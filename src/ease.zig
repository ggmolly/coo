//! the 29 easings of RPE charts, by their number
const base = @import("base");

/// the easings by RPE number: NAMES[n - 1]
pub const NAMES = [29][]const u8{
    "linear",     "out-sine",   "in-sine",   "out-quad",  "in-quad",    "io-sine",   "io-quad",  "out-cubic",
    "in-cubic",   "out-quart",  "in-quart",  "io-cubic",  "io-quart",   "out-quint", "in-quint", "out-expo",
    "in-expo",    "out-circ",   "in-circ",   "out-back",  "in-back",    "io-circ",   "io-back",  "out-elastic",
    "in-elastic", "out-bounce", "in-bounce", "io-bounce", "io-elastic",
};

/// easing n (1 to 29) at progress t, 0 to 1, through base.libm only: bake.lua's bits
pub fn ease(n: u8, t: f64) f64 {
    _ = .{ n, t };
    @panic("unported");
}
