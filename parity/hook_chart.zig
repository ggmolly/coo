//! the hooks of unit P8's parity script, added to `coo` in plua: tracks, a stage and a shading made of lua
//! lists of numbers, asked one time at a go. parity/chart.lua says what each list holds
const std = @import("std");
const Allocator = std.mem.Allocator;
const chart = @import("chart");
const api = @import("lua").api;
const c = api.c;

const MEMORY = "not enough memory";

/// a list of numbers of the script's, read as segments, steps' times or a curve's points
const Probe = struct {
    data: []f64 = &.{},
    hint: u32 = 0,

    const NAME = "coo.chart.probe";

    pub fn deinit(self: *Probe) void {
        api.gpa.free(self.data);
    }

    fn segments(self: *Probe) chart.Track {
        return .{ .segments = as(chart.Segment, self.data), .hint = self.hint };
    }
};

const Staged = struct {
    stage: ?chart.Stage = null,
    out: []f64 = &.{},

    const NAME = "coo.chart.stage";

    pub fn deinit(self: *Staged) void {
        if (self.stage) |*own| own.deinit();
        api.gpa.free(self.out);
    }
};

const Shaded = ?chart.Shading;
const SHADED = "coo.chart.shading";

/// a list of numbers as the list of T they spell, a T being some f64s in a row
fn as(comptime T: type, flat: []const f64) []const T {
    const each = @sizeOf(T) / @sizeOf(f64);
    return @ptrCast(flat[0 .. flat.len - flat.len % each]);
}

/// the list of numbers at `i` of the stack, null for anything else than a table. raw reads only
fn numbers(L: ?*c.lua_State, arena: Allocator, i: c_int) Allocator.Error!?[]const f64 {
    if (c.lua_type(L, i) != c.LUA_TTABLE) return null;
    const list = try arena.alloc(f64, c.lua_rawlen(L, i));
    for (list, 1..) |*n, k| {
        _ = c.lua_rawgeti(L, i, @intCast(k));
        n.* = c.lua_tonumberx(L, -1, null);
        c.lua_settop(L, -2);
    }
    return list;
}

/// the list of numbers the table at `i` holds as `name`, null without one
fn field(L: ?*c.lua_State, arena: Allocator, i: c_int, name: [*:0]const u8) Allocator.Error!?[]const f64 {
    _ = c.lua_getfield(L, i, name);
    const list = try numbers(L, arena, -1);
    c.lua_settop(L, -2);
    return list;
}

fn listOf(comptime T: type, L: ?*c.lua_State, arena: Allocator, i: c_int, name: [*:0]const u8) Allocator.Error!?[]const T {
    return if (try field(L, arena, i, name)) |flat| as(T, flat) else null;
}

// chart_track(list) -> probe
fn track(L: ?*c.lua_State) callconv(.c) c_int {
    c.luaL_checktype(L, 1, c.LUA_TTABLE);
    const scope = api.scope(L);
    const list = (numbers(L, scope.allocator(), 1) catch return api.raise(L, MEMORY)).?;
    const self = api.userdata(L, Probe, Probe.NAME, .{});
    self.data = api.gpa.dupe(f64, list) catch return api.raise(L, MEMORY);
    return 1;
}

// chart_find(probe, t) -> the segment's number from 1, nil without a segment
fn find(L: ?*c.lua_State) callconv(.c) c_int {
    const self = api.check(L, 1, Probe, Probe.NAME);
    var of = self.segments();
    const found = chart.find(&of, c.luaL_checknumber(L, 2));
    self.hint = of.hint;
    if (found) |i| c.lua_pushinteger(L, i + 1) else c.lua_pushnil(L);
    return 1;
}

// chart_during(probe, t) -> whether t is inside a segment
fn during(L: ?*c.lua_State) callconv(.c) c_int {
    const self = api.check(L, 1, Probe, Probe.NAME);
    var of = self.segments();
    const found = chart.during(&of, c.luaL_checknumber(L, 2));
    self.hint = of.hint;
    c.lua_pushboolean(L, @intFromBool(found != null));
    return 1;
}

// chart_value(probe, t) -> number, nil without a segment
fn value(L: ?*c.lua_State) callconv(.c) c_int {
    const self = api.check(L, 1, Probe, Probe.NAME);
    var of = self.segments();
    const found = chart.value(&of, c.luaL_checknumber(L, 2));
    self.hint = of.hint;
    if (found) |v| c.lua_pushnumber(L, v) else c.lua_pushnil(L);
    return 1;
}

// chart_steps(probe, t) -> how many of its times came, the list being times
fn steps(L: ?*c.lua_State) callconv(.c) c_int {
    const self = api.check(L, 1, Probe, Probe.NAME);
    const found = chart.steps(self.data, &self.hint, c.luaL_checknumber(L, 2));
    c.lua_pushinteger(L, if (found) |i| i + 1 else 0);
    return 1;
}

// chart_curve(probe, d) -> number, the list being distance, value pairs
fn curve(L: ?*c.lua_State) callconv(.c) c_int {
    const self = api.check(L, 1, Probe, Probe.NAME);
    c.lua_pushnumber(L, chart.curve(as([2]f64, self.data), c.luaL_checknumber(L, 2)));
    return 1;
}

fn valued(L: ?*c.lua_State, arena: Allocator, i: c_int, name: [*:0]const u8) Allocator.Error!chart.stage.Value {
    return switch (c.lua_getfield(L, i, name)) {
        c.LUA_TNUMBER => number: {
            const n = c.lua_tonumberx(L, -1, null);
            c.lua_settop(L, -2);
            break :number .{ .number = n };
        },
        c.LUA_TTABLE => events: {
            const list = try numbers(L, arena, -1);
            c.lua_settop(L, -2);
            break :events .{ .events = as(chart.Segment, list.?) };
        },
        else => none: {
            c.lua_settop(L, -2);
            break :none .none;
        },
    };
}

fn readStage(L: ?*c.lua_State, arena: Allocator) Allocator.Error!struct { []chart.stage.Line, []chart.stage.Video } {
    const Segment, const Point = .{ chart.Segment, [2]f64 };
    const lines = try arena.alloc(chart.stage.Line, c.lua_rawlen(L, 1));
    for (lines, 1..) |*line, k| {
        _ = c.lua_rawgeti(L, 1, @intCast(k));
        _ = c.lua_getfield(L, -1, "bpm");
        line.* = .{ .bpm = c.lua_tonumberx(L, -1, null) };
        c.lua_settop(L, -2);
        inline for (.{ "alpha", "scaleX", "scaleY", "brush", "gif", "incline", "hide" }) |name| {
            @field(line, name) = try listOf(Segment, L, arena, -1, name);
        }
        line.color = try listOf(chart.stage.Vector, L, arena, -1, "color");
        line.text = try field(L, arena, -1, "text");
        if (c.lua_getfield(L, -1, "control") == c.LUA_TTABLE) {
            inline for (.{ "speed", "size", "alpha", "x" }) |name| {
                @field(line.control, name) = try listOf(Point, L, arena, -1, name);
            }
        }
        c.lua_settop(L, -3);
    }
    const videos = try arena.alloc(chart.stage.Video, c.lua_rawlen(L, 2));
    for (videos, 1..) |*video, k| {
        _ = c.lua_rawgeti(L, 2, @intCast(k));
        video.* = .{ .alpha = try valued(L, arena, -1, "alpha"), .dim = try valued(L, arena, -1, "dim") };
        c.lua_settop(L, -2);
    }
    return .{ lines, videos };
}

// chart_stage(lines, videos) -> stage. a line: bpm, the lists alpha, scaleX, scaleY, brush, gif, incline, hide
// (4 numbers a segment), color (10 an event), text (times), control = { speed, size, alpha, x } (pairs).
// a video: alpha and dim, each a number, a list of segments or nil
fn stage(L: ?*c.lua_State) callconv(.c) c_int {
    c.luaL_checktype(L, 1, c.LUA_TTABLE);
    c.luaL_checktype(L, 2, c.LUA_TTABLE);
    const scope = api.scope(L);
    const lines, const videos = readStage(L, scope.allocator()) catch return api.raise(L, MEMORY);
    const self = api.userdata(L, Staged, Staged.NAME, .{});
    self.stage = chart.Stage.init(api.gpa, lines, videos) catch return api.raise(L, MEMORY);
    self.out = api.gpa.alloc(f64, self.stage.?.size()) catch return api.raise(L, MEMORY);
    return 1;
}

// chart_frame(stage, now) -> the frame's f64s as a string
fn frame(L: ?*c.lua_State) callconv(.c) c_int {
    const self = api.check(L, 1, Staged, Staged.NAME);
    self.stage.?.frame(c.luaL_checknumber(L, 2), self.out);
    api.pushBytes(L, @ptrCast(self.out));
    return 1;
}

// chart_control(stage, line from 1, at) -> speed, size, alpha, x
fn control(L: ?*c.lua_State) callconv(.c) c_int {
    const self = api.check(L, 1, Staged, Staged.NAME);
    const i = c.luaL_checkinteger(L, 2);
    const at = c.luaL_checknumber(L, 3);
    if (i < 1 or i > self.stage.?.lines.len) return api.raise(L, "no such line");
    for (self.stage.?.control(@intCast(i - 1), at)) |v| c.lua_pushnumber(L, v);
    return 4;
}

fn readEffects(L: ?*c.lua_State, arena: Allocator) Allocator.Error![]chart.stage.Effect {
    const effects = try arena.alloc(chart.stage.Effect, c.lua_rawlen(L, 1));
    for (effects, 1..) |*effect, k| {
        _ = c.lua_rawgeti(L, 1, @intCast(k));
        const span = (try field(L, arena, -1, "span")).?;
        _ = c.lua_getfield(L, -1, "uniforms");
        const sets = try arena.alloc(chart.stage.Uniform, c.lua_rawlen(L, -1));
        for (sets, 1..) |*uniform, u| {
            _ = c.lua_rawgeti(L, -1, @intCast(u));
            _ = c.lua_getfield(L, -1, "floats");
            uniform.floats = @intCast(c.lua_tointegerx(L, -1, null));
            c.lua_settop(L, -2);
            if (try field(L, arena, -1, "events")) |flat| {
                uniform.value = .{ .events = as(chart.Segment, flat) };
            } else if (try field(L, arena, -1, "vectors")) |flat| {
                uniform.value = .{ .vectors = as(chart.stage.Vector, flat) };
            } else {
                uniform.value = .{ .fixed = @splat(0) };
                const fixed = (try field(L, arena, -1, "value")).?;
                const n = @min(4, fixed.len);
                @memcpy(uniform.value.fixed[0..n], fixed[0..n]);
            }
            c.lua_settop(L, -2);
        }
        effect.* = .{ .start = span[0], .end = span[1], .uniforms = sets };
        c.lua_settop(L, -3);
    }
    return effects;
}

// chart_shading(effects) -> shading. an effect: span = { start, end }, uniforms = a list of { floats =, and
// value = (up to 4 numbers), events = (4 numbers a segment) or vectors = (10 an event) }
fn shading(L: ?*c.lua_State) callconv(.c) c_int {
    c.luaL_checktype(L, 1, c.LUA_TTABLE);
    const scope = api.scope(L);
    const effects = readEffects(L, scope.allocator()) catch return api.raise(L, MEMORY);
    const self = api.userdata(L, Shaded, SHADED, null);
    var diag: @import("base").Diagnostic = .{};
    self.* = chart.Shading.init(api.gpa, effects, &diag) catch |err| return api.fail(L, err, &diag);
    return 1;
}

// chart_uniforms(shading, t) -> the f32s as a string
fn uniforms(L: ?*c.lua_State) callconv(.c) c_int {
    const self = api.check(L, 1, Shaded, SHADED);
    api.pushBytes(L, @ptrCast(self.*.?.uniforms(c.luaL_checknumber(L, 2))));
    return 1;
}

pub fn open(L: ?*c.lua_State) void {
    api.class(L, Probe, Probe.NAME, &.{});
    api.class(L, Staged, Staged.NAME, &.{});
    api.class(L, Shaded, SHADED, &.{});
    api.set(L, "chart_track", track);
    api.set(L, "chart_find", find);
    api.set(L, "chart_during", during);
    api.set(L, "chart_value", value);
    api.set(L, "chart_steps", steps);
    api.set(L, "chart_curve", curve);
    api.set(L, "chart_stage", stage);
    api.set(L, "chart_frame", frame);
    api.set(L, "chart_control", control);
    api.set(L, "chart_shading", shading);
    api.set(L, "chart_uniforms", uniforms);
}
