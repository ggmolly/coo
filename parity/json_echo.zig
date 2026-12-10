//! `coo.json_echo(text)` for parity/json.lua: base.json's tree written as lua source (A3 fills it, plua opens it)
const std = @import("std");
const Writer = std.Io.Writer;
const json = @import("base").json;
const api = @import("lua").api;
const c = api.c;

// a chunk's expression: numbers keep their bits (%a) and their kind, a list names its indexes so null leaves a hole
fn source(w: *Writer, value: json.Value) Writer.Error!void {
    switch (value) {
        .nil => try w.writeAll("nil"),
        .bool => |b| try w.writeAll(if (b) "true" else "false"),
        // lua reads the digits of the lowest integer as a float
        .int => |i| if (i == std.math.minInt(i64)) try w.writeAll("math.mininteger") else try w.print("{d}", .{i}),
        .float => |f| if (std.math.isInf(f)) try w.writeAll(if (f > 0) "math.huge" else "-math.huge") else try w.print("{x}", .{f}),
        .string => |text| try quote(w, text),
        .list => |list| {
            try w.writeByte('{');
            for (list, 1..) |item, i| {
                try w.print("[{d}]=", .{i});
                try source(w, item);
                try w.writeByte(',');
            }
            try w.writeByte('}');
        },
        .map => |map| {
            try w.writeByte('{');
            for (map.keys, map.values) |key, item| {
                try w.writeByte('[');
                try quote(w, key);
                try w.writeAll("]=");
                try source(w, item);
                try w.writeByte(',');
            }
            try w.writeByte('}');
        },
    }
}

fn quote(w: *Writer, text: []const u8) Writer.Error!void {
    try w.writeByte('"');
    for (text) |ch| {
        if (ch >= ' ' and ch <= '~' and ch != '"' and ch != '\\') try w.writeByte(ch) else try w.print("\\{d:0>3}", .{ch});
    }
    try w.writeByte('"');
}

fn echo(L: ?*c.lua_State) callconv(.c) c_int {
    const text = api.bytes(L, 1);
    const scope = api.scope(L);
    const tree = json.parse(scope.allocator(), text) catch |err| return api.raise(L, @errorName(err));
    var out: Writer.Allocating = .init(scope.allocator());
    out.writer.writeAll("return ") catch return api.raise(L, "OutOfMemory");
    source(&out.writer, tree) catch return api.raise(L, "OutOfMemory");
    api.pushBytes(L, out.written());
    return 1;
}

/// adds json_echo to the table on top of the stack
pub fn open(L: ?*c.lua_State) void {
    api.set(L, "json_echo", echo);
}
