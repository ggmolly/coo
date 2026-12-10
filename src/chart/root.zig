//! what a chart's tracks give at a time: extras.lua's find, during, value, said and curve, and the official
//! line's pose. times are in the track's own unit
const std = @import("std");
const base = @import("base");
const num = base.num;

pub const stage = @import("stage.zig");
pub const Stage = stage.Stage;
pub const Shading = stage.Shading;
pub const F = stage.F;

pub const Segment = extern struct { s: f64, e: f64, a: f64, b: f64 };
/// hint: the segment found last time
pub const Track = struct { segments: []const Segment, hint: u32 = 0 };

/// extras.lua's find over any list of events with an `e`: from the one found last time, forward while it
/// ended at or before t, then back while the one before ends after t. the last one is held past its end
pub fn seek(comptime T: type, list: []const T, hint: *u32, t: f64) ?u32 {
    if (list.len == 0) return null;
    var i = hint.*;
    while (i + 1 < list.len and list[i].e <= t) i += 1;
    while (i > 0 and list[i - 1].e > t) i -= 1;
    hint.* = i;
    return i;
}

/// how far t is into an event from s to e, 0 to 1, divided as written: a zero-length one gives 0 at and
/// before its instant, 1 after it
pub fn progress(s: f64, e: f64, t: f64) f64 {
    return num.min(1, num.max(0, (t - s) / (e - s)));
}

/// the segment t is in: the first with t < e, at t == e the next one answers, the last one past its end.
/// null only for a track with no segment. where segments overlap the answer depends on the hint, as in lua
pub fn find(track: *Track, t: f64) ?u32 {
    return seek(Segment, track.segments, &track.hint, t);
}

/// find, when t is inside what it found (s <= t and t < e): null before it and past the last one
pub fn during(track: *Track, t: f64) ?u32 {
    const i = find(track, t) orelse return null;
    const segment = track.segments[i];
    return if (segment.s <= t and t < segment.e) i else null;
}

/// a + (b - a) * progress of the segment found, so its a before it and the last one's b past it. null only
/// for a track with no segment
pub fn value(track: *Track, t: f64) ?f64 {
    const segment = track.segments[find(track, t) orelse return null];
    return segment.a + (segment.b - segment.a) * progress(segment.s, segment.e, t);
}

/// said: the last step at or before t, null before the first. hint: how many steps had come last time
pub fn steps(times: []const f64, hint: *u32, t: f64) ?u32 {
    var i = hint.*;
    while (i < times.len and times[i] <= t) i += 1;
    while (i > 0 and times[i - 1] > t) i -= 1;
    hint.* = i;
    return if (i > 0) i - 1 else null;
}

/// [distance, value] points at distance d: linear between them, held past both ends. 1 without a point
pub fn curve(points: []const [2]f64, d: f64) f64 {
    if (points.len == 0) return 1;
    var lo: usize = 0;
    var hi = points.len - 1;
    if (d <= points[lo][0]) return points[lo][1];
    if (d >= points[hi][0]) return points[hi][1];
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (points[mid][0] <= d) lo = mid else hi = mid;
    }
    const a, const b = .{ points[lo], points[hi] };
    return a[1] + (b[1] - a[1]) * (d - a[0]) / (b[0] - a[0]);
}

/// a move event of an official judge line: a to b is its x, a2 to b2 its y
pub const Move = extern struct { s: f64, e: f64, a: f64, b: f64, a2: f64, b2: f64 };
/// an official judge line. hint: the move event found last time
pub const LineTracks = struct { move: []const Move, rotate: Track, alpha: Track, hint: u32 = 0 };
/// x and y are fractions of the screen, y down. rotate in radians
pub const Pose = extern struct { x: f64, y: f64, rotate: f64, alpha: f64 };

const PI: f64 = 3.141592653589793;

/// chart.ts's linePose with the segment rules above. a track with no segment gives 0
pub fn pose(line: *LineTracks, t: f64) Pose {
    var x: f64, var y: f64 = .{ 0, 0 };
    if (seek(Move, line.move, &line.hint, t)) |i| {
        const move = line.move[i];
        const k = progress(move.s, move.e, t);
        x, y = .{ move.a + (move.b - move.a) * k, move.a2 + (move.b2 - move.a2) * k };
    }
    return .{
        .x = x,
        .y = 1 - y,
        .rotate = (-(value(&line.rotate, t) orelse 0) * PI) / 180,
        .alpha = value(&line.alpha, t) orelse 0,
    };
}

/// a speed event: v its value, fp the floor position at s
pub const Speed = extern struct { s: f64, e: f64, v: f64, fp: f64 };
/// hint: the event found last time
pub const SpeedTrack = struct { events: []const Speed, hint: u32 = 0 };

/// fp + (t - s) * v of the event at t, 0 for a track without events
pub fn floorAt(speed: *SpeedTrack, t: f64) f64 {
    const event = speed.events[seek(Speed, speed.events, &speed.hint, t) orelse return 0];
    return event.fp + (t - event.s) * event.v;
}

/// the v of the event at t, 0 for a track without events
pub fn speedAt(speed: *SpeedTrack, t: f64) f64 {
    return speed.events[seek(Speed, speed.events, &speed.hint, t) orelse return 0].v;
}

const json = base.json;

fn bit(v: json.Value) u64 {
    return @bitCast(json.number(v).?);
}

// parity/chart.lua wrote what extras.lua answers: each sample is [t, find from 1, inside, value], asked in
// that order then in `shuffled`'s without forgetting the event found last
test "golden tracks in both orders" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const golden = try json.parse(arena.allocator(), @import("fixtures").golden);
    const tracks = json.items(golden.map.get("tracks"));
    try std.testing.expectEqual(3, tracks.len);
    for (tracks) |entry| {
        const list = json.items(entry.map.get("segments"));
        const segments = try arena.allocator().alloc(Segment, list.len);
        for (segments, list) |*segment, from| {
            const n = json.items(from);
            segment.* = .{ .s = json.number(n[0]).?, .e = json.number(n[1]).?, .a = json.number(n[2]).?, .b = json.number(n[3]).? };
        }
        var track: Track = .{ .segments = segments };
        for ([_][]const u8{ "samples", "shuffled" }) |order| {
            const samples = json.items(entry.map.get(order));
            try std.testing.expectEqual(40, samples.len);
            for (samples) |sample| {
                const n = json.items(sample);
                const t = json.number(n[0]).?;
                try std.testing.expectEqual(bit(n[1]), @as(u64, @bitCast(@as(f64, @floatFromInt(find(&track, t).? + 1)))));
                try std.testing.expectEqual(json.number(n[2]).? == 1, during(&track, t) != null);
                try std.testing.expectEqual(bit(n[3]), @as(u64, @bitCast(value(&track, t).?)));
            }
        }
    }
}

test "official line" {
    const moves = [_]Move{
        .{ .s = 0, .e = 8, .a = 0.25, .b = 0.75, .a2 = 0.5, .b2 = 1 },
        .{ .s = 8, .e = 16, .a = 0.75, .b = 0.75, .a2 = 0, .b2 = 0 },
    };
    const turns = [_]Segment{.{ .s = 0, .e = 16, .a = 0, .b = 180 }};
    var line: LineTracks = .{ .move = &moves, .rotate = .{ .segments = &turns }, .alpha = .{ .segments = &.{} } };
    try std.testing.expectEqual(Pose{ .x = 0.5, .y = 0.25, .rotate = (-45.0 * PI) / 180, .alpha = 0 }, pose(&line, 4));
    // at an event's end the next one answers
    try std.testing.expectEqual(Pose{ .x = 0.75, .y = 1, .rotate = (-90.0 * PI) / 180, .alpha = 0 }, pose(&line, 8));
    const events = [_]Speed{ .{ .s = 0, .e = 8, .v = 2, .fp = 0 }, .{ .s = 8, .e = 16, .v = -1, .fp = 16 } };
    var speed: SpeedTrack = .{ .events = &events };
    try std.testing.expectEqual(6, floorAt(&speed, 3));
    try std.testing.expectEqual(14, floorAt(&speed, 10));
    try std.testing.expectEqual(-1, speedAt(&speed, 8));
    // the last event is held past its end
    try std.testing.expectEqual(6, floorAt(&speed, 18));
    var none: SpeedTrack = .{ .events = &.{} };
    try std.testing.expectEqual(0, floorAt(&none, 1));
    try std.testing.expectEqual(0, speedAt(&none, 1));
}

test {
    _ = stage;
}
