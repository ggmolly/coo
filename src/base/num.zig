//! the exact arithmetic of the references: f32 rounding, phc's bit tricks and lua's operators
const std = @import("std");

/// nearest f32, widened: Math.fround, string.pack("f"), (float)x
pub fn f32r(x: f64) f64 {
    return @as(f32, @floatCast(x));
}

pub fn bits(x: f32) u32 {
    return @bitCast(x);
}

pub fn float(b: u32) f32 {
    return @bitCast(b);
}

/// phc.c f64_bits: 0 for non-finite x or an f32 that overflows
pub fn toBits(x: f64) u32 {
    if (!std.math.isFinite(x)) return 0;
    const b = bits(@floatCast(x));
    return if (b & 0x7f800000 == 0x7f800000) 0 else b;
}

/// b < 0x80000000 ? b : -1 - (b - 0x80000000)
pub fn ordf(b: u32) i64 {
    return if (b < 0x80000000) b else -1 - (@as(i64, b) - 0x80000000);
}

/// the inverse of ordf
pub fn unordf(o: i64) u32 {
    return @truncate(@as(u64, @bitCast(if (o >= 0) o else -1 -% o +% 0x80000000)));
}

/// bits of |v|, |INT64_MIN| handled, 63 at most
pub fn bitlen(v: i64) u6 {
    return @intCast(@min(63, 64 - @as(u7, @clz(@abs(v)))));
}

/// lua math.max: if (a < b) b else a
pub fn max(a: f64, b: f64) f64 {
    return if (a < b) b else a;
}

/// lua math.min: if (b < a) b else a
pub fn min(a: f64, b: f64) f64 {
    return if (b < a) b else a;
}

/// js Math.max: NaN wins, 0 is above -0
pub fn jsMax(a: f64, b: f64) f64 {
    if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64);
    if (a == b) return if (std.math.signbit(a)) b else a;
    return @max(a, b);
}

/// js Math.min: NaN wins, -0 is below 0
pub fn jsMin(a: f64, b: f64) f64 {
    if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64);
    if (a == b) return if (std.math.signbit(a)) a else b;
    return @min(a, b);
}

/// @floor(x + 0.5): js Math.round and lua floor(x + 0.5)
pub fn round(x: f64) f64 {
    return @floor(x + 0.5);
}

/// lua // on integers, null when b is 0 (lua raises)
pub fn idiv(a: i64, b: i64) ?i64 {
    if (b == 0) return null;
    if (b == -1) return 0 -% a;
    return @divFloor(a, b);
}

/// lua % on integers, null when b is 0 (lua raises)
pub fn imod(a: i64, b: i64) ?i64 {
    if (b == 0) return null;
    if (b == -1) return 0;
    return @mod(a, b);
}

/// lua % on floats: C fmod, then + b when the signs differ
pub fn fmod(a: f64, b: f64) f64 {
    var m = rem(a, b);
    if (if (m > 0) b < 0 else m < 0 and b > 0) m += b;
    return m;
}

/// C fmod, which is js %. @rem is as exact but leaves these cases undefined
pub fn rem(a: f64, b: f64) f64 {
    if (std.math.isNan(a) or std.math.isNan(b) or std.math.isInf(a) or b == 0) return std.math.nan(f64);
    if (std.math.isInf(b)) return a;
    return @rem(a, b);
}

pub const Number = union(enum) { int: i64, float: f64 };

/// lua_stringtonumber: l_str2int and l_str2d of lobject.c
pub fn tonumber(text: []const u8) ?Number {
    if (str2int(text)) |i| return .{ .int = i };
    if (str2d(text)) |n| return .{ .float = n };
    return null;
}

// a C string's byte: 0 past the end
fn at(s: []const u8, i: usize) u8 {
    return if (i < s.len) s[i] else 0;
}

fn isSpace(c: u8) bool {
    return c == ' ' or (c >= '\t' and c <= '\r');
}

fn skipSpaces(s: []const u8, from: usize) usize {
    var i = from;
    while (isSpace(at(s, i))) i += 1;
    return i;
}

fn skipDigits(s: []const u8, from: usize) usize {
    var i = from;
    while (std.ascii.isDigit(at(s, i))) i += 1;
    return i;
}

fn isNeg(s: []const u8, i: *usize) bool {
    if (at(s, i.*) == '-') {
        i.* += 1;
        return true;
    } else if (at(s, i.*) == '+') i.* += 1;
    return false;
}

fn isHexPrefix(s: []const u8, i: usize) bool {
    return at(s, i) == '0' and (at(s, i + 1) == 'x' or at(s, i + 1) == 'X');
}

fn hexValue(c: u8) u8 {
    return if (std.ascii.isDigit(c)) c - '0' else (c | 0x20) - 'a' + 10;
}

const MAXBY10: u64 = std.math.maxInt(i64) / 10;
const MAXLASTD: u8 = std.math.maxInt(i64) % 10;

fn str2int(s: []const u8) ?i64 {
    var a: u64 = 0;
    var empty = true;
    var i = skipSpaces(s, 0);
    const neg = isNeg(s, &i);
    if (isHexPrefix(s, i)) {
        i += 2;
        while (std.ascii.isHex(at(s, i))) : (i += 1) {
            a = a *% 16 +% hexValue(s[i]);
            empty = false;
        }
    } else {
        while (std.ascii.isDigit(at(s, i))) : (i += 1) {
            const d = s[i] - '0';
            if (a >= MAXBY10 and (a > MAXBY10 or d > MAXLASTD + @intFromBool(neg))) return null;
            a = a * 10 + d;
            empty = false;
        }
    }
    i = skipSpaces(s, i);
    if (empty or i != s.len) return null;
    return @bitCast(if (neg) 0 -% a else a);
}

const Read = struct { value: f64, end: usize };

// strtod on a hexadecimal numeral: every digit counts, rounded once to nearest even
fn strx2number(s: []const u8) ?Read {
    var mant: u64 = 0;
    var sticky = false;
    var digits = false;
    var e: i64 = 0;
    var hasdot = false;
    var i = skipSpaces(s, 0);
    const neg = isNeg(s, &i);
    if (!isHexPrefix(s, i)) return null;
    i += 2;
    while (true) : (i += 1) {
        const c = at(s, i);
        if (c == '.') {
            if (hasdot) break;
            hasdot = true;
        } else if (std.ascii.isHex(c)) {
            digits = true;
            if (mant >> 60 == 0) {
                mant = mant << 4 | hexValue(c);
            } else {
                sticky = sticky or c != '0';
                e += 4;
            }
            if (hasdot) e -= 4;
        } else break;
    }
    if (!digits) return null;
    var end = i;
    if (at(s, i) == 'p' or at(s, i) == 'P') {
        var exp1: i64 = 0;
        i += 1;
        const neg1 = isNeg(s, &i);
        // an exponent without digits leaves the p unread, which lua refuses
        if (!std.ascii.isDigit(at(s, i))) return null;
        while (std.ascii.isDigit(at(s, i))) : (i += 1) exp1 = exp1 *| 10 +| (s[i] - '0');
        e +|= if (neg1) -exp1 else exp1;
        end = i;
    }
    var r: f64 = 0;
    if (mant != 0) {
        const shift = @clz(mant);
        // the top bit is worth 2^(e + 63): a double keeps 53 bits, fewer below 2^-1022
        e = std.math.clamp(e, -5000, 5000) - shift;
        const drop = 11 + @max(0, -1022 - (e + 63));
        if (drop <= 65) {
            const wide = @as(u128, mant << @intCast(shift)) << 2 | @intFromBool(sticky);
            const cut: u7 = @intCast(drop + 2);
            const half = @as(u128, 1) << (cut - 1);
            const rest = wide & (half << 1) - 1;
            var q: u64 = @intCast(wide >> cut);
            if (rest > half or (rest == half and q & 1 != 0)) q += 1;
            r = std.math.ldexp(@as(f64, @floatFromInt(q)), @intCast(e + drop));
        }
    }
    return .{ .value = if (neg) -r else r, .end = end };
}

// strtod on a decimal numeral: the modes of l_str2d leave it nothing else to read
fn str2number(s: []const u8) ?Read {
    const start = skipSpaces(s, 0);
    var i = start;
    _ = isNeg(s, &i);
    const whole = skipDigits(s, i);
    var end = whole;
    if (at(s, end) == '.') end = skipDigits(s, end + 1);
    if (end - i == @intFromBool(end != whole)) return null;
    if (at(s, end) | 0x20 == 'e') {
        var j = end + 1;
        _ = isNeg(s, &j);
        if (std.ascii.isDigit(at(s, j))) end = skipDigits(s, j);
    }
    return .{ .value = std.fmt.parseFloat(f64, s[start..end]) catch return null, .end = end };
}

fn str2d(s: []const u8) ?f64 {
    const pmode = std.mem.findAny(u8, s, ".xXnN");
    const mode = if (pmode) |i| s[i] | 0x20 else 0;
    // reject 'inf' and 'nan'
    if (mode == 'n') return null;
    const read = (if (mode == 'x') strx2number(s) else str2number(s)) orelse return null;
    return if (skipSpaces(s, read.end) == s.len) read.value else null;
}

test "lua's numbers" {
    const t = std.testing;
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    const lowest = std.math.minInt(i64);

    const Row = struct { []const u8, ?Number };
    for ([_]Row{
        .{ "10", .{ .int = 10 } },
        .{ "\t-7 \n", .{ .int = -7 } },
        .{ "0x10", .{ .int = 16 } },
        .{ "0xffffffffffffffff", .{ .int = -1 } },
        .{ "9223372036854775807", .{ .int = std.math.maxInt(i64) } },
        .{ "-9223372036854775808", .{ .int = lowest } },
        .{ "9223372036854775808", .{ .float = 0x1p63 } },
        .{ "-0", .{ .int = 0 } },
        .{ "1e2", .{ .float = 100 } },
        .{ " +.5", .{ .float = 0.5 } },
        .{ "5.", .{ .float = 5 } },
        .{ "0.1E-1 ", .{ .float = 0.01 } },
        .{ "0x.8", .{ .float = 0.5 } },
        .{ "-0xA.8p1", .{ .float = -21 } },
        .{ "0x1.00000000000018", .{ .float = 0x1.0000000000002p0 } },
        .{ "0x1.00000000000008", .{ .float = 1 } },
        .{ "0x1.00000000000008001", .{ .float = 0x1.0000000000001p0 } },
        .{ "1e999", .{ .float = inf } },
        .{ "inf", null },
        .{ "nan", null },
        .{ "", null },
        .{ "1e", null },
        .{ "1 2", null },
        .{ "0x", null },
        .{ "0x1p", null },
        .{ "1_0", null },
    }) |row| try t.expectEqual(row[1], tonumber(row[0]));
    try t.expect(std.math.signbit(tonumber("-0.0").?.float));

    try t.expectEqual([_]?i64{ 3, -4, -4, lowest, null }, [_]?i64{ idiv(7, 2), idiv(-7, 2), idiv(7, -2), idiv(lowest, -1), idiv(1, 0) });
    try t.expectEqual([_]?i64{ 1, 2, -2, 0, null }, [_]?i64{ imod(7, 3), imod(-7, 3), imod(7, -3), imod(lowest, -1), imod(1, 0) });
    try t.expectEqual([_]f64{ 1.5, 0.5, -0.5, 5, inf }, [_]f64{ fmod(5.5, 2), fmod(-5.5, 2), fmod(5.5, -2), fmod(5, inf), fmod(-5, inf) });
    try t.expect(std.math.signbit(fmod(-6, 3)) and std.math.isNan(fmod(1, 0)) and std.math.isNan(fmod(inf, 2)));
    try t.expect(max(1, nan) == 1 and std.math.isNan(max(nan, 1)) and min(1, nan) == 1 and std.math.isNan(min(nan, 1)));
    try t.expect(std.math.signbit(max(-0.0, 0.0)) and !std.math.signbit(min(0.0, -0.0)));
    try t.expectEqual([_]f64{ 3, -2, 1, 0 }, [_]f64{ round(2.5), round(-2.5), round(0.49999999999999994), round(-0.5) });
    try t.expectEqual([_]u32{ 0x3f800000, 0x3dcccccd, 0x80000000, 0, 0 }, [_]u32{ toBits(1), toBits(0.1), toBits(-0.0), toBits(1e39), toBits(nan) });
    for ([_]struct { u32, i64 }{ .{ 0, 0 }, .{ 0x80000000, -1 }, .{ 0x3f800000, 1065353216 }, .{ 0xbf800000, -1065353217 } }) |row| {
        try t.expectEqual(row[1], ordf(row[0]));
        try t.expectEqual(row[0], unordf(row[1]));
    }
}
