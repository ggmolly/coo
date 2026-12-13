//! ticks and seconds of a bpm list, and the beat grids
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const doc = @import("doc.zig");
const Bpm = doc.Bpm;
const TPB = doc.TPB;

/// where a bpm starts, in ticks and seconds
pub const Mark = struct { tick: f64, sec: f64, bpm: f64 };

/// the rounding used everywhere: floor(x + 0.5)
pub const round = base.num.round;

// the last mark at or before v, else the first
fn markAt(marks: []const Mark, comptime key: []const u8, v: f64) Mark {
    var lo: usize = 0;
    var hi = marks.len - 1;
    while (lo < hi) {
        const mid = (lo + hi + 1) / 2;
        if (@field(marks[mid], key) <= v) lo = mid else hi = mid - 1;
    }
    return marks[lo];
}

/// the marks of a sorted bpm list, the first one starting at tick 0 whatever its beat
pub fn tempo(gpa: Allocator, bpm: []const Bpm) Allocator.Error![]Mark {
    const marks = try gpa.alloc(Mark, bpm.len);
    for (bpm, 0..) |b, i| {
        const tick = if (i > 0) b.beat else 0;
        marks[i] = .{ .tick = tick, .sec = if (i > 0) secOf(marks[0..i], tick) else 0, .bpm = b.bpm };
    }
    return marks;
}

/// the second of tick, NaN for an empty list (the references raise there: a caller that must, refuses first)
pub fn secOf(marks: []const Mark, tick: f64) f64 {
    if (marks.len == 0) return std.math.nan(f64);
    const m = markAt(marks, "tick", tick);
    return m.sec + ((tick - m.tick) * 60) / (TPB * m.bpm);
}

/// the tick of sec, NaN for an empty list as secOf
pub fn tickOf(marks: []const Mark, sec: f64) f64 {
    if (marks.len == 0) return std.math.nan(f64);
    const m = markAt(marks, "sec", sec);
    return round(m.tick + ((sec - m.sec) * TPB * m.bpm) / 60);
}

/// the nearest tick on a 1/divisor beat grid
pub fn snap(tick: f64, divisor: f64) f64 {
    const step = TPB / divisor;
    return round(round(tick / step) * step);
}

/// the beat divisions a grid snaps to, the coarsest first
pub const DIVISORS = [_]f64{ 1, 2, 3, 4, 6, 8, 12, 16, 24, 32 };

/// the coarsest of DIVISORS tick sits on, 0 if none
pub fn gridOf(tick: f64) f64 {
    for (DIVISORS) |d| {
        // every one of them divides TPB
        if (base.num.fmod(tick, TPB / d) == 0) return d;
    }
    return 0;
}
