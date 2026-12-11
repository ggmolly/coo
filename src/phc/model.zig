//! the model of a .phc chart (codec.py's channels, phc.c's code_chart): one path codes a chart or decodes it
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const rangecoder = @import("rangecoder");
const phc = @import("root.zig");

const num = base.num;
const bits = num.bits;
const float = num.float;
const toBits = num.toBits;
const ordf = num.ordf;
const unordf = num.unordf;

pub const M = rangecoder.Model(16, 32);
pub const Error = error{ Broken, OutOfMemory };

// a context's 6-bit magnitude tree (nodes 1..63) with its sign at 0, and a channel's mantissa models
const TREE = 64;
const MANT = 64 * 4;
const CAP = 24;
// timed-list kinds: speed, move, rotate, alpha
const K = 4;
const FLAG_K = 12;
const POS_CACHE = 32;

const Channel = struct { base: u32, mant: u32 };

const Layout = struct {
    structure: Channel,
    raw: Channel,
    tjump: [K]Channel,
    dur: [K]Channel,
    traw: [K]Channel,
    vjump: [K][2]Channel,
    val: [K][2]Channel,
    n_type: Channel,
    n_time: Channel,
    n_pos: Channel,
    n_holdi: Channel,
    n_holdr: Channel,
    n_speed: Channel,
    n_fp: Channel,
    s_fp: Channel,
    flags: u32,
    // +0/1 integral hold time, +2/3 position cache hit, +8..39 cache index tree
    note_flags: u32,
    size: u32,
};

const AT: Layout = at: {
    var size: u32 = 0;
    var l: Layout = undefined;
    l.structure = chan(&size, 1);
    l.raw = chan(&size, 1);
    for (&l.tjump) |*c| c.* = chan(&size, 1);
    for (&l.dur) |*c| c.* = chan(&size, CAP);
    for (&l.traw) |*c| c.* = chan(&size, 1);
    for (&l.vjump) |*pair| pair.* = .{ chan(&size, CAP), chan(&size, CAP) };
    for (&l.val) |*pair| pair.* = .{ chan(&size, 4 * CAP * 2), chan(&size, 4 * CAP * 2) };
    l.n_type = chan(&size, 5);
    l.n_time = chan(&size, CAP);
    l.n_pos = chan(&size, CAP);
    l.n_holdi = chan(&size, CAP);
    l.n_holdr = chan(&size, 1);
    l.n_speed = chan(&size, 2);
    l.n_fp = chan(&size, CAP);
    l.s_fp = chan(&size, 1);
    l.flags = size;
    l.note_flags = size + K * FLAG_K;
    l.size = size + K * FLAG_K + 40;
    break :at l;
};

fn chan(size: *u32, contexts: u32) Channel {
    const c: Channel = .{ .base = size.*, .mant = size.* + contexts * TREE };
    size.* += contexts * TREE + MANT;
    return c;
}

/// how many models a chart is coded with
pub const MODELS = AT.size;

const Mant = struct {
    models: [*]M,

    pub inline fn kids(self: Mant, n: u6, m: u32) *[2]M {
        return self.models[@as(usize, n) << 2 | 2 * m ..][0..2];
    }
};

fn capped(r: i64, cap: u32) u32 {
    return @min(num.bitlen(r), cap);
}

const V4 = @Vector(4, f64);
const I4 = @Vector(4, i64);

// the lagrange extrapolations at t of orders 0 to 3 through the last order+1 knots (codec.py's _predict), as
// ordf(toBits(x)). the hn knots end at lane 3 and are never equal, each being past the one before
fn predict(kt: V4, kv: V4, hn: usize, t: f64) I4 {
    // ratios[d - 1][j] = (t - k_m) / (k_j - k_m) for m = (j + d) % 4, the factors all orders share
    var ratios: [3]V4 = undefined;
    inline for (&ratios, 1..) |*r, d| {
        const m = @shuffle(f64, kt, undefined, [4]i32{ d % 4, (d + 1) % 4, (d + 2) % 4, (d + 3) % 4 });
        r.* = (@as(V4, @splat(t)) - m) / (kt - m);
    }
    var pr: V4 = @splat(kv[3]);
    inline for (1..4) |o| {
        // lane j takes its factors in the order the scalar loop did: the other knots from first to last
        var w = kv;
        inline for (0..o) |step| {
            var f: V4 = @splat(1);
            inline for (3 - o..4) |j| {
                const m = 3 - o + step + @intFromBool(3 - o + step >= j);
                f[j] = ratios[(m + 4 - j) % 4 - 1][j];
            }
            w = w * f;
        }
        var s: f64 = 0;
        inline for (3 - o..4) |j| s = s + w[j];
        pr[o] = if (o >= hn) pr[o - 1] else s;
    }
    // toBits (0 for what is not a finite f32) then ordf
    const U4 = @Vector(4, u32);
    const exponent: U4 = @splat(0x7f800000);
    const b: U4 = @bitCast(@as(@Vector(4, f32), @floatCast(pr)));
    const i: @Vector(4, i32) = @bitCast(@select(u32, b & exponent == exponent, @as(U4, @splat(0)), b));
    return @intCast(i ^ (i >> @splat(31) & @as(@Vector(4, i32), @splat(0x7fffffff))));
}

// the line's floor position at `tick`, integrating its speed events from t = 0 (codec.py's speed_floor)
fn speedFloor(sp: []const phc.Event, bpm: f64, tick: f64) f64 {
    if (sp.len == 0) return 0;
    const t = (tick * 1.875) / bpm;
    var fp: f64 = 0;
    var prev_s: f64 = 0;
    var prev_v: f64 = 0;
    for (sp, 0..) |event, i| {
        // C's fmax(0, x): 0 for a NaN and +0 for -0
        const start = (@as(f64, event.start) * 1.875) / bpm;
        const s: f64 = if (start > 0) start else 0;
        if (i > 0) fp += (s - prev_s) * prev_v;
        const e = (@as(f64, event.end) * 1.875) / bpm;
        const v: f64 = event.a;
        if (e >= t or i == sp.len - 1) return fp + (t - s) * v;
        prev_s = s;
        prev_v = v;
    }
    return fp;
}

fn Codec(comptime Coder: type) type {
    return struct {
        rc: *Coder,
        models: []M,
        // lines and list items counted so far
        items: i64 = 0,

        const Self = @This();
        const decoding = @hasDecl(Coder, "overrun");

        inline fn bit(s: *Self, i: u32, b: bool) u1 {
            return s.rc.bit(&s.models[i], @intFromBool(b));
        }

        // a signed residual: magnitude bucket (6-bit tree), sign, 2 adaptive mantissa bits, then raw bits
        fn res(s: *Self, ch: Channel, ctx: u32, r: i64) i64 {
            const tree = s.models[ch.base + ctx * TREE ..][0..TREE];
            return rangecoder.residual(s.rc, tree, 2, Mant{ .models = s.models[ch.mant..].ptr }, r);
        }

        fn integer(s: *Self, v: i64) i64 {
            return s.res(AT.structure, 0, v);
        }

        fn f32bits(s: *Self, v: u32) u32 {
            return unordf(s.res(AT.raw, 0, ordf(v)));
        }

        // a list length: a file with a negative one or more than MAX_COUNT items in all is broken
        fn count(s: *Self, n: usize) Error!usize {
            const v = s.integer(@intCast(n));
            if (!decoding) return n;
            s.items +|= v;
            if (v < 0 or s.items > phc.MAX_COUNT) return error.Broken;
            return @intCast(v);
        }

        // speed events (kind 0) or judge line events
        fn timed(s: *Self, kind: usize, list: []phc.Event) void {
            const fl = AT.flags + @as(u32, @intCast(kind)) * FLAG_K;
            var prev_end: u32 = 0;
            var prev_v = [2]u32{ 0, 0 };
            var prev_dur: i64 = 0;
            var tflag: u1 = 1;
            var dflag: u1 = 1;
            var shp: u1 = 0;
            var dctx: u32 = 0;
            var ht: [2]V4 = @splat(@splat(0));
            var hv: [2]V4 = @splat(@splat(0));
            var last: [2][4]u64 = @splat(@splat(0));
            var hn = [2]usize{ 0, 0 };
            var vctx = [2]u32{ 0, 0 };
            var vsign = [2]u32{ 0, 0 };
            var jctx = [2]u32{ 0, 0 };
            var vflag = [2]u1{ 1, 1 };
            var seen = [2]bool{ false, false };
            for (list, 0..) |*ev, i| {
                var start = bits(ev.start);
                var end = bits(ev.end);
                var a = bits(ev.a);
                var b = bits(ev.b);
                var a2 = bits(ev.a2);
                var b2 = bits(ev.b2);
                if (i == 0) {
                    start = unordf(s.res(AT.tjump[kind], 0, ordf(start)));
                } else {
                    tflag = s.bit(fl + tflag, start == prev_end);
                    start = if (tflag == 1)
                        prev_end
                    else
                        unordf(ordf(prev_end) +% s.res(AT.tjump[kind], 0, ordf(start) - ordf(prev_end)));
                }
                // a whole duration goes as its step from the previous one, any other end as raw bits
                const ts: f64 = float(start);
                const d = @as(f64, float(end)) - ts;
                const whole = d == @floor(d) and d >= 0 and d < 4e9 and toBits(ts + d) == end;
                dflag = s.bit(fl + 2 + dflag, whole);
                if (dflag == 1) {
                    const r = s.res(AT.dur[kind], dctx, (if (whole) @as(i64, @trunc(d)) else 0) -% prev_dur);
                    dctx = capped(r, CAP - 1);
                    prev_dur +%= r;
                    end = toBits(ts + @as(f64, @floatFromInt(prev_dur)));
                } else {
                    end = unordf(ordf(start) +% s.res(AT.traw[kind], 0, ordf(end) - ordf(start)));
                }
                prev_end = end;
                const te: f64 = float(end);
                // shape: speed events with floorPosition, judge line events with start2/end2
                shp = s.bit(fl + 4 + shp, ev.shape != 0);
                const channels: usize = if (kind != 0 and shp == 1) 2 else 1;
                for (0..channels) |c| {
                    if (kind == 0) {
                        const r = s.res(AT.val[kind][c], vctx[0], ordf(a) - ordf(prev_v[0]));
                        a = unordf(ordf(prev_v[0]) +% r);
                        vctx[0] = capped(r, CAP - 1);
                        prev_v[0] = a;
                        continue;
                    }
                    var va = if (c == 1) a2 else a;
                    var cont: u1 = 0;
                    if (seen[c]) {
                        cont = s.bit(fl + 6 + @as(u32, @intCast(c)) * 2 + vflag[c], va == prev_v[c]);
                        vflag[c] = cont;
                    }
                    if (cont == 1) {
                        va = prev_v[c];
                    } else {
                        const r = s.res(AT.vjump[kind][c], jctx[c], ordf(va) - ordf(prev_v[c]));
                        va = unordf(ordf(prev_v[c]) +% r);
                        jctx[c] = capped(r, CAP - 1);
                        hn[c] = 0;
                    }
                    seen[c] = true;
                    const kt = &ht[c];
                    const kv = &hv[c];
                    if (hn[c] == 0) {
                        kt[3] = ts;
                        kv[3] = float(va);
                        hn[c] = 1;
                    }
                    const ob: [4]i64 = predict(kt.*, kv.*, hn[c], te);
                    const errs = &last[c];
                    var best: u32 = 0;
                    for (1..4) |o| {
                        if (errs[o] < errs[best]) best = @intCast(o);
                    }
                    const r = s.res(AT.val[kind][c], (best * CAP + vctx[c]) * 2 + vsign[c], ordf(if (c == 1) b2 else b) - ob[best]);
                    const vb = unordf(ob[best] +% r);
                    vctx[c] = capped(r, CAP - 1);
                    vsign[c] = @intFromBool(r < 0);
                    errs.* = @abs(@as(I4, @splat(ordf(vb))) - ob);
                    const y: f64 = float(vb);
                    if (!(te > kt[3])) {
                        hn[c] = 1;
                    } else {
                        kt.* = std.simd.shiftElementsLeft(kt.*, 1, 0);
                        kv.* = std.simd.shiftElementsLeft(kv.*, 1, 0);
                        hn[c] = @min(hn[c] + 1, 4);
                    }
                    kt[3] = te;
                    kv[3] = y;
                    prev_v[c] = vb;
                    if (c == 0) {
                        a = va;
                        b = vb;
                    } else {
                        a2 = va;
                        b2 = vb;
                    }
                }
                if (decoding) ev.* = .{
                    .start = float(start),
                    .end = float(end),
                    .a = float(a),
                    .b = float(b),
                    .a2 = float(a2),
                    .b2 = float(b2),
                    .shape = shp,
                };
            }
        }

        fn notes(s: *Self, list: []phc.Note, sp: []const phc.Event, bpm: f64) Error!void {
            const nf = AT.note_flags;
            var prev_type: i64 = 0;
            var prev_time: i64 = 0;
            var prev_hold: i64 = 0;
            var prev_pos: u32 = 0;
            var prev_speed = [2]u32{ 0, 0 };
            var cache: [POS_CACHE]u32 = @splat(0);
            var c_time: u32 = 0;
            var c_pos: u32 = 0;
            var c_hold: u32 = 0;
            var c_fp: u32 = 0;
            var ncache: usize = 0;
            var hit: u1 = 0;
            for (list) |*q| {
                const kind = prev_type +% s.res(AT.n_type, @intCast(@min(prev_type, 4)), @as(i64, q.type) -% prev_type);
                // stops before a negative type picks a context outside n_type
                if (decoding and (kind < 1 or kind > 4)) return error.Broken;
                prev_type = kind;
                var r = s.res(AT.n_time, c_time, q.time -% prev_time);
                const time = prev_time +% r;
                c_time = capped(r, CAP - 1);
                prev_time = time;
                // position: a hit in the move-to-front cache of recent positions, or a step from the previous one
                var pos = bits(q.pos);
                var idx: usize = 0;
                if (!decoding) {
                    while (idx < ncache and cache[idx] != pos) idx += 1;
                }
                hit = if (ncache > 0) s.bit(nf + 2 + hit, idx < ncache) else 0;
                if (hit == 1) {
                    var node: u32 = 1;
                    comptime var k: u3 = 5;
                    inline while (k > 0) {
                        k -= 1;
                        node = node * 2 + s.bit(nf + 8 + node - 1, idx >> k & 1 != 0);
                    }
                    idx = node - 32;
                    pos = cache[idx];
                } else {
                    r = s.res(AT.n_pos, c_pos, ordf(pos) - ordf(prev_pos));
                    pos = unordf(ordf(prev_pos) +% r);
                    c_pos = capped(r, CAP - 1);
                    idx = @min(ncache, POS_CACHE - 1);
                    if (ncache < POS_CACHE) ncache += 1;
                }
                std.mem.copyBackwards(u32, cache[1 .. idx + 1], cache[0..idx]);
                cache[0] = pos;
                prev_pos = pos;
                // hold time: integral ticks (holds relative to the previous hold), else raw bits
                const is_hold = kind == 3;
                var hold = bits(q.hold);
                const ticks: f64 = float(hold);
                const whole = ticks == @floor(ticks) and ticks < 4e9 and hold < 0x80000000;
                if (s.bit(nf + @intFromBool(is_hold), whole) == 1) {
                    const from = if (is_hold) prev_hold else 0;
                    r = s.res(AT.n_holdi, if (is_hold) c_hold else CAP - 1, (if (whole) @as(i64, @trunc(ticks)) else 0) -% from);
                    if (is_hold) {
                        c_hold = capped(r, CAP - 2);
                        prev_hold = from +% r;
                    }
                    hold = toBits(@floatFromInt(from +% r));
                } else {
                    hold = unordf(s.res(AT.n_holdr, 0, ordf(hold)));
                }
                const held = @intFromBool(is_hold);
                r = s.res(AT.n_speed, held, ordf(bits(q.speed)) - ordf(prev_speed[held]));
                const speed = unordf(ordf(prev_speed[held]) +% r);
                prev_speed[held] = speed;
                const pb = toBits(speedFloor(sp, bpm, @floatFromInt(time)));
                r = s.res(AT.n_fp, c_fp, ordf(bits(q.fp)) - ordf(pb));
                const fp = unordf(ordf(pb) +% r);
                c_fp = capped(r, CAP - 1);
                if (decoding) q.* = .{
                    .time = time,
                    .pos = float(pos),
                    .hold = float(hold),
                    .speed = float(speed),
                    .fp = float(fp),
                    .type = @intCast(kind),
                };
            }
        }

        // a list of n items that read as 0 until they are decoded
        fn room(s: *Self, arena: Allocator, comptime T: type, n: usize) Error![]T {
            _ = s;
            const list = try arena.alloc(T, n);
            @memset(list, std.mem.zeroes(T));
            return list;
        }

        // codec.py's code_header, code_lines and code_body, allocating the lists when decoding
        fn chart(s: *Self, c: anytype, arena: Allocator) Error!void {
            const version = s.integer(c.version);
            // the C keeps a shape as an int
            const shape: i32 = @truncate(s.integer(c.shape));
            const total = if (shape == 1) s.integer(c.notes) else 0;
            const offset = s.f32bits(bits(c.offset));
            const lines = try s.count(c.lines.len);
            if (decoding) c.* = .{
                .version = version,
                .shape = if (shape == 1 or shape == 2) @intCast(shape) else 0,
                .notes = total,
                .offset = float(offset),
                .lines = try s.room(arena, phc.Line, lines),
                .blocks = null,
                .extras = null,
            };
            for (c.lines) |*l| {
                const counted = @as(i32, @truncate(s.integer(@intFromBool(l.counted)))) == 1;
                var counts = [3]i64{ 0, 0, 0 };
                if (counted) {
                    for (&counts, l.counts) |*n, given| n.* = s.integer(given);
                }
                const bpm = s.f32bits(bits(l.bpm));
                const sizes = [6]usize{
                    try s.count(l.speed.len), try s.count(l.above.len),  try s.count(l.below.len),
                    try s.count(l.move.len),  try s.count(l.rotate.len), try s.count(l.alpha.len),
                };
                if (decoding) l.* = .{
                    .bpm = float(bpm),
                    .counted = counted,
                    .counts = counts,
                    .speed = try s.room(arena, phc.Event, sizes[0]),
                    .above = try s.room(arena, phc.Note, sizes[1]),
                    .below = try s.room(arena, phc.Note, sizes[2]),
                    .move = try s.room(arena, phc.Event, sizes[3]),
                    .rotate = try s.room(arena, phc.Event, sizes[4]),
                    .alpha = try s.room(arena, phc.Event, sizes[5]),
                };
            }
            for (c.lines) |*l| {
                s.timed(0, l.speed);
                const bpm: f64 = l.bpm;
                // the rare speed floor positions, predicted from the integrated speed at the event's start
                for (l.speed) |*e| {
                    if (e.shape == 0) continue;
                    const pb = toBits(speedFloor(l.speed, bpm, e.start));
                    const b = unordf(ordf(pb) +% s.res(AT.s_fp, 0, ordf(bits(e.b)) - ordf(pb)));
                    if (decoding) e.b = float(b);
                }
                try s.notes(l.above, l.speed, bpm);
                try s.notes(l.below, l.speed, bpm);
                s.timed(1, l.move);
                s.timed(2, l.rotate);
                s.timed(3, l.alpha);
            }
        }
    };
}

/// codes `c` (a `*const Chart`) through an encoding coder, or fills `c` (a `*Chart`) from a decoding one, its
/// lists taken from `arena`. `models` are MODELS fresh models. error.Broken is a file that is not a chart
pub fn chart(coder: anytype, c: anytype, models: []M, arena: Allocator) Error!void {
    var codec: Codec(@typeInfo(@TypeOf(coder)).pointer.child) = .{ .rc = coder, .models = models };
    return codec.chart(c, arena);
}
