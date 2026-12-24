//! judges a replay on its chart as the game does, whole or fed live: web/src/judge.ts statement by statement,
//! every value an f32 and every operation rounding once, like the game
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const phc = @import("phc");
const replay = @import("replay");
const rules = @import("rules");

pub const introsort = @import("introsort.zig");
pub const blocks = @import("blocks.zig");

const f = base.num.f32r;
const PI = f(std.math.pi);
const C = f(@as(f64, 16) / 9); // the aspect charts are laid out for, compared against
const C2 = 1.7777780294418335; // and divided by
const NEAR = 0.009999999776482582; // notes this close in time compete by distance
const TAP_REACH = 1.899999976158142; // world units along the line
const REACH = 2.0999999046325684; // for drags and flicks
const HOLD_REACH = 1.899999976158142;
const HELD = 20; // the fingers JudgeLineControl's fingerPositionX and Y hold
const DRAG_WINDOW = 0.10000000149011612;
const LAND = 0.004999999888241291; // drags and flicks are scored this close to the line
// how far a touch must be inside a block area to lose its finger: the level sets 0.05 of the play height (10)
const INSET = 0.5;

/// what of a replay's header the judge reads
pub const Screen = struct { mods: u32, seed: u32, mirror: bool, challenge: u8, width: f64, height: f64, dpi: f64 };

pub const PERFECT = 0;
pub const GOOD = 1;
pub const BAD = 2;
pub const MISS = 3;

/// judgement: PERFECT, GOOD, BAD or MISS. hit: a hold's head hit, even if the hold is dropped later. offset: seconds
/// late, negative when early, none for drags and flicks
pub const Hit = extern struct {
    t: f64,
    hit: f64,
    offset: f64,
    line: u32,
    index: u32,
    judgement: u8,
    below: bool,
    hasHit: bool,
    hasOffset: bool,
};

/// score is NaN for a chart without notes
pub const Result = struct {
    score: f64,
    maxcombo: f64,
    perfect: f64,
    good: f64,
    bad: f64,
    miss: f64,
    early: f64,
    late: f64,
    /// the score PetrichorLevelMod leaves the play with: a miss while a finger is in a block area freezes it. only
    /// chapter 9's story loads it and replays don't say when. NaN without such a miss
    frozen: f64,
    /// song time, combo, score after each frame that changed them
    timeline: []const [3]f64,
    hits: []const Hit,
};

const jsMax = base.num.jsMax;
const jsMin = base.num.jsMin;
const jsRem = base.num.rem;

// the game's ChartNote, with its control's state. its times and positions are f32 roundings, kept exactly
const Note = struct {
    type: u8,
    realTime: f32,
    holdTime: f32,
    positionX: f32,
    line: u32,
    isJudged: bool = false,
    isJudgedForFlick: bool = false,
    // its index in its line's list (above, then below), for the viewer
    below: bool,
    index: u32,
    // a fan chart's judge area: a touch's distance along the line to it is divided by this (extras.lua)
    reach: ?f64,
    // per note control state, a hold also keeps when its head was hit
    c: struct {
        isJudged: bool = false,
        judged: bool = false,
        missed: bool = false,
        over: bool = false,
        perfect: bool = false,
        safe: i32 = 0,
        at: f32 = 0,
        head: f32 = 0,
    } = .{},
};

// every value is an f32 rounding, so f32 keeps it exactly at half the room
const Turn = struct { startTime: f32, endTime: f32, start: f32, end: f32 };
const Move = struct { startTime: f32, endTime: f32, start: f32, end: f32, start2: f32, end2: f32 };

const Line = struct {
    move: []const Move,
    rotate: []const Turn,
    moveIndex: usize = 0,
    rotateIndex: usize = 0,
    // the line's state from the last update, which this frame's fingers are measured against
    x: f64 = 0,
    y: f64 = 0,
    theta: f64 = 0,
    // events ending in order: any frame's index walk gets the same event, so it moves only when measured
    sorted: bool,
    // the measure its fingers were last measured in, and the game's numOfFingers then, which can pass HELD
    stamp: u64 = 0,
    numOfFingers: usize = 0,
    // sin and cos of the angles last made of theta
    trigOf: ?f64 = null,
    sin1: f64 = 0,
    cos1: f64 = 0,
    sin2: f64 = 0,

    // NoteUpdateManager's move to now
    fn update(line: *Line, now: f64) void {
        line.moveIndex = eventIndex(line.move, line.moveIndex, now);
        line.rotateIndex = eventIndex(line.rotate, line.rotateIndex, now);
        if (!(now >= 0)) {
            line.x = 0;
            line.y = 0;
        } else {
            if (line.moveIndex < line.move.len) {
                const e = &line.move[line.moveIndex];
                line.x = lerp(e, now, e.start, e.end);
                line.y = lerp(e, now, e.start2, e.end2);
            }
            if (line.rotateIndex < line.rotate.len) {
                const r = &line.rotate[line.rotateIndex];
                line.theta = lerp(r, now, r.start, r.end);
            }
        }
    }
};

fn inOrder(list: anytype) bool {
    if (list.len < 2) return true;
    for (list[0 .. list.len - 1], list[1..]) |a, b| if (!(a.endTime <= b.endTime)) return false;
    return true;
}

// a line without notes is measured only when its events, out of order, move it every frame. with bpm > 0 the
// seconds keep the beats' order, so ascending beats spare converting events nothing reads
fn unread(line: *const phc.Line) bool {
    if (line.above.len + line.below.len > 0 or !(line.bpm > 0)) return false;
    for ([2][]const phc.Event{ line.move, line.rotate }) |list| {
        if (list.len > 1) for (list[0 .. list.len - 1], list[1..]) |a, b| if (!(a.end <= b.end)) return false;
    }
    return true;
}

const Finger = struct {
    id: i32,
    lastMove: [2]f64,
    nowMove: [2]f64,
    positions: [3][2]f64, // the last three, newest first
    phase: u8,
    isNewFlick: bool,
    stopped: bool,
};

// extrapolated past the segment's ends like the game
fn lerp(e: anytype, now: f64, from: f64, to: f64) f64 {
    return f(f(f(f(to - from) * f(now - e.startTime)) / f(e.endTime - e.startTime)) + from);
}

// the first event ending after now, moved from where it was last frame (UpdateJudgeLineEventIndex)
fn eventIndex(list: anytype, index: usize, now: f64) usize {
    var i = index;
    while (i + 1 < list.len and !(list[i].endTime > now)) i += 1;
    while (i > 0 and list[i - 1].endTime > now) i -= 1;
    return i;
}

fn length(v: [2]f64) f64 {
    return f(@sqrt(f(f(v[0] * v[0]) + f(v[1] * v[1]))));
}

// the note sorts: by floor position within a line, then every note by time
fn byFloor(list: []const phc.Note, a: u32, b: u32) i32 {
    return introsort.compare(f(list[a].fp), f(list[b].fp));
}

fn byRealTime(notes: []const Note, a: u32, b: u32) i32 {
    return introsort.compare(notes[a].realTime, notes[b].realTime);
}

// the extras the judge reads: the play area's aspect and the notes' reach
fn extrasOf(arena: Allocator, chart: *const phc.Chart) Allocator.Error!base.Value {
    const text = chart.extras orelse return .null;
    return base.parse(arena, text) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Json => .null,
    };
}

fn listOf(v: base.Value) []const base.Value {
    return if (v == .array) v.array.items else &.{};
}

/// a chart's block areas, from the tail phc keeps of it. what is not a list of objects reads as none
fn areasOf(arena: Allocator, temp: Allocator, chart: *const phc.Chart, mirror: bool) Allocator.Error![]blocks.Block {
    const tail = chart.blocks orelse return &.{};
    if (tail.len == 0) return &.{};
    const text = try std.mem.concat(temp, u8, &.{ "{", tail[1..] });
    const tree = base.parse(temp, text) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Json => return &.{},
    };
    const list = listOf(base.get(tree, "blockAreaList"));
    const areas = try arena.alloc(blocks.Block, list.len);
    for (list, areas) |value, *b| {
        b.* = try blocks.parse(arena, value, true);
        if (mirror) blocks.mirrorBlock(b);
    }
    return areas;
}

pub const Judge = struct {
    gpa: Allocator,
    // what lives as long as the judge and never grows
    arena: std.heap.ArenaAllocator,
    screen: Screen,
    windows: [3]f64,
    lastDeltas: [10]f64 = undefined,
    aspect: f64,
    flickSpeed: f64,
    areaW: f64,
    notes: []Note,
    byTime: []u32,
    // the notes of each kind that came within 2 seconds of now, by index, the judged ones left out
    queue: [4][]u32,
    // byTime up to it went into the queues
    queued: usize = 0,
    lines: []Line,
    // the move and rotate events of every line, sliced by them
    moves: []Move,
    turns: []Turn,
    // the lines that move every frame, their events out of order
    unsorted: []u32,
    areas: []blocks.Block,
    // fingerX and fingerY of every line, HELD each, from the first `measured` fingers `held` where they were
    fingerX: []f64,
    fingerY: []f64,
    held: [HELD][2]f64 = undefined,
    measured: usize = 0,
    epoch: u64 = 0,
    // the now of the lines' last update when it was >= 0, and of the last one >= 0, then as the last measure saw them
    moved: ?f64 = null,
    turned: ?f64 = null,
    seen: [2]?f64 = .{ null, null },
    fingers: std.ArrayList(Finger) = .empty,
    blocked: std.ArrayList(i32) = .empty,
    // whether a live touch was in a block area at the last CheckBlocks
    touching: bool = false,
    frozen: f64 = std.math.nan(f64),
    hits: std.ArrayList(Hit) = .empty,
    timeline: std.ArrayList([3]f64) = .empty,
    tally: [8]f64 = @splat(0),
    combo: f64 = 0,
    now: f64 = 0,
    before: f64 = 0,
    total: f64,
    fed: u64 = 0,

    /// reads the chart through rules.modChart and the mirror, on a clone when it moves notes
    pub fn init(gpa: Allocator, chart: *const phc.Chart, screen: Screen) Allocator.Error!Judge {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const kept = arena.allocator();
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        const temp = scratch.allocator();
        var raw = chart.*;
        if (screen.mods & rules.RD != 0) {
            raw = try phc.clone(temp, chart);
            rules.modChart(&raw, screen.mods, screen.seed, screen.mirror);
        }
        const extras = try extrasOf(temp, &raw);

        const aspect = f(screen.width / screen.height);
        // lines and notes are laid out in the chart's play area when it's narrower than the screen (extras.lua's
        // phigrospp.box, the same sums), touches on the whole screen
        const box = base.number(base.get(extras, "aspect"));
        const width = if (box) |b|
            (if (b < screen.width / screen.height and b < @as(f64, 16) / 9) @floor(screen.height * b + 0.5) else screen.width)
        else
            screen.width;
        const layout = f(width / screen.height);
        const mirror = screen.mirror;
        const narrow = layout <= C;

        var count: usize = 0;
        var moved: usize = 0;
        var turned: usize = 0;
        for (raw.lines) |*line| {
            count += line.above.len + line.below.len;
            if (unread(line)) continue;
            moved += line.move.len;
            turned += line.rotate.len;
        }
        const notes = try kept.alloc(Note, count);
        const lines = try kept.alloc(Line, raw.lines.len);
        // apart from the arena, which would reserve half as much again
        const moves = try gpa.alloc(Move, moved);
        errdefer gpa.free(moves);
        const turns = try gpa.alloc(Turn, turned);
        errdefer gpa.free(turns);
        var freeMoves = moves;
        var freeTurns = turns;
        var made: usize = 0;
        for (raw.lines, lines, 0..) |*rawLine, *line, i| {
            if (unread(rawLine)) {
                line.* = .{ .move = &.{}, .rotate = &.{}, .sorted = true };
                continue;
            }
            const bpm = f(rawLine.bpm);
            const Sums = struct {
                bpm: f64,
                width: f64,
                height: f64,
                narrow: bool,
                mirror: bool,
                version: i64,

                fn toSec(s: *const @This(), x: f64) f32 {
                    return @floatCast(f(f(f(@trunc(x)) * 1.875) / s.bpm));
                }

                fn lineX(s: *const @This(), v: f64) f32 {
                    return @floatCast(if (s.narrow)
                        f(f(s.width) * f(f(f(f(v) - 0.5) * 10) / f(s.height)))
                    else
                        f(f(f(f(f(v) - 0.5) * 10) / 9) * 16));
                }

                fn packedX(s: *const @This(), q: f64) f64 {
                    return if (s.narrow)
                        f(f(s.width) * f(f(f(f(f(q - 440) / 440) * 5)) / f(s.height)))
                    else
                        f(f(f(f(f(f(q - 440) / 440) * 5) / 9) * 16));
                }

                // mirror mode flips the chart before anything else (Chart.Mirror)
                fn flip(s: *const @This(), v: f64) f64 {
                    return if (!s.mirror)
                        f(v)
                    else if (s.version == 1)
                        f(f(880000 - f(v)) + f(f(jsRem(f(v), 1000)) * 2))
                    else
                        f(1 - f(v));
                }

                // format 1 packs x * 1000 + y
                fn unpack(s: *const @This(), value: f64) [2]f32 {
                    const v = @trunc(f(value));
                    return .{ @floatCast(s.packedX(@trunc(v / 1000))), @floatCast(f(f(jsRem(v, 1000) - 260) / 52)) };
                }
            };
            const sums: Sums = .{
                .bpm = bpm,
                .width = width,
                .height = screen.height,
                .narrow = narrow,
                .mirror = mirror,
                .version = raw.version,
            };

            // by notesBelow, notesAbove
            const reach = [2][]?f64{
                try temp.alloc(?f64, rawLine.below.len),
                try temp.alloc(?f64, rawLine.above.len),
            };
            for (reach) |side| @memset(side, null);
            const lineExtras = listOf(base.get(extras, "lines"));
            if (i < lineExtras.len) for (listOf(base.get(lineExtras[i], "looks"))) |look| {
                const above = base.number(base.get(look, "above")) orelse continue;
                const place = base.number(base.get(look, "i")) orelse continue;
                if (above != 0 and above != 1) continue;
                const side = reach[@as(usize, @trunc(above))];
                if (!(place >= 0 and place < @as(f64, @floatFromInt(side.len)) and @floor(place) == place)) continue;
                side[@as(usize, @trunc(place))] = base.number(base.get(look, "reach"));
            };

            for ([2][]const phc.Note{ rawLine.above, rawLine.below }, [2]bool{ false, true }) |list, below| {
                const sorted = try temp.alloc(u32, list.len);
                for (sorted, 0..) |*index, k| index.* = @intCast(k);
                introsort.sort(u32, sorted, list, byFloor);
                for (sorted) |index| {
                    const note = list[index];
                    var positionX = if (mirror) -f(note.pos) else f(note.pos);
                    if (layout < C) positionX = f(f(layout / C2) * positionX);
                    notes[made] = .{
                        .type = note.type,
                        .realTime = @floatCast(f(f(@floatFromInt(note.time)) * 1.875) / bpm),
                        .holdTime = @floatCast(f(f(@trunc(f(f(note.hold) + 9.999999747378752e-5))) * 1.875) / bpm),
                        .positionX = @floatCast(positionX),
                        .line = @intCast(i),
                        .below = below,
                        .index = index,
                        .reach = reach[@intFromBool(!below)][index],
                    };
                    made += 1;
                }
            }

            const move = freeMoves[0..rawLine.move.len];
            const rotate = freeTurns[0..rawLine.rotate.len];
            freeMoves = freeMoves[move.len..];
            freeTurns = freeTurns[rotate.len..];
            for (rawLine.move, move) |e, *s| {
                s.startTime = sums.toSec(e.start);
                s.endTime = sums.toSec(e.end);
                if (raw.version == 3) {
                    s.start = sums.lineX(sums.flip(e.a));
                    s.end = sums.lineX(sums.flip(e.b));
                    s.start2 = @floatCast(f(f(f(e.a2) - 0.5) * 10));
                    s.end2 = @floatCast(f(f(f(e.b2) - 0.5) * 10));
                } else {
                    const start = sums.unpack(sums.flip(e.a));
                    const end = sums.unpack(sums.flip(e.b));
                    s.start = start[0];
                    s.start2 = start[1];
                    s.end = end[0];
                    s.end2 = end[1];
                }
            }
            for (rawLine.rotate, rotate) |e, *s| s.* = .{
                .startTime = sums.toSec(e.start),
                .endTime = sums.toSec(e.end),
                .start = if (mirror) -e.a else e.a,
                .end = if (mirror) -e.b else e.b,
            };
            line.* = .{ .move = move, .rotate = rotate, .sorted = inOrder(move) and inOrder(rotate) };
        }

        // taps, drags, holds, flicks, in the order the game makes them
        var sizes: [4]usize = @splat(0);
        for (notes) |note| if (note.type >= 1 and note.type <= 4) {
            sizes[note.type - 1] += 1;
        };
        var queue: [4][]u32 = undefined;
        for (&queue, sizes) |*list, size| list.* = (try kept.alloc(u32, size))[0..0];
        const byTime = try kept.alloc(u32, notes.len);
        for (byTime, 0..) |*index, k| index.* = @intCast(k);
        introsort.sort(u32, byTime, @as([]const Note, notes), byRealTime);
        const areas = try areasOf(kept, temp, &raw, mirror);
        var unsorted = try kept.alloc(u32, lines.len);
        var moving: usize = 0;
        for (lines, 0..) |line, i| if (!line.sorted) {
            unsorted[moving] = @intCast(i);
            moving += 1;
        };
        unsorted = unsorted[0..moving];

        return .{
            .gpa = gpa,
            .arena = arena,
            .screen = screen,
            .windows = rules.windows(screen.mods),
            .aspect = aspect,
            .flickSpeed = f(f(@as(f64, 0.05999999865889549) / 380) * f(screen.dpi)),
            // the play area of block areas, width capped at 16:9
            .areaW = 10 * jsMin(aspect, @as(f64, 16) / 9),
            .notes = notes,
            .byTime = byTime,
            .queue = queue,
            .lines = lines,
            .moves = moves,
            .turns = turns,
            .unsorted = unsorted,
            .areas = areas,
            .fingerX = try kept.alloc(f64, lines.len * HELD),
            .fingerY = try kept.alloc(f64, lines.len * HELD),
            .total = f(@floatFromInt(notes.len)),
        };
    }

    pub fn deinit(self: *Judge) void {
        self.fingers.deinit(self.gpa);
        self.blocked.deinit(self.gpa);
        self.hits.deinit(self.gpa);
        self.timeline.deinit(self.gpa);
        self.gpa.free(self.moves);
        self.gpa.free(self.turns);
        self.arena.deinit();
    }

    fn toWorld(self: *const Judge, px: f64, py: f64) [2]f64 {
        return .{
            f(f(f(f(px / self.screen.width) * 2) - 1) * f(5 * self.aspect)),
            f(f(f(f(py / self.screen.height) * 2) - 1) * 5),
        };
    }

    // ScoreControl.Update and the result's rounding. challenge mode leaves the combo out
    fn currentScore(self: *const Judge) f64 {
        const accuracy = f(f(f(f(self.tally[3]) * 0.6499999761581421) + f(self.tally[2])) / self.total);
        const raw = if (self.screen.challenge == 1)
            f(accuracy * 1000000)
        else
            f(f(accuracy * 900000) + f(f(f(self.tally[1]) * 100000) / self.total));
        return @trunc(f(jsMin(1000000, jsMax(0, raw)) + 0.5));
    }

    fn score(self: *Judge, note: *const Note, judgement: u8, late: ?f64, hit: ?f64) Allocator.Error!void {
        try self.hits.append(self.gpa, .{
            .t = self.now,
            .hit = hit orelse 0,
            .offset = late orelse 0,
            .line = note.line,
            .index = note.index,
            .judgement = judgement,
            .below = note.below,
            .hasHit = hit != null,
            .hasOffset = late != null,
        });
        // ScoreControl.Update runs after the notes: the frozen score is the last frame's
        if (judgement == MISS and self.touching and std.math.isNan(self.frozen))
            self.frozen = if (self.timeline.getLastOrNull()) |last| last[2] else 0;
        self.tally[2 + judgement] += 1;
        if (judgement == BAD or judgement == MISS) self.combo = 0 else self.combo += 1;
        if (judgement == GOOD) {
            // a good always has its offset
            if (late.? > 0) self.tally[7] += 1 else self.tally[6] += 1;
        }
    }

    fn has(ids: []const i32, id: i32) bool {
        return std.mem.findScalar(i32, ids, id) != null;
    }

    fn present(touches: []const replay.Touch, id: i32) ?*const replay.Touch {
        for (touches) |*touch| if (touch.id == id) return touch;
        return null;
    }

    fn xsOf(self: *Judge, line: u32) []f64 {
        self.measureLine(line);
        return self.fingerX[line * HELD ..][0..@min(self.lines[line].numOfFingers, HELD)];
    }

    fn ysOf(self: *Judge, line: u32) []f64 {
        self.measureLine(line);
        return self.fingerY[line * HELD ..][0..@min(self.lines[line].numOfFingers, HELD)];
    }

    // the game's walk of a line's fingers reads past its arrays and throws, ending the update that walked
    fn walked(self: *const Judge, line: u32) error{IndexOutOfRange}!void {
        if (self.lines[line].numOfFingers > HELD) return error.IndexOutOfRange;
    }

    // where finger k's tests read a note: one with a reach is moved toward the finger, as extras.lua does to the
    // game's note for the time of CheckNote and CheckFlick
    fn at(self: *Judge, note: *const Note, k: usize) f64 {
        const x = self.xsOf(note.line)[k];
        return if (note.reach) |reach| f(x + (note.positionX - x) / reach) else note.positionX;
    }

    fn distance(self: *Judge, note: *const Note, k: usize) f64 {
        return f(@abs(f(self.at(note, k) - self.xsOf(note.line)[k])) + @abs(f(self.ysOf(note.line)[k] / 2.200000047683716)));
    }

    fn window(self: *const Judge, ahead: f64, behind: f64) [2]isize {
        const notes = self.notes;
        const byTime = self.byTime;
        // byTime is sorted with NaN first, which ends the game's walk before it starts
        if (byTime.len == 0 or std.math.isNan(notes[byTime[0]].realTime)) return .{ -1, -1 };
        const limit = f(self.now + ahead);
        var lo: usize = 0;
        var hi: usize = byTime.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (notes[byTime[mid]].realTime < limit) lo = mid + 1 else hi = mid;
        }
        const end = @as(isize, @intCast(lo)) - 1;
        var start = end;
        while (start >= 1 and notes[byTime[@intCast(start - 1)]].realTime > f(self.now + behind)) start -= 1;
        return .{ start, end };
    }

    // a note with a reach has the fingers moved toward it instead, as extras.lua does for drags and holds
    fn fingersNear(self: *Judge, note: *const Note, reach: f64) bool {
        for (self.xsOf(note.line)) |x| {
            const moved = if (note.reach) |r| f(note.positionX + (x - note.positionX) / r) else x;
            if (@abs(f(moved - note.positionX)) < reach) return true;
        }
        return false;
    }

    /// frames index `touches` as replay.decode leaves them. allocates only when hits and the timeline grow
    pub fn feed(self: *Judge, frames: []const replay.Frame, touches: []const replay.Touch) Allocator.Error!void {
        for (frames) |*frame| try self.step(frame, touches[frame.first..][0..frame.count]);
        self.tally[0] = self.currentScore();
    }

    fn step(self: *Judge, fr: *const replay.Frame, touches: []const replay.Touch) Allocator.Error!void {
        const index = self.fed;
        self.fed += 1;
        self.before = self.now;
        self.now = fr.t;
        const now = self.now;
        const dt: f64 = fr.dt;
        // a ring of the last 10, summed in its slot order like ProgressControl.Update. Hard Rock plays with
        // challenge mode's windows, mods/modifiers.lua widens them the same way
        if (self.screen.challenge == 1 or self.screen.mods & rules.HR != 0) {
            self.lastDeltas[@intCast(index % 10)] = dt;
            const deltas = self.lastDeltas[0..@intCast(@min(index + 1, 10))];
            var sum: f64 = 0;
            for (deltas) |delta| sum = f(sum + delta);
            const half = f(f(sum / @as(f64, @floatFromInt(deltas.len))) * 0.5);
            for (&self.windows, rules.HARD) |*w, c| w.* = f(half + c);
        }
        const P, const G, const B = self.windows;

        // FingerManagement: follow the touches, then tell new flicks
        {
            var k: usize = 0;
            for (self.blocked.items) |id| if (present(touches, id) != null) {
                self.blocked.items[k] = id;
                k += 1;
            };
            self.blocked.items.len = k;
        }
        for (touches) |touch| {
            if (has(self.blocked.items, touch.id)) continue;
            for (self.fingers.items) |finger| {
                if (finger.id == touch.id) break;
            } else {
                const p = self.toWorld(touch.x, touch.y);
                try self.fingers.append(self.gpa, .{
                    .id = touch.id,
                    .lastMove = .{ 0, 0 },
                    .nowMove = .{ 0, 0 },
                    .positions = .{ p, p, p },
                    .phase = 0,
                    .isNewFlick = false,
                    .stopped = true,
                });
            }
        }
        {
            var k: usize = 0;
            for (self.fingers.items) |finger| if (present(touches, finger.id) != null) {
                self.fingers.items[k] = finger;
                k += 1;
            };
            self.fingers.items.len = k;
        }
        for (self.fingers.items) |*finger| {
            const touch = present(touches, finger.id).?;
            const p = self.toWorld(touch.x, touch.y);
            const last = finger.positions;
            finger.positions = .{ p, last[0], last[1] };
            finger.lastMove = finger.nowMove;
            finger.nowMove = .{ f(p[0] - finger.positions[2][0]), f(p[1] - finger.positions[2][1]) };
            finger.phase = touch.phase;
        }
        for (self.fingers.items) |*finger| {
            const lastLength = length(finger.lastMove);
            var speed: f64 = 0;
            if (lastLength > 0.10000000149011612)
                speed = f(f(f(finger.lastMove[0] * finger.nowMove[0]) + f(finger.lastMove[1] * finger.nowMove[1])) / lastLength);
            const v = f(f(speed / 60) / dt);
            if (!(v >= self.flickSpeed) or finger.stopped) {
                const s = f(f(length(finger.nowMove) / 60) / dt);
                const threshold = f(self.flickSpeed * 5);
                finger.isNewFlick = s >= threshold;
                finger.stopped = !(s >= threshold);
            }
        }

        // JudgeControl: fingers measured against the lines as they were last frame, then taps and flicks. it waits
        // while the music doesn't play, so the notes judge themselves with the fingers it last measured
        if (now >= 0 and !fr.still) {
            // JudgeControl.CheckBlocks: a live touch in an enabled area loses its finger. the areas move in their own
            // Update after it, so they stand where the last frame drew them
            if (self.areas.len > 0) {
                self.touching = false;
                for (touches) |touch| {
                    if (replay.lifted(touch.phase)) continue;
                    if (!has(self.blocked.items, touch.id)) {
                        const x, const y = self.toWorld(touch.x, touch.y);
                        if (!blocks.blocking(self.areas, now, self.before, x, y, self.areaW, 10, INSET)) continue;
                        try self.blocked.append(self.gpa, touch.id);
                    }
                    self.touching = true;
                }
                var k: usize = 0;
                for (self.fingers.items) |finger| if (!has(self.blocked.items, finger.id)) {
                    self.fingers.items[k] = finger;
                    k += 1;
                };
                self.fingers.items.len = k;
            }
            if (self.measure()) for (self.fingers.items, 0..) |*finger, k| {
                if (finger.phase == replay.BEGAN) self.tap(k, P, G, B);
                if (finger.isNewFlick) self.flick(finger, k, P);
            };
        }

        // NoteUpdateManager: the lines move to now, then every note close enough judges itself
        for (self.unsorted) |i| self.lines[i].update(now);
        self.moved = if (now >= 0) now else null;
        if (now >= 0) self.turned = now;
        // a judged note leaves its list, the others keep their order
        const soon = f(now + 2);
        while (self.queued < self.byTime.len) : (self.queued += 1) {
            const n = self.byTime[self.queued];
            const note = &self.notes[n];
            if (note.realTime > soon) break;
            if (note.type < 1 or note.type > 4) continue;
            const list = &self.queue[note.type - 1];
            list.len += 1;
            var k = list.len - 1;
            while (k > 0 and list.*[k - 1] > n) : (k -= 1) list.*[k] = list.*[k - 1];
            list.*[k] = n;
        }
        // a note that throws leaves itself and the ones after it for the next frame
        var thrown = false;
        for (&self.queue) |*list| {
            var k: usize = 0;
            for (list.*) |n| {
                const note = &self.notes[n];
                if (!thrown and !(note.realTime > soon)) {
                    const over = self.judgeNote(note, P, G) catch |err| switch (err) {
                        error.IndexOutOfRange => over: {
                            thrown = true;
                            break :over false;
                        },
                        else => |e| return e,
                    };
                    if (over) continue;
                }
                list.*[k] = n;
                k += 1;
            }
            list.len = k;
        }

        // ScoreControl: the max combo is sampled once a frame
        if (self.combo > self.tally[1]) self.tally[1] = self.combo;
        const scored = self.currentScore();
        const items = self.timeline.items;
        if (items.len == 0 or items[items.len - 1][1] != self.combo or items[items.len - 1][2] != scored)
            try self.timeline.append(self.gpa, .{ now, self.combo, scored });
    }

    // GetFingerPosition: fingerX and fingerY of every line against the fingers, made when a test reads them. past HELD
    // fingers it throws on the first line, which keeps the count and HELD of them, the others what they had
    fn measure(self: *Judge) bool {
        const fingers = self.fingers.items;
        const thrown = fingers.len > HELD and self.lines.len > 0;
        if (thrown) for (0..self.lines.len) |i| self.measureLine(@intCast(i));
        self.measured = @min(fingers.len, HELD);
        for (fingers[0..self.measured], self.held[0..self.measured]) |finger, *p| p.* = finger.positions[0];
        self.epoch += 1;
        self.seen = .{ self.moved, self.turned };
        if (thrown) {
            self.measureLine(0);
            self.lines[0].numOfFingers = fingers.len;
            for (self.lines[1..]) |*line| line.stamp = self.epoch;
            return false;
        }
        // the others move after this, before what is measured now is read
        for (self.unsorted) |i| self.measureLine(i);
        return true;
    }

    fn measureLine(self: *Judge, i: u32) void {
        const line = &self.lines[i];
        if (line.stamp == self.epoch) return;
        line.stamp = self.epoch;
        line.numOfFingers = self.measured;
        if (self.measured == 0) return;
        if (line.sorted) {
            line.x = 0;
            line.y = 0;
            if (self.seen[0]) |now| if (line.move.len > 0) {
                line.moveIndex = eventIndex(line.move, line.moveIndex, now);
                const e = &line.move[line.moveIndex];
                line.x = lerp(e, now, e.start, e.end);
                line.y = lerp(e, now, e.start2, e.end2);
            };
            if (self.seen[1]) |now| if (line.rotate.len > 0) {
                line.rotateIndex = eventIndex(line.rotate, line.rotateIndex, now);
                const r = &line.rotate[line.rotateIndex];
                line.theta = lerp(r, now, r.start, r.end);
            };
        }
        if (line.trigOf == null or @as(u64, @bitCast(line.trigOf.?)) != @as(u64, @bitCast(line.theta))) {
            line.trigOf = line.theta;
            line.sin1 = f(@sin(f(f(line.theta / -180) * PI)));
            line.cos1 = f(@cos(f(f(line.theta / -180) * PI)));
            line.sin2 = f(@sin(f(f(line.theta / 180) * PI)));
        }
        const sin1 = line.sin1;
        const cos1 = line.cos1;
        const sin2 = line.sin2;
        const xs = self.fingerX[i * HELD ..][0..self.measured];
        const ys = self.fingerY[i * HELD ..][0..self.measured];
        for (self.held[0..self.measured], xs, ys) |p, *x, *y| {
            const fx, const fy = p;
            x.* = f(f(f(line.y - fy) * sin1) - f(f(line.x - fx) * cos1));
            y.* = f(f(f(line.x - fx) * sin2) - f(cos1 * f(line.y - fy)));
        }
    }

    fn tap(self: *Judge, k: usize, P: f64, G: f64, B: f64) void {
        const now = self.now;
        const start, const end = self.window(B, -G);
        var min: f64 = 10000;
        var code: ?*Note = null;
        if (start >= 0 and start <= end) {
            for (self.byTime[@intCast(start)..@intCast(end + 1)]) |i| {
                const n = &self.notes[i];
                const along = @abs(f(self.at(n, k) - self.xsOf(n.line)[k]));
                if (n.isJudged) continue;
                if (!(f(n.realTime - now) < f(min + NEAR))) continue;
                if (!(along < TAP_REACH)) continue;
                var badTime = B;
                if (along > 0.8999999761581421)
                    badTime = f(B + f(f(f(along + -0.8999999761581421) * P) * -0.5));
                if (f(n.realTime - now) > badTime) continue;
                var take = code == null;
                if (code) |c| {
                    if (c.type == 2 or c.type == 4)
                        take = true
                    else if ((n.type == 1 or n.type == 3) and !(@abs(f(c.realTime - n.realTime)) > NEAR))
                        take = self.distance(n, k) < self.distance(c, k);
                }
                if (take) {
                    code = n;
                    min = @abs(f(n.realTime - now));
                }
            }
            if (code) |c| if (c.type != 4) {
                c.isJudged = true;
            };
        }
    }

    fn flick(self: *Judge, finger: *Finger, k: usize, P: f64) void {
        const now = self.now;
        const W = f(P * 1.75);
        const start, const end = self.window(W, f(P * -1.75));
        var min: f64 = 10000;
        var code: ?*Note = null;
        if (start >= 0 and start <= end) {
            for (self.byTime[@intCast(start)..@intCast(end + 1)]) |i| {
                const n = &self.notes[i];
                if (n.type != 4 or n.isJudgedForFlick) continue;
                if (!(f(n.realTime - now) < f(min + NEAR))) continue;
                if (!(@abs(f(self.at(n, k) - self.xsOf(n.line)[k])) < REACH)) continue;
                var take = code == null;
                if (code) |c| {
                    if (@abs(f(c.realTime - n.realTime)) > NEAR) continue;
                    take = self.distance(n, k) < self.distance(c, k);
                }
                if (take) {
                    code = n;
                    min = @abs(f(n.realTime - now));
                }
            }
            if (code) |c| {
                c.isJudgedForFlick = true;
                finger.isNewFlick = false;
            }
        }
    }

    fn judgeNote(self: *Judge, note: *Note, P: f64, G: f64) (Allocator.Error || error{IndexOutOfRange})!bool {
        const now = self.now;
        const c = &note.c;
        const d = f(note.realTime - now);
        switch (note.type) {
            1 => {
                c.isJudged = c.isJudged or note.isJudged;
                if (c.isJudged) {
                    try self.score(note, if (@abs(d) < P) PERFECT else if (@abs(d) < G) GOOD else BAD, -d, now);
                    return true;
                }
                if (d < -G) {
                    try self.score(note, MISS, null, null);
                    note.isJudged = true;
                    return true;
                }
                return false;
            },
            2 => {
                if (!(@abs(d) > DRAG_WINDOW) and !c.isJudged) {
                    if (self.fingersNear(note, REACH)) c.isJudged = true;
                    try self.walked(note.line);
                }
                if (d < LAND and c.isJudged) {
                    try self.score(note, PERFECT, null, now);
                    note.isJudged = true;
                    return true;
                }
                if (d < -DRAG_WINDOW and !c.isJudged) {
                    try self.score(note, MISS, null, null);
                    note.isJudged = true;
                    return true;
                }
                return false;
            },
            4 => {
                c.isJudged = c.isJudged or note.isJudgedForFlick;
                if (d < LAND and c.isJudged) {
                    try self.score(note, PERFECT, null, now);
                    note.isJudged = true;
                    return true;
                }
                if (d < f(P * -1.75)) {
                    try self.score(note, MISS, null, null);
                    note.isJudged = true;
                    note.isJudgedForFlick = true;
                    return true;
                }
                return false;
            },
            else => {
                // a hold: graded at its head, held with at most 3 frames without a finger, scored near its end
                if (!c.judged and !c.missed) {
                    c.isJudged = c.isJudged or note.isJudged;
                    if (c.isJudged) {
                        if (@abs(d) < P) {
                            c.judged = true;
                            c.perfect = true;
                            c.at = @floatCast(d);
                            c.head = @floatCast(now);
                        } else if (@abs(d) < G) {
                            c.judged = true;
                            c.perfect = false;
                            c.at = @floatCast(d);
                            c.head = @floatCast(now);
                        } else note.isJudged = false;
                    } else if (d < -G) {
                        note.isJudged = true;
                        c.missed = true;
                        try self.score(note, MISS, null, null);
                    }
                }
                if (c.judged and !c.missed and !c.over) {
                    const near = self.fingersNear(note, HOLD_REACH);
                    // the game marks it missed before its walk, so a throw leaves it held to its end without a finger
                    c.missed = !near;
                    try self.walked(note.line);
                    c.missed = false;
                    if (near) c.safe = 2 else if (c.safe >= 0) c.safe -= 1 else {
                        c.over = true;
                        c.missed = true;
                        try self.score(note, MISS, null, c.head);
                    }
                }
                const end = f(note.realTime + note.holdTime);
                if (now > f(end + -0.2199999988079071) and c.judged and !c.over) {
                    try self.score(note, if (c.perfect) PERFECT else GOOD, -c.at, c.head);
                    c.over = true;
                }
                if (now > f(end + 0.25)) {
                    if (!c.judged and !c.missed and !c.over) try self.score(note, MISS, null, null);
                    return true;
                }
                return false;
            },
        }
    }

    /// its slices live until the next feed
    pub fn result(self: *const Judge) Result {
        const t = self.tally;
        return .{
            .score = t[0],
            .maxcombo = t[1],
            .perfect = t[2],
            .good = t[3],
            .bad = t[4],
            .miss = t[5],
            .early = t[6],
            .late = t[7],
            .frozen = self.frozen,
            .timeline = self.timeline.items,
            .hits = self.hits.items,
        };
    }
};

/// 100 when all hits are exactly on time, 0 when all are at the edge of a bad, null without a timed hit. uses normal
/// play's windows so challenge mode compares, or Easy's wider ones
pub fn timingAccuracy(hits: []const Hit, mods: u32) ?f64 {
    const bad = jsMax(rules.windows(0)[2], rules.windows(mods)[2]);
    var sum: f64 = 0;
    var timed: f64 = 0;
    for (hits) |hit| if (hit.hasOffset) {
        sum = sum + 1 - @abs(hit.offset) / bad;
        timed += 1;
    };
    if (timed == 0) return null;
    return (sum / timed) * 100;
}

fn bitsOf(v: base.Value) !f64 {
    return @bitCast(try std.fmt.parseInt(u64, v.string, 16));
}

fn expectSame(want: f64, got: f64) !void {
    try std.testing.expectEqual(@as(u64, @bitCast(want)), @as(u64, @bitCast(got)));
}

fn expectGolden(golden: base.Value, judging: *const Judge, mods: u32) !void {
    const result = judging.result();
    const tally = [8]f64{ result.score, result.maxcombo, result.perfect, result.good, result.bad, result.miss, result.early, result.late };
    for (base.get(golden, "tally").array.items, tally) |want, got| try expectSame(try bitsOf(want), got);
    const timing = base.get(golden, "timing");
    if (timing == .null) try std.testing.expectEqual(null, timingAccuracy(result.hits, mods)) else try expectSame(try bitsOf(timing), timingAccuracy(result.hits, mods).?);
    const hits = base.get(golden, "hits").array.items;
    try std.testing.expectEqual(hits.len, result.hits.len);
    for (hits, result.hits) |want, got| {
        const v = want.array.items;
        try std.testing.expectEqual(v[0].integer, got.line);
        try std.testing.expectEqual(v[1].integer == 1, got.below);
        try std.testing.expectEqual(v[2].integer, got.index);
        try std.testing.expectEqual(v[3].integer, got.judgement);
        try expectSame(try bitsOf(v[4]), got.t);
        try std.testing.expectEqual(v[5] != .null, got.hasHit);
        if (got.hasHit) try expectSame(try bitsOf(v[5]), got.hit);
        try std.testing.expectEqual(v[6] != .null, got.hasOffset);
        if (got.hasOffset) try expectSame(try bitsOf(v[6]), got.offset);
    }
    const timeline = base.get(golden, "timeline").array.items;
    try std.testing.expectEqual(timeline.len, result.timeline.len);
    for (timeline, result.timeline) |want, got| for (want.array.items, got) |w, g| try expectSame(try bitsOf(w), g);
}

test "past 20 fingers the game's lines throw, as the game judged it" {
    const fixtures = @import("fixtures");
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const temp = arena.allocator();
    var diag: base.Diagnostic = .{};
    const chart = try phc.decode(temp, fixtures.fingers_phc, &diag);
    const play = try replay.decode(temp, fixtures.fingers_pigeon, &diag);
    const h = play.header;
    var judging: Judge = try .init(gpa, &chart, .{
        .mods = h.mods,
        .seed = h.seed,
        .mirror = h.mirror == 1,
        .challenge = h.challenge,
        .width = @floatFromInt(h.width),
        .height = @floatFromInt(h.height),
        .dpi = h.dpi,
    });
    defer judging.deinit();
    try judging.feed(play.frames, play.touches);
    const r = judging.result();
    const want = [8]f64{ @floatFromInt(h.score), @floatFromInt(h.maxcombo), @floatFromInt(h.perfect), @floatFromInt(h.good), @floatFromInt(h.bad), @floatFromInt(h.miss), @floatFromInt(h.early), @floatFromInt(h.late) };
    try std.testing.expectEqual(want, [8]f64{ r.score, r.maxcombo, r.perfect, r.good, r.bad, r.miss, r.early, r.late });
}

test "each golden judged whole and in chunks of 30 frames" {
    const fixtures = @import("fixtures");
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const temp = arena.allocator();
    for ([_][]const u8{ fixtures.plain, fixtures.mods, fixtures.challenge, fixtures.blocks }) |text| {
        const golden = (try base.parse(temp, text));
        const plain = std.mem.eql(u8, base.get(golden, "files").string, "plain");
        var diag: base.Diagnostic = .{};
        const chart = try phc.decode(temp, if (plain) fixtures.plain_phc else fixtures.blocks_phc, &diag);
        const play = try replay.decode(temp, if (plain) fixtures.plain_pigeon else fixtures.blocks_pigeon, &diag);
        const s = base.get(golden, "screen");
        const screen: Screen = .{
            .mods = @intCast(base.get(s, "mods").integer),
            .seed = @intCast(base.get(s, "seed").integer),
            .mirror = base.get(s, "mirror").integer == 1,
            .challenge = @intCast(base.get(s, "challenge").integer),
            .width = @floatFromInt(base.get(s, "width").integer),
            .height = @floatFromInt(base.get(s, "height").integer),
            .dpi = try bitsOf(base.get(s, "dpi")),
        };
        var whole: Judge = try .init(gpa, &chart, screen);
        defer whole.deinit();
        try whole.feed(play.frames, play.touches);
        try expectGolden(golden, &whole, screen.mods);
        var chunked: Judge = try .init(gpa, &chart, screen);
        defer chunked.deinit();
        var from: usize = 0;
        while (from < play.frames.len) : (from += 30) try chunked.feed(play.frames[from..@min(from + 30, play.frames.len)], play.touches);
        try expectGolden(golden, &chunked, screen.mods);
    }
}
