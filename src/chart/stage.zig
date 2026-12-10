//! a chart's extras frame by frame: every line's tracks and the videos' in one call, and the effects' uniforms
const std = @import("std");
const Allocator = std.mem.Allocator;
const chart = @import("root.zig");
const Segment = chart.Segment;
const Track = chart.Track;
const libm = @import("base").libm;

/// where a line's values are in a frame: line i (from 0) at i * stride, each field at its number, from 1
/// as a lua table's keys: in a slice field f of line i is at i * stride + f - 1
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

/// a line's extras, times in its own ticks. text: its steps' times. hide: spans, s and e only.
/// a list without an event is as an absent one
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

const nan = std.math.nan(f64);
// lua's math.rad multiplies by this
const RAD: f64 = @as(f64, 3.141592653589793) / @as(f64, 180.0);

/// extras.lua's during on a list of vectors: its event's a and b and how far t is into it
const Vectors = struct {
    list: []const Vector,
    hint: u32 = 0,

    fn at(self: *Vectors, t: f64) ?struct { *const Vector, f64 } {
        const event = &self.list[chart.seek(Vector, self.list, &self.hint, t) orelse return null];
        return .{ event, chart.progress(event.s, event.e, t) };
    }
};

fn track(arena: Allocator, list: ?[]const Segment) Allocator.Error!Track {
    return .{ .segments = try arena.dupe(Segment, list orelse &.{}) };
}

fn points(arena: Allocator, list: ?[]const [2]f64) Allocator.Error!?[]const [2]f64 {
    return if (list) |from| try arena.dupe([2]f64, from) else null;
}

fn valueAt(of: *Track, t: f64) f64 {
    return chart.value(of, t) orelse nan;
}

pub const Stage = struct {
    arena: std.heap.ArenaAllocator,
    lines: []Own,
    videos: []Film,

    // a track the line lacks has no segment
    const Own = struct {
        bpm: f64,
        alpha: Track,
        scaleX: Track,
        scaleY: Track,
        brush: Track,
        gif: Track,
        incline: Track,
        hide: Track,
        color: Vectors,
        text: ?[]const f64,
        said: u32 = 0,
        control: Control,
    };
    const Film = struct { alpha: Track, dim: Track, fixed: [2]f64 };

    /// copies everything it is given
    pub fn init(gpa: Allocator, lines: []const Line, videos: []const Video) Allocator.Error!Stage {
        var self: Stage = .{ .arena = .init(gpa), .lines = &.{}, .videos = &.{} };
        errdefer self.arena.deinit();
        const arena = self.arena.allocator();
        self.lines = try arena.alloc(Own, lines.len);
        for (self.lines, lines) |*own, line| own.* = .{
            .bpm = line.bpm,
            .alpha = try track(arena, line.alpha),
            .scaleX = try track(arena, line.scaleX),
            .scaleY = try track(arena, line.scaleY),
            .brush = try track(arena, line.brush),
            .gif = try track(arena, line.gif),
            .incline = try track(arena, line.incline),
            .hide = try track(arena, line.hide),
            .color = .{ .list = try arena.dupe(Vector, line.color orelse &.{}) },
            .text = if (line.text) |times| try arena.dupe(f64, times) else null,
            .control = .{
                .speed = try points(arena, line.control.speed),
                .size = try points(arena, line.control.size),
                .alpha = try points(arena, line.control.alpha),
                .x = try points(arena, line.control.x),
            },
        };
        self.videos = try arena.alloc(Film, videos.len);
        for (self.videos, videos) |*film, video| {
            film.* = .{ .alpha = .{ .segments = &.{} }, .dim = .{ .segments = &.{} }, .fixed = .{ nan, nan } };
            inline for (.{ &film.alpha, &film.dim }, .{ video.alpha, video.dim }, 0..) |of, v, k| switch (v) {
                .none => {},
                .number => |n| film.fixed[k] = n,
                .events => |events| of.* = try track(arena, events),
            };
        }
        return self;
    }

    pub fn deinit(self: *Stage) void {
        self.arena.deinit();
    }

    /// how many values a frame is: what `out` of `frame` must hold
    pub fn size(self: *const Stage) usize {
        return self.lines.len * F.stride + self.videos.len * 2;
    }

    /// F.stride values per line at now * bpm / 1.875 of each (line i's field f at i * F.stride + f - 1), then
    /// alpha and dim per video at the first line's time. NaN where a track has no value. no allocation
    pub fn frame(self: *Stage, now_seconds: f64, out: []f64) void {
        std.debug.assert(out.len == self.size());
        for (self.lines, 0..) |*line, i| {
            const t = now_seconds * line.bpm / 1.875;
            const o = out[i * F.stride ..][0..F.stride];
            o[F.alpha - 1] = valueAt(&line.alpha, t);
            o[F.scaleX - 1] = valueAt(&line.scaleX, t);
            o[F.scaleY - 1] = valueAt(&line.scaleY, t);
            if (line.color.at(t)) |found| {
                const event, const p = found;
                inline for (.{ F.r, F.g, F.b }, 0..) |f, k| o[f - 1] = event.a[k] + (event.b[k] - event.a[k]) * p;
            } else inline for (.{ F.r, F.g, F.b }) |f| {
                o[f - 1] = nan;
            }
            o[F.brush - 1] = valueAt(&line.brush, t);
            o[F.gif - 1] = valueAt(&line.gif, t);
            o[F.text - 1] = if (line.text) |times| @floatFromInt(if (chart.steps(times, &line.said, t)) |step| step + 1 else 0) else nan;
            o[F.tilt - 1] = if (chart.value(&line.incline, t)) |degrees| libm.sin(degrees * RAD) else nan;
            o[F.hidden - 1] = @floatFromInt(@intFromBool(chart.during(&line.hide, t) != null));
        }
        const t = if (self.lines.len > 0) now_seconds * self.lines[0].bpm / 1.875 else nan;
        const films = out[self.lines.len * F.stride ..];
        for (self.videos, 0..) |*film, i| {
            films[i * 2] = chart.value(&film.alpha, t) orelse film.fixed[0];
            films[i * 2 + 1] = chart.value(&film.dim, t) orelse film.fixed[1];
        }
    }

    /// speed, size, alpha, x of line i's control curves at distance `at`, 1 for a curve it lacks
    pub fn control(self: *const Stage, i: u32, at: f64) [4]f64 {
        const curves = self.lines[i].control;
        var out: [4]f64 = undefined;
        inline for (.{ curves.speed, curves.size, curves.alpha, curves.x }, &out) |list, *o| {
            o.* = if (list) |of| chart.curve(of, at) else 1;
        }
        return out;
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
    arena: std.heap.ArenaAllocator,
    effects: []Kept,
    values: []f32,

    const Kept = struct { start: f64, end: f64, uniforms: []Set };
    const Set = struct { floats: u8, value: union(enum) { fixed: [4]f64, events: Track, vectors: Vectors } };

    /// copies everything it is given and sizes its one buffer
    pub fn init(gpa: Allocator, effects: []const Effect) Allocator.Error!Shading {
        var self: Shading = .{ .arena = .init(gpa), .effects = &.{}, .values = &.{} };
        errdefer self.arena.deinit();
        const arena = self.arena.allocator();
        self.effects = try arena.alloc(Kept, effects.len);
        var most: usize = 0;
        for (self.effects, effects) |*kept, effect| {
            kept.* = .{ .start = effect.start, .end = effect.end, .uniforms = try arena.alloc(Set, effect.uniforms.len) };
            most += 1;
            for (kept.uniforms, effect.uniforms) |*set, uniform| {
                std.debug.assert(uniform.floats >= 1 and uniform.floats <= 4);
                most += uniform.floats;
                set.* = .{ .floats = uniform.floats, .value = switch (uniform.value) {
                    .fixed => |fixed| .{ .fixed = fixed },
                    .events => |events| .{ .events = try track(arena, events) },
                    .vectors => |vectors| .{ .vectors = .{ .list = try arena.dupe(Vector, vectors) } },
                } };
            }
        }
        self.values = try arena.alloc(f32, most);
        return self;
    }

    pub fn deinit(self: *Shading) void {
        self.arena.deinit();
    }

    /// what extras.lua's shade builds in values: for each effect on at `now` (the lines' time), its
    /// number from 1 then its uniforms' floats, NaN for one whose events are none. valid until the next call
    pub fn uniforms(self: *Shading, now: f64) []const f32 {
        var n: usize = 0;
        for (self.effects, 1..) |*effect, i| {
            if (!(effect.start <= now and now < effect.end)) continue;
            self.values[n] = @floatFromInt(i);
            n += 1;
            for (effect.uniforms) |*set| {
                const o = self.values[n..][0..set.floats];
                switch (set.value) {
                    .fixed => |fixed| for (o, fixed[0..o.len]) |*f, v| {
                        f.* = @floatCast(v);
                    },
                    .events => |*events| o[0] = @floatCast(valueAt(events, now)),
                    .vectors => |*vectors| if (vectors.at(now)) |found| {
                        const event, const p = found;
                        for (o, event.a[0..o.len], event.b[0..o.len]) |*f, a, b| f.* = @floatCast(a + (b - a) * p);
                    } else @memset(o, std.math.nan(f32)),
                }
                n += set.floats;
            }
        }
        return self.values[0..n];
    }
};

test "a stage of two lines and its shading" {
    const gpa = std.testing.allocator;
    const fade = [_]Segment{.{ .s = 0, .e = 32, .a = 0, .b = 1 }};
    const tint = [_]Vector{.{ .s = 0, .e = 32, .a = .{ 1, 0, 0, 0 }, .b = .{ 0, 1, 0.5, 0 } }};
    const span = [_]Segment{.{ .s = 8, .e = 16, .a = 0, .b = 0 }};
    const half = [_][2]f64{ .{ 0, 1 }, .{ 2, 0 } };
    var staged: Stage = try .init(gpa, &.{
        .{ .bpm = 120, .alpha = &fade, .color = &tint, .hide = &span, .text = &.{ 4, 16 }, .control = .{ .alpha = &half } },
        .{ .bpm = 60 },
    }, &.{.{ .alpha = .{ .events = &fade }, .dim = .{ .number = 0.25 } }});
    defer staged.deinit();
    var out: [2 * F.stride + 2]f64 = undefined;
    try std.testing.expectEqual(out.len, staged.size());
    // a quarter of a second is 16 ticks at 120
    staged.frame(0.25, &out);
    try std.testing.expectEqualSlices(f64, &.{ 0.5, 0.5, 0.25, 2, 0 }, &.{ out[F.alpha - 1], out[F.r - 1], out[F.b - 1], out[F.text - 1], out[F.hidden - 1] });
    for ([_]usize{ F.scaleX, F.brush, F.tilt, F.stride + F.alpha, F.stride + F.text }) |f| try std.testing.expect(std.math.isNan(out[f - 1]));
    try std.testing.expectEqual(0, out[F.stride + F.hidden - 1]);
    try std.testing.expectEqualSlices(f64, &.{ 0.5, 0.25 }, out[2 * F.stride ..]);
    staged.frame(0.1875, &out);
    try std.testing.expectEqual(1, out[F.hidden - 1]);
    try std.testing.expectEqual([4]f64{ 1, 1, 0.75, 1 }, staged.control(0, 0.5));

    var shading: Shading = try .init(gpa, &.{
        .{ .start = 0, .end = 8, .uniforms = &.{.{ .floats = 1, .value = .{ .fixed = .{ 9, 0, 0, 0 } } }} },
        .{ .start = 8, .end = 32, .uniforms = &.{
            .{ .floats = 1, .value = .{ .events = &fade } },
            .{ .floats = 3, .value = .{ .vectors = &tint } },
        } },
    });
    defer shading.deinit();
    try std.testing.expectEqualSlices(f32, &.{ 1, 9 }, shading.uniforms(4));
    try std.testing.expectEqualSlices(f32, &.{ 2, 0.5, 0.5, 0.5, 0.25 }, shading.uniforms(16));
    try std.testing.expectEqual(0, shading.uniforms(32).len);
}
