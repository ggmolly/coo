//! what every package shares: exact numbers, and json values read as lua and js read them
const std = @import("std");
const Allocator = std.mem.Allocator;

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

/// json as fan, judge and the editor read it: slices into the text std.json's scanner reads, objects in their
/// order (the last of duplicate keys wins)
pub const Value = union(enum) {
    null,
    bool: bool,
    integer: i64,
    float: f64,
    /// a number too long for i64 or f64 (1e999)
    number_string: []const u8,
    string: []const u8,
    array: struct { items: []const Value },
    object: Map,

    pub fn jsonStringify(v: Value, s: anytype) !void {
        switch (v) {
            .null => try s.write(null),
            .number_string => |text| try s.print("{s}", .{text}),
            .array => |a| {
                try s.beginArray();
                for (a.items) |item| try s.write(item);
                try s.endArray();
            },
            .object => |m| {
                try s.beginObject();
                for (m.entries) |e| {
                    try s.objectField(e.key);
                    try s.write(e.value);
                }
                try s.endObject();
            },
            inline .bool, .integer, .float, .string => |x| try s.write(x),
        }
    }
};

pub const Map = struct {
    entries: []const Entry,

    pub const Entry = struct { key: []const u8, value: Value };
    pub const empty: Map = .{ .entries = &.{} };

    pub fn get(m: Map, key: []const u8) ?Value {
        var i = m.entries.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, m.entries[i].key, key)) return m.entries[i].value;
        }
        return null;
    }
};

// lists and objects being read keep their items on shared stacks, copied out once complete
const Parser = struct {
    arena: Allocator,
    scanner: std.json.Scanner,
    items: std.ArrayList(Value) = .empty,
    entries: std.ArrayList(Map.Entry) = .empty,

    fn next(p: *Parser) !std.json.Token {
        return p.scanner.nextAlloc(p.arena, .alloc_if_needed);
    }

    fn document(p: *Parser) !Value {
        const root = try p.value(try p.next(), 0);
        if (try p.next() != .end_of_document) return error.SyntaxError;
        return root;
    }

    fn value(p: *Parser, token: std.json.Token, depth: u16) !Value {
        switch (token) {
            .null => return .null,
            .true => return .{ .bool = true },
            .false => return .{ .bool = false },
            inline .string, .allocated_string => |text| return .{ .string = text },
            inline .number, .allocated_number => |text| return switch (std.json.Value.parseFromNumberSlice(text)) {
                .integer => |i| .{ .integer = i },
                .float => |f| .{ .float = f },
                else => .{ .number_string = text },
            },
            .array_begin => {
                if (depth == 256) return error.SyntaxError;
                const from = p.items.items.len;
                while (true) {
                    const got = try p.next();
                    if (got == .array_end) break;
                    const item = try p.value(got, depth + 1);
                    try p.items.append(p.arena, item);
                }
                defer p.items.shrinkRetainingCapacity(from);
                return .{ .array = .{ .items = try p.arena.dupe(Value, p.items.items[from..]) } };
            },
            .object_begin => {
                if (depth == 256) return error.SyntaxError;
                const from = p.entries.items.len;
                while (true) switch (try p.next()) {
                    .object_end => break,
                    inline .string, .allocated_string => |key| {
                        const item = try p.value(try p.next(), depth + 1);
                        try p.entries.append(p.arena, .{ .key = key, .value = item });
                    },
                    else => unreachable,
                };
                defer p.entries.shrinkRetainingCapacity(from);
                return .{ .object = .{ .entries = try p.arena.dupe(Map.Entry, p.entries.items[from..]) } };
            },
            else => unreachable,
        }
    }
};

/// json text as a tree, which points into it
pub fn parse(arena: Allocator, text: []const u8) error{ Json, OutOfMemory }!Value {
    var p: Parser = .{ .arena = arena, .scanner = .initCompleteInput(arena, text) };
    return p.document() catch |err| if (err == error.OutOfMemory) error.OutOfMemory else error.Json;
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

/// a list of `values`
pub fn list(values: []const Value) Value {
    return .{ .array = .{ .items = values } };
}

/// an object of these keys and values, in this order
pub fn object(arena: Allocator, keys: []const []const u8, values: []const Value) Allocator.Error!Value {
    const entries = try arena.alloc(Map.Entry, keys.len);
    for (entries, keys, values) |*e, key, value| e.* = .{ .key = key, .value = value };
    return .{ .object = .{ .entries = entries } };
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
