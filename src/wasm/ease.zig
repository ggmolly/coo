//! ease for the site
const std = @import("std");
const ease = @import("ease");

/// easing n (1 to 29) at progress t, NaN for any other n
export fn coo_ease(n: i32, t: f64) f64 {
    return ease.ease(std.math.cast(u8, n) orelse 0, t);
}
