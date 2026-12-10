//! phigrospp.fan: fan charts converted for the game's lua
const std = @import("std");
const base = @import("base");
const json = base.json;
const fan = @import("fan");
const phc = @import("phc");
const api = @import("api.zig");
const c = api.c;

// the stack of convert once its arguments are read
const PEC = 3;
const OFFSET = 4;
const INFO = 5;
const EXTRA = 6;
const HAS = 7;
const FILE = 8;
const KEEP = 9;

// pkg.has and pkg.file asked from the core: a lua error leaves its value on top of the stack and stops asking
const Asker = struct {
    L: ?*c.lua_State,
    failed: bool = false,

    // protected: calls the function (2) with the name (3), keeps its result in the table (1) so a file stays alive
    fn ask(L: ?*c.lua_State) callconv(.c) c_int {
        c.lua_callk(L, 1, 1, 0, null);
        c.lua_pushvalue(L, -1);
        c.lua_rawseti(L, 1, c.luaL_len(L, 1) + 1);
        return 1;
    }

    // the function at `at` called with `name`, its result on top of the stack, false once one failed
    fn call(self: *Asker, at: c_int, name: []const u8) bool {
        if (self.failed) return false;
        c.lua_pushcclosure(self.L, ask, 0);
        c.lua_pushvalue(self.L, KEEP);
        c.lua_pushvalue(self.L, at);
        api.pushBytes(self.L, name);
        api.call(self.L, 3, 1) catch {
            self.failed = true;
            return false;
        };
        return true;
    }

    fn has(ctx: *anyopaque, name: []const u8) bool {
        const self: *Asker = @ptrCast(@alignCast(ctx));
        if (!self.call(HAS, name)) return false;
        const yes = c.lua_toboolean(self.L, -1) != 0;
        c.lua_settop(self.L, -2);
        return yes;
    }

    // the string stays alive in KEEP until the call returns
    fn read(ctx: *anyopaque, name: []const u8, _: std.mem.Allocator) ?[]const u8 {
        const self: *Asker = @ptrCast(@alignCast(ctx));
        if (!self.call(FILE, name)) return null;
        const data = if (c.lua_type(self.L, -1) == c.LUA_TSTRING) api.optBytes(self.L, -1) else null;
        c.lua_settop(self.L, -2);
        return data;
    }
};

// a value of the manifest as rpe.lua reads it: a table is neither a number nor "true"
fn value(L: ?*c.lua_State, i: c_int) json.Value {
    return switch (c.lua_type(L, i)) {
        c.LUA_TNIL => .nil,
        c.LUA_TBOOLEAN => .{ .bool = c.lua_toboolean(L, i) != 0 },
        c.LUA_TNUMBER => if (c.lua_isinteger(L, i) != 0) .{ .int = c.lua_tointegerx(L, i, null) } else .{ .float = c.lua_tonumberx(L, i, null) },
        c.LUA_TSTRING => .{ .string = api.bytes(L, i) },
        else => .{ .map = .{ .keys = &.{}, .values = &.{} } },
    };
}

// the manifest's string keys and their values, which live as long as the table on the stack
fn manifest(arena: std.mem.Allocator, L: ?*c.lua_State) std.mem.Allocator.Error!json.Value {
    if (c.lua_type(L, INFO) != c.LUA_TTABLE) return value(L, INFO);
    var keys: std.ArrayList([]const u8) = .empty;
    var values: std.ArrayList(json.Value) = .empty;
    c.lua_pushnil(L);
    while (c.lua_next(L, INFO) != 0) {
        if (c.lua_type(L, -2) == c.LUA_TSTRING) {
            try keys.append(arena, api.bytes(L, -2));
            try values.append(arena, value(L, -1));
        }
        c.lua_settop(L, -2);
    }
    return .{ .map = .{ .keys = keys.items, .values = values.items } };
}

// convert(source, pkg) -> .phc bytes, list of the file names its extras name
fn convert(L: ?*c.lua_State) callconv(.c) c_int {
    const source = api.bytes(L, 1);
    c.lua_settop(L, 2);
    const given = c.lua_type(L, 2) > c.LUA_TNIL;
    if (given) c.luaL_checktype(L, 2, c.LUA_TTABLE);
    for ([_][*:0]const u8{ "pec", "offset", "info", "extra", "has", "file" }) |key| {
        if (given) _ = c.lua_getfield(L, 2, key) else c.lua_pushnil(L);
    }
    const offset = if (c.lua_type(L, OFFSET) <= c.LUA_TNIL) null else c.luaL_checknumber(L, OFFSET);
    const extra = api.optBytes(L, EXTRA);
    c.lua_createtable(L, 0, 0);
    c.luaL_checkstack(L, 8, null);
    const scope = api.scope(L);
    const arena = scope.allocator();
    var diag: base.Diagnostic = .{};
    var asker: Asker = .{ .L = L };
    const files: fan.Files = .{
        .ctx = &asker,
        .has = if (c.lua_type(L, HAS) <= c.LUA_TNIL) null else Asker.has,
        .read = if (c.lua_type(L, FILE) <= c.LUA_TNIL) null else Asker.read,
    };
    const info = manifest(arena, L) catch |err| return api.fail(L, err, &diag);
    const pkg: fan.Package = .{
        .pec = c.lua_toboolean(L, PEC) != 0,
        .offset = offset,
        .info = info,
        .extra = extra,
        .files = &files,
    };
    const chart = fan.official(arena, source, &pkg, &diag);
    if (asker.failed) return api.rethrow(L);
    const done = chart catch |err| return api.fail(L, err, &diag);
    const names = fan.names(arena, &done) catch |err| {
        diag.message = "malformed";
        return api.fail(L, err, &diag);
    };
    var out: std.ArrayList(u8) = .empty;
    phc.encode(arena, &done, &out) catch |err| return api.fail(L, err, &diag);
    api.pushBytes(L, out.items);
    c.lua_createtable(L, @intCast(names.len), 0);
    for (names, 1..) |name, i| {
        api.pushBytes(L, name);
        c.lua_rawseti(L, -2, @intCast(i));
    }
    return 2;
}

/// adds to the table on top of the stack:
/// phigrospp.fan.convert(source, pkg) -> .phc bytes, list of the file names its extras name
///   source: chart file bytes. pkg = { pec, offset, info, extra, has, file }, all optional, has and file
///   called through lua_pcallk. errors: rpe.lua's and pec.lua's messages
pub fn open(L: *c.lua_State) void {
    api.table(L, "fan");
    api.set(L, "convert", convert);
    c.lua_settop(L, -2);
}
