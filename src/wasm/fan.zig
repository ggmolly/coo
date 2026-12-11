//! fan for the site
const std = @import("std");
const base = @import("base");
const fan = @import("fan");
const phc = @import("phc");
const abi = @import("abi.zig");

/// whether the package has the file: 1 or 0
extern "env" fn coo_has(name_ptr: u32, name_len: u32) i32;
/// 1 once the wrapper wrote the file through coo_alloc and coo_give (then in coo_in, coo_in_len), 0 for none
extern "env" fn coo_file(name_ptr: u32, name_len: u32) i32;

fn has(_: *anyopaque, name: []const u8) bool {
    return coo_has(@intFromPtr(name.ptr), @intCast(name.len)) != 0;
}

// the bytes stay in the call arena until the next coo_reset
fn read(_: *anyopaque, name: []const u8, _: std.mem.Allocator) ?[]const u8 {
    return if (coo_file(@intFromPtr(name.ptr), @intCast(name.len)) != 0) abi.given() else null;
}

/// chart file bytes and the package as json ({ pec, offset, info, extra, has, file }, the last two whether js
/// gave those callbacks) -> slot 0 the .phc bytes,
/// slot 1 the names of the files its extras name as a json list
export fn coo_fan_convert(src_ptr: u32, src_len: u32, pkg_json_ptr: u32, pkg_json_len: u32) u32 {
    const arena = abi.arena();
    var diag: base.Diagnostic = .{};
    const given = base.parse(arena, abi.input(pkg_json_ptr, pkg_json_len)) catch return abi.refuse("bad package json");
    if (given != .object) return abi.refuse("bad package json");
    const extra = base.get(given, "extra");
    // the wrapper's host answers, for the callbacks the package has: no context
    const files: fan.Files = .{
        .ctx = undefined,
        .has = if (base.get(given, "has") == .bool and base.get(given, "has").bool) has else null,
        .read = if (base.get(given, "file") == .bool and base.get(given, "file").bool) read else null,
    };
    const pkg: fan.Package = .{
        .pec = base.get(given, "pec") == .bool and base.get(given, "pec").bool,
        .offset = base.number(base.get(given, "offset")),
        .info = base.get(given, "info"),
        .extra = if (extra == .string) extra.string else null,
        .files = &files,
    };
    const chart = fan.official(arena, abi.input(src_ptr, src_len), &pkg, &diag) catch |err| return abi.fail(err, &diag);
    const names = fan.names(arena, &chart) catch |err| {
        diag.message = "malformed";
        return abi.fail(err, &diag);
    };
    var out: std.ArrayList(u8) = .empty;
    phc.encode(arena, &chart, &out) catch return abi.refuse("out of memory");
    var list: std.Io.Writer.Allocating = .init(arena);
    writeNames(&list.writer, names) catch return abi.refuse("out of memory");
    abi.out(0, out.items);
    abi.out(1, list.written());
    return 0;
}

fn writeNames(w: *std.Io.Writer, names: []const []const u8) std.Io.Writer.Error!void {
    try w.writeByte('[');
    for (names, 0..) |name, i| {
        if (i > 0) try w.writeByte(',');
        try std.json.Stringify.encodeJsonString(name, .{}, w);
    }
    try w.writeByte(']');
}
