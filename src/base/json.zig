//! the reader of mod/phigrospp/lua/net.lua (parse), same leniency
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const num = @import("num.zig");

pub const Value = union(enum) { nil, bool: bool, int: i64, float: f64, string: []const u8, list: []const Value, map: Map };

pub const Map = struct {
    keys: []const []const u8,
    values: []const Value,

    /// .nil when absent, the last of duplicate keys
    pub fn get(self: Map, key: []const u8) Value {
        var i = self.keys.len;
        while (i > 0) {
            i -= 1;
            if (self.keys[i].len == key.len and std.mem.eql(u8, self.keys[i], key)) return self.values[i];
        }
        return .nil;
    }
};

const Error = error{ Json, OutOfMemory };
const depth_limit = 256;

pub fn parse(arena: Allocator, text: []const u8) Error!Value {
    var parser: Parser = .{ .arena = arena, .text = text };
    return parser.value(0, 0);
}

/// int or float as f64, null otherwise
pub fn number(v: Value) ?f64 {
    return switch (v) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
}

/// lua arithmetic: a number, or a string tonumber() reads
pub fn arith(v: Value) ?f64 {
    return switch (v) {
        .string => |text| number(numeral(text) orelse return null),
        else => number(v),
    };
}

/// ipairs: a list up to its first nil, empty for anything else
pub fn items(v: Value) []const Value {
    if (v != .list) return &.{};
    for (v.list, 0..) |item, i| if (item == .nil) return v.list[0..i];
    return v.list;
}

/// a JSON string, JSON.stringify's escapes
pub fn string(w: *Writer, text: []const u8) Writer.Error!void {
    try w.writeByte('"');
    var from: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const ch = text[i];
        const short: u8 = switch (ch) {
            '"', '\\' => ch,
            8 => 'b',
            12 => 'f',
            '\n' => 'n',
            '\r' => 'r',
            '\t' => 't',
            0...7, 11, 14...0x1f => 0,
            // a lone surrogate, as parse wrote its \uXXXX
            0xed => if (i + 2 < text.len and text[i + 1] >= 0xa0 and text[i + 1] <= 0xbf) 1 else continue,
            else => continue,
        };
        try w.writeAll(text[from..i]);
        switch (short) {
            0 => try w.print("\\u{x:0>4}", .{ch}),
            1 => {
                try w.print("\\ud{x:0>3}", .{@as(u16, text[i + 1] & 0x3f) << 6 | (text[i + 2] & 0x3f)});
                i += 2;
            },
            else => try w.writeAll(&.{ '\\', short }),
        }
        from = i + 1;
    }
    try w.writeAll(text[from..]);
    try w.writeByte('"');
}

// lua's tonumber(text) reads a C string: a NUL inside is never a number
fn numeral(text: []const u8) ?Value {
    if (plain(text, 0)) |got| if (got[1] == text.len) return got[0];
    if (std.mem.indexOfScalar(u8, text, 0) != null) return null;
    return switch (num.tonumber(text) orelse return null) {
        .int => |i| .{ .int = i },
        .float => |f| .{ .float = f },
    };
}

/// 10^k, exact as a double
pub const POW10 = pow: {
    var p: [23]f64 = undefined;
    for (&p, 0..) |*v, k| v.* = if (k == 0) 1 else p[k - 1] * 10;
    break :pow p;
};

// what tonumber reads of a json number -?d*(.d*)? from `from` and where it stops, when its digits fit a double
// so that one division rounds it exactly as strtod does. null leaves it to tonumber
fn plain(text: []const u8, from: usize) ?struct { Value, usize } {
    const neg = from < text.len and text[from] == '-';
    var m: u64 = 0;
    var digits: usize = 0;
    var point: ?usize = null;
    var i = from + @intFromBool(neg);
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (c == '.' and point == null) {
            point = digits;
        } else if (c >= '0' and c <= '9') {
            if (digits == 18) return null;
            m = m * 10 + (c - '0');
            digits += 1;
        } else break;
    }
    if (digits == 0) return null;
    const whole = point orelse {
        const n: i64 = @intCast(m);
        return .{ .{ .int = if (neg) -n else n }, i };
    };
    if (m > 1 << 53 or digits - whole >= POW10.len) return null;
    const x = @as(f64, @floatFromInt(m)) / POW10[digits - whole];
    return .{ .{ .float = if (neg) -x else x }, i };
}

// lua's %s
fn space(ch: u8) bool {
    return ch == ' ' or (ch >= '\t' and ch <= '\r');
}

// the bytes a word ends at
fn ends(ch: u8) bool {
    return ch == ',' or ch == '}' or ch == ']' or space(ch);
}

// append, the call only made when the list is full
fn push(comptime T: type, list: *std.ArrayList(T), arena: Allocator, item: T) Allocator.Error!void {
    if (list.items.len == list.capacity) try list.ensureUnusedCapacity(arena, 1);
    list.appendAssumeCapacity(item);
}

// tonumber(text, 16) of lbaselib.c (l_str2int), then what utf8.char takes: null where lua raises
fn unit(text: []const u8) ?u16 {
    var i: usize = 0;
    while (i < text.len and space(text[i])) i += 1;
    var neg = false;
    if (i < text.len and text[i] == '-') {
        i += 1;
        neg = true;
    } else if (i < text.len and text[i] == '+') i += 1;
    if (i == text.len or !std.ascii.isAlphanumeric(text[i])) return null;
    var n: u16 = 0;
    while (true) {
        const digit = if (std.ascii.isDigit(text[i])) text[i] - '0' else std.ascii.toUpper(text[i]) - 'A' + 10;
        if (digit >= 16) return null;
        n = n * 16 + digit;
        i += 1;
        if (i == text.len or !std.ascii.isAlphanumeric(text[i])) break;
    }
    while (i < text.len and space(text[i])) i += 1;
    return if (i == text.len and (!neg or n == 0)) n else null;
}

/// the bytes of a string's body, counted when `out` is null
const Sink = struct {
    out: ?[]u8,
    len: usize = 0,

    fn put(self: *Sink, byte: u8) void {
        if (self.out) |out| out[self.len] = byte;
        self.len += 1;
    }
};

// the string's body from `start`: where its closing quote is and how long it is unescaped
fn unescape(text: []const u8, start: usize, out: ?[]u8) error{Json}!struct { usize, usize } {
    var sink: Sink = .{ .out = out };
    var i = start;
    while (true) {
        if (i >= text.len) return error.Json;
        const ch = text[i];
        if (ch == '"') return .{ i, sink.len };
        if (ch != '\\') {
            sink.put(ch);
            i += 1;
        } else if (i + 1 >= text.len) {
            return error.Json;
        } else if (text[i + 1] == 'u') {
            // utf8.char of one code unit: a surrogate is written as it is, never paired
            const code = unit(text[i + 2 .. @min(i + 6, text.len)]) orelse return error.Json;
            if (code < 0x80) {
                sink.put(@intCast(code));
            } else if (code < 0x800) {
                sink.put(@intCast(0xc0 | code >> 6));
                sink.put(@intCast(0x80 | (code & 0x3f)));
            } else {
                sink.put(@intCast(0xe0 | code >> 12));
                sink.put(@intCast(0x80 | (code >> 6 & 0x3f)));
                sink.put(@intCast(0x80 | (code & 0x3f)));
            }
            i += 6;
        } else {
            sink.put(switch (text[i + 1]) {
                'b' => 8,
                'f' => 12,
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                else => |c| c,
            });
            i += 2;
        }
    }
}

const Parser = struct {
    arena: Allocator,
    text: []const u8,
    /// where the last value ended
    at: usize = 0,
    // the items and keys of the open containers: one that closes copies its own out, exactly sized
    values: std.ArrayList(Value) = .empty,
    keys: std.ArrayList([]const u8) = .empty,

    // json:find("%S", from)
    fn skip(self: *const Parser, from: usize) error{Json}!usize {
        var at = from;
        while (at < self.text.len and space(self.text[at])) at += 1;
        return if (at < self.text.len) at else error.Json;
    }

    // the value starting at or after `from`, `depth` containers deep
    fn value(self: *Parser, from: usize, depth: usize) Error!Value {
        const text = self.text;
        var at = try self.skip(from);
        const c = text[at];
        if (c == '"') {
            // most strings have no escape: their end is the next quote
            const quote = std.mem.indexOfScalarPos(u8, text, at + 1, '"') orelse return error.Json;
            if (std.mem.indexOfScalar(u8, text[at + 1 .. quote], '\\') == null) {
                self.at = quote + 1;
                return .{ .string = text[at + 1 .. quote] };
            }
            const end, const len = try unescape(text, at + 1, null);
            self.at = end + 1;
            const out = try self.arena.alloc(u8, len);
            _ = unescape(text, at + 1, out) catch unreachable;
            return .{ .string = out };
        }
        if (c != '{' and c != '[') {
            if (plain(text, at)) |got| if (got[1] == text.len or ends(text[got[1]])) {
                self.at = got[1];
                return got[0];
            };
            var end = at;
            while (end < text.len and !ends(text[end])) end += 1;
            // lua reads no word and loses its place: false at the top, an error in any container
            if (end == at) return if (depth == 0) .{ .bool = false } else error.Json;
            self.at = end;
            const word = text[at..end];
            if (std.mem.eql(u8, word, "null")) return .nil;
            return numeral(word) orelse .{ .bool = std.mem.eql(u8, word, "true") };
        }
        if (depth == depth_limit) return error.Json;
        const close: u8 = if (c == '{') '}' else ']';
        const first_value = self.values.items.len;
        const first_key = self.keys.items.len;
        const first = try self.skip(at + 1);
        if (text[first] == close) {
            self.at = first + 1;
        } else {
            while (true) {
                if (close == '}') {
                    const key = try self.value(at + 1, depth + 1);
                    if (key != .string) return error.Json;
                    try push([]const u8, &self.keys, self.arena, key.string);
                    at = std.mem.indexOfScalarPos(u8, text, self.at, ':') orelse return error.Json;
                }
                const item = try self.value(at + 1, depth + 1);
                try push(Value, &self.values, self.arena, item);
                at = try self.skip(self.at);
                if (text[at] != ',') break;
            }
            if (text[at] != close) return error.Json;
            self.at = at + 1;
        }
        const values = try self.arena.dupe(Value, self.values.items[first_value..]);
        self.values.shrinkRetainingCapacity(first_value);
        if (close == ']') return .{ .list = values };
        const keys = try self.arena.dupe([]const u8, self.keys.items[first_key..]);
        self.keys.shrinkRetainingCapacity(first_key);
        return .{ .map = .{ .keys = keys, .values = values } };
    }
};

fn same(a: Value, b: Value) bool {
    if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
    switch (a) {
        .nil => return true,
        .bool => |x| return x == b.bool,
        .int => |x| return x == b.int,
        .float => |x| return @as(u64, @bitCast(x)) == @as(u64, @bitCast(b.float)),
        .string => |x| return std.mem.eql(u8, x, b.string),
        .list => |x| {
            if (x.len != b.list.len) return false;
            for (x, b.list) |p, q| if (!same(p, q)) return false;
            return true;
        },
        .map => |x| {
            if (x.keys.len != b.map.keys.len) return false;
            for (x.keys, b.map.keys) |p, q| if (!std.mem.eql(u8, p, q)) return false;
            return same(.{ .list = x.values }, .{ .list = b.map.values });
        },
    }
}

test "json reads as net.lua does" {
    const nest = @as([depth_limit + 1]u8, @splat('[')) ++ @as([depth_limit + 1]u8, @splat(']'));
    const Row = struct { text: []const u8, tree: ?Value };
    const rows = [25]Row{
        .{ .text = "\"caf\\u00e9\"", .tree = .{ .string = "caf\xc3\xa9" } },
        .{ .text = "\"\\ud83d\"", .tree = .{ .string = "\xed\xa0\xbd" } },
        .{ .text = "\"\\u 41 \\u-000\"", .tree = .{ .string = "A\x00" } },
        .{ .text = "\"a\\nb\\/\\q\\\\\\\"\"", .tree = .{ .string = "a\nb/q\\\"" } },
        .{ .text = "\"\\u12\"", .tree = null },
        .{ .text = "\"open", .tree = null },
        .{ .text = "1e5", .tree = .{ .float = 100000 } },
        .{ .text = "100000", .tree = .{ .int = 100000 } },
        .{ .text = "0x10", .tree = .{ .int = 16 } },
        .{ .text = "9007199254740993", .tree = .{ .int = 9007199254740993 } },
        .{ .text = "-0.0", .tree = .{ .float = -0.0 } },
        .{ .text = "1e999", .tree = .{ .float = std.math.inf(f64) } },
        .{ .text = "[1,null,2]", .tree = .{ .list = &.{ .{ .int = 1 }, .nil, .{ .int = 2 } } } },
        .{ .text = "{\"a\":1,\"a\":2}", .tree = .{ .map = .{ .keys = &.{ "a", "a" }, .values = &.{ .{ .int = 1 }, .{ .int = 2 } } } } },
        .{ .text = "{\"a\":1} trailing", .tree = .{ .map = .{ .keys = &.{"a"}, .values = &.{.{ .int = 1 }} } } },
        .{ .text = "yes", .tree = .{ .bool = false } },
        .{ .text = "true", .tree = .{ .bool = true } },
        .{ .text = "null", .tree = .nil },
        .{ .text = ",", .tree = .{ .bool = false } },
        .{ .text = " \t[ ]", .tree = .{ .list = &.{} } },
        .{ .text = "{\"a\" junk : [1.5,\"x\", { }]}", .tree = .{ .map = .{ .keys = &.{"a"}, .values = &.{.{ .list = &.{ .{ .float = 1.5 }, .{ .string = "x" }, .{ .map = .{ .keys = &.{}, .values = &.{} } } } }} } } },
        .{ .text = "[1,]", .tree = null },
        .{ .text = "[1 2]", .tree = null },
        .{ .text = "{1:2}", .tree = null },
        .{ .text = &nest, .tree = null },
    };
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for (rows) |row| {
        const tree = parse(arena.allocator(), row.text) catch |err| switch (err) {
            error.Json => null,
            error.OutOfMemory => return err,
        };
        const ok = if (row.tree) |expected| tree != null and same(tree.?, expected) else tree == null;
        if (!ok) {
            std.debug.print("json: {s}\n", .{row.text});
            return error.TestUnexpectedResult;
        }
    }
    const deep = try parse(arena.allocator(), nest[1 .. nest.len - 1]);
    try std.testing.expect(deep.list[0].list.len == 1);

    const list = try parse(arena.allocator(), "[1,null,2]");
    try std.testing.expectEqual(1, items(list).len);
    try std.testing.expectEqual(0, items(.{ .int = 1 }).len);
    const map = (try parse(arena.allocator(), "{\"a\":1,\"b\":\"0x10\",\"a\":2.5}")).map;
    try std.testing.expectEqual(2.5, number(map.get("a")));
    try std.testing.expectEqual(null, number(map.get("b")));
    try std.testing.expectEqual(16, arith(map.get("b")));
    try std.testing.expectEqual(null, arith(.{ .string = "x" }));
    try std.testing.expectEqual(null, arith(map.get("c")));
    for ([_][]const u8{ "-0", "-0.0", "5.", "-.5", ".5", "0.1", "-123.456", "999999999999999999", "9007199254740993.5", "0.0000000000000000000001", "1.7976931348623157", "123456789.123456789" }) |text| {
        const want = num.tonumber(text).?;
        const got = (plain(text, 0) orelse continue)[0];
        try std.testing.expect(same(got, switch (want) {
            .int => |i| .{ .int = i },
            .float => |f| .{ .float = f },
        }));
    }
    var prng: std.Random.DefaultPrng = .init(1);
    const r = prng.random();
    for (0..100_000) |_| {
        var buf: [32]u8 = undefined;
        const text = try std.fmt.bufPrint(&buf, "{d}.{d}", .{ r.intRangeAtMost(i32, -99999, 99999), r.int(u32) >> r.int(u5) });
        try std.testing.expectEqual(num.tonumber(text).?.float, plain(text, 0).?[0].float);
    }

    var buffer: [64]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    try string(&w, "a\"\\\n\x01\x7f\xc3\xa9\xed\xa0\xbd");
    try std.testing.expectEqualStrings("\"a\\\"\\\\\\n\\u0001\x7f\xc3\xa9\\ud83d\"", w.buffered());
}
