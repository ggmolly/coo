//! the lua binding of replay: the replayfile table and its recorder
const std = @import("std");
const api = @import("api.zig");
const c = api.c;
const base = @import("base");
const replay = @import("replay");
const headers = replay.headers;

const RECORDER = "coo.replay.recorder";
const EVENTS = [_][]const u8{ "pause", "resume" };

// a recorder and the bytes of its last encoding, kept so that encoding takes memory once
const Native = struct {
    recorder: replay.Recorder,
    out: std.ArrayList(u8) = .empty,

    pub fn deinit(self: *Native) void {
        self.out.deinit(self.recorder.gpa);
        self.recorder.deinit();
    }
};

fn setInteger(L: ?*api.State, name: [*:0]const u8, v: i64) void {
    c.lua_pushinteger(L, v);
    c.lua_setfield(L, -2, name);
}

fn setNumber(L: ?*api.State, name: [*:0]const u8, v: f64) void {
    c.lua_pushnumber(L, v);
    c.lua_setfield(L, -2, name);
}

fn pushHeader(L: ?*api.State, head: *const replay.Header) void {
    c.lua_createtable(L, 0, headers.NAMES.len);
    inline for (headers.NAMES) |name| {
        const value = @field(head, name);
        switch (@TypeOf(value)) {
            []const u8 => {
                api.pushBytes(L, value);
                c.lua_setfield(L, -2, name);
            },
            f32, f64 => setNumber(L, name, value),
            else => setInteger(L, name, value),
        }
    }
}

fn current(L: ?*api.State) callconv(.c) c_int {
    c.lua_pushboolean(L, @intFromBool(replay.current(api.bytes(L, 1))));
    return 1;
}

fn header(L: ?*api.State) callconv(.c) c_int {
    const data = api.bytes(L, 1);
    const scope = api.scope(L);
    var diag: base.Diagnostic = .{};
    const head = replay.header(scope.allocator(), data, &diag) catch |err| return api.fail(L, err, &diag);
    pushHeader(L, &head);
    return 1;
}

// the header, frames and events as replayfile.lua's decode gives them
fn decode(L: ?*api.State) callconv(.c) c_int {
    const data = api.bytes(L, 1);
    const scope = api.scope(L);
    var diag: base.Diagnostic = .{};
    const play = replay.decode(scope.allocator(), data, &diag) catch |err| return api.fail(L, err, &diag);
    c.luaL_checkstack(L, 8, null);
    pushHeader(L, &play.header);
    c.lua_createtable(L, @intCast(play.frames.len), 0);
    for (play.frames, play.clocks.?, 1..) |frame, clocks, k| {
        c.lua_createtable(L, 0, 12);
        setNumber(L, "t", frame.t);
        setNumber(L, "dt", frame.dt);
        c.lua_createtable(L, frame.count, 0);
        for (play.touches[frame.first..][0..frame.count], 1..) |touch, i| {
            c.lua_createtable(L, 0, 4);
            setInteger(L, "id", touch.id);
            setInteger(L, "phase", touch.phase);
            setNumber(L, "x", touch.x);
            setNumber(L, "y", touch.y);
            c.lua_rawseti(L, -2, @intCast(i));
        }
        c.lua_setfield(L, -2, "touches");
        setNumber(L, "udt", clocks.udt);
        setNumber(L, "scale", clocks.scale);
        setInteger(L, "mono", clocks.mono);
        setNumber(L, "real", clocks.real);
        setInteger(L, "dsp", clocks.dsp);
        setNumber(L, "music", clocks.music);
        c.lua_pushboolean(L, @intFromBool(clocks.focus));
        c.lua_setfield(L, -2, "focus");
        if (frame.still) {
            c.lua_pushboolean(L, 1);
            c.lua_setfield(L, -2, "still");
        }
        c.lua_rawseti(L, -2, @intCast(k));
    }
    c.lua_createtable(L, @intCast(play.events.len), 0);
    for (play.events, 1..) |happened, k| {
        c.lua_createtable(L, 0, 3);
        api.pushBytes(L, EVENTS[happened.kind - 1]);
        c.lua_setfield(L, -2, "kind");
        setInteger(L, "frame", happened.frame);
        setInteger(L, "mono", happened.mono);
        c.lua_rawseti(L, -2, @intCast(k));
    }
    return 3;
}

fn recorder(L: ?*api.State) callconv(.c) c_int {
    _ = api.userdata(L, Native, RECORDER, .{ .recorder = .init(api.gpa) });
    return 1;
}

// a field of the touch on top of the stack
fn field(L: ?*api.State, comptime T: type, name: [*:0]const u8) ?T {
    _ = c.lua_getfield(L, -1, name);
    var is: c_int = 0;
    const value: ?T = switch (T) {
        f64 => c.lua_tonumberx(L, -1, &is),
        else => std.math.cast(T, c.lua_tointegerx(L, -1, &is)),
    };
    c.lua_settop(L, -2);
    return if (is != 0) value else null;
}

// rec:push(t, dt, touches, udt, scale, real, music, mono, dsp, focus)
fn push(L: ?*api.State) callconv(.c) c_int {
    const native = api.check(L, 1, Native, RECORDER);
    const frame: replay.Frame = .{
        .t = @floatCast(c.luaL_checknumber(L, 2)),
        .dt = @floatCast(c.luaL_checknumber(L, 3)),
        .first = 0,
        .count = 0,
        .still = false,
    };
    c.luaL_checktype(L, 4, c.LUA_TTABLE);
    const clocks: replay.Clocks = .{
        .udt = @floatCast(c.luaL_checknumber(L, 5)),
        .scale = @floatCast(c.luaL_checknumber(L, 6)),
        .real = @floatCast(c.luaL_checknumber(L, 7)),
        .music = @floatCast(c.luaL_checknumber(L, 8)),
        .mono = c.luaL_checkinteger(L, 9),
        .dsp = c.luaL_checkinteger(L, 10),
        .focus = c.lua_toboolean(L, 11) != 0,
    };
    var touches: [replay.MAX_TOUCHES]replay.Touch = undefined;
    var held: usize = 0;
    while (c.lua_geti(L, 4, @intCast(held + 1)) != c.LUA_TNIL) : (held += 1) {
        if (held == touches.len or c.lua_type(L, -1) != c.LUA_TTABLE) return api.raise(L, replay.MALFORMED);
        touches[held] = .{
            .id = field(L, i32, "id") orelse return api.raise(L, replay.MALFORMED),
            .phase = field(L, u8, "phase") orelse return api.raise(L, replay.MALFORMED),
            .x = field(L, f64, "x") orelse return api.raise(L, replay.MALFORMED),
            .y = field(L, f64, "y") orelse return api.raise(L, replay.MALFORMED),
        };
        c.lua_settop(L, -2);
    }
    var diag: base.Diagnostic = .{};
    native.recorder.push(frame, clocks, touches[0..held], &diag) catch |err| return api.fail(L, err, &diag);
    return 0;
}

// rec:event(kind, mono)
fn event(L: ?*api.State) callconv(.c) c_int {
    const native = api.check(L, 1, Native, RECORDER);
    const kind = c.luaL_checkinteger(L, 2);
    const mono = c.luaL_checkinteger(L, 3);
    if (kind != replay.PAUSE and kind != replay.RESUME) return c.luaL_argerror(L, 2, "1 (pause) or 2 (resume) expected");
    native.recorder.event(@intCast(kind), mono) catch return api.raise(L, "not enough memory");
    return 0;
}

fn count(L: ?*api.State) callconv(.c) c_int {
    c.lua_pushinteger(L, @intCast(api.check(L, 1, Native, RECORDER).recorder.frames.items.len));
    return 1;
}

// rec:time(): the last frame's t, nil before any
fn time(L: ?*api.State) callconv(.c) c_int {
    const pushed = api.check(L, 1, Native, RECORDER).recorder.frames.items;
    if (pushed.len == 0) return 0;
    c.lua_pushnumber(L, pushed[pushed.len - 1].t);
    return 1;
}

// the header table at `index` as headers.gather's source. what it reads stays on the stack: a text lives there
const Table = struct {
    L: ?*api.State,
    index: c_int,

    pub fn get(self: Table, comptime name: [:0]const u8) headers.Given {
        const L = self.L;
        switch (c.lua_getfield(L, self.index, name)) {
            c.LUA_TNUMBER => {
                if (c.lua_isinteger(L, -1) != 0) return .{ .int = c.lua_tointegerx(L, -1, null) };
                return .{ .float = c.lua_tonumberx(L, -1, null) };
            },
            c.LUA_TSTRING => {
                var len: usize = 0;
                const text = c.lua_tolstring(L, -1, &len);
                return .{ .text = text[0..len] };
            },
            else => |kind| return .{ .other = std.mem.span(c.lua_typename(L, kind)) },
        }
    }
};

// rec:encode(header) and rec:chunk(header, from)
fn encoded(L: ?*api.State, comptime chunked: bool) c_int {
    const native = api.check(L, 1, Native, RECORDER);
    c.luaL_checktype(L, 2, c.LUA_TTABLE);
    const from = if (chunked) c.luaL_checkinteger(L, 3) else 0;
    if (from < 0) return c.luaL_argerror(L, 3, "a count of frames expected");
    c.luaL_checkstack(L, headers.NAMES.len + 8, null);
    const scope = api.scope(L);
    var diag: base.Diagnostic = .{};
    const head = headers.gather(scope.allocator(), Table{ .L = L, .index = 2 }, &diag) catch |err| return api.fail(L, err, &diag);
    native.out.clearRetainingCapacity();
    if (chunked) {
        const some = native.recorder.chunk(&head, std.math.cast(u32, from) orelse std.math.maxInt(u32), &native.out, &diag) catch |err|
            return api.fail(L, err, &diag);
        if (!some) return 0;
    } else native.recorder.encode(&head, &native.out, &diag) catch |err| return api.fail(L, err, &diag);
    api.pushBytes(L, native.out.items);
    return 1;
}

fn encode(L: ?*api.State) callconv(.c) c_int {
    return encoded(L, false);
}

fn chunk(L: ?*api.State) callconv(.c) c_int {
    return encoded(L, true);
}

/// adds the table `replayfile` to the table on top of the stack:
/// replayfile.current(data) -> boolean
/// replayfile.header(data) -> a table with the Header field names
/// replayfile.decode(data) -> header table, frames list, events list, as replayfile.lua's decode
///   (frame: t, dt, touches = { { id, phase, x, y } }, udt, scale, mono, real, dsp, music, focus, still.
///   event: kind, frame, mono)
/// replayfile.recorder() -> a recorder userdata
/// rec:push(t, dt, touches, udt, scale, real, music, mono, dsp, focus): appends a frame, `touches` the list
///   readTouches() builds. a position off the 1/1024 grid raises replayfile.lua's assert message
/// rec:event(kind, mono): a pause (1) or resume (2) after the last pushed frame
/// rec:count() -> frames pushed
/// rec:time() -> the last frame's t
/// rec:encode(header) -> the whole replay's bytes
/// rec:chunk(header, from) -> the bytes of the frames after the first `from` with their events moved, nil when none
pub fn open(L: *c.lua_State) void {
    api.class(L, Native, RECORDER, &.{
        .{ .name = "push", .function = push },
        .{ .name = "event", .function = event },
        .{ .name = "count", .function = count },
        .{ .name = "time", .function = time },
        .{ .name = "encode", .function = encode },
        .{ .name = "chunk", .function = chunk },
    });
    api.table(L, "replayfile");
    api.set(L, "current", current);
    api.set(L, "header", header);
    api.set(L, "decode", decode);
    api.set(L, "recorder", recorder);
    c.lua_settop(L, -2);
}
