//! the json reader every package shares: tokens read straight off the text, a string without escapes is a slice of it
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("root.zig");
const Value = base.Value;
const Map = base.Map;

pub const Error = error{ Json, OutOfMemory };

/// `at` is where the text was refused
pub const Reader = struct {
    text: []const u8,
    at: usize = 0,
    arena: Allocator,
    // lists and objects being read keep their items here, copied out once complete
    items: std.ArrayList(Value) = .empty,
    entries: std.ArrayList(Map.Entry) = .empty,

    /// the next byte past whitespace, 0 at the end
    pub fn peek(r: *Reader) u8 {
        while (r.at < r.text.len) : (r.at += 1) switch (r.text[r.at]) {
            ' ', '\t', '\n', '\r' => {},
            else => |c| return c,
        };
        return 0;
    }

    /// the end of the text, past whitespace
    pub fn end(r: *Reader) error{Json}!void {
        if (r.peek() != 0 or r.at < r.text.len) return error.Json;
    }

    pub fn word(r: *Reader, comptime w: []const u8) error{Json}!void {
        _ = r.peek();
        if (!std.mem.startsWith(u8, r.text[r.at..], w)) return error.Json;
        r.at += w.len;
    }

    /// `[` or `{`, false when its list is empty
    pub fn open(r: *Reader, comptime bracket: u8) error{Json}!bool {
        try r.word(&.{bracket});
        if (r.peek() != bracket + 2) return true;
        r.at += 1;
        return false;
    }

    /// past an item of the list `bracket` opened, true when another follows
    pub fn more(r: *Reader, comptime bracket: u8) error{Json}!bool {
        const c = r.peek();
        if (c != ',' and c != bracket + 2) return error.Json;
        r.at += 1;
        return c == ',';
    }

    /// an object's key and its colon
    pub fn key(r: *Reader) Error![]const u8 {
        const k = try r.string();
        try r.word(":");
        return k;
    }

    pub fn string(r: *Reader) Error![]const u8 {
        if (r.peek() != '"') return error.Json;
        const from = r.at + 1;
        var escaped = false;
        var high: Chunk = @splat(0);
        var i = from;
        while (true) {
            // 16 bytes at a time up to a quote, a backslash or a control byte, noting any byte past ascii
            while (i + 16 <= r.text.len) : (i += 16) {
                const c: Chunk = r.text[i..][0..16].*;
                high |= c;
                const stop: u16 = @as(u16, @bitCast(c == @as(Chunk, @splat('"')))) |
                    @as(u16, @bitCast(c == @as(Chunk, @splat('\\')))) | @as(u16, @bitCast(c < @as(Chunk, @splat(0x20))));
                if (stop != 0) {
                    i += @ctz(stop);
                    break;
                }
            }
            if (i >= r.text.len) return error.Json;
            switch (r.text[i]) {
                '"' => break,
                '\\' => {
                    escaped = true;
                    i += 2;
                },
                0...0x1f => {
                    r.at = i;
                    return error.Json;
                },
                else => |c| {
                    high[0] |= c;
                    i += 1;
                },
            }
        }
        const raw = r.text[from..i];
        if (@reduce(.Or, high) >= 0x80 and !std.unicode.utf8ValidateSlice(raw)) return error.Json;
        r.at = i + 1;
        if (escaped) return unescape(r.arena, raw);
        return raw;
    }

    pub fn number(r: *Reader) error{Json}!Number {
        _ = r.peek();
        const from = r.at;
        const neg = r.byte() == '-';
        r.at += @intFromBool(neg);
        var d: Digits = .{};
        if (r.byte() == '0') r.at += 1 else try r.digits(&d);
        const whole = d.n;
        if (r.byte() == '.') {
            r.at += 1;
            try r.digits(&d);
        }
        var scale = @as(i64, @intCast(whole)) - @as(i64, @intCast(d.n));
        const integral = scale == 0 and r.byte() | 0x20 != 'e';
        if (r.byte() | 0x20 == 'e') {
            r.at += 1;
            const minus = r.byte() == '-';
            if (minus or r.byte() == '+') r.at += 1;
            var power: Digits = .{};
            try r.digits(&power);
            const e: i64 = if (power.n > 4) 9999 else @intCast(power.m);
            scale += if (minus) -e else e;
        }
        const text = r.text[from..r.at];
        // m * 10^scale rounds once, as parseFloat does, when m and 10^scale are exact doubles
        if (d.n > 19 or d.m > 1 << 53 or @abs(scale) >= POW10.len) return .{ .text = text, .integral = integral, .value = std.fmt.parseFloat(f64, text) catch unreachable };
        const m: f64 = @floatFromInt(d.m);
        const x = if (scale < 0) m / POW10[@intCast(-scale)] else m * POW10[@intCast(scale)];
        return .{ .text = text, .integral = integral, .value = if (neg) -x else x };
    }

    fn byte(r: *Reader) u8 {
        return if (r.at < r.text.len) r.text[r.at] else 0;
    }

    const Digits = struct { m: u64 = 0, n: usize = 0 };

    // past 19 digits `m` is wrong, and unused
    fn digits(r: *Reader, got: *Digits) error{Json}!void {
        const from = r.at;
        while (true) : (r.at += 1) {
            const c = r.byte() -% '0';
            if (c > 9) break;
            got.m = got.m *% 10 +% c;
        }
        if (r.at == from) return error.Json;
        got.n += r.at - from;
    }

    /// past any value as `value` reads it, keeping no list nor object
    pub fn skip(r: *Reader, depth: u16) Error!void {
        switch (r.peek()) {
            inline '[', '{' => |bracket| {
                if (depth == 256) return error.Json;
                var next = try r.open(bracket);
                while (next) : (next = try r.more(bracket)) {
                    if (bracket == '{') _ = try r.key();
                    try r.skip(depth + 1);
                }
            },
            else => _ = try r.value(depth),
        }
    }

    /// any value as a tree, which points into the text
    pub fn value(r: *Reader, depth: u16) Error!Value {
        switch (r.peek()) {
            '[' => return .{ .array = .{ .items = try r.list(depth) } },
            '{' => return .{ .object = .{ .entries = try r.object(depth) } },
            '"' => return .{ .string = try r.string() },
            't', 'f' => |c| {
                if (c == 't') try r.word("true") else try r.word("false");
                return .{ .bool = c == 't' };
            },
            'n' => {
                try r.word("null");
                return .null;
            },
            else => {
                const n = try r.number();
                // -0 is a float, an integer too long for i64 is kept as its text as one too long for f64.
                // below 2^53 a double holds every integer, past it parseFloat may round
                if (n.integral and !std.mem.eql(u8, n.text, "-0")) {
                    if (@abs(n.value) < 0x1p53) return .{ .integer = @intFromFloat(n.value) };
                    return if (std.fmt.parseInt(i64, n.text, 10)) |i| .{ .integer = i } else |_| .{ .number_string = n.text };
                }
                return if (std.math.isFinite(n.value)) .{ .float = n.value } else .{ .number_string = n.text };
            },
        }
    }

    fn list(r: *Reader, depth: u16) Error![]const Value {
        if (depth == 256) return error.Json;
        const from = r.items.items.len;
        defer r.items.shrinkRetainingCapacity(from);
        var next = try r.open('[');
        while (next) : (next = try r.more('[')) try r.items.append(r.arena, try r.value(depth + 1));
        return r.arena.dupe(Value, r.items.items[from..]);
    }

    fn object(r: *Reader, depth: u16) Error![]const Map.Entry {
        if (depth == 256) return error.Json;
        const from = r.entries.items.len;
        defer r.entries.shrinkRetainingCapacity(from);
        var next = try r.open('{');
        while (next) : (next = try r.more('{')) {
            const k = try r.key();
            try r.entries.append(r.arena, .{ .key = k, .value = try r.value(depth + 1) });
        }
        return r.arena.dupe(Map.Entry, r.entries.items[from..]);
    }
};

/// a json number, its value as parseFloat reads it
pub const Number = struct {
    text: []const u8,
    /// without a fraction or an exponent
    integral: bool,
    value: f64,
};

const Chunk = @Vector(16, u8);

// the powers of ten a double holds exactly
const POW10 = pow: {
    var p: [23]f64 = undefined;
    for (&p, 0..) |*v, k| v.* = if (k == 0) 1 else p[k - 1] * 10;
    break :pow p;
};

noinline fn unescape(arena: Allocator, raw: []const u8) Error![]const u8 {
    const out = try arena.alloc(u8, raw.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] != '\\') {
            out[n] = raw[i];
            n += 1;
            i += 1;
            continue;
        }
        const e = raw[i + 1];
        i += 2;
        out[n] = switch (e) {
            '"', '\\', '/' => e,
            'b' => 8,
            'f' => 12,
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            'u' => {
                var code = try hex(raw, &i);
                if (code >= 0xdc00 and code <= 0xdfff) return error.Json;
                if (code >= 0xd800 and code <= 0xdbff) {
                    if (!std.mem.startsWith(u8, raw[i..], "\\u")) return error.Json;
                    i += 2;
                    const low = try hex(raw, &i);
                    if (low < 0xdc00 or low > 0xdfff) return error.Json;
                    code = 0x10000 + ((code - 0xd800) << 10 | (low - 0xdc00));
                }
                n += std.unicode.utf8Encode(code, out[n..]) catch unreachable;
                continue;
            },
            else => return error.Json,
        };
        n += 1;
    }
    return out[0..n];
}

fn hex(raw: []const u8, i: *usize) error{Json}!u21 {
    if (raw.len - i.* < 4) return error.Json;
    var code: u21 = 0;
    for (raw[i.*..][0..4]) |c| code = code << 4 | (std.fmt.charToDigit(c, 16) catch return error.Json);
    i.* += 4;
    return code;
}
