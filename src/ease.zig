//! the 29 easings of RPE charts, by their number
const std = @import("std");
const base = @import("base");
const libm = base.libm;

/// the easings by RPE number: NAMES[n - 1]
pub const NAMES = [29][]const u8{
    "linear",     "out-sine",   "in-sine",   "out-quad",  "in-quad",    "io-sine",   "io-quad",  "out-cubic",
    "in-cubic",   "out-quart",  "in-quart",  "io-cubic",  "io-quart",   "out-quint", "in-quint", "out-expo",
    "in-expo",    "out-circ",   "in-circ",   "out-back",  "in-back",    "io-circ",   "io-back",  "out-elastic",
    "in-elastic", "out-bounce", "in-bounce", "io-bounce", "io-elastic",
};

const Kind = enum { in, out, io };
const Curve = enum { linear, sine, quad, cubic, quart, quint, expo, circ, back, elastic, bounce };

const CURVES = curves: {
    var list: [NAMES.len]struct { kind: Kind, curve: Curve } = undefined;
    @setEvalBranchQuota(20000);
    for (&list, NAMES) |*entry, name| {
        const kind, const curve = std.mem.cutScalar(u8, name, '-') orelse .{ "in", name };
        entry.* = .{ .kind = std.meta.stringToEnum(Kind, kind).?, .curve = std.meta.stringToEnum(Curve, curve).? };
    }
    break :curves list;
};

// a runtime f64 division: zig would fold `1.5 / 2.75` with more bits than lua and js do
fn over(a: f64) f64 {
    return a / 2.75;
}

fn outBounce(t: f64) f64 {
    if (t < over(1)) return 7.5625 * t * t;
    if (t < over(2)) return 7.5625 * (t - over(1.5)) * (t - over(1.5)) + 0.75;
    if (t < over(2.5)) return 7.5625 * (t - over(2.25)) * (t - over(2.25)) + 0.9375;
    return 7.5625 * (t - over(2.625)) * (t - over(2.625)) + 0.984375;
}

// powers are products, as in bake.lua
fn in(curve: Curve, t: f64) f64 {
    return switch (curve) {
        .linear => unreachable,
        .sine => 1 - libm.cos(t * std.math.pi / 2),
        .quad => t * t,
        .cubic => t * t * t,
        .quart => t * t * t * t,
        .quint => t * t * t * t * t,
        .expo => if (t == 0) 0 else libm.pow(2, 10 * t - 10),
        .circ => 1 - @sqrt(base.num.max(0, 1 - t * t)),
        .back => 2.70158 * t * t * t - 1.70158 * t * t,
        .elastic => if (t == 0 or t == 1)
            t
        else
            -libm.pow(2, 10 * t - 10) * libm.sin((10 * t - 10.75) * 2 * std.math.pi / 3),
        .bounce => 1 - outBounce(1 - t),
    };
}

/// easing n (1 to 29) at progress t, through base.libm only: bake.lua's bits. NaN for any other n
pub fn ease(n: u8, t: f64) f64 {
    if (n < 1 or n > NAMES.len) return std.math.nan(f64);
    const kind, const curve = .{ CURVES[n - 1].kind, CURVES[n - 1].curve };
    if (curve == .linear) return t;
    return switch (kind) {
        .in => in(curve, t),
        .out => 1 - in(curve, 1 - t),
        .io => if (t < 0.5) in(curve, 2 * t) / 2 else 1 - in(curve, 2 - 2 * t) / 2,
    };
}

test "every value equals the golden bit for bit" {
    const golden = @import("fixtures").golden;
    try std.testing.expectEqual(NAMES.len * 1001 * 8, golden.len);
    for (1..NAMES.len + 1) |n| for (0..1001) |i| {
        const want = std.mem.readInt(u64, golden[((n - 1) * 1001 + i) * 8 ..][0..8], .little);
        const got: u64 = @bitCast(ease(@intCast(n), @as(f64, @floatFromInt(i)) / 1000));
        std.testing.expectEqual(want, got) catch |err| {
            std.debug.print("{s} at {d}/1000\n", .{ NAMES[n - 1], i });
            return err;
        };
    };
}
