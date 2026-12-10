//! ticks and seconds of a bpm list, and the beat grids
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const Bpm = @import("doc.zig").Bpm;

/// where a bpm starts, in ticks and seconds
pub const Mark = struct { tick: f64, sec: f64, bpm: f64 };

/// the rounding used everywhere: floor(x + 0.5)
pub const round = base.num.round;

/// the marks of a sorted bpm list, the first one starting at tick 0 whatever its beat
pub fn tempo(gpa: Allocator, bpm: []const Bpm) Allocator.Error![]Mark {
    _ = .{ gpa, bpm };
    @panic("unported");
}

pub fn secOf(marks: []const Mark, tick: f64) f64 {
    _ = .{ marks, tick };
    @panic("unported");
}

pub fn tickOf(marks: []const Mark, sec: f64) f64 {
    _ = .{ marks, sec };
    @panic("unported");
}

/// the nearest tick on a 1/divisor beat grid
pub fn snap(tick: f64, divisor: f64) f64 {
    _ = .{ tick, divisor };
    @panic("unported");
}

/// the coarsest beat division tick sits on of model.lua's 1, 2, 3, 4, 6, 8, 12, 16, 0 if none
pub fn gridOf(tick: f64) f64 {
    _ = tick;
    @panic("unported");
}
