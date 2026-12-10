//! ease for the site
const std = @import("std");
const ease = @import("ease");

/// easing n (1 to 29) at progress t, NaN for any other n
export fn coo_ease(n: i32, t: f64) f64 {
    if (n < 1 or n > ease.NAMES.len) return std.math.nan(f64);
    return ease.ease(@intCast(n), t);
}
