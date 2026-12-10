//! the hooks of unit E6's parity script, added to `coo` in plua: `link_outcome(game, window)`,
//! `link_snapshot(text, limit)` the snapshot's ops text and its parts' texts, `link_target(tr, now)`, `link_off(tr, clock, now)`
const std = @import("std");
const base = @import("base");
const editor = @import("editor");
const link = editor.link;
const api = @import("lua").api;
const c = api.c;

fn number(L: ?*c.lua_State, i: c_int, key: [*:0]const u8) f64 {
    _ = c.lua_getfield(L, i, key);
    const n = c.luaL_checknumber(L, -1);
    c.lua_settop(L, -2);
    return n;
}

fn flag(L: ?*c.lua_State, i: c_int, key: [*:0]const u8) bool {
    _ = c.lua_getfield(L, i, key);
    const b = c.lua_toboolean(L, -1) != 0;
    c.lua_settop(L, -2);
    return b;
}

// the table keeps the string alive
fn text(L: ?*c.lua_State, i: c_int, key: [*:0]const u8) []const u8 {
    _ = c.lua_getfield(L, i, key);
    const s = api.bytes(L, -1);
    c.lua_settop(L, -2);
    return s;
}

fn have(L: ?*c.lua_State, i: c_int) link.Have {
    c.luaL_checktype(L, i, c.LUA_TTABLE);
    return .{
        .id = text(L, i, "id"),
        .name = text(L, i, "name"),
        .edited = number(L, i, "edited"),
        .count = @trunc(number(L, i, "count")),
        .n = @trunc(number(L, i, "n")),
        .dirty = flag(L, i, "dirty"),
        .ahead = @trunc(number(L, i, "ahead")),
    };
}

fn transport(L: ?*c.lua_State, i: c_int) link.Transport {
    c.luaL_checktype(L, i, c.LUA_TTABLE);
    return .{
        .v = @trunc(number(L, i, "v")),
        .playing = flag(L, i, "playing"),
        .at = number(L, i, "at"),
        .time = number(L, i, "time"),
        .rate = number(L, i, "rate"),
    };
}

fn outcome(L: ?*c.lua_State) callconv(.c) c_int {
    const o = link.outcome(have(L, 1), have(L, 2));
    api.pushBytes(L, @tagName(o.what));
    if (o.side == .none) c.lua_pushnil(L) else api.pushBytes(L, @tagName(o.side));
    return 2;
}

fn snapshot(L: ?*c.lua_State) callconv(.c) c_int {
    const project = api.bytes(L, 1);
    const limit: usize = @trunc(c.luaL_checknumber(L, 2));
    const scope = api.scope(L);
    const arena = scope.allocator();
    var diag: base.Diagnostic = .{};
    // the arena frees the document with the scope
    const doc = editor.parse(arena, project, &diag) catch |err| return api.fail(L, err, &diag);
    const ops = link.snapshot(arena, &doc) catch return api.raise(L, "not enough memory");
    const parts = link.cut(arena, &doc, ops, limit) catch return api.raise(L, "not enough memory");
    var out: std.Io.Writer.Allocating = .init(arena);
    editor.writeOps(&doc, ops, &out.writer) catch return api.raise(L, "not enough memory");
    const whole = out.written();
    const texts = arena.alloc([]const u8, parts.len) catch return api.raise(L, "not enough memory");
    for (parts, texts) |part, *t| {
        var one: std.Io.Writer.Allocating = .init(arena);
        editor.writeOps(&doc, part, &one.writer) catch return api.raise(L, "not enough memory");
        t.* = one.written();
    }
    api.pushBytes(L, whole);
    c.lua_createtable(L, @intCast(texts.len), 0);
    for (texts, 1..) |t, i| {
        api.pushBytes(L, t);
        c.lua_rawseti(L, -2, @intCast(i));
    }
    return 2;
}

fn target(L: ?*c.lua_State) callconv(.c) c_int {
    c.lua_pushnumber(L, link.target(transport(L, 1), c.luaL_checknumber(L, 2)));
    return 1;
}

fn off(L: ?*c.lua_State) callconv(.c) c_int {
    c.lua_pushboolean(L, @intFromBool(link.off(transport(L, 1), c.luaL_checknumber(L, 2), c.luaL_checknumber(L, 3))));
    return 1;
}

pub fn open(L: ?*c.lua_State) void {
    api.set(L, "link_outcome", outcome);
    api.set(L, "link_snapshot", snapshot);
    api.set(L, "link_target", target);
    api.set(L, "link_off", off);
}
