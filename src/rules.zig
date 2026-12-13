//! the modifiers a song can be played with: what they are and what they do to a score, a chart and a note
const std = @import("std");
const base = @import("base");
const phc = @import("phc");
const num = base.num;

/// bit: the modifier in a replay's mods (osu!'s values), percent: what it makes of the score,
/// kind: 0 easier, 1 harder, 2 neither
pub const Mod = struct { bit: u32, id: []const u8, name: []const u8, percent: u16, kind: u2 };

pub const EZ: u32 = 2;
pub const HR: u32 = 16;
pub const HT: u32 = 256;
pub const NC: u32 = 512;
pub const HD: u32 = 8;
pub const FL: u32 = 1024;
pub const SD: u32 = 32;
pub const PF: u32 = 16384;
pub const RD: u32 = 2097152;

/// in modifiers.lua's order
pub const LIST = [9]Mod{
    .{ .bit = EZ, .id = "EZ", .name = "Easy", .percent = 50, .kind = 0 },
    .{ .bit = HR, .id = "HR", .name = "Hard Rock", .percent = 106, .kind = 1 },
    .{ .bit = HT, .id = "HT", .name = "Half Time", .percent = 30, .kind = 0 },
    .{ .bit = NC, .id = "NC", .name = "Nightcore", .percent = 112, .kind = 1 },
    .{ .bit = HD, .id = "HD", .name = "Hidden", .percent = 106, .kind = 1 },
    .{ .bit = FL, .id = "FL", .name = "Flashlight", .percent = 112, .kind = 1 },
    .{ .bit = SD, .id = "SD", .name = "Sudden Death", .percent = 100, .kind = 1 },
    .{ .bit = PF, .id = "PF", .name = "Perfect", .percent = 100, .kind = 1 },
    .{ .bit = RD, .id = "RD", .name = "Random", .percent = 100, .kind = 2 },
};

const ALL = blk: {
    var mask: u32 = 0;
    for (LIST) |m| mask |= m.bit;
    break :blk mask;
};
// the ones that can't go together
const PAIRS = [_]u32{ EZ | HR, HT | NC, SD | PF };

/// validMods: an integer of known bits, no pair of opposites, none in challenge mode
pub fn valid(mods: f64, challenge: f64) bool {
    if (!std.math.isFinite(mods) or @trunc(mods) != mods) return false;
    // js's `&` reads mods modulo 2^32
    var wrapped = @rem(mods, 4294967296.0);
    if (wrapped < 0) wrapped += 4294967296.0;
    const bits: u32 = @trunc(wrapped);
    if (bits & ~ALL != 0) return false;
    for (PAIRS) |pair| if (bits & pair == pair) return false;
    return !(mods != 0 and challenge != 0 and !std.math.isNan(challenge));
}

/// the score's multiplier as a fraction of integers: num, den
pub fn ratio(mods: u32) [2]u64 {
    var n: u64 = 1;
    var d: u64 = 1;
    for (LIST) |m| {
        if (mods & m.bit != 0 and m.percent != 100) {
            n *= m.percent;
            d *= 100;
        }
    }
    return .{ n, d };
}

pub fn multiplier(mods: u32) f64 {
    const r = ratio(mods);
    return @as(f64, @floatFromInt(r[0])) / @as(f64, @floatFromInt(r[1]));
}

/// (score * num + den / 2) floor-divided by den
pub fn total(score: i64, mods: u32) i64 {
    const r = ratio(mods);
    const n: i64 = @intCast(r[0]);
    const d: i64 = @intCast(r[1]);
    // lua's integers wrap
    return @divFloor(score *% n +% @divFloor(d, 2), d);
}

const EASY = [3]f64{ num.f32r(0.112), num.f32r(0.252), num.f32r(0.308) };
/// challenge mode's, which the judge widens each frame by half the average of the last 10 frame times
pub const HARD = [3]f64{ num.f32r(0.04), num.f32r(0.09), num.f32r(0.14) };
const WINDOWS = [3]f64{ num.f32r(0.08), num.f32r(0.18), num.f32r(0.22) };

/// f32-rounded seconds: perfect, good, bad. Hard Rock's are challenge mode's before the judge widens them
pub fn windows(mods: u32) [3]f64 {
    return if (mods & EZ != 0) EASY else if (mods & HR != 0) HARD else WINDOWS;
}

/// the song's speed: 0.75, 1.25 or 1
pub fn rate(mods: u32) f64 {
    return if (mods & HT != 0) 0.75 else if (mods & NC != 0) 1.25 else 1;
}

/// mulberry32, wrapping arithmetic
pub const Random = struct {
    a: u32,

    pub fn next(self: *Random) u32 {
        self.a +%= 0x6D2B79F5;
        const a = self.a;
        var t = (a ^ (a >> 15)) *% (1 | a);
        t = (t +% ((t ^ (t >> 7)) *% (61 | t))) ^ t;
        return t ^ (t >> 14);
    }
};

// Random's, 3 wide and centred on the positions charts put most notes at
const LANES = 5;
const LANE = 3;
const EDGE = @as(f64, LANES * LANE) / 2;

/// the shuffle of modChart: lanes[i] is the lane the notes of lane i go to
pub fn lanes(seed: u32) [5]u8 {
    var random: Random = .{ .a = seed };
    var list: [LANES]u8 = .{ 0, 1, 2, 3, 4 };
    var i: u8 = LANES - 1;
    while (i >= 1) : (i -= 1) {
        const j = random.next() % (i + 1);
        std.mem.swap(u8, &list[i], &list[j]);
    }
    return list;
}

/// moves positionX in place
pub fn modChart(chart: *phc.Chart, mods: u32, seed: u32, mirror: bool) void {
    if (mods & RD == 0) return;
    const shuffle = lanes(seed);
    // the game shuffles after mirroring the chart but the judge mirrors after this, hence the signs
    const sign: f64 = if (mirror) -1 else 1;
    for (chart.lines) |line| {
        for ([2][]phc.Note{ line.above, line.below }) |notes| {
            for (notes) |*note| {
                const x = sign * @as(f64, note.pos);
                if (!(x >= -EDGE and x < EDGE)) continue;
                const lane: u8 = @floor((x + EDGE) / LANE);
                const moved: f64 = @floatFromInt((@as(i32, shuffle[lane]) - lane) * LANE);
                note.pos = @floatCast(sign * num.f32r(x + moved));
            }
        }
    }
}

// js's Math.max(0, Math.min(1, x)): NaN stays, -0 becomes 0
fn clamp(x: f64) f64 {
    if (std.math.isNan(x)) return x;
    return if (x <= 0) 0 else if (x > 1) 1 else x;
}

/// d is in screen heights from the line (a hold's head, 0 once held)
pub fn noteAlpha(mods: u32, d: f64, combo: u32) f64 {
    var alpha: f64 = 1;
    if (mods & HD != 0) alpha *= clamp((d - 0.15) / 0.15);
    if (mods & FL != 0) {
        // Flashlight's range shrinks as the combo grows
        const lit: f64 = if (combo >= 200) 0.75 else if (combo >= 100) 0.8125 else 1;
        alpha *= clamp((0.7 * lit - d) / (0.15 * lit));
    }
    return alpha;
}

const testing = std.testing;

fn int(comptime T: type, v: base.Value) T {
    return @intCast(v.integer);
}

fn float(v: base.Value) f64 {
    return base.number(v).?;
}

// rows of the old modifiers.lua (ratio, total, random, lanes) and modifiers.ts (the rest)
test "golden" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const fixtures = @import("fixtures");
    const golden = try base.parse(arena.allocator(), fixtures.golden);
    const rows = base.items(base.get(golden, "lua")).len + base.items(base.get(golden, "ts")).len;
    try testing.expectEqual(30, rows);
    for ([2][]const u8{ "lua", "ts" }) |side| for (base.items(base.get(golden, side))) |row| {
        const map = row;
        if (base.get(map, "ratio") != .null) {
            const mods = int(u32, base.get(map, "mods"));
            const r = ratio(mods);
            try testing.expectEqual(int(u64, base.get(map, "ratio").array.items[0]), r[0]);
            try testing.expectEqual(int(u64, base.get(map, "ratio").array.items[1]), r[1]);
            for ([_]i64{ 0, 1, 999999, 1000000, 654321 }, base.get(map, "total").array.items) |score, want|
                try testing.expectEqual(int(i64, want), total(score, mods));
        } else if (base.get(map, "random") != .null) {
            const seed = int(u32, base.get(map, "seed"));
            var random: Random = .{ .a = seed };
            for (base.get(map, "random").array.items) |want| try testing.expectEqual(int(u32, want), random.next());
            const shuffle = lanes(seed);
            for (base.get(map, "lanes").array.items, shuffle) |want, got| try testing.expectEqual(int(u8, want), got);
        } else if (base.get(map, "valid") != .null) {
            const mods = int(u32, base.get(map, "mods"));
            try testing.expectEqual(base.get(map, "valid").bool, valid(@floatFromInt(mods), float(base.get(map, "challenge"))));
            try testing.expectEqual(float(base.get(map, "multiplier")), multiplier(mods));
            try testing.expectEqual(float(base.get(map, "rate")), rate(mods));
            for (base.get(map, "windows").array.items, windows(mods)) |want, got| try testing.expectEqual(float(want), got);
        } else if (base.get(map, "alpha") != .null) {
            const mods = int(u32, base.get(map, "mods"));
            const got = noteAlpha(mods, float(base.get(map, "d")), int(u32, base.get(map, "combo")));
            try testing.expectEqual(float(base.get(map, "alpha")), got);
        } else {
            var diag: phc.Diagnostic = .{};
            var chart = try phc.decode(arena.allocator(), fixtures.tap, &diag);
            const mods = int(u32, base.get(map, "mods"));
            modChart(&chart, mods, int(u32, base.get(map, "seed")), base.get(map, "mirror").bool);
            const want = base.get(map, "x").array.items;
            var at: usize = 0;
            for (chart.lines) |line| for ([2][]phc.Note{ line.above, line.below }) |notes| for (notes) |note| {
                try testing.expectEqual(int(u32, want[at]), num.bits(note.pos));
                at += 1;
            };
            try testing.expectEqual(want.len, at);
        }
    };
}
