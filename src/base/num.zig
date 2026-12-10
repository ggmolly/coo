//! the exact arithmetic of the references: f32 rounding, phc's bit tricks and lua's operators
const std = @import("std");

/// nearest f32, widened: Math.fround, string.pack("f"), (float)x
pub fn f32r(x: f64) f64 {
    _ = x;
    @panic("unported");
}

pub fn bits(x: f32) u32 {
    _ = x;
    @panic("unported");
}

pub fn float(b: u32) f32 {
    _ = b;
    @panic("unported");
}

/// phc.c f64_bits: 0 for non-finite x or an f32 that overflows
pub fn toBits(x: f64) u32 {
    _ = x;
    @panic("unported");
}

/// b < 0x80000000 ? b : -1 - (b - 0x80000000)
pub fn ordf(b: u32) i64 {
    _ = b;
    @panic("unported");
}

/// the inverse of ordf
pub fn unordf(o: i64) u32 {
    _ = o;
    @panic("unported");
}

/// bits of |v|, |INT64_MIN| handled, 63 at most
pub fn bitlen(v: i64) u6 {
    _ = v;
    @panic("unported");
}

/// lua math.max: if (a < b) b else a
pub fn max(a: f64, b: f64) f64 {
    _ = .{ a, b };
    @panic("unported");
}

/// lua math.min: if (b < a) b else a
pub fn min(a: f64, b: f64) f64 {
    _ = .{ a, b };
    @panic("unported");
}

/// @floor(x + 0.5): js Math.round and lua floor(x + 0.5)
pub fn round(x: f64) f64 {
    _ = x;
    @panic("unported");
}

/// lua // on integers
pub fn idiv(a: i64, b: i64) i64 {
    _ = .{ a, b };
    @panic("unported");
}

/// lua % on integers
pub fn imod(a: i64, b: i64) i64 {
    _ = .{ a, b };
    @panic("unported");
}

/// lua % on floats: C fmod, then + b when the signs differ
pub fn fmod(a: f64, b: f64) f64 {
    _ = .{ a, b };
    @panic("unported");
}

pub const Number = union(enum) { int: i64, float: f64 };

/// lua_stringtonumber: l_str2int and l_str2d of lobject.c
pub fn tonumber(text: []const u8) ?Number {
    _ = text;
    @panic("unported");
}
