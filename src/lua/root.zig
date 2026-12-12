//! the lua binding of coo: `open` adds every package to the table on top of the stack (the game's `phigrospp`)
const std = @import("std");

pub const api = @import("api.zig");
const c = api.c;

const PACKAGES = .{
    @import("json.zig"),
    @import("phc.zig"),
    @import("replay.zig"),
    @import("rules.zig"),
    @import("fan.zig"),
    @import("chart.zig"),
    @import("editor.zig"),
};

pub fn open(L: *c.lua_State) callconv(.c) void {
    inline for (PACKAGES) |package| package.open(L);
}

comptime {
    @export(&open, .{ .name = "coo_open" });
}

// runs fixtures/lua/*.lua (cwd is the repo's root) on the testing allocator: an error or a leaked byte fails
test "fixtures run and leak nothing" {
    const io = std.testing.io;
    api.gpa = std.testing.allocator;
    const L = c.luaL_newstate().?;
    c.luaL_openlibs(L);
    c.lua_createtable(L, 0, 0);
    open(L);
    c.lua_setglobal(L, "phigrospp");

    var failed = false;
    var dir = try std.Io.Dir.cwd().openDir(io, "fixtures/lua", .{ .iterate = true });
    var files = dir.iterate();
    while (try files.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".lua")) continue;
        var path: [256]u8 = undefined;
        const name = try std.fmt.bufPrintSentinel(&path, "fixtures/lua/{s}", .{entry.name}, 0);
        if (c.luaL_loadfilex(L, name, null) == c.LUA_OK and c.lua_pcallk(L, 0, 0, 0, 0, null) == c.LUA_OK) continue;
        std.debug.print("{s}\n", .{c.lua_tolstring(L, -1, null)});
        c.lua_settop(L, 0);
        failed = true;
    }
    dir.close(io);
    c.lua_close(L);
    try std.testing.expect(!failed);
}
