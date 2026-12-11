//! what every package shares: exact numbers, and json values read as lua and js read them
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

pub const num = @import("num.zig");

pub const Error = error{ Refused, OutOfMemory };

/// why a call returned error.Refused, in the words the player or a log reads
pub const Diagnostic = struct {
    message: []const u8 = "",

    pub fn refuse(self: *Diagnostic, message: []const u8) Error {
        self.message = message;
        return error.Refused;
    }

    pub fn refusef(self: *Diagnostic, arena: std.mem.Allocator, comptime format: []const u8, args: anytype) Error {
        return self.refuse(try arena.print(format, args));
    }
};

/// json text as std.json's tree, the last of duplicate keys kept
pub fn parse(arena: Allocator, text: []const u8) error{ Json, OutOfMemory }!Value {
    return std.json.parseFromSliceLeaky(Value, arena, text, .{ .duplicate_field_behavior = .use_last }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Json,
    };
}

/// a json number as f64, null for anything else. one too long for i64 or f64 (1e999) is a number_string
pub fn number(v: Value) ?f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

/// lua arithmetic: a number, or a string tonumber reads (a C string: one holding a NUL is none)
pub fn arith(v: Value) ?f64 {
    if (v != .string) return number(v);
    if (std.mem.findScalar(u8, v.string, 0) != null) return null;
    return switch (num.tonumber(v.string) orelse return null) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
    };
}

/// ipairs: a list up to its first null, empty for anything else
pub fn items(v: Value) []const Value {
    if (v != .array) return &.{};
    for (v.array.items, 0..) |item, i| if (item == .null) return v.array.items[0..i];
    return v.array.items;
}

/// t.key, null for anything but an object
pub fn get(t: Value, key: []const u8) Value {
    return if (t == .object) t.object.get(key) orelse .null else .null;
}

/// a number as JSON.stringify writes it: shortest, -0 as 0, null when not finite
pub fn writeNumber(w: *std.Io.Writer, x: f64) std.Io.Writer.Error!void {
    if (!std.math.isFinite(x)) return w.writeAll("null");
    try w.print("{d}", .{x + 0});
}

/// a list of std.json's tree made of `values`, which it never grows
pub fn list(values: []const Value) Value {
    return .{ .array = .{ .items = @constCast(values), .capacity = values.len, .allocator = undefined, .pointer_stability = .{} } };
}

/// an object of std.json's tree, its keys in this order
pub fn object(arena: Allocator, keys: []const []const u8, values: []const Value) Allocator.Error!Value {
    var map: std.json.ObjectMap = .empty;
    try map.ensureTotalCapacity(arena, keys.len);
    for (keys, values) |key, value| map.putAssumeCapacity(key, value);
    return .{ .object = map };
}

test {
    _ = num;
}

test "json values read as lua reads them" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const map = try parse(arena.allocator(), "{\"a\":1,\"b\":\"0x10\",\"a\":2.5,\"c\":[1,null,2],\"d\":1e999,\"e\":\"1\\u0000\"}");
    try std.testing.expectEqual(2.5, number(get(map, "a")));
    try std.testing.expectEqual(null, number(get(map, "b")));
    try std.testing.expectEqual(16, arith(get(map, "b")));
    try std.testing.expectEqual(null, arith(get(map, "e")));
    try std.testing.expectEqual(std.math.inf(f64), number(get(map, "d")));
    try std.testing.expectEqual(null, arith(get(map, "z")));
    try std.testing.expectEqual(1, items(get(map, "c")).len);
    try std.testing.expectError(error.Json, parse(arena.allocator(), "{\"a\":1} trailing"));

    var buffer: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    for ([_]f64{ -0.0, 0.1, 3, 1e21, std.math.nan(f64) }) |x| {
        try writeNumber(&w, x);
        try w.writeByte(' ');
    }
    try std.testing.expectEqualStrings("0 0.1 3 1000000000000000000000 null ", w.buffered());
}
