//! rpe.lua's speed events: the height a line's notes have scrolled, as Phira makes it
const std = @import("std");
const base = @import("base");
const json = base.json;
const Value = json.Value;
const ease = @import("ease");
const clock = @import("clock.zig");
const curves = @import("curves.zig");

const Ctx = clock.Ctx;
const Clock = clock.Clock;
const Error = clock.Error;
const Tween = curves.Tween;
const Key = curves.Key;
const Channel = curves.Channel;
const LINEAR = curves.LINEAR;
const EPS = curves.EPS;
const get = clock.get;
const max = base.num.max;
const min = base.num.min;
const f32r = base.num.f32r;
const pi: f64 = std.math.pi;

/// RPE speed is px/s, 1 official is 0.6 screens/s
const SPEED = @as(f64, 2) / 9;

/// the height a span adds while its speed runs straight from s to e (Phira's speed_linear_tween)
pub fn straight(arena: std.mem.Allocator, s: f64, e: f64) Error!?Tween {
    if (@abs(s - e) < EPS) return LINEAR;
    if (@abs(s) > @abs(e)) return curves.slice(arena, 4, 0, 1 - e / s);
    return curves.slice(arena, 5, s / e, 1);
}

/// the integrals of the in easings from 0 (Phira's INT_TWEEN_FUNCTIONS)
fn elastic(x: f64) f64 {
    const a = std.math.ln2;
    const b = 2 * pi / 3;
    const v = (x * 10 - 10.75) * b;
    return -(std.math.pow(f64, 2, 10 * x - 10) / (10 * (a * a + b * b))) * (a * @sin(v) - b * @cos(v));
}

fn bounce(u: f64) f64 {
    const h = struct {
        fn h(c: f64, s: f64, x: f64) f64 {
            return @as(f64, 7.5625) / 3 * (x - c) * (x - c) * (x - c) + s * x;
        }
    }.h;
    const c1: f64 = @as(f64, 1.5) / 2.75;
    const c2_: f64 = @as(f64, 2.25) / 2.75;
    const c3_: f64 = @as(f64, 2.625) / 2.75;
    const e1, const e2, const e3 = .{ @as(f64, 1) / 2.75, @as(f64, 2) / 2.75, @as(f64, 2.5) / 2.75 };
    const c2 = h(0, 0, e1) - h(c1, 0.75, e1);
    const c3 = h(c1, 0.75, e2) + c2 - h(c2_, 0.9375, e2);
    const c4 = h(c2_, 0.9375, e3) + c3 - h(c3_, 0.984375, e3);
    if (u < e1) return h(0, 0, u);
    if (u < e2) return h(c1, 0.75, u) + c2;
    if (u < e3) return h(c2_, 0.9375, u) + c3;
    return h(c3_, 0.984375, u) + c4;
}

const Curve = enum { linear, sine, quad, cubic, quart, quint, expo, circ, back, elastic, bounce };

fn areas(curve: Curve, x: f64) f64 {
    return switch (curve) {
        .linear => unreachable,
        .sine => x - @sin(x * pi / 2) * (2 / pi),
        .quad => x * x * x / 3,
        .cubic => x * x * x * x / 4,
        .quart => x * x * x * x * x / 5,
        .quint => x * x * x * x * x * x / 6,
        .expo => (std.math.pow(f64, 2, 10 * x - 10) - std.math.pow(f64, 2, -10)) / (10 * std.math.ln2),
        .circ => x - 0.5 * (x * @sqrt(1 - x * x) + std.math.asin(x)),
        .back => (2.70158 * x / 4 - @as(f64, 1.70158) / 3) * x * x * x,
        .elastic => elastic(x) - elastic(0),
        .bounce => x - bounce(1) + bounce(1 - x),
    };
}

const Kind = enum { in, out, io };
const AREAS = table: {
    var list: [ease.NAMES.len]struct { kind: Kind, curve: Curve } = undefined;
    @setEvalBranchQuota(20000);
    for (&list, ease.NAMES) |*entry, name| {
        const kind, const curve = std.mem.cutScalar(u8, name, '-') orelse .{ "in", "linear" };
        entry.* = .{ .kind = std.meta.stringToEnum(Kind, kind).?, .curve = std.meta.stringToEnum(Curve, curve).? };
    }
    break :table list;
};

/// the integrals of the easings from 0 by RPE number: AREA[n](x)
fn area(n: u8, x: f64) f64 {
    const e = AREAS[n - 1];
    if (e.curve == .linear) return x * x / 2;
    return switch (e.kind) {
        .in => areas(e.curve, x),
        .out => x + areas(e.curve, 1 - x) - areas(e.curve, 1),
        .io => if (x < 0.5) areas(e.curve, 2 * x) / 4 else x - 0.5 + areas(e.curve, 2 - 2 * x) / 4,
    };
}

/// the integral from 0 of easing n from l to r played as a whole (Phira's IntClampedTween)
pub const SliceArea = struct {
    n: u8,
    l: f64,
    r: f64,
    from: f64,
    to: f64,
    base: f64,

    fn eval(s: SliceArea, x: f64) f64 {
        if (@abs(s.to - s.from) < 1e-8) return x * x / 2;
        const u = s.l + (s.r - s.l) * x;
        return (area(s.n, u) - s.base - s.from * (u - s.l)) / ((s.r - s.l) * (s.to - s.from));
    }
};

fn sliceArea(n: u8, l: f64, r: f64) SliceArea {
    return .{ .n = n, .l = l, .r = r, .from = ease.ease(n, l), .to = ease.ease(n, r), .base = area(n, l) };
}

/// the integral from 0 of any easing, by Gauss-Legendre at 3 points (Phira's GeneralIntTween)
fn gauss(y: Tween, x: f64) f64 {
    const h = x / 2;
    const w = @as(f64, 5) / 9;
    return h * (w * y.eval(h * (@as(f64, 1) - 0.7745967)) + @as(f64, 8) / 9 * y.eval(h) + w * y.eval(h * (@as(f64, 0.7745967) + 1)));
}

/// Phira's numeric derivative of an easing (TweenFunction::derivative)
fn derivative(y: Tween, x: f64) f64 {
    const l, const r = .{ max(x - 1e-6, 1e-7), min(x + 1e-6, 1 - 1e-7) };
    return if (r <= l) 0 else (y.eval(r) - y.eval(l)) / (r - l);
}

/// what an integral scales: an easing, its integral by gauss(), one of AREA or of sliceArea()
pub const Area = union(enum) {
    tween: Tween,
    gauss: Tween,
    slice: SliceArea,
    area: u8,

    fn eval(f: Area, x: f64) f64 {
        return switch (f) {
            .tween => |y| y.eval(x),
            .gauss => |y| gauss(y, x),
            .slice => |s| s.eval(x),
            .area => |n| area(n, x),
        };
    }
};

/// the height over a span as f(x) * k + c * x scaled to reach 1 (SpeedIntegralTween)
pub const Integral = struct {
    f: Area,
    k: f64,
    c: f64,
    mean: f64,

    pub fn eval(i: *const Integral, x: f64) f64 {
        if (x <= 0) return 0;
        if (x >= 1) return 1;
        const v = (i.f.eval(x) * i.k + i.c * x) / i.mean;
        return if (@abs(v) < std.math.inf(f64)) v else x;
    }
};

/// the height over a span and the mean speed it gives, nothing when that mean is no number Phira divides by
fn integral(f: Area, k: f64, c: f64) ?Integral {
    const mean = f.eval(1) * k + c;
    if (!(@abs(mean) >= EPS and @abs(mean) < std.math.inf(f64))) return null;
    return .{ .f = f, .k = k, .c = c, .mean = mean };
}

pub const Eased = struct { h: ?Tween, mean: f64 };

/// the height an eased speed event adds and its mean speed (speed_segment_tween), its integral kept in `slot`.
/// from RPE 1.7 (`modern`) the speed eases, before it the height does, scaled to the speeds at both ends
fn eased(arena: std.mem.Allocator, a: f64, b: f64, modern: bool, p: curves.Picked, slot: *Integral) Error!Eased {
    var found: ?Integral = null;
    if (p.y) |y| {
        if (!modern) {
            const d0 = derivative(y, 0);
            const d = derivative(y, 1) - d0;
            if (@abs(d) >= 1e-8 and @abs(d) < std.math.inf(f64)) {
                const k = (b - a) / d;
                found = integral(.{ .tween = y }, k, a - k * d0);
            }
        } else {
            const n: u8 = if (p.n) |n| @intFromFloat(n) else 0;
            const f: Area = if (p.n == null) .{ .gauss = y } else if (p.l != null) .{ .slice = sliceArea(n, p.l.?, p.r.?) } else .{ .area = n };
            found = integral(f, b - a, a);
        }
    }
    if (found) |i| {
        slot.* = i;
        return .{ .h = .{ .integral = slot }, .mean = i.mean };
    }
    return .{ .h = try straight(arena, a, b), .mean = (a + b) / 2 };
}

/// Phira's Anim as it plays: set_time moves its cursor on from where the last call left it, now() reads there
const Anim = struct { keys: []Key, cursor: usize = 0, time: f64 = 0 };

fn seek(anim: *Anim, t: f64) f64 {
    const keys = anim.keys;
    if (t != anim.time) {
        var c = anim.cursor;
        while (c + 1 < keys.len and keys[c + 1].t <= t) c += 1;
        while (c > 0 and keys[c].t > t) c -= 1;
        anim.cursor, anim.time = .{ c, t };
    }
    const k = keys[anim.cursor];
    if (anim.cursor + 1 >= keys.len or k.y == null) return k.v;
    const n = keys[anim.cursor + 1];
    return k.v + (n.v - k.v) * k.y.?.eval((t - k.t) / (n.t - k.t));
}

fn lessThan(_: void, a: f64, b: f64) bool {
    return a < b;
}

// sorted and without a time twice in a row
fn sorted(pts: *std.ArrayList(f64)) void {
    std.sort.pdq(f64, pts.items, {}, lessThan);
    var n: usize = 0;
    for (pts.items) |t| {
        if (n > 0 and t == pts.items[n - 1]) continue;
        pts.items[n] = t;
        n += 1;
    }
    pts.shrinkRetainingCapacity(n);
}

/// how far a line's notes have scrolled as Phira makes it for most charts (parse_speed_events_legacy): speeds
/// run straight, the layers summed, sampled at every key and where the speed turns back
pub fn legacyHeights(cx: Ctx, layers: []const []const Value, clk: Clock, maxTime: f64) Error![]Channel {
    if (layers.len == 0) return &.{};
    const anims = try cx.arena.alloc(Anim, layers.len);
    var count: usize = 1;
    for (layers) |events| count = try clock.count(events.len, 2, count);
    var pts: std.ArrayList(f64) = try .initCapacity(cx.arena, try clock.count(count, 2, 0));
    pts.appendAssumeCapacity(maxTime);
    for (layers, anims) |events, *a| {
        const keys = try cx.arena.alloc(Key, try clock.count(events.len, 2, 0));
        for (events, 0..) |e, j| {
            keys[2 * j] = .{ .t = try clk.sec(get(e, "startTime"), cx.diag), .v = curves.limited(try cx.num(get(e, "start")) * SPEED), .y = LINEAR };
            keys[2 * j + 1] = .{ .t = try clk.sec(get(e, "endTime"), cx.diag), .v = curves.limited(try cx.num(get(e, "end")) * SPEED) };
            pts.appendSliceAssumeCapacity(&.{ keys[2 * j].t, keys[2 * j + 1].t });
        }
        a.* = .{ .keys = keys };
    }
    const speed = struct {
        fn speed(all: []Anim, t: f64) f64 {
            var sum: f64 = 0;
            for (all) |*a| sum = sum + seek(a, t);
            return sum;
        }
    }.speed;
    sorted(&pts);
    const n0 = pts.items.len;
    for (1..n0) |i| {
        const a, const b = .{ pts.items[i - 1], pts.items[i] };
        const s, const e = .{ speed(anims, a), speed(anims, b - 1e-4) };
        if (s * e < 0) try pts.append(cx.arena, a + (b - a) * (s / (s - e)));
    }
    sorted(&pts);
    if (pts.items.len < 2) return &.{};
    const keys = try cx.arena.alloc(Key, pts.items.len);
    var height: f64 = 0;
    for (1..pts.items.len) |i| {
        const a, const b = .{ pts.items[i - 1], pts.items[i] };
        // Phira's: the end itself would read the next event
        const s, const e = .{ speed(anims, a), speed(anims, b - 1e-4) };
        keys[i - 1] = .{ .t = a, .v = f32r(height), .y = try straight(cx.arena, s, e) };
        height = height + (s + e) * (b - a) / 2;
    }
    keys[keys.len - 1] = .{ .t = maxTime, .v = f32r(height) };
    curves.tops(keys);
    const out = try cx.arena.alloc(Channel, 1);
    out[0] = .{ .keys = keys };
    return out;
}

const Order = struct { e: Value, k: usize, at: f64 };

fn earlier(_: void, x: Order, y: Order) bool {
    if (x.at != y.at) return x.at < y.at;
    return x.k < y.k;
}

/// the same when the package asks for RPE 1.7's speeds (parse_speed_events): a layer's events in start order, one
/// starting before the last's end waits for it, the speed holds between them and is 0 before the first
pub fn easedHeights(cx: Ctx, layers: []const []const Value, clk: Clock, maxTime: f64, all: *const curves.Curves, modern: bool) Error![]Channel {
    const out = try cx.arena.alloc(Channel, layers.len);
    for (layers, out) |events, *channel| {
        const order = try cx.arena.alloc(Order, events.len);
        for (events, order, 0..) |e, *o, k| o.* = .{ .e = e, .k = k, .at = try clock.beat(get(e, "startTime"), cx.diag) };
        // (at, k) is a total order
        std.sort.pdq(Order, order, {}, earlier);
        const slots = try cx.arena.alloc(Integral, events.len);
        var line: Heights = .{ .keys = try .initCapacity(cx.arena, try clock.count(events.len, 3, 2)) };
        line.keys.appendAssumeCapacity(.{ .t = 0, .v = 0, .y = LINEAR });
        var from: f64 = 0;
        var last: f64 = 0;
        for (order, slots) |o, *slot| {
            const e = o.e;
            const s = max(try clk.sec(get(e, "startTime"), cx.diag), from);
            const to = max(try clk.sec(get(e, "endTime"), cx.diag), s);
            const a = curves.limited(try cx.num(get(e, "start")) * SPEED);
            const b = curves.limited(try cx.num(get(e, "end")) * SPEED);
            try line.push(cx, from, s, LINEAR, last);
            if (to > s + EPS) {
                const n = json.number(clock.either(get(e, "easingType"), .{ .int = 1 })) orelse return cx.malformed();
                if (n == 0) {
                    try line.push(cx, s, to, LINEAR, a);
                } else if (n > 1) {
                    const h = try eased(cx.arena, a, b, modern, try curves.tween(cx, e, all), slot);
                    try line.push(cx, s, to, h.h, h.mean);
                } else if (a * b < 0) {
                    const mid = s + (to - s) * (a / (a - b));
                    try line.push(cx, s, mid, try straight(cx.arena, a, 0), a / 2);
                    try line.push(cx, mid, to, try straight(cx.arena, 0, b), b / 2);
                } else {
                    try line.push(cx, s, to, try straight(cx.arena, a, b), (a + b) / 2);
                }
            }
            from, last = .{ to, b };
        }
        try line.push(cx, from, maxTime, LINEAR, last);
        if (@abs(line.keys.getLast().t - maxTime) > EPS) try line.keys.append(cx.arena, .{ .t = maxTime, .v = f32r(line.height) });
        curves.tops(line.keys.items);
        channel.* = .{ .keys = line.keys.items };
    }
    return out;
}

const Heights = struct {
    keys: std.ArrayList(Key),
    height: f64 = 0,

    fn push(self: *Heights, cx: Ctx, s: f64, e: f64, y: ?Tween, mean: f64) Error!void {
        if (e - s <= EPS) return;
        const p = &self.keys.items[self.keys.items.len - 1];
        if (@abs(p.t - s) < EPS) {
            p.v, p.y = .{ f32r(self.height), y };
        } else {
            try self.keys.append(cx.arena, .{ .t = s, .v = f32r(self.height), .y = y });
        }
        self.height = self.height + mean * (e - s);
    }
};
