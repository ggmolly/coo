//! rpe.lua's text: the extras written key by key, and the chart's numbers as the official chart holds them
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const Value = base.Value;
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

    /// x as rpe.lua's %.9g gives it
    pub fn num(o: *Out, x: f64) Error!void {
        base.writeNumber(&o.a.writer, g9(x)) catch return error.OutOfMemory;
    }

    pub fn int(o: *Out, v: i64) Error!void {
        o.a.writer.print("{d}", .{v}) catch return error.OutOfMemory;
    }

    pub fn quote(o: *Out, text: []const u8) Error!void {
        std.json.Stringify.encodeJsonString(text, .{}, &o.a.writer) catch return error.OutOfMemory;
    }
};

/// numbers as a json list, each divided by d
pub fn numbers(o: *Out, v: []const f64, d: f64) Error!void {
    try o.s("[");
    for (v, 0..) |x, i| {
        if (i > 0) try o.s(",");
        try o.num(x / d);
    }
    try o.s("]");
}

/// numbers() of a list of the chart, ipairs and lua's arithmetic
pub fn numbersOf(cx: Ctx, o: *Out, v: Value, d: f64) Error!void {
    try o.s("[");
    for (try clock.ipairs(cx, v), 0..) |x, i| {
        if (i > 0) try o.s(",");
        try o.num(try cx.num(x) / d);
    }
    try o.s("]");
}

/// %d of string.format: the integer a number is, else lua's error naming its argument
pub fn integer(cx: Ctx, n: clock.Number, arg: u8) Error!i64 {
    if (n == .int) return n.int;
    const x = n.float;
    const two63: f64 = 9223372036854775808;
    if (x == @floor(x) and x >= -two63 and x < two63) return @intFromFloat(x);
    return cx.diag.refusef(cx.arena, "bad argument #{d} to 'format' (number has no integer representation)", .{arg});
}

/// x rounded to 9 digits as %.9g does. std rounds x's shortest digits, %.9g x itself: they differ when those are 10
/// digits ending in 5, x then being that midpoint (rounded to even), above or below
pub fn g9(x: f64) f64 {
    if (!std.math.isFinite(x)) return x;
    var buf: [32]u8 = undefined;
    const short = std.fmt.bufPrint(&buf, "{e}", .{x}) catch unreachable;
    const e = std.mem.findScalar(u8, short, 'e').?;
    const sign: usize = @intFromBool(x < 0);
    if (e <= 10 + sign) return x;
    var nine: [32]u8 = undefined;
    const tie = e == 11 + sign and short[e - 1] == '5';
    const text = if (tie and below(x, short, short[e - 2]))
        std.fmt.bufPrint(&nine, "{s}{s}", .{ short[0 .. e - 1], short[e..] }) catch unreachable
    else
        std.fmt.bufPrint(&nine, "{e:.8}", .{x}) catch unreachable;
    return std.fmt.parseFloat(f64, text) catch unreachable;
}

/// whether C rounds |x| down to the digits of `mid` without its last 5: x is below that midpoint, or on it with
/// `kept` (the digit before the 5) even
pub fn below(x: f64, mid: []const u8, kept: u8) bool {
    // mid is d * 10^k, x is m * 2^e: both scaled by 2 and 5 to integers then compared
    var d: u64 = 0;
    var k: i32 = 0;
    var dot = false;
    for (mid, 0..) |c, i| switch (c) {
        '0'...'9' => {
            d = d * 10 + (c - '0');
            k -= @intFromBool(dot);
        },
        '.' => dot = true,
        'e' => {
            k += std.fmt.parseInt(i32, mid[i + 1 ..], 10) catch unreachable;
            break;
        },
        else => {},
    };
    const bits: u64 = @bitCast(@abs(x));
    const biased: i32 = @intCast(bits >> 52);
    const m = bits & (1 << 52) - 1 | @as(u64, @intFromBool(biased != 0)) << 52;
    const e = @as(i32, @max(biased, 1)) - 1075;
    var a: Big = .of(m);
    var b: Big = .of(d);
    if (k < 0) a.pow5(@intCast(-k)) else b.pow5(@intCast(k));
    if (e > k) a.shl(@intCast(e - k)) else b.shl(@intCast(k - e));
    return switch (a.order(b)) {
        .lt => true,
        .eq => (kept - '0') % 2 == 0,
        .gt => false,
    };
}

// an unsigned integer of up to 1024 bits, enough for any double or midpoint scaled as above
const Big = struct {
    limbs: [16]u64,

    fn of(n: u64) Big {
        var b: Big = .{ .limbs = @splat(0) };
        b.limbs[0] = n;
        return b;
    }

    fn mul(b: *Big, f: u64) void {
        var carry: u64 = 0;
        for (&b.limbs) |*l| {
            const p = @as(u128, l.*) * f + carry;
            l.* = @truncate(p);
            carry = @intCast(p >> 64);
        }
        std.debug.assert(carry == 0);
    }

    fn pow5(b: *Big, n: u32) void {
        var left = n;
        while (left > 27) : (left -= 27) b.mul(comptime std.math.pow(u64, 5, 27));
        b.mul(std.math.pow(u64, 5, left));
    }

    fn shl(b: *Big, n: u32) void {
        const words = n / 64;
        const bits: u7 = @intCast(n % 64);
        var i: usize = b.limbs.len;
        while (i > words) {
            i -= 1;
            const low = if (i > words) b.limbs[i - words - 1] else 0;
            b.limbs[i] = @truncate((@as(u128, b.limbs[i - words]) << 64 | low) >> (64 - bits));
        }
        @memset(b.limbs[0..words], 0);
    }

    fn order(a: Big, b: Big) std.math.Order {
        var i: usize = a.limbs.len;
        while (i > 0) {
            i -= 1;
            if (a.limbs[i] != b.limbs[i]) return std.math.order(a.limbs[i], b.limbs[i]);
        }
        return .eq;
    }
};

/// the chart's numbers as the official chart holds them: floats, and whole numbers a double holds exactly.
/// `bad` once one doesn't fit
pub const Fit = struct {
    cx: Ctx,
    bad: bool = false,

    /// x as rpe.lua writes it (%.9g) then tophc reads it
    pub fn float(t: *Fit, x: f64) f32 {
        if (!std.math.isFinite(x)) {
            t.bad = true;
            return 0;
        }
        const near: f32 = @floatCast(x);
        // %.9g moves x by 5e-9 of it at most: with no f32 midpoint that close, it rounds as x does
        if (std.math.isNormal(near) and @abs(near) < std.math.floatMax(f32)) {
            const a: f64 = @abs(near);
            const up = @as(f64, std.math.nextAfter(f32, @abs(near), std.math.inf(f32))) - a;
            const down = a - @as(f64, std.math.nextAfter(f32, @abs(near), 0));
            const ax = @abs(x);
            if (@min(a + up / 2 - ax, ax - (a - down / 2)) > 6e-9 * ax) return near;
        }
        const f: f32 = @floatCast(g9(x));
        if (!std.math.isFinite(f)) t.bad = true;
        return f;
    }

    pub fn int(t: *Fit, v: i64) i64 {
        if (@abs(v) > 1 << 53) t.bad = true;
        return v;
    }

    pub fn whole(_: *Fit, v: i64) f32 {
        return @floatCast(@as(f64, @floatFromInt(v)));
    }

    pub fn refuse(t: *const Fit) Error {
        return t.cx.diag.refuse("its numbers don't fit an official chart");
    }
};
