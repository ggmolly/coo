//! the lua binding of phc
const std = @import("std");
const phc = @import("phc");
const api = @import("api.zig");
const c = api.c;

// raises as phc.c's luaL_error does: the message after where the lua code calling the function is
fn fail(L: ?*c.lua_State, err: phc.Error, diag: *const phc.Diagnostic) c_int {
    if (err == error.OutOfMemory) return api.fail(L, err, diag);
    c.luaL_where(L, 1);
    api.pushBytes(L, diag.message);
    c.lua_concat(L, 2);
    return c.lua_error(L);
}

// phc(data) -> the chart's json, and its extras' json when it has some
fn decode(L: ?*c.lua_State) callconv(.c) c_int {
    const data = api.bytes(L, 1);
    const scope = api.scope(L);
    const arena = scope.allocator();
    var diag: phc.Diagnostic = .{};
    const chart = phc.decode(arena, data, &diag) catch |err| return fail(L, err, &diag);
    var text: std.Io.Writer.Allocating = .init(arena);
    phc.writeJson(&chart, &text.writer) catch return fail(L, error.OutOfMemory, &diag);
    api.pushBytes(L, text.written());
    const extras = chart.extras orelse return 1;
    api.pushBytes(L, extras);
    return 2;
}

// tophc(json, extras) -> the chart's .phc file: mode 1, in mode 5 with the text of its block areas when it has
// some, then in mode 6 with its extras' json when given
fn encode(L: ?*c.lua_State) callconv(.c) c_int {
    const json = api.bytes(L, 1);
    c.lua_settop(L, 2);
    const extras = api.optBytes(L, 2);
    const scope = api.scope(L);
    const arena = scope.allocator();
    var diag: phc.Diagnostic = .{};
    var chart = phc.parseJson(arena, json, &diag) catch |err| return fail(L, err, &diag);
    chart.extras = extras;
    var out: std.ArrayList(u8) = .empty;
    phc.encode(arena, &chart, &out) catch |err| return fail(L, err, &diag);
    api.pushBytes(L, out.items);
    return 1;
}

/// adds to the table on top of the stack:
/// phc(data): .phc bytes -> chart json text, and extras json text for a mode 6 file. raises phc.c's three messages
/// tophc(json, extras): chart json text, optional extras text -> .phc bytes
pub fn open(L: *c.lua_State) void {
    api.set(L, "phc", decode);
    api.set(L, "tophc", encode);
}
