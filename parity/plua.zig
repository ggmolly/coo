//! `plua <script.lua> [args…]`: lua 5.4.7 with the old code and the new side by side, for the parity scripts.
//! `old` is the old phc.c (`old.phc`, `old.tophc`), `coo` the lua module, `host` the files and the clock
const std = @import("std");
const lua = @import("lua");
const c = lua.api.c;
const api = lua.api;

extern fn open_phc(L: ?*c.lua_State) void;

var io: std.Io = undefined;
const gpa = std.heap.c_allocator;

/// host.read(path) -> the file's bytes, nil when there is none
fn read(L: ?*c.lua_State) callconv(.c) c_int {
    const path = api.bytes(L, 1);
    const data = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited) catch |err| switch (err) {
        error.FileNotFound => return 0,
        else => return failed(L, "read", path, err),
    };
    api.pushBytes(L, data);
    gpa.free(data);
    return 1;
}

/// host.write(path, data), making the folders above it
fn write(L: ?*c.lua_State) callconv(.c) c_int {
    const path = api.bytes(L, 1);
    const data = api.bytes(L, 2);
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |dir| cwd.createDirPath(io, dir) catch |err| return failed(L, "write", path, err);
    cwd.writeFile(io, .{ .sub_path = path, .data = data }) catch |err| return failed(L, "write", path, err);
    return 0;
}

fn before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// host.list(dir) -> the names it holds, sorted by their bytes
fn list(L: ?*c.lua_State) callconv(.c) c_int {
    const path = api.bytes(L, 1);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const names = entries(arena.allocator(), path) catch |err| {
        arena.deinit();
        return failed(L, "list", path, err);
    };
    c.lua_createtable(L, @intCast(names.len), 0);
    for (names, 1..) |name, i| {
        api.pushBytes(L, name);
        c.lua_rawseti(L, -2, @intCast(i));
    }
    arena.deinit();
    return 1;
}

fn entries(arena: std.mem.Allocator, path: []const u8) ![]const []const u8 {
    var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| try names.append(arena, try arena.dupe(u8, entry.name));
    std.mem.sort([]const u8, names.items, {}, before);
    return names.items;
}

/// host.clock() -> seconds of a clock that only goes forward
fn clock(L: ?*c.lua_State) callconv(.c) c_int {
    const ns: f64 = @floatFromInt(std.Io.Clock.awake.now(io).toNanoseconds());
    c.lua_pushnumber(L, ns / 1e9);
    return 1;
}

fn failed(L: ?*c.lua_State, what: []const u8, path: []const u8, err: anyerror) c_int {
    var buffer: [4096]u8 = undefined;
    const message = std.fmt.bufPrint(&buffer, "host.{s} {s}: {t}", .{ what, path, err }) catch "host: a path too long";
    return api.raise(L, message);
}

fn traceback(L: ?*c.lua_State) callconv(.c) c_int {
    c.luaL_traceback(L, L, c.lua_tolstring(L, 1, null), 1);
    return 1;
}

pub fn main(init: std.process.Init) !void {
    io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) {
        std.debug.print("usage: plua <script.lua> [args…]\n", .{});
        std.process.exit(2);
    }
    const L = c.luaL_newstate().?;
    c.luaL_openlibs(L);

    c.lua_createtable(L, 0, 2);
    open_phc(L);
    c.lua_setglobal(L, "old");

    c.lua_createtable(L, 0, 8);
    lua.open(L);
    @import("json_echo.zig").open(L);
    c.lua_setglobal(L, "coo");

    c.lua_createtable(L, 0, 4);
    api.set(L, "read", read);
    api.set(L, "write", write);
    api.set(L, "list", list);
    api.set(L, "clock", clock);
    c.lua_setglobal(L, "host");

    // as lua.c: arg[0] is the script, what follows it from 1
    c.lua_createtable(L, @intCast(args.len - 2), 1);
    for (args[1..], 0..) |arg, i| {
        api.pushBytes(L, arg);
        c.lua_rawseti(L, -2, @intCast(i));
    }
    c.lua_setglobal(L, "arg");

    c.lua_pushcclosure(L, traceback, 0);
    if (c.luaL_loadfilex(L, args[1], null) != c.LUA_OK or c.lua_pcallk(L, 0, 0, 1, 0, null) != c.LUA_OK) {
        std.debug.print("{s}\n", .{c.lua_tolstring(L, -1, null)});
        std.process.exit(1);
    }
    c.lua_close(L);
}
