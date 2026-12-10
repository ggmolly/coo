//! phigrospp.chart: the stage of a chart's extras for the game's lua
const std = @import("std");
const Allocator = std.mem.Allocator;
const api = @import("api.zig");
const c = api.c;
const base = @import("base");
const chart = @import("chart");
const stage = chart.stage;
const F = chart.F;

const STAGE = "coo.stage";

// a stage, its effects once registered and the frame it fills before copying it into lua's table
const Native = struct {
    stage: ?chart.Stage = null,
    shading: ?chart.Shading = null,
    out: []f64 = &.{},

    pub fn deinit(self: *Native) void {
        if (self.stage) |*own| own.deinit();
        if (self.shading) |*own| own.deinit();
        api.gpa.free(self.out);
    }
};

const Error = error{ Malformed, OutOfMemory };

/// pushes the field `name` of the table at `t` and gives its type
fn get(L: ?*api.State, t: c_int, name: [*:0]const u8) c_int {
    return c.lua_getfield(L, t, name);
}

fn pop(L: ?*api.State) void {
    c.lua_settop(L, -2);
}

/// the number on top of the stack, popped: a number or a string lua's arithmetic reads
fn popNumber(L: ?*api.State) Error!f64 {
    var is: c_int = 0;
    const n = c.lua_tonumberx(L, -1, &is);
    pop(L);
    return if (is != 0) n else error.Malformed;
}

fn number(L: ?*api.State, t: c_int, name: [*:0]const u8) Error!f64 {
    _ = get(L, t, name);
    return popNumber(L);
}

fn item(L: ?*api.State, t: c_int, k: usize) Error!f64 {
    _ = c.lua_geti(L, t, @intCast(k));
    return popNumber(L);
}

/// `need` numbers of the list at `t`, then zeros up to 4
fn vector(L: ?*api.State, t: c_int, need: usize) Error![4]f64 {
    if (c.lua_type(L, t) != c.LUA_TTABLE) return error.Malformed;
    var out: [4]f64 = @splat(0);
    for (out[0..need], 1..) |*n, k| n.* = try item(L, t, k);
    return out;
}

/// the list `name` of the table at `t` as `T`s, each read by `read(L, index of the entry)`. null when absent
fn list(comptime T: type, L: ?*api.State, arena: Allocator, t: c_int, name: [*:0]const u8, read: anytype, extra: anytype) Error!?[]T {
    switch (get(L, t, name)) {
        c.LUA_TNIL => {
            pop(L);
            return null;
        },
        c.LUA_TTABLE => {},
        else => return error.Malformed,
    }
    const at = c.lua_gettop(L);
    const out = try arena.alloc(T, c.lua_rawlen(L, at));
    for (out, 1..) |*entry, k| {
        if (c.lua_geti(L, at, @intCast(k)) != c.LUA_TTABLE) return error.Malformed;
        entry.* = try @call(.auto, read, .{ L, c.lua_gettop(L) } ++ extra);
        pop(L);
    }
    pop(L);
    return out;
}

/// an event of official values: startTime, endTime and, unless `spans` (a hide), start and end
fn segment(L: ?*api.State, t: c_int, spans: bool) Error!chart.Segment {
    return .{
        .s = try number(L, t, "startTime"),
        .e = try number(L, t, "endTime"),
        .a = if (spans) 0 else try number(L, t, "start"),
        .b = if (spans) 0 else try number(L, t, "end"),
    };
}

/// an event whose start and end are lists of `need` numbers (a colour, a uniform's vector)
fn vectorEvent(L: ?*api.State, t: c_int, need: usize) Error!stage.Vector {
    var event: stage.Vector = .{ .s = try number(L, t, "startTime"), .e = try number(L, t, "endTime"), .a = undefined, .b = undefined };
    inline for (.{ "start", "end" }, .{ &event.a, &event.b }) |name, to| {
        _ = get(L, t, name);
        to.* = try vector(L, c.lua_gettop(L), need);
        pop(L);
    }
    return event;
}

fn time(L: ?*api.State, t: c_int) Error!f64 {
    return number(L, t, "time");
}

fn point(L: ?*api.State, t: c_int) Error![2]f64 {
    return .{ try item(L, t, 1), try item(L, t, 2) };
}

fn segments(L: ?*api.State, arena: Allocator, t: c_int, name: [*:0]const u8) Error!?[]const chart.Segment {
    return list(chart.Segment, L, arena, t, name, segment, .{false});
}

/// a chart-wide value of a video: a number, official events or absent
fn valued(L: ?*api.State, arena: Allocator, t: c_int, name: [*:0]const u8) Error!stage.Value {
    switch (get(L, t, name)) {
        c.LUA_TNIL => {
            pop(L);
            return .none;
        },
        c.LUA_TTABLE => {
            pop(L);
            return .{ .events = (try segments(L, arena, t, name)).? };
        },
        else => return .{ .number = try popNumber(L) },
    }
}

fn line(L: ?*api.State, t: c_int, arena: Allocator) Error!stage.Line {
    var out: stage.Line = .{
        .bpm = try number(L, t, "bpm"),
        .color = try list(stage.Vector, L, arena, t, "color", vectorEvent, .{3}),
        .hide = try list(chart.Segment, L, arena, t, "hide", segment, .{true}),
        .text = try list(f64, L, arena, t, "text", time, .{}),
    };
    inline for (.{ "alpha", "scaleX", "scaleY", "brush", "gif", "incline" }) |name| {
        @field(out, name) = try segments(L, arena, t, name);
    }
    switch (get(L, t, "control")) {
        c.LUA_TNIL => {},
        c.LUA_TTABLE => inline for (.{ "speed", "size", "alpha", "x" }) |name| {
            @field(out.control, name) = try list([2]f64, L, arena, c.lua_gettop(L), name, point, .{});
        },
        else => return error.Malformed,
    }
    pop(L);
    return out;
}

fn video(L: ?*api.State, t: c_int, arena: Allocator) Error!stage.Video {
    return .{ .alpha = try valued(L, arena, t, "alpha"), .dim = try valued(L, arena, t, "dim") };
}

/// a kept effect: start, end and uniforms { name, floats, events = or value = }. floats outside a byte are 0,
/// which the core refuses
fn effect(L: ?*api.State, t: c_int, arena: Allocator) Error!stage.Effect {
    return .{
        .start = try number(L, t, "start"),
        .end = try number(L, t, "end"),
        .uniforms = (try list(stage.Uniform, L, arena, t, "uniforms", uniform, .{arena})) orelse return error.Malformed,
    };
}

fn uniform(L: ?*api.State, t: c_int, arena: Allocator) Error!stage.Uniform {
    _ = c.lua_geti(L, t, 2);
    var is: c_int = 0;
    const floats = std.math.cast(u8, c.lua_tointegerx(L, -1, &is)) orelse 0;
    pop(L);
    if (is == 0) return error.Malformed;
    const need = @min(floats, 4);
    if (get(L, t, "events") == c.LUA_TTABLE) {
        pop(L);
        if (floats == 1) return .{ .floats = floats, .value = .{ .events = (try segments(L, arena, t, "events")).? } };
        return .{ .floats = floats, .value = .{ .vectors = (try list(stage.Vector, L, arena, t, "events", vectorEvent, .{need})).? } };
    }
    pop(L);
    _ = get(L, t, "value");
    const fixed = try vector(L, c.lua_gettop(L), need);
    pop(L);
    return .{ .floats = floats, .value = .{ .fixed = fixed } };
}

fn readStage(L: ?*api.State, arena: Allocator) Error!struct { []const stage.Line, []const stage.Video } {
    const lines = (try list(stage.Line, L, arena, 1, "lines", line, .{arena})) orelse return error.Malformed;
    const videos = try list(stage.Video, L, arena, 1, "videos", video, .{arena});
    return .{ lines, videos orelse &.{} };
}

fn raise(L: ?*api.State, err: Error) c_int {
    return api.raise(L, switch (err) {
        error.Malformed => "malformed",
        error.OutOfMemory => "not enough memory",
    });
}

// phigrospp.chart.stage(loaded)
fn create(L: ?*api.State) callconv(.c) c_int {
    c.luaL_checktype(L, 1, c.LUA_TTABLE);
    const scope = api.scope(L);
    const lines, const videos = readStage(L, scope.allocator()) catch |err| return raise(L, err);
    const self = api.userdata(L, Native, STAGE, .{});
    self.stage = chart.Stage.init(api.gpa, lines, videos) catch return raise(L, error.OutOfMemory);
    self.out = api.gpa.alloc(f64, self.stage.?.size()) catch return raise(L, error.OutOfMemory);
    return 1;
}

// stage:frame(now, out)
fn frame(L: ?*api.State) callconv(.c) c_int {
    const self = api.check(L, 1, Native, STAGE);
    const now = c.luaL_checknumber(L, 2);
    c.luaL_checktype(L, 3, c.LUA_TTABLE);
    self.stage.?.frame(now, self.out);
    for (self.out, 1..) |v, k| {
        c.lua_pushnumber(L, v);
        c.lua_rawseti(L, 3, @intCast(k));
    }
    return 0;
}

// stage:control(i, at)
fn control(L: ?*api.State) callconv(.c) c_int {
    const self = api.check(L, 1, Native, STAGE);
    const i = c.luaL_checkinteger(L, 2);
    const at = c.luaL_checknumber(L, 3);
    if (i < 1 or i > self.stage.?.lines.len) return api.raise(L, "no such line");
    for (self.stage.?.control(@intCast(i - 1), at)) |v| c.lua_pushnumber(L, v);
    return 4;
}

// stage:shading(list)
fn shading(L: ?*api.State) callconv(.c) c_int {
    const self = api.check(L, 1, Native, STAGE);
    c.luaL_checktype(L, 2, c.LUA_TTABLE);
    const scope = api.scope(L);
    const arena = scope.allocator();
    const effects = arena.alloc(stage.Effect, c.lua_rawlen(L, 2)) catch return raise(L, error.OutOfMemory);
    for (effects, 1..) |*kept, k| {
        if (c.lua_geti(L, 2, @intCast(k)) != c.LUA_TTABLE) return raise(L, error.Malformed);
        kept.* = effect(L, c.lua_gettop(L), arena) catch |err| return raise(L, err);
        pop(L);
    }
    var diag: base.Diagnostic = .{};
    const made = chart.Shading.init(api.gpa, effects, &diag) catch |err| return api.fail(L, err, &diag);
    if (self.shading) |*old| old.deinit();
    self.shading = made;
    return 0;
}

// stage:uniforms(now)
fn uniforms(L: ?*api.State) callconv(.c) c_int {
    const self = api.check(L, 1, Native, STAGE);
    const now = c.luaL_checknumber(L, 2);
    const shaded = if (self.shading) |*own| own else return api.raise(L, "no effects: call stage:shading first");
    const lines = self.stage.?.lines;
    const t = if (lines.len > 0) now * lines[0].bpm / 1.875 else std.math.nan(f64);
    const values = shaded.uniforms(t);
    c.lua_pushlightuserdata(L, @ptrCast(@constCast(values.ptr)));
    c.lua_pushinteger(L, @intCast(values.len));
    return 2;
}

/// adds to the table on top of the stack:
/// phigrospp.chart.stage(loaded) -> a stage userdata, reading once
///   loaded.lines[i].{bpm, alpha, scaleX, scaleY, color, brush, gif, incline, hide, text, control}
///   and loaded.videos[j].{alpha, dim}, as extras.lua holds them. raises "malformed" for a value lua's
///   arithmetic could not use
/// stage:frame(now, out): now in seconds. fills the table out with lua_rawseti, no allocation: line i's
///   field f at (i - 1) * F.stride + f, then alpha and dim of each video. a track without a value gives
///   NaN, which is written as it is (test it with v ~= v)
/// stage:control(i, at) -> speed, size, alpha, x of line i's control curves at distance at (1 for a
///   curve it lacks)
/// stage:shading(list): registers extras.lua's kept effects
///   (start, end, uniforms = { { name, floats, events or value } }), replacing those before. raises
///   "a uniform is 1, 2 or 4 floats"
/// stage:uniforms(now) -> lightuserdata of floats, count: what shade builds in values today, now in
///   seconds. the floats stay until the next call
/// phigrospp.chart.fields: { alpha = 1, scaleX = 2, scaleY = 3, r = 4, g = 5, b = 6, brush = 7, gif = 8,
///   text = 9, tilt = 10, hidden = 11, stride = 11 }
pub fn open(L: *c.lua_State) void {
    api.class(L, Native, STAGE, &.{
        .{ .name = "frame", .function = frame },
        .{ .name = "control", .function = control },
        .{ .name = "shading", .function = shading },
        .{ .name = "uniforms", .function = uniforms },
    });
    api.table(L, "chart");
    api.set(L, "stage", create);
    api.table(L, "fields");
    inline for (comptime std.meta.declarations(F)) |name| {
        c.lua_pushinteger(L, @field(F, name));
        c.lua_setfield(L, -2, name);
    }
    c.lua_settop(L, -3);
}
