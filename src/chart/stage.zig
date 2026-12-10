//! a chart's extras frame by frame: every line's tracks and the videos' in one call, and the effects' uniforms
const std = @import("std");
const Allocator = std.mem.Allocator;
const chart = @import("root.zig");
const Segment = chart.Segment;

/// where a line's values are in a frame: line i (from 0) at i * stride, each field at its number, from 1
pub const F = struct {
    pub const alpha = 1;
    pub const scaleX = 2;
    pub const scaleY = 3;
    pub const r = 4;
    pub const g = 5;
    pub const b = 6;
    pub const brush = 7;
    pub const gif = 8;
    /// the step its text says, from 1, 0 before the first
    pub const text = 9;
    /// the sine of its incline
    pub const tilt = 10;
    /// 1 inside a hide span, else 0
    pub const hidden = 11;
    pub const stride = 11;
};

/// a colour or vector event: floats of a and b are used
pub const Vector = extern struct { s: f64, e: f64, a: [4]f64, b: [4]f64 };
/// a line's control curves by distance, [distance, value] points
pub const Control = struct {
    speed: ?[]const [2]f64 = null,
    size: ?[]const [2]f64 = null,
    alpha: ?[]const [2]f64 = null,
    x: ?[]const [2]f64 = null,
};

/// a line's extras, times in its own ticks. text: its steps' times. hide: spans, s and e only
pub const Line = struct {
    bpm: f64,
    alpha: ?[]const Segment = null,
    scaleX: ?[]const Segment = null,
    scaleY: ?[]const Segment = null,
    color: ?[]const Vector = null,
    brush: ?[]const Segment = null,
    gif: ?[]const Segment = null,
    incline: ?[]const Segment = null,
    hide: ?[]const Segment = null,
    text: ?[]const f64 = null,
    control: Control = .{},
};

/// a chart-wide value: absent, a number, or official events of it in the first line's ticks
pub const Value = union(enum) { none, number: f64, events: []const Segment };
pub const Video = struct { alpha: Value = .none, dim: Value = .none };

pub const Stage = struct {
    gpa: Allocator,

    /// copies everything it is given
    pub fn init(gpa: Allocator, lines: []const Line, videos: []const Video) Allocator.Error!Stage {
        _ = .{ gpa, lines, videos };
        @panic("unported");
    }

    pub fn deinit(self: *Stage) void {
        _ = self;
        @panic("unported");
    }

    /// F.stride values per line at now * bpm / 1.875 of each, then alpha and dim per video at the first
    /// line's time. NaN where a track has no value. no allocation
    pub fn frame(self: *Stage, now_seconds: f64, out: []f64) void {
        _ = .{ self, now_seconds, out };
        @panic("unported");
    }

    /// speed, size, alpha, x of line i's control curves at distance `at`, 1 for a curve it lacks
    pub fn control(self: *const Stage, i: u32, at: f64) [4]f64 {
        _ = .{ self, i, at };
        @panic("unported");
    }
};

/// floats: 1 to 4. a uniform that changes has events when floats is 1, else vectors
pub const Uniform = struct {
    floats: u8,
    value: union(enum) { fixed: [4]f64, events: []const Segment, vectors: []const Vector },
};
/// an effect extras.lua kept, on from start to end (the lines' time)
pub const Effect = struct { start: f64, end: f64, uniforms: []const Uniform };

pub const Shading = struct {
    gpa: Allocator,

    /// copies everything it is given and sizes its one buffer
    pub fn init(gpa: Allocator, effects: []const Effect) Allocator.Error!Shading {
        _ = .{ gpa, effects };
        @panic("unported");
    }

    pub fn deinit(self: *Shading) void {
        _ = self;
        @panic("unported");
    }

    /// what extras.lua's shade builds in values: for each effect on at `now` (the lines' time), its
    /// number from 1 then its uniforms' floats. valid until the next call
    pub fn uniforms(self: *Shading, now: f64) []const f32 {
        _ = .{ self, now };
        @panic("unported");
    }
};
