//! `coo.sha256(text)` and `coo.stat(path)` for parity/ref.lua, the cache of the old side's results
const std = @import("std");
const linux = std.os.linux;
const api = @import("lua").api;
const c = api.c;

/// sha256(text) -> its 64 hex digits
fn sha256(L: ?*c.lua_State) callconv(.c) c_int {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(api.bytes(L, 1), &digest, .{});
    api.pushBytes(L, &std.fmt.bytesToHex(digest, .lower));
    return 1;
}

/// stat(path) -> its size and mtime in nanoseconds, nil when there is none
fn stat(L: ?*c.lua_State) callconv(.c) c_int {
    const path: [*:0]const u8 = @ptrCast(c.luaL_checklstring(L, 1, null));
    var st: linux.Statx = undefined;
    if (std.c.statx(linux.AT.FDCWD, path, 0, .{ .SIZE = true, .MTIME = true }, &st) != 0) return 0;
    c.lua_pushinteger(L, @intCast(st.size));
    c.lua_pushinteger(L, st.mtime.sec * std.time.ns_per_s + st.mtime.nsec);
    return 2;
}

/// adds sha256 and stat to the table on top of the stack
pub fn open(L: ?*c.lua_State) void {
    api.set(L, "sha256", sha256);
    api.set(L, "stat", stat);
}
