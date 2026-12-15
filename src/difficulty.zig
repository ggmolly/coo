//! how hard a chart is on the scale of the game's constants (0 to 20), from its notes alone: osu!'s strain, kept
//! by each hand. its numbers were fitted on the game's 1045 constants, never retune one by hand
const std = @import("std");
const Allocator = std.mem.Allocator;
const phc = @import("phc");
const chart = @import("chart");
const rules = @import("rules");

// what a note adds by its type (tap, drag, hold, flick): a drag or a flick asks for no press of its own
const WEIGHT = [5]f64{ 0, 1, 0.034, 1.084, 0.3 };
// the types from the heaviest
const HEAVIEST = [4]u8{ 3, 1, 4, 2 };
// a note's positionX unit in screen widths, and the screen's height in them
const NOTE_UNIT = 0.05625;
const ASPECT = 9.0 / 16.0;
const SECTION = 0.4;
const FADE = 0.18;

const Hit = struct { t: f64, type: u8, x: f64, y: f64 };
const Hand = struct { strain: f64 = 0, t: f64 = -1e9, x: f64, y: f64 };

// notes at one time from the left, so a chord's left half goes to the left hand
fn earlier(_: void, a: Hit, b: Hit) bool {
    if (a.t != b.t) return a.t < b.t;
    if (a.x != b.x) return a.x < b.x;
    return if (a.y != b.y) a.y < b.y else a.type < b.type;
}

fn segments(gpa: Allocator, events: []const phc.Event) Allocator.Error![]chart.Segment {
    const list = try gpa.alloc(chart.Segment, events.len);
    for (events, list) |e, *s| s.* = .{ .s = e.start, .e = e.end, .a = e.a, .b = e.b };
    return list;
}

// where each note is hit: its line's pose at its time, as chart.ts's parseChart and linePose place it
fn hitsOf(gpa: Allocator, c: *const phc.Chart, rate: f64, hits: *std.ArrayList(Hit)) Allocator.Error!void {
    for (c.lines) |l| {
        const bpm: f64 = l.bpm;
        const move = try gpa.alloc(chart.Move, l.move.len);
        defer gpa.free(move);
        for (l.move, move) |e, *m| {
            const a: f64, const b: f64 = .{ e.a, e.b };
            m.* = if (c.version == 3)
                .{ .s = e.start, .e = e.end, .a = a, .b = b, .a2 = e.a2, .b2 = e.b2 }
            else
                // format 1 packs a move's x and y into one number: x.880.1000 + y.520
                .{ .s = e.start, .e = e.end, .a = @floor(a / 1000) / 880, .b = @floor(b / 1000) / 880, .a2 = @rem(a, 1000) / 520, .b2 = @rem(b, 1000) / 520 };
        }
        const rotate = try segments(gpa, l.rotate);
        defer gpa.free(rotate);
        const alpha = try segments(gpa, l.alpha);
        defer gpa.free(alpha);
        var line: chart.LineTracks = .{ .move = move, .rotate = .{ .segments = rotate }, .alpha = .{ .segments = alpha } };
        for ([_][]const phc.Note{ l.above, l.below }) |notes| for (notes) |n| {
            const sec = @as(f64, @floatFromInt(n.time)) * 1.875 / bpm;
            // engine placeholders are no notes
            if (!(sec >= 0 and sec <= 3600)) continue;
            const pose = chart.pose(&line, sec * bpm / 1.875);
            const reach = @as(f64, n.pos) * NOTE_UNIT;
            try hits.append(gpa, .{ .t = sec / rate, .type = n.type, .x = pose.x + @cos(pose.rotate) * reach, .y = pose.y * ASPECT + @sin(pose.rotate) * reach });
        };
    }
}

// how far a hand is from a note, farther when it just played
fn far(hand: Hand, note: Hit) f64 {
    return @sqrt((note.x - hand.x) * (note.x - hand.x) + (note.y - hand.y) * (note.y - hand.y)) + @as(f64, if (note.t - hand.t < 0.09) 0.086 else 0);
}

pub fn of(gpa: Allocator, c: *const phc.Chart) Allocator.Error!f64 {
    return @min(20, @max(0, try rated(gpa, c, 1)));
}

/// what a play with these modifiers is worth over one without: the chart's difficulty at their speed and with their
/// lanes over its own, times the score's percent of those changing no note (Easy, Hard Rock, Hidden, Flashlight)
pub fn factor(gpa: Allocator, c: *const phc.Chart, mods: u32, seed: u32, mirror: bool) Allocator.Error!f64 {
    var f: f64 = 1;
    for (rules.LIST) |m| {
        if (mods & m.bit & (rules.EZ | rules.HR | rules.HD | rules.FL) != 0) f *= @as(f64, @floatFromInt(m.percent)) / 100;
    }
    if (mods & (rules.HT | rules.NC | rules.RD) == 0) return f;
    const plain = try rated(gpa, c, 1);
    if (plain <= 0) return f;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var modded = try phc.clone(arena.allocator(), c);
    rules.modChart(&modded, mods, seed, mirror);
    return f * @max(0, try rated(gpa, &modded, rules.rate(mods))) / plain;
}

// the fitted scale, uncapped so a ratio of two keeps its meaning past the official range
fn rated(gpa: Allocator, c: *const phc.Chart, rate: f64) Allocator.Error!f64 {
    var hits: std.ArrayList(Hit) = .empty;
    defer hits.deinit(gpa);
    try hitsOf(gpa, c, rate, &hits);
    const h = hits.items;
    if (h.len == 0) return 0;
    std.sort.pdq(Hit, h, {}, earlier);
    var hands = [2]Hand{ .{ .x = 0.25, .y = 0.28 }, .{ .x = 0.75, .y = 0.28 } };
    var peaks: std.ArrayList(f64) = .empty;
    defer peaks.deinit(gpa);
    var peak: f64 = 0;
    var section: f64 = 0;
    var last: f64 = -1e9;
    var from: usize = 0;
    while (from < h.len) {
        const t = h[from].t;
        // notes within 10 ms are hit together
        var to = from + 1;
        while (to < h.len and h[to].t - t < 0.01) to += 1;
        const chord = h[from..to];
        from = to;
        // one note goes to the nearest hand, less so one that just played. several are split left and right
        const left = if (chord.len > 1) chord.len / 2 else @intFromBool(far(hands[0], chord[0]) <= far(hands[1], chord[0]));
        for ([2][]const Hit{ chord[0..left], chord[left..] }, &hands) |notes, *hand| {
            if (notes.len == 0) continue;
            // how soon after the last note, mostly of either hand
            const gap = @max(0.675 * (t - last) + 0.325 * (t - hand.t), 0.001);
            // the heaviest note counts whole, each next one 0.311 of the one before
            var counts: [5]usize = @splat(0);
            var x: f64 = 0;
            var y: f64 = 0;
            for (notes) |n| {
                counts[n.type] += 1;
                x += n.x;
                y += n.y;
            }
            var added: f64 = 0;
            var share: f64 = 1;
            for (HEAVIEST) |kind| for (0..counts[kind]) |_| {
                added += WEIGHT[kind] * share;
                share *= 0.311;
            };
            hand.strain = hand.strain * @exp((hand.t - t) / FADE) + added * (0.109 + @min(1.4, std.math.pow(f64, 0.162 / gap, 2.87)));
            hand.t = t;
            hand.x = x / @as(f64, @floatFromInt(notes.len));
            hand.y = y / @as(f64, @floatFromInt(notes.len));
        }
        last = t;
        const at = @floor((t - h[0].t) / SECTION);
        if (at != section) {
            try peaks.append(gpa, peak);
            peak = 0;
            section = at;
        }
        var both: f64 = 0;
        for (hands) |hand| both += std.math.pow(f64, hand.strain * @exp((hand.t - t) / FADE), 2.362);
        peak = @max(peak, std.math.pow(f64, both, 1.0 / 2.362));
    }
    try peaks.append(gpa, peak);
    // the hardest sections count most, each next one 0.972 of the one before
    std.sort.pdq(f64, peaks.items, {}, std.sort.asc(f64));
    var strain: f64 = 0;
    var share: f64 = 1;
    var i = peaks.items.len;
    while (i > 0) {
        i -= 1;
        const value = peaks.items[i];
        strain += value * share;
        share *= 0.972;
    }
    return 8.683 * std.math.pow(f64, strain, 0.22) - 8.812;
}
