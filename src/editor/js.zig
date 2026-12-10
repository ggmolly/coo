//! Math.min and Math.max, for what only the TS of web/src/editor computes (the Lua's are base.num's)
const std = @import("std");

/// NaN wins, -0 is below 0
pub fn min(a: f64, b: f64) f64 {
    if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64);
    if (a == b) return if (std.math.signbit(a)) a else b;
    return @min(a, b);
}

/// NaN wins, 0 is above -0
pub fn max(a: f64, b: f64) f64 {
    if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64);
    if (a == b) return if (std.math.signbit(a)) b else a;
    return @max(a, b);
}
