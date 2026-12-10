//! numbers as C's printf writes them, exact, ties to even
const std = @import("std");
const Writer = std.Io.Writer;

/// C printf("%.{precision}g")
pub fn g(w: *Writer, x: f64, precision: u8) Writer.Error!void {
    return fp(w, x, precision, .g);
}

/// C printf("%.{digits}f")
pub fn fixed(w: *Writer, x: f64, digits: u8) Writer.Error!void {
    return fp(w, x, digits, .f);
}

/// C printf("%d")
pub fn int(w: *Writer, v: i64) Writer.Error!void {
    return w.print("{d}", .{v});
}

/// the f64 that "%.9g" of x reads back as
pub fn g9(x: f64) f64 {
    var buf: [32]u8 = undefined;
    var w: Writer = .fixed(&buf);
    g(&w, x, 9) catch unreachable;
    return std.fmt.parseFloat(f64, w.buffered()) catch unreachable;
}

/// the shortest text that reads back as x, valid JSON
pub fn shortest(w: *Writer, x: f64) Writer.Error!void {
    if (!std.math.isFinite(x)) return w.writeAll("null");
    if (x == 0) return w.writeByte('0');
    if (x < 0) try w.writeByte('-');
    // d.ddde-n or den: the shortest digits and their exponent
    var buf: [std.fmt.float.min_buffer_size]u8 = undefined;
    const text = std.fmt.float.render(&buf, @abs(x), .{}) catch unreachable;
    const mark = std.mem.findScalar(u8, text, 'e').?;
    const exponent = std.fmt.parseInt(i32, text[mark + 1 ..], 10) catch unreachable;
    // drop the point after the first digit
    if (mark > 1) buf[1] = buf[0];
    var s: []const u8 = buf[@intFromBool(mark > 1)..mark];
    while (s.len > 1 and s[s.len - 1] == '0') s.len -= 1;
    // Number::toString of ECMAScript, x being 0.s * 10^n
    const k: i32 = @intCast(s.len);
    const n = exponent + 1;
    if (n >= k and n <= 21) {
        try w.writeAll(s);
        return w.splatByteAll('0', @intCast(n - k));
    }
    if (n > 0 and n <= 21) {
        try w.writeAll(s[0..@intCast(n)]);
        try w.writeByte('.');
        return w.writeAll(s[@intCast(n)..]);
    }
    if (n > -6 and n <= 0) {
        try w.writeAll("0.");
        try w.splatByteAll('0', @intCast(-n));
        return w.writeAll(s);
    }
    try w.writeByte(s[0]);
    if (k > 1) {
        try w.writeByte('.');
        try w.writeAll(s[1..]);
    }
    try w.print("e{c}{d}", .{ @as(u8, if (n > 0) '+' else '-'), @abs(n - 1) });
}

const MANT_DIG = 53;
const MAX_EXP = 1024;
const BILLION: u32 = 1000000000;

// v as 9 digits padded with zeros, gives where its own digits start
fn digits9(buf: *[9]u8, v: u32) usize {
    var s: usize = 9;
    var y = v;
    while (y != 0) : (y /= 10) {
        s -= 1;
        buf[s] = '0' + @as(u8, @intCast(y % 10));
    }
    @memset(buf[0..s], '0');
    return s;
}

// musl's fmt_fp for a double: without flags and width, 'f' and 'g' only
fn fp(w: *Writer, x: f64, precision: u8, style: enum { f, g }) Writer.Error!void {
    var big: [(MANT_DIG + 28) / 29 + 1 + (MAX_EXP + MANT_DIG + 28 + 8) / 9]u32 = undefined;
    var buf: [9]u8 = undefined;
    var p: i32 = precision;

    var y = x;
    const negative = std.math.signbit(y);
    if (negative) {
        y = -y;
        try w.writeByte('-');
    }
    if (!std.math.isFinite(y)) return w.writeAll(if (y != y) "nan" else "inf");

    const parts = std.math.frexp(y);
    y = parts.significand * 2;
    var e2: i32 = parts.exponent;
    if (y != 0) e2 -= 1;

    if (y != 0) {
        y *= 0x1p28;
        e2 -= 28;
    }

    // a, r and z index big: its first word, the one before the radix, its end
    var a: usize = if (e2 < 0) 0 else big.len - MANT_DIG - 1;
    const r = a;
    var z = a;

    while (true) {
        big[z] = @trunc(y);
        y = BILLION * (y - @as(f64, @floatFromInt(big[z])));
        z += 1;
        if (y == 0) break;
    }

    while (e2 > 0) {
        var carry: u32 = 0;
        const sh: u5 = @intCast(@min(29, e2));
        var d = z;
        while (d > a) {
            d -= 1;
            const v = (@as(u64, big[d]) << sh) + carry;
            big[d] = @intCast(v % BILLION);
            carry = @intCast(v / BILLION);
        }
        if (carry != 0) {
            a -= 1;
            big[a] = carry;
        }
        while (z > a and big[z - 1] == 0) z -= 1;
        e2 -= sh;
    }
    while (e2 < 0) {
        var carry: u32 = 0;
        const sh: u5 = @intCast(@min(9, -e2));
        const need = 1 + (@as(usize, @intCast(p)) + MANT_DIG / 3 + 8) / 9;
        var d = a;
        while (d < z) : (d += 1) {
            const rm = big[d] & (@as(u32, 1) << sh) - 1;
            big[d] = (big[d] >> sh) + carry;
            carry = (BILLION >> sh) * rm;
        }
        if (big[a] == 0) a += 1;
        if (carry != 0) {
            big[z] = carry;
            z += 1;
        }
        // avoid (slow!) computation past requested precision
        const b = if (style == .f) r else a;
        if (z > b + need) z = b + need;
        e2 += sh;
    }

    var e: i32 = 0;
    if (a < z) e = exponent10(&big, a, r);

    // perform rounding: j is precision after the radix (possibly neg)
    var j = p - (if (style != .f) e else 0) - @intFromBool(style == .g and p != 0);
    if (j < 9 * (signed(z) - signed(r) - 1)) {
        var d: usize = @intCast(signed(r) + 1 + (@divTrunc(j + 9 * MAX_EXP, 9) - MAX_EXP));
        j += 9 * MAX_EXP;
        j = @rem(j, 9);
        var i: u32 = 10;
        j += 1;
        while (j < 9) : (j += 1) i *= 10;
        const rest = big[d] % i;
        // are there any significant digits past j?
        if (rest != 0 or d + 1 != z) {
            var round: f64 = 2 / std.math.floatEps(f64);
            if (big[d] / i & 1 != 0 or (i == BILLION and d > a and big[d - 1] & 1 != 0)) round += 2;
            var small: f64 = if (rest < i / 2) 0x0.8p0 else if (rest == i / 2 and d + 1 == z) 0x1.0p0 else 0x1.8p0;
            if (negative) {
                round *= -1;
                small *= -1;
            }
            big[d] -= rest;
            // decide whether to round by probing round+small
            if (round + small != round) {
                big[d] += i;
                while (big[d] > BILLION - 1) {
                    big[d] = 0;
                    if (d == a) {
                        a -= 1;
                        big[a] = 0;
                    }
                    d -= 1;
                    big[d] += 1;
                }
                e = exponent10(&big, a, r);
            }
        }
        if (z > d + 1) z = d + 1;
    }
    while (z > a and big[z - 1] == 0) z -= 1;

    var scientific = false;
    if (style == .g) {
        if (p == 0) p += 1;
        if (p > e and e >= -4) {
            p -= e + 1;
        } else {
            scientific = true;
            p -= 1;
        }
        // count trailing zeros in last place
        j = 9;
        if (z > a and big[z - 1] != 0) {
            j = 0;
            var i: u32 = 10;
            while (big[z - 1] % i == 0) : (i *= 10) j += 1;
        }
        const after = 9 * (signed(z) - signed(r) - 1) + (if (scientific) e else 0) - j;
        p = @min(p, @max(0, after));
    }

    if (!scientific) {
        if (a > r) a = r;
        var d = a;
        while (d <= r) : (d += 1) {
            const s = digits9(&buf, big[d]);
            try w.writeAll(buf[if (d != a) 0 else @min(s, 8)..]);
        }
        if (p != 0) try w.writeByte('.');
        while (d < z and p > 0) : ({
            d += 1;
            p -= 9;
        }) {
            _ = digits9(&buf, big[d]);
            try w.writeAll(buf[0..@intCast(@min(9, p))]);
        }
        return w.splatByteAll('0', @intCast(@max(0, p)));
    }
    if (z <= a) z = a + 1;
    var d = a;
    while (d < z and p >= 0) : (d += 1) {
        var s: usize = 0;
        if (d == a) {
            s = @min(digits9(&buf, big[d]), 8);
            try w.writeByte(buf[s]);
            s += 1;
            if (p > 0) try w.writeByte('.');
        } else _ = digits9(&buf, big[d]);
        try w.writeAll(buf[s..][0..@intCast(@min(signed(9 - s), p))]);
        p -= signed(9 - s);
    }
    try w.splatByteAll('0', @intCast(@max(0, p)));
    try w.print("e{c}{d:0>2}", .{ @as(u8, if (e < 0) '-' else '+'), @abs(e) });
}

fn signed(index: usize) i32 {
    return @intCast(index);
}

// the decimal exponent of the number whose first word is big[a]
fn exponent10(big: []const u32, a: usize, r: usize) i32 {
    var e = 9 * (signed(r) - signed(a));
    var i: u32 = 10;
    while (big[a] >= i) : (i *= 10) e += 1;
    return e;
}

extern "c" fn snprintf(buf: [*]u8, len: usize, format: [*:0]const u8, ...) c_int;

fn expectPrintf(x: f64) !void {
    const Case = struct { run: *const fn (*Writer, f64, u8) Writer.Error!void, format: [*:0]const u8, precision: u8 };
    for ([_]Case{
        .{ .run = g, .format = "%.*g", .precision = 9 },
        .{ .run = g, .format = "%.*g", .precision = 14 },
        .{ .run = fixed, .format = "%.*f", .precision = 3 },
        .{ .run = fixed, .format = "%.*f", .precision = 6 },
    }) |case| {
        var want: [400]u8 = undefined;
        var got: [400]u8 = undefined;
        var w: Writer = .fixed(&got);
        try case.run(&w, x, case.precision);
        const len: usize = @intCast(snprintf(&want, want.len, case.format, @as(c_int, case.precision), x));
        try std.testing.expectEqualStrings(want[0..len], w.buffered());
    }
}

fn fuzzPrintf(_: void, smith: *std.testing.Smith) !void {
    const x: f64 = @bitCast(smith.value(u64));
    if (std.math.isFinite(x)) try expectPrintf(x);
}

test "g and fixed write what musl's printf writes" {
    const f32s = [_]f32{ 0.1, 0.7, 1.0e-45, 3.4028235e38, 16777216, 0.15625, 299792.47, 1.1754944e-38 };
    for ([_]f64{
        0,                      -0.0,             0.5,                     1.5,
        2.5,                    -2.5,             0.0005,                  0.0015,
        0.0000005,              1e21,             1e-5,                    123456789.5,
        1234567890.5,           0.1,              1.0 / 3.0,               -1e-4,
        9.9999e-5,              999999999.5,      99999999999999.5,        0.9995,
        0.9999995,              1e9,              1e14,                    1e15,
        123456.7890125,         4.9e-324,         2.2250738585072014e-308, 2.2250738585072009e-308,
        1.7976931348623157e308, 9007199254740992, 0x1p-1022,               5e-324 * 12345,
    } ++ f32s) |x| try expectPrintf(x);
    try std.testing.fuzz({}, fuzzPrintf, .{});
}
