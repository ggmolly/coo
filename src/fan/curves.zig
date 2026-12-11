//! rpe.lua's beziers and tweens, and the keys of a line's events as Phira plays them
const std = @import("std");
const base = @import("base");
const Value = base.Value;
const ease = @import("ease");
const clock = @import("clock.zig");
const speed = @import("speed.zig");

const Ctx = clock.Ctx;
const Clock = clock.Clock;
const Error = clock.Error;
const get = base.get;
const idx = clock.idx;
const truthy = clock.truthy;
const max = base.num.max;
const min = base.num.min;

/// Phira's
pub const EPS = 1e-5;

/// easing n from l to r played as a whole (Phira's ClampedTween)
pub const Slice = struct { n: u8, l: f64, r: f64, from: f64, to: f64 };

/// an easing as y(x), x from 0 to 1
pub const Tween = union(enum) {
    curve: u8,
    slice: *const Slice,
    bezier: *const Bezier,
    integral: *const speed.Integral,

    pub fn eval(y: Tween, x: f64) f64 {
        return switch (y) {
            .curve => |n| ease.ease(n, x),
            .slice => |s| (ease.ease(s.n, s.l + (s.r - s.l) * x) - s.from) / (s.to - s.from),
            .bezier => |b| b.eval(x),
            .integral => |i| i.eval(x),
        };
    }

    pub fn linear(y: Tween) bool {
        return y == .curve and y.curve == 1;
    }
};

/// the easings as y(x) by RPE number: CURVE[n], none for a number that isn't one
pub fn curve(n: f64) ?Tween {
    if (!(n >= 1 and n <= 29) or n != @floor(n)) return null;
    return .{ .curve = @intFromFloat(n) };
}

pub const LINEAR: Tween = .{ .curve = 1 };

/// n as an easing's number, "malformed" where lua's ease(n, x) raises (no easing of that number)
pub fn easeOf(cx: Ctx, n: f64) Error!u8 {
    const y = curve(n) orelse return cx.malformed();
    return y.curve;
}

/// easing n from l to r played as a whole (Phira's ClampedTween), nil when it doesn't move: Phira divides by 0 there
pub fn slice(arena: std.mem.Allocator, n: u8, l: f64, r: f64) Error!?Tween {
    const from, const to = .{ ease.ease(n, l), ease.ease(n, r) };
    if (from == to) return null;
    const s = try arena.create(Slice);
    s.* = .{ .n = n, .l = l, .r = r, .from = from, .to = to };
    return .{ .slice = s };
}

/// the bezier easing from (0, 0) to (1, 1) through { x1, y1, x2, y2 }, solved for x as Phira's BezierTween does
pub const Bezier = struct {
    x1: f64,
    y1: f64,
    x2: f64,
    y2: f64,
    samples: [21]f64,

    fn sample(a1: f64, a2: f64, t: f64) f64 {
        return ((((a1 - a2) * 3 + 1) * t + (a2 * 3 - a1 * 6)) * t + a1 * 3) * t;
    }

    fn slope(a1: f64, a2: f64, t: f64) f64 {
        return (((a1 - a2) * 3 + 1) * 3 * t + (a2 * 3 - a1 * 6) * 2) * t + a1 * 3;
    }

    pub fn eval(b: *const Bezier, x: f64) f64 {
        if (x == 0 or x == 1) return x;
        const id: usize = if (x > 0) @intFromFloat(min(@floor(x / 0.05), 19)) else 0;
        const fid: f64 = @floatFromInt(id);
        var t = 0.05 * (fid + (x - b.samples[id]) / (b.samples[id + 1] - b.samples[id]));
        const s = slope(b.x1, b.x2, t);
        if (s >= 1e-3) {
            for (0..4) |_| {
                const d = slope(b.x1, b.x2, t);
                if (d <= 1e-7) break;
                t = t - (sample(b.x1, b.x2, t) - x) / d;
            }
        } else if (s > 1e-7) {
            var lo = 0.05 * fid;
            var hi = 0.05 * (fid + 1);
            t = (lo + hi) / 2;
            for (0..10) |_| {
                const d = sample(b.x1, b.x2, t) - x;
                if (@abs(d) <= 1e-7) break;
                if (d > 0) hi = t else lo = t;
                t = (lo + hi) / 2;
            }
        }
        return sample(b.y1, b.y2, t);
    }
};

pub fn bezier(cx: Ctx, p: Value) Error!*const Bezier {
    const b = try cx.arena.create(Bezier);
    b.* = .{
        .x1 = try cx.num(idx(p, 1)),
        .y1 = try cx.num(idx(p, 2)),
        .x2 = try cx.num(idx(p, 3)),
        .y2 = try cx.num(idx(p, 4)),
        .samples = undefined,
    };
    for (&b.samples, 0..) |*s, i| s.* = Bezier.sample(b.x1, b.x2, @as(f64, @floatFromInt(i)) * 0.05);
    return b;
}

/// Phira's key of bezier points (bezier_key): each to 2 decimals, the first two folded into one 16 bit number, so
/// points that differ a little or fold the same share a key
pub fn bezierKey(cx: Ctx, p: Value) Error![3]i64 {
    var v: [4]f64 = undefined;
    for (&v, 1..) |*x, i| {
        const f = base.num.f32r(base.num.f32r(try cx.num(idx(p, i))) * 100);
        x.* = max(-32768, min(32767, if (f < 0) -@floor(0.5 - f) else @floor(f + 0.5)));
    }
    return .{ @intFromFloat(base.num.fmod(v[0] * 100 + v[1], 65536)), @intFromFloat(v[2]), @intFromFloat(v[3]) };
}

pub const Curves = std.AutoHashMapUnmanaged([3]i64, *const Bezier);

/// the event lists of a layer or of a line's extended events
pub const TIMED = [_][]const u8{
    "alphaEvents",  "moveXEvents", "moveYEvents", "rotateEvents",  "speedEvents", "scaleXEvents",
    "scaleYEvents", "colorEvents", "textEvents",  "inclineEvents", "gifEvents",   "paintEvents",
};

/// a layer's (or a line's extended) event lists once timed(): null where the table has none
pub const Layer = struct {
    lists: [TIMED.len]?[]const Value = @splat(null),

    pub fn list(layer: *const Layer, comptime key: []const u8) ?[]const Value {
        inline for (TIMED, 0..) |name, i| {
            if (comptime std.mem.eql(u8, name, key)) return layer.lists[i];
        }
        @compileError("no event list " ++ key);
    }

    /// `layer[key] or {}`
    pub fn events(layer: *const Layer, comptime key: []const u8) []const Value {
        return layer.list(key) orelse &.{};
    }
};

/// a line of the chart as convert reads it once timed() went over it
pub const Line = struct {
    v: Value,
    notes: []const Value,
    layers: []const Layer,
    ext: Layer,
};

/// a line's event layers in order, a null one left out. pairs() takes a table only, and math.max a key that is
/// a number only
pub fn layersOf(cx: Ctx, l: Value) Error![]const Value {
    const layers = clock.either(try clock.field(cx, l, "eventLayers"), .null);
    switch (layers) {
        .null => return &.{},
        .object => |m| {
            for (m.entries) |e| if (e.value != .null) return cx.malformed();
            return &.{};
        },
        .array => |list| {
            const out = try cx.arena.alloc(Value, list.items.len);
            var n: usize = 0;
            for (list.items) |layer| {
                if (layer == .null) continue;
                out[n] = layer;
                n += 1;
            }
            return out[0..n];
        },
        .bool, .integer, .float, .number_string, .string => return cx.malformed(),
    }
}

/// a time of no beat (n / 0) is NaN or never to Phira, so what is at one is left out
pub fn timed(cx: Ctx, list: Value) Error![]const Value {
    const all = try clock.ipairs(cx, list);
    // most lists keep every event: they are copied from the first one left out only
    for (all, 0..) |e, i| {
        if (try timeless(cx, e)) {
            const out = try cx.arena.alloc(Value, all.len - 1);
            @memcpy(out[0..i], all[0..i]);
            var n = i;
            for (all[i + 1 ..]) |f| {
                if (try timeless(cx, f)) continue;
                out[n] = f;
                n += 1;
            }
            return out[0..n];
        }
    }
    return all;
}

fn timeless(cx: Ctx, e: Value) Error!bool {
    const start = try clock.field(cx, e, "startTime");
    if (clock.is(try clock.index(cx, start, 3), 0)) return true;
    const end = clock.either(try clock.field(cx, e, "endTime"), start);
    return clock.is(try clock.index(cx, end, 3), 0);
}

fn bezierOn(e: Value) bool {
    const b = get(e, "bezier");
    return truthy(b) and !clock.is(b, 0);
}

fn points(e: Value) Value {
    return clock.either(get(e, "bezierPoints"), base.list(&.{ .{ .integer = 0 }, .{ .integer = 0 }, .{ .integer = 0 }, .{ .integer = 0 } }));
}

/// the chart's bezier easings by key, the first event of a key giving its curve to every other (get_bezier_map)
pub fn beziers(cx: Ctx, lines: []const Line) Error!Curves {
    var curves: Curves = .empty;
    const add = struct {
        fn add(c: Ctx, all: *Curves, events: []const Value) Error!void {
            for (events) |e| {
                if (!bezierOn(e)) continue;
                const p = points(e);
                const key = try bezierKey(c, p);
                const slot = try all.getOrPut(c.arena, key);
                if (!slot.found_existing) slot.value_ptr.* = try bezier(c, p);
            }
        }
    }.add;
    for (lines) |*l| {
        for (l.layers) |*layer| {
            inline for (.{ "alphaEvents", "moveXEvents", "moveYEvents", "rotateEvents" }) |key| try add(cx, &curves, layer.events(key));
        }
        inline for (.{ "paintEvents", "scaleXEvents", "scaleYEvents", "gifEvents", "inclineEvents", "textEvents", "colorEvents" }) |key| {
            try add(cx, &curves, l.ext.events(key));
        }
    }
    return curves;
}

/// an event's easing as Phira picks it (RPEEvent::tween), y (null holds the start) then the number and the part
/// it came from
pub const Picked = struct { y: ?Tween, n: ?f64 = null, l: ?f64 = null, r: ?f64 = null };

/// an event's easing as Phira picks it (RPEEvent::tween): its bezier from the chart's curves, else its RPE number
/// whole or from easingLeft to easingRight
pub fn tween(cx: Ctx, e: Value, curves: *const Curves) Error!Picked {
    if (bezierOn(e)) {
        const p = points(e);
        // a speed event's own: Phira has none for it and fails
        return .{ .y = .{ .bezier = curves.get(try bezierKey(cx, p)) orelse try bezier(cx, p) } };
    }
    const n = try clock.easing(cx, get(e, "easingType"));
    // math.max compares: a number only
    const l = min(1, max(0, base.number(clock.either(get(e, "easingLeft"), .{ .integer = 0 })) orelse return cx.malformed()));
    const r = min(1, max(0, base.number(clock.either(get(e, "easingRight"), .{ .integer = 1 })) orelse return cx.malformed()));
    if (n == 1 or l < EPS and @abs(r - 1) < EPS or l >= r) return .{ .y = curve(n), .n = n };
    return .{ .y = try slice(cx.arena, try easeOf(cx, n), l, r), .n = n, .l = l, .r = r };
}

/// a line run back far before its first event overflows (or is 0 times infinity: NaN), which Phira draws off any
/// screen as it does one at a million, and that keeps its baking short
const FAR = 1e6;
pub fn bound(v: f64) f64 {
    return if (v != v) FAR else min(FAR, max(-FAR, v));
}

/// a value written past a float's range is infinite to Phira, which draws it nowhere: this far is as much nowhere,
/// and what is made of it stays a float
const LIMIT = 1e30;
pub fn limited(v: f64) f64 {
    return min(LIMIT, max(-LIMIT, v));
}

/// the parts a bake may add, and the steps texts or speeds may take, for each of their keys: real charts use a
/// third of it at most, and however wild its curves, a chart gives as much as its keys
pub const SPLITS = 4096;

/// a key { t, v, y } eases to the next by y, or holds without. top: the latest time up to it, see cursor()
pub fn KeyOf(comptime V: type) type {
    return struct { t: f64, v: V, y: ?Tween = null, top: f64 = 0 };
}

/// keys and the one the last cursor() rested on
pub fn ChannelOf(comptime V: type) type {
    return struct { keys: []KeyOf(V), hint: usize = 0 };
}

pub const Key = KeyOf(f64);
pub const Channel = ChannelOf(f64);

/// `top` of each key: the latest time up to it, see cursor()
pub fn tops(keys: anytype) void {
    var top = -std.math.inf(f64);
    for (keys) |*k| {
        top = max(top, k.t);
        k.top = top;
    }
}

/// an event list as Phira keys it (parse_events): each event's start then its end, after `lead` held from 0 when
/// the first starts later. f64 keys: values scaled (part c of a list when given), Value keys: texts as written
pub fn channel(comptime V: type, cx: Ctx, events: []const Value, clk: Clock, scale: f64, curves: *const Curves, lead: ?V, part: ?usize) Error!ChannelOf(V) {
    if (lead != null and events.len == 0) return cx.malformed();
    const first = lead != null and try clock.beat(get(events[0], "startTime"), cx.diag) > 0;
    const keys = try cx.arena.alloc(KeyOf(V), try clock.count(events.len, 2, @intFromBool(first)));
    var n: usize = 0;
    if (first) {
        keys[0] = .{ .t = 0, .v = lead.? };
        n = 1;
    }
    for (events) |e| {
        keys[n] = .{ .t = try clk.sec(get(e, "startTime"), cx.diag), .v = try value(V, cx, get(e, "start"), scale, part), .y = (try tween(cx, e, curves)).y };
        keys[n + 1] = .{ .t = try clk.sec(get(e, "endTime"), cx.diag), .v = try value(V, cx, get(e, "end"), scale, part) };
        n += 2;
    }
    tops(keys);
    return .{ .keys = keys };
}

fn value(comptime V: type, cx: Ctx, v: Value, scale: f64, part: ?usize) Error!V {
    if (V == Value) return v;
    return limited(try cx.num(if (part) |c| idx(v, c) else v) * scale);
}

/// an event list of extra.json as Phira keys it (ExtAnim), part c of a list value: no bezier there, easingLeft and
/// easingRight aren't clamped, and `lead` is held from 0 when the first starts at another beat
pub fn extraChannel(cx: Ctx, events: []const Value, clk: Clock, c: ?usize, lead: ?f64) Error!Channel {
    const first = lead != null and try clock.beat(get(events[0], "startTime"), cx.diag) != 0;
    const keys = try cx.arena.alloc(Key, try clock.count(events.len, 2, @intFromBool(first)));
    var n: usize = 0;
    if (first) {
        keys[0] = .{ .t = 0, .v = lead.? };
        n = 1;
    }
    for (events) |e| {
        const k = try clock.easing(cx, get(e, "easingType"));
        const l = try cx.num(clock.either(get(e, "easingLeft"), .{ .integer = 0 }));
        const r = try cx.num(clock.either(get(e, "easingRight"), .{ .integer = 1 }));
        const whole = if (@abs(l) < EPS and @abs(r - 1) < EPS) curve(k) else null;
        const y = whole orelse try slice(cx.arena, try easeOf(cx, k), l, r);
        const start, const end = .{ get(e, "start"), get(e, "end") };
        keys[n] = .{ .t = try clk.sec(get(e, "startTime"), cx.diag), .v = try cx.num(if (c) |i| idx(start, i) else start), .y = y };
        keys[n + 1] = .{ .t = try clk.sec(get(e, "endTime"), cx.diag), .v = try cx.num(if (c) |i| idx(end, i) else end) };
        n += 2;
    }
    tops(keys);
    return .{ .keys = keys };
}

/// the key Phira's cursor rests on at t as the song plays (Anim::set_time): the last one that no key up to it is
/// later than t, the first when none. with `left`, as t is neared from before
pub fn cursor(ev: anytype, t: f64, left: bool) usize {
    const keys = ev.keys;
    const past = struct {
        fn past(k: anytype, time: f64, l: bool) bool {
            return k.top < time or k.top == time and !l;
        }
    }.past;
    var lo: usize = 0;
    var hi: usize = keys.len - 1;
    var h = ev.hint;
    // the key of the last call is most often the one again or a near one: steps from it double until past t
    var step: usize = 1;
    if (past(keys[h], t, left)) {
        while (h + step <= hi and past(keys[h + step], t, left)) : (step *= 2) h += step;
        lo, hi = .{ h, @min(hi, h + step - 1) };
    } else {
        while (h >= step and !past(keys[h - step], t, left)) : (step *= 2) h -= step;
        lo, hi = .{ if (h >= step) h - step else 0, if (h == 0) 0 else h - 1 };
    }
    while (lo < hi) {
        const mid = (lo + hi + 1) / 2;
        if (past(keys[mid], t, left)) lo = mid else hi = mid - 1;
    }
    ev.hint = lo;
    return lo;
}

/// keys at t: from the one the cursor rests on to the next. before the first, its easing runs back (a line
/// shrinking to a scale at beat 300 is that much larger before)
pub fn at(ev: *Channel, t: f64, left: bool) f64 {
    const i = cursor(ev, t, left);
    const k = ev.keys[i];
    if (i + 1 >= ev.keys.len or k.y == null or ev.keys[i + 1].t == k.t) return k.v;
    const n = ev.keys[i + 1];
    return k.v + (n.v - k.v) * k.y.?.eval((t - k.t) / (n.t - k.t));
}

/// at(), the run back before the first key bounded
pub fn bounded(ev: *Channel, t: f64, left: bool) f64 {
    const v = at(ev, t, left);
    return if (t < ev.keys[0].t) bound(v) else v;
}

pub fn total(channels: []Channel, t: f64, left: bool) f64 {
    var sum: f64 = 0;
    for (channels) |*ev| sum = sum + bounded(ev, t, left);
    return sum;
}

pub fn stamps(cx: Ctx, channels: []const Channel, times: *std.ArrayList(f64)) Error!void {
    var n: usize = 0;
    for (channels) |ev| n += ev.keys.len;
    try times.ensureUnusedCapacity(cx.arena, n);
    for (channels) |ev| {
        for (ev.keys) |k| times.appendAssumeCapacity(k.t);
    }
}
