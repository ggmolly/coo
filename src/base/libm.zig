//! the libm zig 0.17 links on x86_64-linux-musl, bit for bit, no FMA: the one libm of every host
//!
//! sin, cos, asin and log are zig's, copied from its lib/compiler_rt/{sin,cos,trig,rem_pio2,rem_pio2_large,log}.zig
//! and lib/std/math/asin.zig, whose header is:
//!     Ported from musl, which is licensed under the MIT license:
//!     https://git.musl-libc.org/cgit/musl/tree/COPYRIGHT
//! pow and scalbn are ported from the musl 1.2.5 zig bundles, src/math/{pow,pow_data,exp_data,scalbn}.c:
//!     Copyright (c) 2018, Arm Limited.
//!     SPDX-License-Identifier: MIT
const std = @import("std");

const INF: u64 = 0x7ff0000000000000;
const ONE: u64 = 0x3ff0000000000000;
const ABS: u64 = 0x7fffffffffffffff;

fn bits(x: f64) u64 {
    return @bitCast(x);
}

// compiler_rt/sin.zig
pub fn sin(x: f64) f64 {
    var ix = bits(x) >> 32;
    ix &= 0x7fffffff;

    // |x| ~< pi/4
    if (ix <= 0x3fe921fb) {
        // |x| < 2**-26
        if (ix < 0x3e500000) return x;
        return kernelSin(x, 0.0, 0);
    }

    // sin(Inf or NaN) is NaN
    if (ix >= 0x7ff00000) return x - x;

    var y: [2]f64 = undefined;
    const n = remPio2(x, &y);
    return switch (n & 3) {
        0 => kernelSin(y[0], y[1], 1),
        1 => kernelCos(y[0], y[1]),
        2 => -kernelSin(y[0], y[1], 1),
        else => -kernelCos(y[0], y[1]),
    };
}

// compiler_rt/cos.zig
pub fn cos(x: f64) f64 {
    var ix = bits(x) >> 32;
    ix &= 0x7fffffff;

    // |x| ~< pi/4
    if (ix <= 0x3fe921fb) {
        // |x| < 2**-27 * sqrt(2)
        if (ix < 0x3e46a09e) return 1.0;
        return kernelCos(x, 0);
    }

    // cos(Inf or NaN) is NaN
    if (ix >= 0x7ff00000) return x - x;

    var y: [2]f64 = undefined;
    const n = remPio2(x, &y);
    return switch (n & 3) {
        0 => kernelCos(y[0], y[1]),
        1 => -kernelSin(y[0], y[1], 1),
        2 => -kernelCos(y[0], y[1]),
        else => kernelSin(y[0], y[1], 1),
    };
}

// the untyped constants of zig's ports stay untyped: 3 * pio2_1t is rounded once, from more than 53 bits

// compiler_rt/trig.zig: cos on [-pi/4, pi/4], y is the tail of x
fn kernelCos(x: f64, y: f64) f64 {
    const C1 = 4.16666666666666019037e-02; // 0x3FA55555, 0x5555554C
    const C2 = -1.38888888888741095749e-03; // 0xBF56C16C, 0x16C15177
    const C3 = 2.48015872894767294178e-05; // 0x3EFA01A0, 0x19CB1590
    const C4 = -2.75573143513906633035e-07; // 0xBE927E4F, 0x809C52AD
    const C5 = 2.08757232129817482790e-09; // 0x3E21EE9E, 0xBDB4B1C4
    const C6 = -1.13596475577881948265e-11; // 0xBDA8FAE9, 0xBE8838D4

    const z = x * x;
    const zs = z * z;
    const r = z * (C1 + z * (C2 + z * C3)) + zs * zs * (C4 + z * (C5 + z * C6));
    const hz = 0.5 * z;
    const w = 1.0 - hz;
    return w + (((1.0 - w) - hz) + (z * r - x * y));
}

// compiler_rt/trig.zig: sin on [-pi/4, pi/4], y is the tail of x and iy says whether it has one
fn kernelSin(x: f64, y: f64, iy: i32) f64 {
    const S1 = -1.66666666666666324348e-01; // 0xBFC55555, 0x55555549
    const S2 = 8.33333333332248946124e-03; // 0x3F811111, 0x1110F8A6
    const S3 = -1.98412698298579493134e-04; // 0xBF2A01A0, 0x19C161D5
    const S4 = 2.75573137070700676789e-06; // 0x3EC71DE3, 0x57B1FE7D
    const S5 = -2.50507602534068634195e-08; // 0xBE5AE5E6, 0x8A2B9CEB
    const S6 = 1.58969099521155010221e-10; // 0x3DE5D93A, 0x5ACFD57C

    const z = x * x;
    const w = z * z;
    const r = S2 + z * (S3 + z * S4) + z * w * (S5 + z * S6);
    const v = z * x;
    if (iy == 0) {
        return x + v * (S1 + z * r);
    } else {
        return x - ((z * (0.5 * y - v * r) - y) - v * S1);
    }
}

// compiler_rt/rem_pio2.zig
const toint: f64 = 1.5 / 0x1p-52;
// pi/4
const pio4 = 0x1.921fb54442d18p-1;
// invpio2:  53 bits of 2/pi
const invpio2 = 6.36619772367581382433e-01; // 0x3FE45F30, 0x6DC9C883
// pio2_1:   first  33 bit of pi/2
const pio2_1 = 1.57079632673412561417e+00; // 0x3FF921FB, 0x54400000
// pio2_1t:  pi/2 - pio2_1
const pio2_1t = 6.07710050650619224932e-11; // 0x3DD0B461, 0x1A626331
// pio2_2:   second 33 bit of pi/2
const pio2_2 = 6.07710050630396597660e-11; // 0x3DD0B461, 0x1A600000
// pio2_2t:  pi/2 - (pio2_1+pio2_2)
const pio2_2t = 2.02226624879595063154e-21; // 0x3BA3198A, 0x2E037073
// pio2_3:   third  33 bit of pi/2
const pio2_3 = 2.02226624871116645580e-21; // 0x3BA3198A, 0x2E000000
// pio2_3t:  pi/2 - (pio2_1+pio2_2+pio2_3)
const pio2_3t = 8.47842766036889956997e-32; // 0x397B839A, 0x252049C1

fn medium(ix: u32, x: f64, y: *[2]f64) i32 {
    // rint(x/(pi/2))
    var f = x * invpio2 + toint - toint;
    var n: i32 = @trunc(f);
    var r = x - f * pio2_1;
    var w = f * pio2_1t; // 1st round, good to 85 bits
    // matters with directed rounding
    if (r - w < -pio4) {
        n -= 1;
        f -= 1;
        r = x - f * pio2_1;
        w = f * pio2_1t;
    } else if (r - w > pio4) {
        n += 1;
        f += 1;
        r = x - f * pio2_1;
        w = f * pio2_1t;
    }
    y[0] = r - w;
    var ey: i32 = @intCast((bits(y[0]) >> 52) & 0x7ff);
    const ex: i32 = @intCast(ix >> 20);
    if (ex - ey > 16) { // 2nd round, good to 118 bits
        var t = r;
        w = f * pio2_2;
        r = t - w;
        w = f * pio2_2t - ((t - r) - w);
        y[0] = r - w;
        ey = @intCast((bits(y[0]) >> 52) & 0x7ff);
        if (ex - ey > 49) { // 3rd round, good to 151 bits, covers all cases
            t = r;
            w = f * pio2_3;
            r = t - w;
            w = f * pio2_3t - ((t - r) - w);
            y[0] = r - w;
        }
    }
    y[1] = (r - y[0]) - w;
    return n;
}

// the remainder of x rem pi/2 in y[0]+y[1], for |x| above ~pi/4
fn remPio2(x: f64, y: *[2]f64) i32 {
    var z: f64 = undefined;
    var tx: [3]f64 = undefined;
    var ty: [2]f64 = undefined;

    var ui = bits(x);
    const sign = ui >> 63 != 0;
    const ix: u32 = @truncate((ui >> 32) & 0x7fffffff);
    if (ix <= 0x400f6a7a) { // |x| ~<= 5pi/4
        if ((ix & 0xfffff) == 0x921fb) { // |x| ~= pi/2 or 2pi/2
            return medium(ix, x, y);
        }
        if (ix <= 0x4002d97c) { // |x| ~<= 3pi/4
            if (!sign) {
                z = x - pio2_1; // one round good to 85 bits
                y[0] = z - pio2_1t;
                y[1] = (z - y[0]) - pio2_1t;
                return 1;
            } else {
                z = x + pio2_1;
                y[0] = z + pio2_1t;
                y[1] = (z - y[0]) + pio2_1t;
                return -1;
            }
        } else {
            if (!sign) {
                z = x - 2 * pio2_1;
                y[0] = z - 2 * pio2_1t;
                y[1] = (z - y[0]) - 2 * pio2_1t;
                return 2;
            } else {
                z = x + 2 * pio2_1;
                y[0] = z + 2 * pio2_1t;
                y[1] = (z - y[0]) + 2 * pio2_1t;
                return -2;
            }
        }
    }
    if (ix <= 0x401c463b) { // |x| ~<= 9pi/4
        if (ix <= 0x4015fdbc) { // |x| ~<= 7pi/4
            if (ix == 0x4012d97c) { // |x| ~= 3pi/2
                return medium(ix, x, y);
            }
            if (!sign) {
                z = x - 3 * pio2_1;
                y[0] = z - 3 * pio2_1t;
                y[1] = (z - y[0]) - 3 * pio2_1t;
                return 3;
            } else {
                z = x + 3 * pio2_1;
                y[0] = z + 3 * pio2_1t;
                y[1] = (z - y[0]) + 3 * pio2_1t;
                return -3;
            }
        } else {
            if (ix == 0x401921fb) { // |x| ~= 4pi/2
                return medium(ix, x, y);
            }
            if (!sign) {
                z = x - 4 * pio2_1;
                y[0] = z - 4 * pio2_1t;
                y[1] = (z - y[0]) - 4 * pio2_1t;
                return 4;
            } else {
                z = x + 4 * pio2_1;
                y[0] = z + 4 * pio2_1t;
                y[1] = (z - y[0]) + 4 * pio2_1t;
                return -4;
            }
        }
    }
    if (ix < 0x413921fb) { // |x| ~< 2^20*(pi/2), medium size
        return medium(ix, x, y);
    }
    // all other (large) arguments
    if (ix >= 0x7ff00000) { // x is inf or NaN
        y[0] = x - x;
        y[1] = y[0];
        return 0;
    }
    // set z = scalbn(|x|,-ilogb(x)+23)
    ui &= ~@as(u64, 0) >> 12;
    ui |= @as(u64, 0x3ff + 23) << 52;
    z = @bitCast(ui);

    var i: usize = 0;
    while (i < 2) : (i += 1) {
        tx[i] = @floatFromInt(@as(i32, @trunc(z)));
        z = (z - tx[i]) * 0x1p24;
    }
    tx[i] = z;
    // skip zero terms, first term is non-zero
    while (tx[i] == 0.0) i -= 1;
    const n = remPio2Large(tx[0 .. i + 1], &ty, @as(i32, @intCast(ix >> 20)) - (0x3ff + 23));
    if (sign) {
        y[0] = -ty[0];
        y[1] = -ty[1];
        return -n;
    }
    y[0] = ty[0];
    y[1] = ty[1];
    return n;
}

// compiler_rt/rem_pio2_large.zig, with what it only does for f32, f80 and f128 left out (prec is 1, jk is 4)

// the bits of 2/pi after the binary point, 24 by entry: enough for e0 <= 1000
const ipio2 = [66]i32{
    0xA2F983, 0x6E4E44, 0x1529FC, 0x2757D1, 0xF534DD, 0xC0DB62,
    0x95993C, 0x439041, 0xFE5163, 0xABDEBB, 0xC561B7, 0x246E3A,
    0x424DD2, 0xE00649, 0x2EEA09, 0xD1921C, 0xFE1DEB, 0x1CB129,
    0xA73EE8, 0x8235F5, 0x2EBB44, 0x84E99C, 0x7026B4, 0x5F7E41,
    0x3991D6, 0x398353, 0x39F49C, 0x845F8B, 0xBDF928, 0x3B1FF8,
    0x97FFDE, 0x05980F, 0xEF2F11, 0x8B5A0A, 0x6D1F6D, 0x367ECF,
    0x27CB09, 0xB74F46, 0x3F669E, 0x5FEA2D, 0x7527BA, 0xC7EBE5,
    0xF17B3D, 0x0739F7, 0x8A5292, 0xEA6BFB, 0x5FB11F, 0x8D5D08,
    0x560330, 0x46FC7B, 0x6BABF0, 0xCFBC20, 0x9AF436, 0x1DA9E3,
    0x91615E, 0xE61B08, 0x659985, 0x5F14A0, 0x68408D, 0xFFD880,
    0x4D7327, 0x310606, 0x1556CA, 0x73A8C9, 0x60E27B, 0xC08C6B,
};

// pi/2 cut into chunks of 24 bits
const PIo2 = [_]f64{
    1.57079625129699707031e+00, // 0x3FF921FB, 0x40000000
    7.54978941586159635335e-08, // 0x3E74442D, 0x00000000
    5.39030252995776476554e-15, // 0x3CF84698, 0x80000000
    3.28200341580791294123e-22, // 0x3B78CC51, 0x60000000
    1.27065575308067607349e-29, // 0x39F01B83, 0x80000000
    1.22933308981111328932e-36, // 0x387A2520, 0x40000000
    2.73370053816464559624e-44, // 0x36E38222, 0x80000000
    2.16741683877804819444e-51, // 0x3569F31D, 0x00000000
};

// x is a positive value cut into 24-bit integers, x[0] * 2^e0 being its top: n mod 8 and y = x - n*pi/2
fn remPio2Large(x: []const f64, y: *[2]f64, e0: i32) i32 {
    var carry: i32 = undefined;
    var n: i32 = undefined;
    var iq: [20]i32 = undefined;
    var i: i32 = undefined;
    var j: i32 = undefined;
    var k: i32 = undefined;
    var ih: i32 = undefined;

    var z: f64 = undefined;
    var fw: f64 = undefined;
    var f: [20]f64 = undefined;
    var fq: [20]f64 = undefined;
    var q: [20]f64 = undefined;

    const jk = 4;
    const jp = jk;

    // determine jx,jv,q0, note that 3>q0
    const jx = @as(i32, @intCast(x.len)) - 1;
    var jv = @divFloor(e0 - 3, 24);
    if (jv < 0) jv = 0;
    var q0 = e0 - 24 * (jv + 1);

    // set up f[0] to f[jx+jk] where f[jx+jk] = ipio2[jv+jk]
    j = jv - jx;
    const m = jx + jk;
    i = 0;
    while (i <= m) : ({
        i += 1;
        j += 1;
    }) {
        f[@intCast(i)] = if (j < 0) 0.0 else @floatFromInt(ipio2[@intCast(j)]);
    }

    // compute q[0],q[1],...q[jk]
    i = 0;
    while (i <= jk) : (i += 1) {
        j = 0;
        fw = 0;
        while (j <= jx) : (j += 1) {
            fw += x[@intCast(j)] * f[@intCast(jx + i - j)];
        }
        q[@intCast(i)] = fw;
    }

    var jz: i32 = jk;

    // every pass returns, unless it finds it needs more terms
    recompute: while (true) {
        // distill q[] into iq[] reversingly
        i = 0;
        j = jz;
        z = q[@intCast(jz)];
        while (j > 0) : ({
            i += 1;
            j -= 1;
        }) {
            fw = @floatFromInt(@as(i32, @trunc(0x1p-24 * z)));
            iq[@intCast(i)] = @trunc(z - 0x1p24 * fw);
            z = q[@intCast(j - 1)] + fw;
        }

        // compute n
        z = scalbn(z, q0); // actual value of z
        z -= 8.0 * @floor(z * 0.125); // trim off integer >= 8
        n = @trunc(z);
        z -= @floatFromInt(n);
        ih = 0;
        if (q0 > 0) { // need iq[jz-1] to determine n
            i = iq[@intCast(jz - 1)] >> @intCast(24 - q0);
            n += i;
            iq[@intCast(jz - 1)] -= i << @intCast(24 - q0);
            ih = iq[@intCast(jz - 1)] >> @intCast(23 - q0);
        } else if (q0 == 0) {
            ih = iq[@intCast(jz - 1)] >> 23;
        } else if (z >= 0.5) {
            ih = 2;
        }

        if (ih > 0) { // q > 0.5
            n += 1;
            carry = 0;
            i = 0;
            while (i < jz) : (i += 1) { // compute 1-q
                j = iq[@intCast(i)];
                if (carry == 0) {
                    if (j != 0) {
                        carry = 1;
                        iq[@intCast(i)] = 0x1000000 - j;
                    }
                } else {
                    iq[@intCast(i)] = 0xffffff - j;
                }
            }
            if (q0 > 0) { // rare case: chance is 1 in 12
                switch (q0) {
                    1 => iq[@intCast(jz - 1)] &= 0x7fffff,
                    2 => iq[@intCast(jz - 1)] &= 0x3fffff,
                    else => unreachable,
                }
            }
            if (ih == 2) {
                z = 1.0 - z;
                if (carry != 0) {
                    z -= scalbn(1.0, q0);
                }
            }
        }

        // check if recomputation is needed
        if (z == 0.0) {
            j = 0;
            i = jz - 1;
            while (i >= jk) : (i -= 1) {
                j |= iq[@intCast(i)];
            }

            if (j == 0) { // need recomputation
                k = 1;
                // k = no. of terms needed
                while (iq[@intCast(jk - k)] == 0) k += 1;

                i = jz + 1;
                while (i <= jz + k) : (i += 1) { // add q[jz+1] to q[jz+k]
                    f[@intCast(jx + i)] = @floatFromInt(ipio2[@intCast(jv + i)]);
                    j = 0;
                    fw = 0;
                    while (j <= jx) : (j += 1) {
                        fw += x[@intCast(j)] * f[@intCast(jx + i - j)];
                    }
                    q[@intCast(i)] = fw;
                }
                jz += k;
                continue :recompute;
            }
        }

        // chop off zero terms
        if (z == 0.0) {
            jz -= 1;
            q0 -= 24;
            while (iq[@intCast(jz)] == 0) {
                jz -= 1;
                q0 -= 24;
            }
        } else { // break z into 24-bit if necessary
            z = scalbn(z, -q0);
            if (z >= 0x1p24) {
                fw = @floatFromInt(@as(i32, @trunc(0x1p-24 * z)));
                iq[@intCast(jz)] = @trunc(z - 0x1p24 * fw);
                jz += 1;
                q0 += 24;
                iq[@intCast(jz)] = @trunc(fw);
            } else {
                iq[@intCast(jz)] = @trunc(z);
            }
        }

        // convert integer "bit" chunk to floating-point value
        fw = scalbn(1.0, q0);
        i = jz;
        while (i >= 0) : (i -= 1) {
            q[@intCast(i)] = fw * @as(f64, @floatFromInt(iq[@intCast(i)]));
            fw *= 0x1p-24;
        }

        // compute PIo2[0,...,jp]*q[jz,...,0]
        i = jz;
        while (i >= 0) : (i -= 1) {
            fw = 0;
            k = 0;
            while (k <= jp and k <= jz - i) : (k += 1) {
                fw += PIo2[@intCast(k)] * q[@intCast(i + k)];
            }
            fq[@intCast(jz - i)] = fw;
        }

        // compress fq[] into y[]
        fw = 0.0;
        i = jz;
        while (i >= 0) : (i -= 1) {
            fw += fq[@intCast(i)];
        }
        y[0] = if (ih == 0) fw else -fw;
        fw = fq[0] - fw;
        i = 1;
        while (i <= jz) : (i += 1) {
            fw += fq[@intCast(i)];
        }
        y[1] = if (ih == 0) fw else -fw;

        return n & 7;
    }
}

// musl's scalbn.c
fn scalbn(x: f64, n_: i32) f64 {
    var n = n_;
    var y = x;

    if (n > 1023) {
        y *= 0x1p1023;
        n -= 1023;
        if (n > 1023) {
            y *= 0x1p1023;
            n -= 1023;
            if (n > 1023) n = 1023;
        }
    } else if (n < -1022) {
        // make sure final n < -53 to avoid double rounding in the subnormal range
        y *= 0x1p-1022 * 0x1p53;
        n += 1022 - 53;
        if (n < -1022) {
            y *= 0x1p-1022 * 0x1p53;
            n += 1022 - 53;
            if (n < -1022) n = -1022;
        }
    }
    const scale: f64 = @bitCast(@as(u64, @intCast(0x3ff + n)) << 52);
    return y * scale;
}

// std/math/asin.zig
fn rationalApproxBinary64(z: f64) f64 {
    const pS0: f64 = 1.66666666666666657415e-01;
    const pS1: f64 = -3.25565818622400915405e-01;
    const pS2: f64 = 2.01212532134862925881e-01;
    const pS3: f64 = -4.00555345006794114027e-02;
    const pS4: f64 = 7.91534994289814532176e-04;
    const pS5: f64 = 3.47933107596021167570e-05;
    const qS1: f64 = -2.40339491173441421878e+00;
    const qS2: f64 = 2.02094576023350569471e+00;
    const qS3: f64 = -6.88283971605453293030e-01;
    const qS4: f64 = 7.70381505559019352791e-02;

    const p = z * (pS0 + z * (pS1 + z * (pS2 + z * (pS3 + z * (pS4 + z * pS5)))));
    const q = 1.0 + z * (qS1 + z * (qS2 + z * (qS3 + z * qS4)));
    return p / q;
}

pub fn asin(x: f64) f64 {
    const pio2_hi: f64 = 1.57079632679489655800e+00;
    const pio2_lo: f64 = 6.12323399573676603587e-17;

    const hx: u32 = @intCast(bits(x) >> 32);
    const ix = hx & 0x7fffffff;

    // |x| >= 1 or nan
    if (ix >= 0x3ff0_0000) {
        const lx: u32 = @truncate(bits(x));
        // asin(1) = +-pi/2 with inexact
        if ((ix - 0x3ff0_0000 | lx) == 0) {
            return x * pio2_hi + 0x1.0p-120;
        }
        return 0.0 / (x - x);
    }

    // |x| < 0.5
    if (ix < 0x3fe0_0000) {
        // if 0x1p-1022 <= |x| < 0x1p-26 avoid raising overflow
        if (ix < 0x3e50_0000 and ix >= 0x0010_0000) {
            return x;
        }
        return x + x * rationalApproxBinary64(x * x);
    }

    // 1 > |x| >= 0.5
    const z = (1.0 - @abs(x)) * 0.5;
    const s = @sqrt(z);
    const r = rationalApproxBinary64(z);
    // |x| > 0.975
    if (ix >= 0x3fef_3333) {
        const x_local = pio2_hi - (2 * (s + s * r) - pio2_lo);
        return if (hx >> 31 != 0) -x_local else x_local;
    }
    // f+c = sqrt(z)
    const hs = bits(s);
    const f: f64 = @bitCast(hs & 0xffff_ffff_0000_0000);
    const c: f64 = (z - f * f) / (s + f);
    const x_local = 0.5 * pio2_hi - (2.0 * s * r - (pio2_lo - 2.0 * c) - (0.5 * pio2_hi - 2.0 * f));
    return if (hx >> 31 != 0) -x_local else x_local;
}

// compiler_rt/log.zig
pub fn log(x: f64) f64 {
    var ix: i64 = @bitCast(x);

    const LO: i64 = @bitCast(@as(f64, 1.0 - 0x1p-4));
    const HI: i64 = @bitCast(@as(f64, 1.0 + 0x1.09p-4));
    if (LO <= ix and ix < HI) {
        if (ix == @as(i64, @bitCast(@as(f64, 1)))) return 0;

        const r = x - 1;
        const r2 = r * r;
        const r3 = r * r2;

        const y = r3 * (LOG_NEAR[1] + r * LOG_NEAR[2] + r2 * LOG_NEAR[3] +
            r3 * (LOG_NEAR[4] + r * LOG_NEAR[5] + r2 * LOG_NEAR[6] +
                r3 * (LOG_NEAR[7] + r * LOG_NEAR[8] + r2 * LOG_NEAR[9] + r3 * LOG_NEAR[10])));

        var w = r * 0x1p27;
        const rhi = r + w - w;
        const rlo = r - rhi;
        w = rhi * rhi * LOG_NEAR[0];
        const hi = r + w;
        const lo = r - hi + w + LOG_NEAR[0] * rlo * (rhi + r);
        return y + lo + hi;
    }
    const top = @as(u64, @bitCast(ix)) >> 48;
    if (top < 0x0010 or 0x7ff0 <= top) {
        if (ix << 1 == 0) return -1 / (x * x);
        if (ix == INF) return x;
        if (top & 0x8000 != 0 or top & 0x7ff0 == 0x7ff0) return (x - x) / 0.0;

        ix = @as(i64, @bitCast(x * 0x1p52)) - (52 << 52);
    }

    const tmp: packed struct(i64) { unused: u45, i: u7, k: i12 } = @bitCast(ix - 0x3fe6000000000000);
    const i = tmp.i;
    const k = tmp.k;
    const iz = ix - (@as(i64, tmp.k) << 52);
    const invc = LOG_INVC[i].invc;
    const logc = LOG_INVC[i].logc;
    const z: f64 = @bitCast(iz);

    const r = (z - LOG_C[i].chi - LOG_C[i].clo) * invc;

    const kd: f64 = k;
    const w = kd * 0x1.62e42fefa3800p-1 + logc;
    const hi = w + r;
    const lo = w - hi + r + kd * 0x1.ef35793c76730p-45;

    const r2 = r * r;

    return lo + r2 * LOG_POLY[0] + r * r2 * (LOG_POLY[1] + r * LOG_POLY[2] + r2 * (LOG_POLY[3] + r * LOG_POLY[4])) + hi;
}

const LOG_NEAR = [_]f64{
    -0x1p-1,
    0x1.5555555555577p-2,
    -0x1.ffffffffffdcbp-3,
    0x1.999999995dd0cp-3,
    -0x1.55555556745a7p-3,
    0x1.24924a344de3p-3,
    -0x1.fffffa4423d65p-4,
    0x1.c7184282ad6cap-4,
    -0x1.999eb43b068ffp-4,
    0x1.78182f7afd085p-4,
    -0x1.5521375d145cdp-4,
};

const LOG_POLY = [_]f64{
    -0x1.0000000000001p-1,
    0x1.555555551305bp-2,
    -0x1.fffffffeb459p-3,
    0x1.999b324f10111p-3,
    -0x1.55575e506c89fp-3,
};

const LOG_INVC = [128]struct { invc: f64, logc: f64 }{
    .{ .invc = 0x1.734f0c3e0de9fp+0, .logc = -0x1.7cc7f79e69000p-2 },
    .{ .invc = 0x1.713786a2ce91fp+0, .logc = -0x1.76feec20d0000p-2 },
    .{ .invc = 0x1.6f26008fab5a0p+0, .logc = -0x1.713e31351e000p-2 },
    .{ .invc = 0x1.6d1a61f138c7dp+0, .logc = -0x1.6b85b38287800p-2 },
    .{ .invc = 0x1.6b1490bc5b4d1p+0, .logc = -0x1.65d5590807800p-2 },
    .{ .invc = 0x1.69147332f0cbap+0, .logc = -0x1.602d076180000p-2 },
    .{ .invc = 0x1.6719f18224223p+0, .logc = -0x1.5a8ca86909000p-2 },
    .{ .invc = 0x1.6524f99a51ed9p+0, .logc = -0x1.54f4356035000p-2 },
    .{ .invc = 0x1.63356aa8f24c4p+0, .logc = -0x1.4f637c36b4000p-2 },
    .{ .invc = 0x1.614b36b9ddc14p+0, .logc = -0x1.49da7fda85000p-2 },
    .{ .invc = 0x1.5f66452c65c4cp+0, .logc = -0x1.445923989a800p-2 },
    .{ .invc = 0x1.5d867b5912c4fp+0, .logc = -0x1.3edf439b0b800p-2 },
    .{ .invc = 0x1.5babccb5b90dep+0, .logc = -0x1.396ce448f7000p-2 },
    .{ .invc = 0x1.59d61f2d91a78p+0, .logc = -0x1.3401e17bda000p-2 },
    .{ .invc = 0x1.5805612465687p+0, .logc = -0x1.2e9e2ef468000p-2 },
    .{ .invc = 0x1.56397cee76bd3p+0, .logc = -0x1.2941b3830e000p-2 },
    .{ .invc = 0x1.54725e2a77f93p+0, .logc = -0x1.23ec58cda8800p-2 },
    .{ .invc = 0x1.52aff42064583p+0, .logc = -0x1.1e9e129279000p-2 },
    .{ .invc = 0x1.50f22dbb2bddfp+0, .logc = -0x1.1956d2b48f800p-2 },
    .{ .invc = 0x1.4f38f4734ded7p+0, .logc = -0x1.141679ab9f800p-2 },
    .{ .invc = 0x1.4d843cfde2840p+0, .logc = -0x1.0edd094ef9800p-2 },
    .{ .invc = 0x1.4bd3ec078a3c8p+0, .logc = -0x1.09aa518db1000p-2 },
    .{ .invc = 0x1.4a27fc3e0258ap+0, .logc = -0x1.047e65263b800p-2 },
    .{ .invc = 0x1.4880524d48434p+0, .logc = -0x1.feb224586f000p-3 },
    .{ .invc = 0x1.46dce1b192d0bp+0, .logc = -0x1.f474a7517b000p-3 },
    .{ .invc = 0x1.453d9d3391854p+0, .logc = -0x1.ea4443d103000p-3 },
    .{ .invc = 0x1.43a2744b4845ap+0, .logc = -0x1.e020d44e9b000p-3 },
    .{ .invc = 0x1.420b54115f8fbp+0, .logc = -0x1.d60a22977f000p-3 },
    .{ .invc = 0x1.40782da3ef4b1p+0, .logc = -0x1.cc00104959000p-3 },
    .{ .invc = 0x1.3ee8f5d57fe8fp+0, .logc = -0x1.c202956891000p-3 },
    .{ .invc = 0x1.3d5d9a00b4ce9p+0, .logc = -0x1.b81178d811000p-3 },
    .{ .invc = 0x1.3bd60c010c12bp+0, .logc = -0x1.ae2c9ccd3d000p-3 },
    .{ .invc = 0x1.3a5242b75dab8p+0, .logc = -0x1.a45402e129000p-3 },
    .{ .invc = 0x1.38d22cd9fd002p+0, .logc = -0x1.9a877681df000p-3 },
    .{ .invc = 0x1.3755bc5847a1cp+0, .logc = -0x1.90c6d69483000p-3 },
    .{ .invc = 0x1.35dce49ad36e2p+0, .logc = -0x1.87120a645c000p-3 },
    .{ .invc = 0x1.34679984dd440p+0, .logc = -0x1.7d68fb4143000p-3 },
    .{ .invc = 0x1.32f5cceffcb24p+0, .logc = -0x1.73cb83c627000p-3 },
    .{ .invc = 0x1.3187775a10d49p+0, .logc = -0x1.6a39a9b376000p-3 },
    .{ .invc = 0x1.301c8373e3990p+0, .logc = -0x1.60b3154b7a000p-3 },
    .{ .invc = 0x1.2eb4ebb95f841p+0, .logc = -0x1.5737d76243000p-3 },
    .{ .invc = 0x1.2d50a0219a9d1p+0, .logc = -0x1.4dc7b8fc23000p-3 },
    .{ .invc = 0x1.2bef9a8b7fd2ap+0, .logc = -0x1.4462c51d20000p-3 },
    .{ .invc = 0x1.2a91c7a0c1babp+0, .logc = -0x1.3b08abc830000p-3 },
    .{ .invc = 0x1.293726014b530p+0, .logc = -0x1.31b996b490000p-3 },
    .{ .invc = 0x1.27dfa5757a1f5p+0, .logc = -0x1.2875490a44000p-3 },
    .{ .invc = 0x1.268b39b1d3bbfp+0, .logc = -0x1.1f3b9f879a000p-3 },
    .{ .invc = 0x1.2539d838ff5bdp+0, .logc = -0x1.160c8252ca000p-3 },
    .{ .invc = 0x1.23eb7aac9083bp+0, .logc = -0x1.0ce7f57f72000p-3 },
    .{ .invc = 0x1.22a012ba940b6p+0, .logc = -0x1.03cdc49fea000p-3 },
    .{ .invc = 0x1.2157996cc4132p+0, .logc = -0x1.f57bdbc4b8000p-4 },
    .{ .invc = 0x1.201201dd2fc9bp+0, .logc = -0x1.e370896404000p-4 },
    .{ .invc = 0x1.1ecf4494d480bp+0, .logc = -0x1.d17983ef94000p-4 },
    .{ .invc = 0x1.1d8f5528f6569p+0, .logc = -0x1.bf9674ed8a000p-4 },
    .{ .invc = 0x1.1c52311577e7cp+0, .logc = -0x1.adc79202f6000p-4 },
    .{ .invc = 0x1.1b17c74cb26e9p+0, .logc = -0x1.9c0c3e7288000p-4 },
    .{ .invc = 0x1.19e010c2c1ab6p+0, .logc = -0x1.8a646b372c000p-4 },
    .{ .invc = 0x1.18ab07bb670bdp+0, .logc = -0x1.78d01b3ac0000p-4 },
    .{ .invc = 0x1.1778a25efbcb6p+0, .logc = -0x1.674f145380000p-4 },
    .{ .invc = 0x1.1648d354c31dap+0, .logc = -0x1.55e0e6d878000p-4 },
    .{ .invc = 0x1.151b990275fddp+0, .logc = -0x1.4485cdea1e000p-4 },
    .{ .invc = 0x1.13f0ea432d24cp+0, .logc = -0x1.333d94d6aa000p-4 },
    .{ .invc = 0x1.12c8b7210f9dap+0, .logc = -0x1.22079f8c56000p-4 },
    .{ .invc = 0x1.11a3028ecb531p+0, .logc = -0x1.10e4698622000p-4 },
    .{ .invc = 0x1.107fbda8434afp+0, .logc = -0x1.ffa6c6ad20000p-5 },
    .{ .invc = 0x1.0f5ee0f4e6bb3p+0, .logc = -0x1.dda8d4a774000p-5 },
    .{ .invc = 0x1.0e4065d2a9fcep+0, .logc = -0x1.bbcece4850000p-5 },
    .{ .invc = 0x1.0d244632ca521p+0, .logc = -0x1.9a1894012c000p-5 },
    .{ .invc = 0x1.0c0a77ce2981ap+0, .logc = -0x1.788583302c000p-5 },
    .{ .invc = 0x1.0af2f83c636d1p+0, .logc = -0x1.5715e67d68000p-5 },
    .{ .invc = 0x1.09ddb98a01339p+0, .logc = -0x1.35c8a49658000p-5 },
    .{ .invc = 0x1.08cabaf52e7dfp+0, .logc = -0x1.149e364154000p-5 },
    .{ .invc = 0x1.07b9f2f4e28fbp+0, .logc = -0x1.e72c082eb8000p-6 },
    .{ .invc = 0x1.06ab58c358f19p+0, .logc = -0x1.a55f152528000p-6 },
    .{ .invc = 0x1.059eea5ecf92cp+0, .logc = -0x1.63d62cf818000p-6 },
    .{ .invc = 0x1.04949cdd12c90p+0, .logc = -0x1.228fb8caa0000p-6 },
    .{ .invc = 0x1.038c6c6f0ada9p+0, .logc = -0x1.c317b20f90000p-7 },
    .{ .invc = 0x1.02865137932a9p+0, .logc = -0x1.419355daa0000p-7 },
    .{ .invc = 0x1.0182427ea7348p+0, .logc = -0x1.81203c2ec0000p-8 },
    .{ .invc = 0x1.008040614b195p+0, .logc = -0x1.0040979240000p-9 },
    .{ .invc = 0x1.fe01ff726fa1ap-1, .logc = 0x1.feff384900000p-9 },
    .{ .invc = 0x1.fa11cc261ea74p-1, .logc = 0x1.7dc41353d0000p-7 },
    .{ .invc = 0x1.f6310b081992ep-1, .logc = 0x1.3cea3c4c28000p-6 },
    .{ .invc = 0x1.f25f63ceeadcdp-1, .logc = 0x1.b9fc114890000p-6 },
    .{ .invc = 0x1.ee9c8039113e7p-1, .logc = 0x1.1b0d8ce110000p-5 },
    .{ .invc = 0x1.eae8078cbb1abp-1, .logc = 0x1.58a5bd001c000p-5 },
    .{ .invc = 0x1.e741aa29d0c9bp-1, .logc = 0x1.95c8340d88000p-5 },
    .{ .invc = 0x1.e3a91830a99b5p-1, .logc = 0x1.d276aef578000p-5 },
    .{ .invc = 0x1.e01e009609a56p-1, .logc = 0x1.07598e598c000p-4 },
    .{ .invc = 0x1.dca01e577bb98p-1, .logc = 0x1.253f5e30d2000p-4 },
    .{ .invc = 0x1.d92f20b7c9103p-1, .logc = 0x1.42edd8b380000p-4 },
    .{ .invc = 0x1.d5cac66fb5ccep-1, .logc = 0x1.606598757c000p-4 },
    .{ .invc = 0x1.d272caa5ede9dp-1, .logc = 0x1.7da76356a0000p-4 },
    .{ .invc = 0x1.cf26e3e6b2ccdp-1, .logc = 0x1.9ab434e1c6000p-4 },
    .{ .invc = 0x1.cbe6da2a77902p-1, .logc = 0x1.b78c7bb0d6000p-4 },
    .{ .invc = 0x1.c8b266d37086dp-1, .logc = 0x1.d431332e72000p-4 },
    .{ .invc = 0x1.c5894bd5d5804p-1, .logc = 0x1.f0a3171de6000p-4 },
    .{ .invc = 0x1.c26b533bb9f8cp-1, .logc = 0x1.067152b914000p-3 },
    .{ .invc = 0x1.bf583eeece73fp-1, .logc = 0x1.147858292b000p-3 },
    .{ .invc = 0x1.bc4fd75db96c1p-1, .logc = 0x1.2266ecdca3000p-3 },
    .{ .invc = 0x1.b951e0c864a28p-1, .logc = 0x1.303d7a6c55000p-3 },
    .{ .invc = 0x1.b65e2c5ef3e2cp-1, .logc = 0x1.3dfc33c331000p-3 },
    .{ .invc = 0x1.b374867c9888bp-1, .logc = 0x1.4ba366b7a8000p-3 },
    .{ .invc = 0x1.b094b211d304ap-1, .logc = 0x1.5933928d1f000p-3 },
    .{ .invc = 0x1.adbe885f2ef7ep-1, .logc = 0x1.66acd2418f000p-3 },
    .{ .invc = 0x1.aaf1d31603da2p-1, .logc = 0x1.740f8ec669000p-3 },
    .{ .invc = 0x1.a82e63fd358a7p-1, .logc = 0x1.815c0f51af000p-3 },
    .{ .invc = 0x1.a5740ef09738bp-1, .logc = 0x1.8e92954f68000p-3 },
    .{ .invc = 0x1.a2c2a90ab4b27p-1, .logc = 0x1.9bb3602f84000p-3 },
    .{ .invc = 0x1.a01a01393f2d1p-1, .logc = 0x1.a8bed1c2c0000p-3 },
    .{ .invc = 0x1.9d79f24db3c1bp-1, .logc = 0x1.b5b515c01d000p-3 },
    .{ .invc = 0x1.9ae2505c7b190p-1, .logc = 0x1.c2967ccbcc000p-3 },
    .{ .invc = 0x1.9852ef297ce2fp-1, .logc = 0x1.cf635d5486000p-3 },
    .{ .invc = 0x1.95cbaeea44b75p-1, .logc = 0x1.dc1bd3446c000p-3 },
    .{ .invc = 0x1.934c69de74838p-1, .logc = 0x1.e8c01b8cfe000p-3 },
    .{ .invc = 0x1.90d4f2f6752e6p-1, .logc = 0x1.f5509c0179000p-3 },
    .{ .invc = 0x1.8e6528effd79dp-1, .logc = 0x1.00e6c121fb800p-2 },
    .{ .invc = 0x1.8bfce9fcc007cp-1, .logc = 0x1.071b80e93d000p-2 },
    .{ .invc = 0x1.899c0dabec30ep-1, .logc = 0x1.0d46b9e867000p-2 },
    .{ .invc = 0x1.87427aa2317fbp-1, .logc = 0x1.13687334bd000p-2 },
    .{ .invc = 0x1.84f00acb39a08p-1, .logc = 0x1.1980d67234800p-2 },
    .{ .invc = 0x1.82a49e8653e55p-1, .logc = 0x1.1f8ffe0cc8000p-2 },
    .{ .invc = 0x1.8060195f40260p-1, .logc = 0x1.2595fd7636800p-2 },
    .{ .invc = 0x1.7e22563e0a329p-1, .logc = 0x1.2b9300914a800p-2 },
    .{ .invc = 0x1.7beb377dcb5adp-1, .logc = 0x1.3187210436000p-2 },
    .{ .invc = 0x1.79baa679725c2p-1, .logc = 0x1.377266dec1800p-2 },
    .{ .invc = 0x1.77907f2170657p-1, .logc = 0x1.3d54ffbaf3000p-2 },
    .{ .invc = 0x1.756cadbd6130cp-1, .logc = 0x1.432eee32fe000p-2 },
};

const LOG_C = [128]struct { chi: f64, clo: f64 }{
    .{ .chi = 0x1.61000014fb66bp-1, .clo = 0x1.e026c91425b3cp-56 },
    .{ .chi = 0x1.63000034db495p-1, .clo = 0x1.dbfea48005d41p-55 },
    .{ .chi = 0x1.650000d94d478p-1, .clo = 0x1.e7fa786d6a5b7p-55 },
    .{ .chi = 0x1.67000074e6fadp-1, .clo = 0x1.1fcea6b54254cp-57 },
    .{ .chi = 0x1.68ffffedf0faep-1, .clo = -0x1.c7e274c590efdp-56 },
    .{ .chi = 0x1.6b0000763c5bcp-1, .clo = -0x1.ac16848dcda01p-55 },
    .{ .chi = 0x1.6d0001e5cc1f6p-1, .clo = 0x1.33f1c9d499311p-55 },
    .{ .chi = 0x1.6efffeb05f63ep-1, .clo = -0x1.e80041ae22d53p-56 },
    .{ .chi = 0x1.710000e86978p-1, .clo = 0x1.bff6671097952p-56 },
    .{ .chi = 0x1.72ffffc67e912p-1, .clo = 0x1.c00e226bd8724p-55 },
    .{ .chi = 0x1.74fffdf81116ap-1, .clo = -0x1.e02916ef101d2p-57 },
    .{ .chi = 0x1.770000f679c9p-1, .clo = -0x1.7fc71cd549c74p-57 },
    .{ .chi = 0x1.78ffffa7ec835p-1, .clo = 0x1.1bec19ef50483p-55 },
    .{ .chi = 0x1.7affffe20c2e6p-1, .clo = -0x1.07e1729cc6465p-56 },
    .{ .chi = 0x1.7cfffed3fc9p-1, .clo = -0x1.08072087b8b1cp-55 },
    .{ .chi = 0x1.7efffe9261a76p-1, .clo = 0x1.dc0286d9df9aep-55 },
    .{ .chi = 0x1.81000049ca3e8p-1, .clo = 0x1.97fd251e54c33p-55 },
    .{ .chi = 0x1.8300017932c8fp-1, .clo = -0x1.afee9b630f381p-55 },
    .{ .chi = 0x1.850000633739cp-1, .clo = 0x1.9bfbf6b6535bcp-55 },
    .{ .chi = 0x1.87000204289c6p-1, .clo = -0x1.bbf65f3117b75p-55 },
    .{ .chi = 0x1.88fffebf57904p-1, .clo = -0x1.9006ea23dcb57p-55 },
    .{ .chi = 0x1.8b00022bc04dfp-1, .clo = -0x1.d00df38e04b0ap-56 },
    .{ .chi = 0x1.8cfffe50c1b8ap-1, .clo = -0x1.8007146ff9f05p-55 },
    .{ .chi = 0x1.8effffc918e43p-1, .clo = 0x1.3817bd07a7038p-55 },
    .{ .chi = 0x1.910001efa5fc7p-1, .clo = 0x1.93e9176dfb403p-55 },
    .{ .chi = 0x1.9300013467bb9p-1, .clo = 0x1.f804e4b980276p-56 },
    .{ .chi = 0x1.94fffe6ee076fp-1, .clo = -0x1.f7ef0d9ff622ep-55 },
    .{ .chi = 0x1.96fffde3c12d1p-1, .clo = -0x1.082aa962638bap-56 },
    .{ .chi = 0x1.98ffff4458a0dp-1, .clo = -0x1.7801b9164a8efp-55 },
    .{ .chi = 0x1.9afffdd982e3ep-1, .clo = -0x1.740e08a5a9337p-55 },
    .{ .chi = 0x1.9cfffed49fb66p-1, .clo = 0x1.fce08c19bep-60 },
    .{ .chi = 0x1.9f00020f19c51p-1, .clo = -0x1.a3faa27885b0ap-55 },
    .{ .chi = 0x1.a10001145b006p-1, .clo = 0x1.4ff489958da56p-56 },
    .{ .chi = 0x1.a300007bbf6fap-1, .clo = 0x1.cbeab8a2b6d18p-55 },
    .{ .chi = 0x1.a500010971d79p-1, .clo = 0x1.8fecadd78793p-55 },
    .{ .chi = 0x1.a70001df52e48p-1, .clo = -0x1.f41763dd8abdbp-55 },
    .{ .chi = 0x1.a90001c593352p-1, .clo = -0x1.ebf0284c27612p-55 },
    .{ .chi = 0x1.ab0002a4f3e4bp-1, .clo = -0x1.9fd043cff3f5fp-57 },
    .{ .chi = 0x1.acfffd7ae1ed1p-1, .clo = -0x1.23ee7129070b4p-55 },
    .{ .chi = 0x1.aefffee510478p-1, .clo = 0x1.a063ee00edea3p-57 },
    .{ .chi = 0x1.b0fffdb650d5bp-1, .clo = 0x1.a06c8381f0ab9p-58 },
    .{ .chi = 0x1.b2ffffeaaca57p-1, .clo = -0x1.9011e74233c1dp-56 },
    .{ .chi = 0x1.b4fffd995badcp-1, .clo = -0x1.9ff1068862a9fp-56 },
    .{ .chi = 0x1.b7000249e659cp-1, .clo = 0x1.aff45d0864f3ep-55 },
    .{ .chi = 0x1.b8ffff987164p-1, .clo = 0x1.cfe7796c2c3f9p-56 },
    .{ .chi = 0x1.bafffd204cb4fp-1, .clo = -0x1.3ff27eef22bc4p-57 },
    .{ .chi = 0x1.bcfffd2415c45p-1, .clo = -0x1.cffb7ee3bea21p-57 },
    .{ .chi = 0x1.beffff86309dfp-1, .clo = -0x1.14103972e0b5cp-55 },
    .{ .chi = 0x1.c0fffe1b57653p-1, .clo = 0x1.bc16494b76a19p-55 },
    .{ .chi = 0x1.c2ffff1fa57e3p-1, .clo = -0x1.4feef8d30c6edp-57 },
    .{ .chi = 0x1.c4fffdcbfe424p-1, .clo = -0x1.43f68bcec4775p-55 },
    .{ .chi = 0x1.c6fffed54b9f7p-1, .clo = 0x1.47ea3f053e0ecp-55 },
    .{ .chi = 0x1.c8fffeb998fd5p-1, .clo = 0x1.383068df992f1p-56 },
    .{ .chi = 0x1.cb0002125219ap-1, .clo = -0x1.8fd8e64180e04p-57 },
    .{ .chi = 0x1.ccfffdd94469cp-1, .clo = 0x1.e7ebe1cc7ea72p-55 },
    .{ .chi = 0x1.cefffeafdc476p-1, .clo = 0x1.ebe39ad9f88fep-55 },
    .{ .chi = 0x1.d1000169af82bp-1, .clo = 0x1.57d91a8b95a71p-56 },
    .{ .chi = 0x1.d30000d0ff71dp-1, .clo = 0x1.9c1906970c7dap-55 },
    .{ .chi = 0x1.d4fffea790fc4p-1, .clo = -0x1.80e37c558fe0cp-58 },
    .{ .chi = 0x1.d70002edc87e5p-1, .clo = -0x1.f80d64dc10f44p-56 },
    .{ .chi = 0x1.d900021dc82aap-1, .clo = -0x1.47c8f94fd5c5cp-56 },
    .{ .chi = 0x1.dafffd86b0283p-1, .clo = 0x1.c7f1dc521617ep-55 },
    .{ .chi = 0x1.dd000296c4739p-1, .clo = 0x1.8019eb2ffb153p-55 },
    .{ .chi = 0x1.defffe54490f5p-1, .clo = 0x1.e00d2c652cc89p-57 },
    .{ .chi = 0x1.e0fffcdabf694p-1, .clo = -0x1.f8340202d69d2p-56 },
    .{ .chi = 0x1.e2fffdb52c8ddp-1, .clo = 0x1.b00c1ca1b0864p-56 },
    .{ .chi = 0x1.e4ffff24216efp-1, .clo = 0x1.2ffa8b094ab51p-56 },
    .{ .chi = 0x1.e6fffe88a5e11p-1, .clo = -0x1.7f673b1efbe59p-58 },
    .{ .chi = 0x1.e9000119eff0dp-1, .clo = -0x1.4808d5e0bc801p-55 },
    .{ .chi = 0x1.eafffdfa51744p-1, .clo = 0x1.80006d54320b5p-56 },
    .{ .chi = 0x1.ed0001a127fa1p-1, .clo = -0x1.002f860565c92p-58 },
    .{ .chi = 0x1.ef00007babcc4p-1, .clo = -0x1.540445d35e611p-55 },
    .{ .chi = 0x1.f0ffff57a8d02p-1, .clo = -0x1.ffb3139ef9105p-59 },
    .{ .chi = 0x1.f30001ee58ac7p-1, .clo = 0x1.a81acf2731155p-55 },
    .{ .chi = 0x1.f4ffff5823494p-1, .clo = 0x1.a3f41d4d7c743p-55 },
    .{ .chi = 0x1.f6ffffca94c6bp-1, .clo = -0x1.202f41c987875p-57 },
    .{ .chi = 0x1.f8fffe1f9c441p-1, .clo = 0x1.77dd1f477e74bp-56 },
    .{ .chi = 0x1.fafffd2e0e37ep-1, .clo = -0x1.f01199a7ca331p-57 },
    .{ .chi = 0x1.fd0001c77e49ep-1, .clo = 0x1.181ee4bceacb1p-56 },
    .{ .chi = 0x1.feffff7e0c331p-1, .clo = -0x1.e05370170875ap-57 },
    .{ .chi = 0x1.00ffff465606ep+0, .clo = -0x1.a7ead491c0adap-55 },
    .{ .chi = 0x1.02ffff3867a58p+0, .clo = -0x1.77f69c3fcb2ep-54 },
    .{ .chi = 0x1.04ffffdfc0d17p+0, .clo = 0x1.7bffe34cb945bp-54 },
    .{ .chi = 0x1.0700003cd4d82p+0, .clo = 0x1.20083c0e456cbp-55 },
    .{ .chi = 0x1.08ffff9f2cbe8p+0, .clo = -0x1.dffdfbe37751ap-57 },
    .{ .chi = 0x1.0b000010cda65p+0, .clo = -0x1.13f7faee626ebp-54 },
    .{ .chi = 0x1.0d00001a4d338p+0, .clo = 0x1.07dfa79489ff7p-55 },
    .{ .chi = 0x1.0effffadafdfdp+0, .clo = -0x1.7040570d66bcp-56 },
    .{ .chi = 0x1.110000bbafd96p+0, .clo = 0x1.e80d4846d0b62p-55 },
    .{ .chi = 0x1.12ffffae5f45dp+0, .clo = 0x1.dbffa64fd36efp-54 },
    .{ .chi = 0x1.150000dd59ad9p+0, .clo = 0x1.a0077701250aep-54 },
    .{ .chi = 0x1.170000f21559ap+0, .clo = 0x1.dfdf9e2e3deeep-55 },
    .{ .chi = 0x1.18ffffc275426p+0, .clo = 0x1.10030dc3b7273p-54 },
    .{ .chi = 0x1.1b000123d3c59p+0, .clo = 0x1.97f7980030188p-54 },
    .{ .chi = 0x1.1cffff8299eb7p+0, .clo = -0x1.5f932ab9f8c67p-57 },
    .{ .chi = 0x1.1effff48ad4p+0, .clo = 0x1.37fbf9da75bebp-54 },
    .{ .chi = 0x1.210000c8b86a4p+0, .clo = 0x1.f806b91fd5b22p-54 },
    .{ .chi = 0x1.2300003854303p+0, .clo = 0x1.3ffc2eb9fbf33p-54 },
    .{ .chi = 0x1.24fffffbcf684p+0, .clo = 0x1.601e77e2e2e72p-56 },
    .{ .chi = 0x1.26ffff52921d9p+0, .clo = 0x1.ffcbb767f0c61p-56 },
    .{ .chi = 0x1.2900014933a3cp+0, .clo = -0x1.202ca3c02412bp-56 },
    .{ .chi = 0x1.2b00014556313p+0, .clo = -0x1.2808233f21f02p-54 },
    .{ .chi = 0x1.2cfffebfe523bp+0, .clo = -0x1.8ff7e384fdcf2p-55 },
    .{ .chi = 0x1.2f0000bb8ad96p+0, .clo = -0x1.5ff51503041c5p-55 },
    .{ .chi = 0x1.30ffffb7ae2afp+0, .clo = -0x1.10071885e289dp-55 },
    .{ .chi = 0x1.32ffffeac5f7fp+0, .clo = -0x1.1ff5d3fb7b715p-54 },
    .{ .chi = 0x1.350000ca66756p+0, .clo = 0x1.57f82228b82bdp-54 },
    .{ .chi = 0x1.3700011fbf721p+0, .clo = 0x1.000bac40dd5ccp-55 },
    .{ .chi = 0x1.38ffff9592fb9p+0, .clo = -0x1.43f9d2db2a751p-54 },
    .{ .chi = 0x1.3b00004ddd242p+0, .clo = 0x1.57f6b707638e1p-55 },
    .{ .chi = 0x1.3cffff5b2c957p+0, .clo = 0x1.a023a10bf1231p-56 },
    .{ .chi = 0x1.3efffeab0b418p+0, .clo = 0x1.87f6d66b152bp-54 },
    .{ .chi = 0x1.410001532aff4p+0, .clo = 0x1.7f8375f198524p-57 },
    .{ .chi = 0x1.4300017478b29p+0, .clo = 0x1.301e672dc5143p-55 },
    .{ .chi = 0x1.44fffe795b463p+0, .clo = 0x1.9ff69b8b2895ap-55 },
    .{ .chi = 0x1.46fffe80475ep+0, .clo = -0x1.5c0b19bc2f254p-54 },
    .{ .chi = 0x1.48fffef6fc1e7p+0, .clo = 0x1.b4009f23a2a72p-54 },
    .{ .chi = 0x1.4afffe5bea704p+0, .clo = -0x1.4ffb7bf0d7d45p-54 },
    .{ .chi = 0x1.4d000171027dep+0, .clo = -0x1.9c06471dc6a3dp-54 },
    .{ .chi = 0x1.4f0000ff03ee2p+0, .clo = 0x1.77f890b85531cp-54 },
    .{ .chi = 0x1.5100012dc4bd1p+0, .clo = 0x1.004657166a436p-57 },
    .{ .chi = 0x1.530001605277ap+0, .clo = -0x1.6bfcece233209p-54 },
    .{ .chi = 0x1.54fffecdb704cp+0, .clo = -0x1.902720505a1d7p-55 },
    .{ .chi = 0x1.56fffef5f54a9p+0, .clo = 0x1.bbfe60ec96412p-54 },
    .{ .chi = 0x1.5900017e61012p+0, .clo = 0x1.87ec581afef9p-55 },
    .{ .chi = 0x1.5b00003c93e92p+0, .clo = -0x1.f41080abf0ccp-54 },
    .{ .chi = 0x1.5d0001d4919bcp+0, .clo = -0x1.8812afb254729p-54 },
    .{ .chi = 0x1.5efffe7b87a89p+0, .clo = -0x1.47eb780ed6904p-54 },
};

// musl's pow.c, the paths without FMA

const LN2HI: f64 = 0x1.62e42fefa3800p-1;
const LN2LO: f64 = 0x1.ef35793c76730p-45;
// scaled to match the scaling during evaluation
const A = [7]f64{
    -0x1p-1,
    0x1.555555555556p-2 * -2,
    -0x1.0000000000006p-2 * -2,
    0x1.999999959554ep-3 * 4,
    -0x1.555555529a47ap-3 * 4,
    0x1.2495b9b4845e9p-3 * -8,
    -0x1.0002b8b263fc3p-3 * -8,
};
const POW_LOG_TABLE_BITS = 7;
const OFF: u64 = 0x3fe6955500000000;

// top 12 bits of a double (sign and exponent bits)
fn top12(x: f64) u32 {
    return @intCast(bits(x) >> 52);
}

// y+tail = log(x), ix being the bits of x, normalized in the subnormal range with the sign bit for the exponent
fn logInline(ix: u64, tail: *f64) f64 {
    // x = 2^k z; where z is in range [OFF,2*OFF) and exact
    const tmp = ix -% OFF;
    const i: usize = @intCast((tmp >> (52 - POW_LOG_TABLE_BITS)) % (1 << POW_LOG_TABLE_BITS));
    const k = @as(i64, @bitCast(tmp)) >> 52; // arithmetic shift
    const iz = ix -% (tmp & (0xfff << 52));
    const z: f64 = @bitCast(iz);
    const kd: f64 = @floatFromInt(k);

    // log(x) = k*Ln2 + log(c) + log1p(z/c-1)
    const invc: f64 = @bitCast(POW_LOG[i][0]);
    const logc: f64 = @bitCast(POW_LOG[i][1]);
    const logctail: f64 = @bitCast(POW_LOG[i][2]);

    // split z such that rhi, rlo and rhi*rhi are exact and |rlo| <= |r|
    const zhi: f64 = @bitCast((iz +% (1 << 31)) & (~@as(u64, 0) << 32));
    const zlo = z - zhi;
    const rhi = zhi * invc - 1.0;
    const rlo = zlo * invc;
    const r = rhi + rlo;

    // k*Ln2 + log(c) + r
    const t1 = kd * LN2HI + logc;
    const t2 = t1 + r;
    const lo1 = kd * LN2LO + logctail;
    const lo2 = t1 - t2 + r;

    const ar = A[0] * r; // A[0] = -0.5
    const ar2 = r * ar;
    const ar3 = r * ar2;
    // k*Ln2 + log(c) + r + A[0]*r*r
    const arhi = A[0] * rhi;
    const arhi2 = rhi * arhi;
    const hi = t2 + arhi2;
    const lo3 = rlo * (ar + arhi);
    const lo4 = t2 - hi + arhi2;
    // p = log1p(r) - r - A[0]*r*r
    const p = (ar3 * (A[1] + r * A[2] + ar2 * (A[3] + r * A[4] + ar2 * (A[5] + r * A[6]))));
    const lo = lo1 + lo2 + lo3 + lo4 + p;
    const y = hi + lo;
    tail.* = hi - y + lo;
    return y;
}

const EXP_TABLE_BITS = 7;
const N = 1 << EXP_TABLE_BITS;
const INVLN2N: f64 = 0x1.71547652b82fep0 * N;
const NEGLN2HIN: f64 = -0x1.62e42fefa0000p-8;
const NEGLN2LON: f64 = -0x1.cf79abc9e3b3ap-47;
const SHIFT: f64 = 0x1.8p52;
const SIGN_BIAS = 0x800 << EXP_TABLE_BITS;

// __math_oflow is y = 0x1p769, __math_uflow is y = 0x1p-767
fn xflow(sign: u32, y: f64) f64 {
    return (if (sign != 0) -y else y) * y;
}

// scale*(1+tmp) where it may overflow or underflow: sbits is scale with an exponent that may have
// overflown into the sign bit, ki the k of the reduction (positive: may overflow, negative: underflow)
fn specialcase(tmp: f64, sbits_: u64, ki: u64) f64 {
    var sbits = sbits_;
    if ((ki & 0x80000000) == 0) {
        // k > 0, the exponent of scale might have overflowed by <= 460
        sbits -%= 1009 << 52;
        const scale: f64 = @bitCast(sbits);
        return 0x1p1009 * (scale + scale * tmp);
    }
    // k < 0, need special care in the subnormal range
    sbits +%= 1022 << 52;
    // note: sbits is signed scale
    const scale: f64 = @bitCast(sbits);
    var y = scale + scale * tmp;
    if (@abs(y) < 1.0) {
        // round y to the right precision before scaling it into the subnormal range
        var one: f64 = 1.0;
        if (y < 0.0) one = -1.0;
        var lo = scale - y + scale * tmp;
        const hi = one + y;
        lo = one - hi + y + lo;
        y = (hi + lo) - one;
        // fix the sign of 0
        if (y == 0.0) y = @bitCast(sbits & 0x8000000000000000);
    }
    return 0x1p-1022 * y;
}

// sign*exp(x+xtail) where |xtail| < 2^-8/N and |xtail| <= |x|, sign_bias is SIGN_BIAS (-1) or 0 (1)
fn expInline(x: f64, xtail: f64, sign_bias: u32) f64 {
    const C2: f64 = 0x1.ffffffffffdbdp-2;
    const C3: f64 = 0x1.555555555543cp-3;
    const C4: f64 = 0x1.55555cf172b91p-5;
    const C5: f64 = 0x1.1111167a4d017p-7;

    var abstop = top12(x) & 0x7ff;
    if (abstop -% top12(0x1p-54) >= top12(512.0) - top12(0x1p-54)) {
        if (abstop -% top12(0x1p-54) >= 0x80000000) {
            // avoid spurious underflow for tiny x
            const one = 1.0 + x;
            return if (sign_bias != 0) -one else one;
        }
        if (abstop >= top12(1024.0)) {
            // note: inf and nan are already handled
            return if (bits(x) >> 63 != 0) xflow(sign_bias, 0x1p-767) else xflow(sign_bias, 0x1p769);
        }
        // large x is special cased below
        abstop = 0;
    }

    // exp(x) = 2^(k/N) * exp(r), with exp(r) in [2^(-1/2N),2^(1/2N)]
    // x = ln2/N*k + r, with int k and r in [-ln2/2N, ln2/2N]
    const z = INVLN2N * x;
    var kd = z + SHIFT;
    const ki = bits(kd);
    kd -= SHIFT;
    var r = x + kd * NEGLN2HIN + kd * NEGLN2LON;
    // the code assumes 2^-200 < |xtail| < 2^-8/N
    r += xtail;
    // 2^(k/N) ~= scale * (1 + tail)
    const idx: usize = @intCast(2 * (ki % N));
    const top = (ki +% sign_bias) << (52 - EXP_TABLE_BITS);
    const tail: f64 = @bitCast(EXP[idx]);
    // this is only a valid scale when -1023*N < k < 1024*N
    const sbits = EXP[idx + 1] +% top;
    // exp(x) = 2^(k/N) * exp(r) ~= scale + scale * (tail + exp(r) - 1)
    const r2 = r * r;
    const tmp = tail + r + r2 * (C2 + r * C3) + r2 * r2 * (C4 + r * C5);
    if (abstop == 0) return specialcase(tmp, sbits, ki);
    const scale: f64 = @bitCast(sbits);
    return scale + scale * tmp;
}

// 0 if not int, 1 if odd int, 2 if even int, of the bits of a non-zero finite value
fn checkint(iy: u64) u2 {
    const e: u32 = @intCast(iy >> 52 & 0x7ff);
    if (e < 0x3ff) return 0;
    if (e > 0x3ff + 52) return 2;
    const unit = @as(u64, 1) << @intCast(0x3ff + 52 - e);
    if (iy & (unit - 1) != 0) return 0;
    if (iy & unit != 0) return 1;
    return 2;
}

// whether i is the bits of 0, infinity or nan
fn zeroinfnan(i: u64) bool {
    return 2 *% i -% 1 >= 2 * INF - 1;
}

pub fn pow(x: f64, y: f64) f64 {
    var sign_bias: u32 = 0;
    var ix = bits(x);
    const iy = bits(y);
    var topx = top12(x);
    const topy = top12(y);
    if (topx -% 0x001 >= 0x7ff - 0x001 or (topy & 0x7ff) -% 0x3be >= 0x43e - 0x3be) {
        // special cases: (x < 0x1p-126 or inf or nan) or (|y| < 0x1p-65 or |y| >= 0x1p63 or nan)
        if (zeroinfnan(iy)) {
            if (2 *% iy == 0) return 1.0;
            if (ix == ONE) return 1.0;
            if (2 *% ix > 2 * INF or 2 *% iy > 2 * INF) return x + y;
            if (2 *% ix == 2 * ONE) return 1.0;
            // |x|<1 && y==inf or |x|>1 && y==-inf
            if ((2 *% ix < 2 * ONE) == (iy >> 63 == 0)) return 0.0;
            return y * y;
        }
        if (zeroinfnan(ix)) {
            var x2 = x * x;
            if (ix >> 63 != 0 and checkint(iy) == 1) x2 = -x2;
            return if (iy >> 63 != 0) 1 / x2 else x2;
        }
        // here x and y are non-zero finite
        if (ix >> 63 != 0) {
            // finite x < 0
            const yint = checkint(iy);
            if (yint == 0) return (x - x) / (x - x);
            if (yint == 1) sign_bias = SIGN_BIAS;
            ix &= ABS;
            topx &= 0x7ff;
        }
        if ((topy & 0x7ff) -% 0x3be >= 0x43e - 0x3be) {
            // note: sign_bias == 0 here because y is not odd
            if (ix == ONE) return 1.0;
            // |y| < 2^-65, x^y ~= 1 + y*log(x)
            if ((topy & 0x7ff) < 0x3be) return if (ix > ONE) 1.0 + y else 1.0 - y;
            return if ((ix > ONE) == (topy < 0x800)) xflow(0, 0x1p769) else xflow(0, 0x1p-767);
        }
        if (topx == 0) {
            // normalize subnormal x so exponent becomes negative
            ix = bits(x * 0x1p52);
            ix &= ABS;
            ix -%= 52 << 52;
        }
    }

    var lo: f64 = undefined;
    const hi = logInline(ix, &lo);
    const yhi: f64 = @bitCast(iy & (~@as(u64, 0) << 27));
    const ylo = y - yhi;
    const lhi: f64 = @bitCast(bits(hi) & (~@as(u64, 0) << 27));
    const llo = hi - lhi + lo;
    const ehi = yhi * lhi;
    const elo = ylo * lhi + y * llo; // |elo| < |ehi| * 2^-25
    return expInline(ehi, elo, sign_bias);
}

// pow_data.c: invc, logc and logctail of each subinterval of [0x1.69555p-1, 0x1.69555p0]
const POW_LOG = [128][3]u64{
    .{ 0x3ff6a00000000000, 0xbfd62c82f2b9c800, 0x3cfab42428375680 },
    .{ 0x3ff6800000000000, 0xbfd5d1bdbf580800, 0xbd1ca508d8e0f720 },
    .{ 0x3ff6600000000000, 0xbfd5767717455800, 0xbd2362a4d5b6506d },
    .{ 0x3ff6400000000000, 0xbfd51aad872df800, 0xbce684e49eb067d5 },
    .{ 0x3ff6200000000000, 0xbfd4be5f95777800, 0xbd041b6993293ee0 },
    .{ 0x3ff6000000000000, 0xbfd4618bc21c6000, 0x3d13d82f484c84cc },
    .{ 0x3ff5e00000000000, 0xbfd404308686a800, 0x3cdc42f3ed820b3a },
    .{ 0x3ff5c00000000000, 0xbfd3a64c55694800, 0x3d20b1c686519460 },
    .{ 0x3ff5a00000000000, 0xbfd347dd9a988000, 0x3d25594dd4c58092 },
    .{ 0x3ff5800000000000, 0xbfd2e8e2bae12000, 0x3d267b1e99b72bd8 },
    .{ 0x3ff5600000000000, 0xbfd2895a13de8800, 0x3d15ca14b6cfb03f },
    .{ 0x3ff5600000000000, 0xbfd2895a13de8800, 0x3d15ca14b6cfb03f },
    .{ 0x3ff5400000000000, 0xbfd22941fbcf7800, 0xbd165a242853da76 },
    .{ 0x3ff5200000000000, 0xbfd1c898c1699800, 0xbd1fafbc68e75404 },
    .{ 0x3ff5000000000000, 0xbfd1675cababa800, 0x3d1f1fc63382a8f0 },
    .{ 0x3ff4e00000000000, 0xbfd1058bf9ae4800, 0xbd26a8c4fd055a66 },
    .{ 0x3ff4c00000000000, 0xbfd0a324e2739000, 0xbd0c6bee7ef4030e },
    .{ 0x3ff4a00000000000, 0xbfd0402594b4d000, 0xbcf036b89ef42d7f },
    .{ 0x3ff4a00000000000, 0xbfd0402594b4d000, 0xbcf036b89ef42d7f },
    .{ 0x3ff4800000000000, 0xbfcfb9186d5e4000, 0x3d0d572aab993c87 },
    .{ 0x3ff4600000000000, 0xbfcef0adcbdc6000, 0x3d2b26b79c86af24 },
    .{ 0x3ff4400000000000, 0xbfce27076e2af000, 0xbd172f4f543fff10 },
    .{ 0x3ff4200000000000, 0xbfcd5c216b4fc000, 0x3d21ba91bbca681b },
    .{ 0x3ff4000000000000, 0xbfcc8ff7c79aa000, 0x3d27794f689f8434 },
    .{ 0x3ff4000000000000, 0xbfcc8ff7c79aa000, 0x3d27794f689f8434 },
    .{ 0x3ff3e00000000000, 0xbfcbc286742d9000, 0x3d194eb0318bb78f },
    .{ 0x3ff3c00000000000, 0xbfcaf3c94e80c000, 0x3cba4e633fcd9066 },
    .{ 0x3ff3a00000000000, 0xbfca23bc1fe2b000, 0xbd258c64dc46c1ea },
    .{ 0x3ff3a00000000000, 0xbfca23bc1fe2b000, 0xbd258c64dc46c1ea },
    .{ 0x3ff3800000000000, 0xbfc9525a9cf45000, 0xbd2ad1d904c1d4e3 },
    .{ 0x3ff3600000000000, 0xbfc87fa06520d000, 0x3d2bbdbf7fdbfa09 },
    .{ 0x3ff3400000000000, 0xbfc7ab890210e000, 0x3d2bdb9072534a58 },
    .{ 0x3ff3400000000000, 0xbfc7ab890210e000, 0x3d2bdb9072534a58 },
    .{ 0x3ff3200000000000, 0xbfc6d60fe719d000, 0xbd10e46aa3b2e266 },
    .{ 0x3ff3000000000000, 0xbfc5ff3070a79000, 0xbd1e9e439f105039 },
    .{ 0x3ff3000000000000, 0xbfc5ff3070a79000, 0xbd1e9e439f105039 },
    .{ 0x3ff2e00000000000, 0xbfc526e5e3a1b000, 0xbd20de8b90075b8f },
    .{ 0x3ff2c00000000000, 0xbfc44d2b6ccb8000, 0x3d170cc16135783c },
    .{ 0x3ff2c00000000000, 0xbfc44d2b6ccb8000, 0x3d170cc16135783c },
    .{ 0x3ff2a00000000000, 0xbfc371fc201e9000, 0x3cf178864d27543a },
    .{ 0x3ff2800000000000, 0xbfc29552f81ff000, 0xbd248d301771c408 },
    .{ 0x3ff2600000000000, 0xbfc1b72ad52f6000, 0xbd2e80a41811a396 },
    .{ 0x3ff2600000000000, 0xbfc1b72ad52f6000, 0xbd2e80a41811a396 },
    .{ 0x3ff2400000000000, 0xbfc0d77e7cd09000, 0x3d0a699688e85bf4 },
    .{ 0x3ff2400000000000, 0xbfc0d77e7cd09000, 0x3d0a699688e85bf4 },
    .{ 0x3ff2200000000000, 0xbfbfec9131dbe000, 0xbd2575545ca333f2 },
    .{ 0x3ff2000000000000, 0xbfbe27076e2b0000, 0x3d2a342c2af0003c },
    .{ 0x3ff2000000000000, 0xbfbe27076e2b0000, 0x3d2a342c2af0003c },
    .{ 0x3ff1e00000000000, 0xbfbc5e548f5bc000, 0xbd1d0c57585fbe06 },
    .{ 0x3ff1c00000000000, 0xbfba926d3a4ae000, 0x3d253935e85baac8 },
    .{ 0x3ff1c00000000000, 0xbfba926d3a4ae000, 0x3d253935e85baac8 },
    .{ 0x3ff1a00000000000, 0xbfb8c345d631a000, 0x3d137c294d2f5668 },
    .{ 0x3ff1a00000000000, 0xbfb8c345d631a000, 0x3d137c294d2f5668 },
    .{ 0x3ff1800000000000, 0xbfb6f0d28ae56000, 0xbd269737c93373da },
    .{ 0x3ff1600000000000, 0xbfb51b073f062000, 0x3d1f025b61c65e57 },
    .{ 0x3ff1600000000000, 0xbfb51b073f062000, 0x3d1f025b61c65e57 },
    .{ 0x3ff1400000000000, 0xbfb341d7961be000, 0x3d2c5edaccf913df },
    .{ 0x3ff1400000000000, 0xbfb341d7961be000, 0x3d2c5edaccf913df },
    .{ 0x3ff1200000000000, 0xbfb16536eea38000, 0x3d147c5e768fa309 },
    .{ 0x3ff1000000000000, 0xbfaf0a30c0118000, 0x3d2d599e83368e91 },
    .{ 0x3ff1000000000000, 0xbfaf0a30c0118000, 0x3d2d599e83368e91 },
    .{ 0x3ff0e00000000000, 0xbfab42dd71198000, 0x3d1c827ae5d6704c },
    .{ 0x3ff0e00000000000, 0xbfab42dd71198000, 0x3d1c827ae5d6704c },
    .{ 0x3ff0c00000000000, 0xbfa77458f632c000, 0xbd2cfc4634f2a1ee },
    .{ 0x3ff0c00000000000, 0xbfa77458f632c000, 0xbd2cfc4634f2a1ee },
    .{ 0x3ff0a00000000000, 0xbfa39e87b9fec000, 0x3cf502b7f526feaa },
    .{ 0x3ff0a00000000000, 0xbfa39e87b9fec000, 0x3cf502b7f526feaa },
    .{ 0x3ff0800000000000, 0xbf9f829b0e780000, 0xbd2980267c7e09e4 },
    .{ 0x3ff0800000000000, 0xbf9f829b0e780000, 0xbd2980267c7e09e4 },
    .{ 0x3ff0600000000000, 0xbf97b91b07d58000, 0xbd288d5493faa639 },
    .{ 0x3ff0400000000000, 0xbf8fc0a8b0fc0000, 0xbcdf1e7cf6d3a69c },
    .{ 0x3ff0400000000000, 0xbf8fc0a8b0fc0000, 0xbcdf1e7cf6d3a69c },
    .{ 0x3ff0200000000000, 0xbf7fe02a6b100000, 0xbd19e23f0dda40e4 },
    .{ 0x3ff0200000000000, 0xbf7fe02a6b100000, 0xbd19e23f0dda40e4 },
    .{ 0x3ff0000000000000, 0x0000000000000000, 0x0000000000000000 },
    .{ 0x3ff0000000000000, 0x0000000000000000, 0x0000000000000000 },
    .{ 0x3fefc00000000000, 0x3f80101575890000, 0xbd10c76b999d2be8 },
    .{ 0x3fef800000000000, 0x3f90205658938000, 0xbd23dc5b06e2f7d2 },
    .{ 0x3fef400000000000, 0x3f98492528c90000, 0xbd2aa0ba325a0c34 },
    .{ 0x3fef000000000000, 0x3fa0415d89e74000, 0x3d0111c05cf1d753 },
    .{ 0x3feec00000000000, 0x3fa466aed42e0000, 0xbd2c167375bdfd28 },
    .{ 0x3fee800000000000, 0x3fa894aa149fc000, 0xbd197995d05a267d },
    .{ 0x3fee400000000000, 0x3faccb73cdddc000, 0xbd1a68f247d82807 },
    .{ 0x3fee200000000000, 0x3faeea31c006c000, 0xbd0e113e4fc93b7b },
    .{ 0x3fede00000000000, 0x3fb1973bd1466000, 0xbd25325d560d9e9b },
    .{ 0x3feda00000000000, 0x3fb3bdf5a7d1e000, 0x3d2cc85ea5db4ed7 },
    .{ 0x3fed600000000000, 0x3fb5e95a4d97a000, 0xbd2c69063c5d1d1e },
    .{ 0x3fed400000000000, 0x3fb700d30aeac000, 0x3cec1e8da99ded32 },
    .{ 0x3fed000000000000, 0x3fb9335e5d594000, 0x3d23115c3abd47da },
    .{ 0x3fecc00000000000, 0x3fbb6ac88dad6000, 0xbd1390802bf768e5 },
    .{ 0x3feca00000000000, 0x3fbc885801bc4000, 0x3d2646d1c65aacd3 },
    .{ 0x3fec600000000000, 0x3fbec739830a2000, 0xbd2dc068afe645e0 },
    .{ 0x3fec400000000000, 0x3fbfe89139dbe000, 0xbd2534d64fa10afd },
    .{ 0x3fec000000000000, 0x3fc1178e8227e000, 0x3d21ef78ce2d07f2 },
    .{ 0x3febe00000000000, 0x3fc1aa2b7e23f000, 0x3d2ca78e44389934 },
    .{ 0x3feba00000000000, 0x3fc2d1610c868000, 0x3d039d6ccb81b4a1 },
    .{ 0x3feb800000000000, 0x3fc365fcb0159000, 0x3cc62fa8234b7289 },
    .{ 0x3feb400000000000, 0x3fc4913d8333b000, 0x3d25837954fdb678 },
    .{ 0x3feb200000000000, 0x3fc527e5e4a1b000, 0x3d2633e8e5697dc7 },
    .{ 0x3feae00000000000, 0x3fc6574ebe8c1000, 0x3d19cf8b2c3c2e78 },
    .{ 0x3feac00000000000, 0x3fc6f0128b757000, 0xbd25118de59c21e1 },
    .{ 0x3feaa00000000000, 0x3fc7898d85445000, 0xbd1c661070914305 },
    .{ 0x3fea600000000000, 0x3fc8beafeb390000, 0xbd073d54aae92cd1 },
    .{ 0x3fea400000000000, 0x3fc95a5adcf70000, 0x3d07f22858a0ff6f },
    .{ 0x3fea000000000000, 0x3fca93ed3c8ae000, 0xbd28724350562169 },
    .{ 0x3fe9e00000000000, 0x3fcb31d8575bd000, 0xbd0c358d4eace1aa },
    .{ 0x3fe9c00000000000, 0x3fcbd087383be000, 0xbd2d4bc4595412b6 },
    .{ 0x3fe9a00000000000, 0x3fcc6ffbc6f01000, 0xbcf1ec72c5962bd2 },
    .{ 0x3fe9600000000000, 0x3fcdb13db0d49000, 0xbd2aff2af715b035 },
    .{ 0x3fe9400000000000, 0x3fce530effe71000, 0x3cc212276041f430 },
    .{ 0x3fe9200000000000, 0x3fcef5ade4dd0000, 0xbcca211565bb8e11 },
    .{ 0x3fe9000000000000, 0x3fcf991c6cb3b000, 0x3d1bcbecca0cdf30 },
    .{ 0x3fe8c00000000000, 0x3fd07138604d5800, 0x3cf89cdb16ed4e91 },
    .{ 0x3fe8a00000000000, 0x3fd0c42d67616000, 0x3d27188b163ceae9 },
    .{ 0x3fe8800000000000, 0x3fd1178e8227e800, 0xbd2c210e63a5f01c },
    .{ 0x3fe8600000000000, 0x3fd16b5ccbacf800, 0x3d2b9acdf7a51681 },
    .{ 0x3fe8400000000000, 0x3fd1bf99635a6800, 0x3d2ca6ed5147bdb7 },
    .{ 0x3fe8200000000000, 0x3fd214456d0eb800, 0x3d0a87deba46baea },
    .{ 0x3fe7e00000000000, 0x3fd2bef07cdc9000, 0x3d2a9cfa4a5004f4 },
    .{ 0x3fe7c00000000000, 0x3fd314f1e1d36000, 0xbd28e27ad3213cb8 },
    .{ 0x3fe7a00000000000, 0x3fd36b6776be1000, 0x3d116ecdb0f177c8 },
    .{ 0x3fe7800000000000, 0x3fd3c25277333000, 0x3d183b54b606bd5c },
    .{ 0x3fe7600000000000, 0x3fd419b423d5e800, 0x3d08e436ec90e09d },
    .{ 0x3fe7400000000000, 0x3fd4718dc271c800, 0xbd2f27ce0967d675 },
    .{ 0x3fe7200000000000, 0x3fd4c9e09e173000, 0xbd2e20891b0ad8a4 },
    .{ 0x3fe7000000000000, 0x3fd522ae0738a000, 0x3d2ebe708164c759 },
    .{ 0x3fe6e00000000000, 0x3fd57bf753c8d000, 0x3d1fadedee5d40ef },
    .{ 0x3fe6c00000000000, 0x3fd5d5bddf596000, 0xbd0a0b2a08a465dc },
};
// exp_data.c: 2^(k/N) ~= H[k]*(1 + T[k]), as the bits of T[k] then those of H[k] - (k << 52)/N
const EXP = [256]u64{
    0x0000000000000000, 0x3ff0000000000000,
    0x3c9b3b4f1a88bf6e, 0x3feff63da9fb3335,
    0xbc7160139cd8dc5d, 0x3fefec9a3e778061,
    0xbc905e7a108766d1, 0x3fefe315e86e7f85,
    0x3c8cd2523567f613, 0x3fefd9b0d3158574,
    0xbc8bce8023f98efa, 0x3fefd06b29ddf6de,
    0x3c60f74e61e6c861, 0x3fefc74518759bc8,
    0x3c90a3e45b33d399, 0x3fefbe3ecac6f383,
    0x3c979aa65d837b6d, 0x3fefb5586cf9890f,
    0x3c8eb51a92fdeffc, 0x3fefac922b7247f7,
    0x3c3ebe3d702f9cd1, 0x3fefa3ec32d3d1a2,
    0xbc6a033489906e0b, 0x3fef9b66affed31b,
    0xbc9556522a2fbd0e, 0x3fef9301d0125b51,
    0xbc5080ef8c4eea55, 0x3fef8abdc06c31cc,
    0xbc91c923b9d5f416, 0x3fef829aaea92de0,
    0x3c80d3e3e95c55af, 0x3fef7a98c8a58e51,
    0xbc801b15eaa59348, 0x3fef72b83c7d517b,
    0xbc8f1ff055de323d, 0x3fef6af9388c8dea,
    0x3c8b898c3f1353bf, 0x3fef635beb6fcb75,
    0xbc96d99c7611eb26, 0x3fef5be084045cd4,
    0x3c9aecf73e3a2f60, 0x3fef54873168b9aa,
    0xbc8fe782cb86389d, 0x3fef4d5022fcd91d,
    0x3c8a6f4144a6c38d, 0x3fef463b88628cd6,
    0x3c807a05b0e4047d, 0x3fef3f49917ddc96,
    0x3c968efde3a8a894, 0x3fef387a6e756238,
    0x3c875e18f274487d, 0x3fef31ce4fb2a63f,
    0x3c80472b981fe7f2, 0x3fef2b4565e27cdd,
    0xbc96b87b3f71085e, 0x3fef24dfe1f56381,
    0x3c82f7e16d09ab31, 0x3fef1e9df51fdee1,
    0xbc3d219b1a6fbffa, 0x3fef187fd0dad990,
    0x3c8b3782720c0ab4, 0x3fef1285a6e4030b,
    0x3c6e149289cecb8f, 0x3fef0cafa93e2f56,
    0x3c834d754db0abb6, 0x3fef06fe0a31b715,
    0x3c864201e2ac744c, 0x3fef0170fc4cd831,
    0x3c8fdd395dd3f84a, 0x3feefc08b26416ff,
    0xbc86a3803b8e5b04, 0x3feef6c55f929ff1,
    0xbc924aedcc4b5068, 0x3feef1a7373aa9cb,
    0xbc9907f81b512d8e, 0x3feeecae6d05d866,
    0xbc71d1e83e9436d2, 0x3feee7db34e59ff7,
    0xbc991919b3ce1b15, 0x3feee32dc313a8e5,
    0x3c859f48a72a4c6d, 0x3feedea64c123422,
    0xbc9312607a28698a, 0x3feeda4504ac801c,
    0xbc58a78f4817895b, 0x3feed60a21f72e2a,
    0xbc7c2c9b67499a1b, 0x3feed1f5d950a897,
    0x3c4363ed60c2ac11, 0x3feece086061892d,
    0x3c9666093b0664ef, 0x3feeca41ed1d0057,
    0x3c6ecce1daa10379, 0x3feec6a2b5c13cd0,
    0x3c93ff8e3f0f1230, 0x3feec32af0d7d3de,
    0x3c7690cebb7aafb0, 0x3feebfdad5362a27,
    0x3c931dbdeb54e077, 0x3feebcb299fddd0d,
    0xbc8f94340071a38e, 0x3feeb9b2769d2ca7,
    0xbc87deccdc93a349, 0x3feeb6daa2cf6642,
    0xbc78dec6bd0f385f, 0x3feeb42b569d4f82,
    0xbc861246ec7b5cf6, 0x3feeb1a4ca5d920f,
    0x3c93350518fdd78e, 0x3feeaf4736b527da,
    0x3c7b98b72f8a9b05, 0x3feead12d497c7fd,
    0x3c9063e1e21c5409, 0x3feeab07dd485429,
    0x3c34c7855019c6ea, 0x3feea9268a5946b7,
    0x3c9432e62b64c035, 0x3feea76f15ad2148,
    0xbc8ce44a6199769f, 0x3feea5e1b976dc09,
    0xbc8c33c53bef4da8, 0x3feea47eb03a5585,
    0xbc845378892be9ae, 0x3feea34634ccc320,
    0xbc93cedd78565858, 0x3feea23882552225,
    0x3c5710aa807e1964, 0x3feea155d44ca973,
    0xbc93b3efbf5e2228, 0x3feea09e667f3bcd,
    0xbc6a12ad8734b982, 0x3feea012750bdabf,
    0xbc6367efb86da9ee, 0x3fee9fb23c651a2f,
    0xbc80dc3d54e08851, 0x3fee9f7df9519484,
    0xbc781f647e5a3ecf, 0x3fee9f75e8ec5f74,
    0xbc86ee4ac08b7db0, 0x3fee9f9a48a58174,
    0xbc8619321e55e68a, 0x3fee9feb564267c9,
    0x3c909ccb5e09d4d3, 0x3feea0694fde5d3f,
    0xbc7b32dcb94da51d, 0x3feea11473eb0187,
    0x3c94ecfd5467c06b, 0x3feea1ed0130c132,
    0x3c65ebe1abd66c55, 0x3feea2f336cf4e62,
    0xbc88a1c52fb3cf42, 0x3feea427543e1a12,
    0xbc9369b6f13b3734, 0x3feea589994cce13,
    0xbc805e843a19ff1e, 0x3feea71a4623c7ad,
    0xbc94d450d872576e, 0x3feea8d99b4492ed,
    0x3c90ad675b0e8a00, 0x3feeaac7d98a6699,
    0x3c8db72fc1f0eab4, 0x3feeace5422aa0db,
    0xbc65b6609cc5e7ff, 0x3feeaf3216b5448c,
    0x3c7bf68359f35f44, 0x3feeb1ae99157736,
    0xbc93091fa71e3d83, 0x3feeb45b0b91ffc6,
    0xbc5da9b88b6c1e29, 0x3feeb737b0cdc5e5,
    0xbc6c23f97c90b959, 0x3feeba44cbc8520f,
    0xbc92434322f4f9aa, 0x3feebd829fde4e50,
    0xbc85ca6cd7668e4b, 0x3feec0f170ca07ba,
    0x3c71affc2b91ce27, 0x3feec49182a3f090,
    0x3c6dd235e10a73bb, 0x3feec86319e32323,
    0xbc87c50422622263, 0x3feecc667b5de565,
    0x3c8b1c86e3e231d5, 0x3feed09bec4a2d33,
    0xbc91bbd1d3bcbb15, 0x3feed503b23e255d,
    0x3c90cc319cee31d2, 0x3feed99e1330b358,
    0x3c8469846e735ab3, 0x3feede6b5579fdbf,
    0xbc82dfcd978e9db4, 0x3feee36bbfd3f37a,
    0x3c8c1a7792cb3387, 0x3feee89f995ad3ad,
    0xbc907b8f4ad1d9fa, 0x3feeee07298db666,
    0xbc55c3d956dcaeba, 0x3feef3a2b84f15fb,
    0xbc90a40e3da6f640, 0x3feef9728de5593a,
    0xbc68d6f438ad9334, 0x3feeff76f2fb5e47,
    0xbc91eee26b588a35, 0x3fef05b030a1064a,
    0x3c74ffd70a5fddcd, 0x3fef0c1e904bc1d2,
    0xbc91bdfbfa9298ac, 0x3fef12c25bd71e09,
    0x3c736eae30af0cb3, 0x3fef199bdd85529c,
    0x3c8ee3325c9ffd94, 0x3fef20ab5fffd07a,
    0x3c84e08fd10959ac, 0x3fef27f12e57d14b,
    0x3c63cdaf384e1a67, 0x3fef2f6d9406e7b5,
    0x3c676b2c6c921968, 0x3fef3720dcef9069,
    0xbc808a1883ccb5d2, 0x3fef3f0b555dc3fa,
    0xbc8fad5d3ffffa6f, 0x3fef472d4a07897c,
    0xbc900dae3875a949, 0x3fef4f87080d89f2,
    0x3c74a385a63d07a7, 0x3fef5818dcfba487,
    0xbc82919e2040220f, 0x3fef60e316c98398,
    0x3c8e5a50d5c192ac, 0x3fef69e603db3285,
    0x3c843a59ac016b4b, 0x3fef7321f301b460,
    0xbc82d52107b43e1f, 0x3fef7c97337b9b5f,
    0xbc892ab93b470dc9, 0x3fef864614f5a129,
    0x3c74b604603a88d3, 0x3fef902ee78b3ff6,
    0x3c83c5ec519d7271, 0x3fef9a51fbc74c83,
    0xbc8ff7128fd391f0, 0x3fefa4afa2a490da,
    0xbc8dae98e223747d, 0x3fefaf482d8e67f1,
    0x3c8ec3bc41aa2008, 0x3fefba1bee615a27,
    0x3c842b94c3a9eb32, 0x3fefc52b376bba97,
    0x3c8a64a931d185ee, 0x3fefd0765b6e4540,
    0xbc8e37bae43be3ed, 0x3fefdbfdad9cbe14,
    0x3c77893b4d91cd9d, 0x3fefe7c1819e90d8,
    0x3c5305c14160cc89, 0x3feff3c22b8f71f1,
};

const libc = struct {
    extern "c" fn sin(x: f64) f64;
    extern "c" fn cos(x: f64) f64;
    extern "c" fn asin(x: f64) f64;
    extern "c" fn log(x: f64) f64;
    extern "c" fn pow(x: f64, y: f64) f64;
};

fn same(ours: f64, theirs: f64) !void {
    if (ours != ours and theirs != theirs) return;
    try std.testing.expectEqual(bits(theirs), bits(ours));
}

fn check(x: f64, y: f64) !void {
    try same(sin(x), libc.sin(x));
    try same(cos(x), libc.cos(x));
    try same(asin(x), libc.asin(x));
    try same(log(x), libc.log(x));
    try same(pow(x, y), libc.pow(x, y));
}

// a 2 llvm cannot see, or it turns the libc's pow(2, y) into exp2(y)
var opaque_two: f64 = 2;
fn two() f64 {
    return @as(*volatile f64, &opaque_two).*;
}

// a in [-1, 1)
fn fraction(a: u64) f64 {
    return @as(f64, @floatFromInt(@as(i64, @bitCast(a)))) * 0x1p-63;
}

// any two doubles, then the ranges charts live in: angles, asin's domain, small bases and exponents
fn checkBits(a: u64, b: u64) !void {
    try check(@bitCast(a), @bitCast(b));
    try check(fraction(a), fraction(b) * 1100);
    try check(fraction(a) * 64, fraction(b) * 64);
    try check(fraction(a) * 0x1p21, fraction(b));
    try same(pow(two(), fraction(b) * 1100), libc.pow(two(), fraction(b) * 1100));
}

fn fuzzed(_: void, smith: *std.testing.Smith) !void {
    try checkBits(smith.value(u64), smith.value(u64));
}

test "every function gives the bits of the linked libc" {
    const inf: f64 = @bitCast(INF);
    const pi = 0x1.921fb54442d18p1;
    var table: std.ArrayList(f64) = .empty;
    defer table.deinit(std.testing.allocator);
    try table.appendSlice(std.testing.allocator, &.{
        0.0,       0x1p-1074,           0x1p-1023,    0x1p-1022, 1e-300, 0x1p-65,              0x1p-54, 0x1p-30,  0x1p-27,                0x1p-26,
        1e-5,      0.1,                 0.25,         1.0 / 3.0, 0.5,    0x1.fffffffffffffp-2, 0.75,    0.975,    0.99,                   0x1.fffffffffffffp-1,
        1.0,       0x1.0000000000001p0, 1.0625,       1.5,       2.0,    2.5,                  3.0,     4.0,      7.0,                    8.0,
        10.0,      12.0,                100.0,        709.0,     745.0,  1023.0,               1024.0,  1075.0,   0x1p20,                 0x1p31,
        0x1p52,    0x1p53,              0x1p53 + 2.0, 0x1p63,    0x1p64, 1e22,                 1e300,   0x1p1023, 0x1.fffffffffffffp1023, inf,
        inf - inf,
    });
    // multiples of pi/4 and their neighbours
    for (0..34) |k| {
        const multiple = bits(@as(f64, @floatFromInt(k + 1)) * (pi / 4.0));
        for ([_]u64{ multiple - 1, multiple, multiple + 1 }) |near| try table.append(std.testing.allocator, @bitCast(near));
        const far = bits(@as(f64, @floatFromInt((k + 1) * 0x3243f)) * (pi / 4.0));
        for ([_]u64{ far - 1, far, far + 1 }) |near| try table.append(std.testing.allocator, @bitCast(near));
    }
    for (table.items) |x| for (table.items) |y| {
        try check(x, y);
        try check(-x, y);
        try check(x, -y);
        try check(-x, -y);
    };
    // 2 with fractional exponents: semitones, cents and the steps of the exp table
    for (0..4800) |n| {
        const e = @as(f64, @floatFromInt(n)) - 2400;
        for ([_]f64{ e / 12.0, e / 1200.0, e / 128.0, e / 256.0, e * 0.45 }) |y| try same(pow(two(), y), libc.pow(two(), y));
    }
    var state: u64 = 0x9e3779b97f4a7c15;
    for (0..200_000) |_| {
        const a = state;
        state = state *% 6364136223846793005 +% 1442695040888963407;
        try checkBits(a, state);
        state = state *% 6364136223846793005 +% 1442695040888963407;
    }
    try std.testing.fuzz({}, fuzzed, .{});
}
