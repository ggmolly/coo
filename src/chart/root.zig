//! what a chart's tracks give at a time: extras.lua's find, during, value, said and curve, and the official
//! line's pose. times are in the track's own unit
const std = @import("std");
const base = @import("base");

pub const stage = @import("stage.zig");
pub const Stage = stage.Stage;
pub const Shading = stage.Shading;
pub const F = stage.F;

pub const Segment = extern struct { s: f64, e: f64, a: f64, b: f64 };
/// hint: the segment found last time
pub const Track = struct { segments: []const Segment, hint: u32 = 0 };

/// the first segment with t < e, searched from hint: at t == e the next segment answers
pub fn find(track: *Track, t: f64) ?u32 {
    _ = .{ track, t };
    @panic("unported");
}

/// find, and s <= t
pub fn during(track: *Track, t: f64) ?u32 {
    _ = .{ track, t };
    @panic("unported");
}

/// a + (b - a) * clamp((t - s) / (e - s)), divided as written, null past the last segment
pub fn value(track: *Track, t: f64) ?f64 {
    _ = .{ track, t };
    @panic("unported");
}

/// said: the last step at or before t, null before the first
pub fn steps(times: []const f64, hint: *u32, t: f64) ?u32 {
    _ = .{ times, hint, t };
    @panic("unported");
}

/// [distance, value] points at distance d: linear between them, held past both ends
pub fn curve(points: []const [2]f64, d: f64) f64 {
    _ = .{ points, d };
    @panic("unported");
}

/// a move event of an official judge line: a to b is its x, a2 to b2 its y
pub const Move = extern struct { s: f64, e: f64, a: f64, b: f64, a2: f64, b2: f64 };
/// an official judge line. hint: the move event found last time
pub const LineTracks = struct { move: []const Move, rotate: Track, alpha: Track, hint: u32 = 0 };
pub const Pose = extern struct { x: f64, y: f64, rotate: f64, alpha: f64 };

pub fn pose(line: *LineTracks, t: f64) Pose {
    _ = .{ line, t };
    @panic("unported");
}

/// a speed event: v its value, fp the floor position at s
pub const Speed = extern struct { s: f64, e: f64, v: f64, fp: f64 };
/// hint: the event found last time
pub const SpeedTrack = struct { events: []const Speed, hint: u32 = 0 };

/// fp + (t - s) * v of the event at t, 0 for a track without events
pub fn floorAt(speed: *SpeedTrack, t: f64) f64 {
    _ = .{ speed, t };
    @panic("unported");
}

pub fn speedAt(speed: *SpeedTrack, t: f64) f64 {
    _ = .{ speed, t };
    @panic("unported");
}

test {
    _ = stage;
}
