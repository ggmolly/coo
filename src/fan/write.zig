//! rpe.lua's text: the extras written key by key with C's numbers, and the chart's numbers as tophc reads back
//! the text the lua writes
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const fmt = base.fmt;
const json = base.json;
const Value = json.Value;
const clock = @import("clock.zig");

const Ctx = clock.Ctx;
const Error = clock.Error;

/// json text in the arena, as rpe.lua builds its strings
pub const Out = struct {
    a: std.Io.Writer.Allocating,

    pub fn init(arena: Allocator) Out {
        return .{ .a = .init(arena) };
    }

    pub fn len(o: *Out) usize {
        return o.a.written().len;
    }

    pub fn since(o: *Out, from: usize) []const u8 {
        return o.a.written()[from..];
    }

    /// drops what was written past `n`
    pub fn cut(o: *Out, n: usize) void {
        o.a.shrinkRetainingCapacity(n);
    }

    pub fn s(o: *Out, text: []const u8) Error!void {
        o.a.writer.writeAll(text) catch return error.OutOfMemory;
    }

    /// a "," unless at `from`, where a list starts
    pub fn comma(o: *Out, from: usize) Error!void {
        if (o.len() != from) try o.s(",");
    }

    /// %.9g
    pub fn g9(o: *Out, x: f64) Error!void {
        if (Nine.of(x)) |g| {
            var buf: [24]u8 = undefined;
            return o.s(g.text(&buf));
        }
        fmt.g(&o.a.writer, x, 9) catch return error.OutOfMemory;
    }

    /// %d of a number lua already took as an integer
    pub fn int(o: *Out, v: i64) Error!void {
        fmt.int(&o.a.writer, v) catch return error.OutOfMemory;
    }

    /// %.{digits}f
    pub fn fixed(o: *Out, x: f64, digits: u8) Error!void {
        fmt.fixed(&o.a.writer, x, digits) catch return error.OutOfMemory;
    }

    pub fn quote(o: *Out, text: []const u8) Error!void {
        return quoted(o, text);
    }
};

/// numbers as a json list, each divided by d
pub fn numbers(o: *Out, v: []const f64, d: f64) Error!void {
    try o.s("[");
    for (v, 0..) |x, i| {
        if (i > 0) try o.s(",");
        try o.g9(x / d);
    }
    try o.s("]");
}

/// numbers() of a list of the chart, ipairs and lua's arithmetic
pub fn numbersOf(cx: Ctx, o: *Out, v: Value, d: f64) Error!void {
    try o.s("[");
    for (try clock.ipairs(cx, v), 0..) |x, i| {
        if (i > 0) try o.s(",");
        try o.g9(try cx.num(x) / d);
    }
    try o.s("]");
}

/// a json string, every control byte, quote and backslash as \u00XX
fn quoted(o: *Out, text: []const u8) Error!void {
    try o.s("\"");
    var from: usize = 0;
    for (text, 0..) |c, i| {
        if (c >= 0x20 and c != 0x7f and c != '"' and c != '\\') continue;
        try o.s(text[from..i]);
        o.a.writer.print("\\u{x:0>4}", .{c}) catch return error.OutOfMemory;
        from = i + 1;
    }
    try o.s(text[from..]);
    try o.s("\"");
}

/// %d of string.format: the integer a number is, else lua's error naming its argument
pub fn integer(cx: Ctx, n: clock.Number, arg: u8) Error!i64 {
    if (n == .int) return n.int;
    const x = n.float;
    const two63: f64 = 9223372036854775808;
    if (x == @floor(x) and x >= -two63 and x < two63) return @intFromFloat(x);
    return cx.diag.refusef(cx.arena, "bad argument #{d} to 'format' (number has no integer representation)", .{arg});
}

/// the chart's text as rpe.lua writes it, counted but not kept: each number is read back as tophc reads it, and
/// `bad` is where tophc stops at the first one it refuses
pub const Text = struct {
    cx: Ctx,
    pos: u64 = 0,
    bad: ?u64 = null,

    pub fn lit(t: *Text, comptime text: []const u8) void {
        t.pos += text.len;
    }

    fn mark(t: *Text, at: u64) void {
        if (t.bad == null) t.bad = at;
    }

    /// tophc's refusal at a place of the text
    pub fn refuse(cx: Ctx, at: u64) Error {
        return cx.diag.refusef(cx.arena, "bad chart json at byte {d}", .{at});
    }

    /// %.9g, read back as a float
    pub fn float(t: *Text, x: f64) f32 {
        const back = if (Nine.of(x)) |g| fast: {
            t.pos += g.len();
            break :fast g.value();
        } else slow: {
            var buf: [32]u8 = undefined;
            var w: std.Io.Writer = .fixed(&buf);
            fmt.g(&w, x, 9) catch unreachable;
            const text = w.buffered();
            // "inf" and "nan" stop the reader where they start, "-inf" and "-nan" where they end
            if (!std.math.isFinite(x)) {
                t.mark(if (text[0] == '-') t.pos + text.len else t.pos);
                t.pos += text.len;
                return 0;
            }
            t.pos += text.len;
            break :slow std.fmt.parseFloat(f64, text) catch unreachable;
        };
        const f: f32 = @floatCast(back);
        if (!std.math.isFinite(f)) t.mark(t.pos);
        return f;
    }

    fn digits(v: i64) u64 {
        var n: u64 = @intFromBool(v < 0) + 1;
        var u = @abs(v);
        while (u >= 10) : (u /= 10) n += 1;
        return n;
    }

    /// %d, read back as an integer: at most 2^53 once a double
    pub fn int(t: *Text, v: i64) i64 {
        t.pos += digits(v);
        const x: f64 = @floatFromInt(v);
        if (@abs(x) > 9007199254740992.0) t.mark(t.pos);
        return @intFromFloat(x);
    }

    /// %d, read back as a float
    pub fn whole(t: *Text, v: i64) f32 {
        t.pos += digits(v);
        return @floatCast(@as(f64, @floatFromInt(v)));
    }
};

// 10^k times a, one rounding: 10^k is exact up to 22
fn scale(a: f64, k: i32) f64 {
    return if (k >= 0) a * json.POW10[@intCast(k)] else a / json.POW10[@intCast(-k)];
}

/// x as %.9g writes it, when rounding it to 9 digits is sure without musl's exact ones: the digits s (d of them,
/// trailing zeros dropped) start at 10^e
const Nine = struct {
    neg: bool,
    s: u32,
    d: u8,
    e: i32,

    fn of(x: f64) ?Nine {
        const neg = std.math.signbit(x);
        if (x == 0) return .{ .neg = neg, .s = 0, .d = 1, .e = 0 };
        const a = @abs(x);
        if (!(a >= 1e-13 and a < 1e30)) return null;
        // the decimal exponent is this floor of a's binary one's, or one more
        const exp2: i32 = @as(i32, @intCast(@as(u64, @bitCast(a)) >> 52)) - 1023;
        var e: i32 = @intFromFloat(@floor(@as(f64, @floatFromInt(exp2)) * 0.30102999566398120));
        var y = scale(a, 8 - e);
        if (y >= 1e9) {
            e += 1;
            y = scale(a, 8 - e);
        }
        const whole = @floor(y);
        // y is off by an ulp of 1e9 at most: a near tie is left to the exact digits
        if (@abs(y - whole - 0.5) < 1e-6) return null;
        var s: u32 = @intFromFloat(whole);
        if (y - whole > 0.5) s += 1;
        if (s == 1_000_000_000) {
            s = 100_000_000;
            e += 1;
        }
        var d: u8 = 9;
        while (s % 10 == 0) : (d -= 1) s /= 10;
        return .{ .neg = neg, .s = s, .d = d, .e = e };
    }

    fn scientific(g: Nine) bool {
        return g.e < -4 or g.e >= 9;
    }

    /// what the text reads back as: its 9 digits (exact) scaled once, as a reader rounds them
    fn value(g: Nine) f64 {
        const v = scale(@as(f64, @floatFromInt(g.s)) * json.POW10[9 - g.d], g.e - 8);
        return if (g.neg) -v else v;
    }

    fn len(g: Nine) usize {
        const d: i32 = g.d;
        const n = if (g.scientific())
            d + @intFromBool(d > 1) + 4
        else if (g.e < 0) 1 - g.e + d else @max(d, g.e + 1) + @intFromBool(d > g.e + 1);
        return @as(usize, @intCast(n)) + @intFromBool(g.neg);
    }

    fn text(g: Nine, buf: *[24]u8) []const u8 {
        var digits: [9]u8 = undefined;
        var s = g.s;
        var i: usize = g.d;
        while (i > 0) : (s /= 10) {
            i -= 1;
            digits[i] = '0' + @as(u8, @intCast(s % 10));
        }
        const d = digits[0..g.d];
        var n: usize = 0;
        const put = struct {
            fn put(b: *[24]u8, at: *usize, bytes: []const u8) void {
                @memcpy(b[at.*..][0..bytes.len], bytes);
                at.* += bytes.len;
            }
        }.put;
        if (g.neg) put(buf, &n, "-");
        if (g.scientific()) {
            put(buf, &n, d[0..1]);
            if (d.len > 1) {
                put(buf, &n, ".");
                put(buf, &n, d[1..]);
            }
            // of 2 digits: of() takes no exponent past them
            const e: u8 = @intCast(@abs(g.e));
            put(buf, &n, if (g.e < 0) "e-" else "e+");
            put(buf, &n, &.{ '0' + e / 10, '0' + e % 10 });
        } else if (g.e < 0) {
            put(buf, &n, "0.0000"[0..@intCast(1 - g.e)]);
            put(buf, &n, d);
        } else {
            const int: usize = @intCast(g.e + 1);
            put(buf, &n, d[0..@min(d.len, int)]);
            if (d.len > int) {
                put(buf, &n, ".");
                put(buf, &n, d[int..]);
            } else put(buf, &n, "00000000"[0 .. int - d.len]);
        }
        return buf[0..n];
    }
};

test "Nine writes and reads as fmt.g and parseFloat" {
    var prng: std.Random.DefaultPrng = .init(9);
    const r = prng.random();
    const edges = [_]f64{ 0, -0.0, 0.5, 1, 1e8, 1e9, 999999999.5, 999999999.4, 99999999.95, 123456789.5, 1e-5, 1e-4, 0.0001234, 1e-13, 9.99999999e29, 9.999999999e29, -999999, 1000000000, 1.5e-7, 0.1, 0.3, 2.5e-5 };
    for (0..200_000) |k| {
        const x = if (k < edges.len) edges[k] else switch (k % 3) {
            0 => (r.float(f64) - 0.5) * std.math.pow(f64, 10, @floatFromInt(r.intRangeAtMost(i32, -14, 30))),
            1 => @as(f64, @floatFromInt(r.intRangeAtMost(i64, -1_000_000, 1_000_000))) / 1000,
            else => @as(f64, @floatFromInt(r.int(u32))) / 255,
        };
        const g = Nine.of(x) orelse continue;
        var fast: [24]u8 = undefined;
        var slow: [32]u8 = undefined;
        var w: std.Io.Writer = .fixed(&slow);
        try fmt.g(&w, x, 9);
        try std.testing.expectEqualStrings(w.buffered(), g.text(&fast));
        try std.testing.expectEqual(w.buffered().len, g.len());
        const back = try std.fmt.parseFloat(f64, w.buffered());
        try std.testing.expectEqual(@as(u64, @bitCast(back)), @as(u64, @bitCast(g.value())));
    }
}
