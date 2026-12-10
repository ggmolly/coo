//! the game's block areas (GameInformation.BlockArea and PreviewBlockControl), ported from web/src/player/blocks.ts:
//! positions are fractions of the play area with y up, times are seconds on the notes' clock
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const json = base.json;
const libm = base.libm;
const f = base.num.f32r;
const judge = @import("root.zig");

pub const Vec = struct { x: f64, y: f64 };
/// the centre, the size and the angle in degrees, counterclockwise, in a play area centred on the origin
pub const BlockPose = extern struct { x: f64, y: f64, w: f64, h: f64, rot: f64 };

pub const Rotate = struct { anchor: Vec, time: f64, easeType: f64, rotation: f64 };
pub const Move = struct { endPosition: Vec, time: f64, easeTypeX: f64, easeTypeY: f64 };
pub const Scale = struct { anchor: Vec, time: f64, easeTypeX: f64, easeTypeY: f64, scale: Vec };

pub const Block = struct {
    topRightPercentage: Vec,
    bottomLeftPercentage: Vec,
    appearTime: f64,
    enableTime: f64,
    disableTime: f64,
    disappearTime: f64,
    isSubtract: bool,
    rotateEvents: []Rotate,
    moveEvents: []Move,
    scaleEvents: []Scale,
};

// a value of a map, nil for anything else
fn field(v: json.Value, key: []const u8) json.Value {
    return if (v == .map) v.map.get(key) else .nil;
}

// what is not a number is NaN, as js's undefined in arithmetic
fn number(v: json.Value, key: []const u8, rounded: bool) f64 {
    const x = json.number(field(v, key)) orelse return std.math.nan(f64);
    return if (rounded) f(x) else x;
}

fn vec(v: json.Value, key: []const u8, rounded: bool) Vec {
    const p = field(v, key);
    return .{ .x = number(p, "x", rounded), .y = number(p, "y", rounded) };
}

fn list(v: json.Value, key: []const u8) []const json.Value {
    const l = field(v, key);
    return if (l == .list) l.list else &.{};
}

// js's truthiness of a decoded value
fn truthy(v: json.Value, rounded: bool) bool {
    return switch (v) {
        .nil => false,
        .bool => |b| b,
        .int => |i| i != 0,
        .float => |x| (if (rounded) f(x) else x) != 0 and !std.math.isNan(x),
        .string => |s| s.len > 0,
        .list, .map => true,
    };
}

/// one entry of a blockAreaList, its numbers rounded with f32r when `rounded` (read from a .phc, as phc.ts does).
/// a field of the wrong kind reads as js's undefined
pub fn parse(arena: Allocator, value: json.Value, rounded: bool) Allocator.Error!Block {
    const rotate = list(value, "rotateEvents");
    const move = list(value, "moveEvents");
    const scale = list(value, "scaleEvents");
    const b: Block = .{
        .topRightPercentage = vec(value, "topRightPercentage", rounded),
        .bottomLeftPercentage = vec(value, "bottomLeftPercentage", rounded),
        .appearTime = number(value, "appearTime", rounded),
        .enableTime = number(value, "enableTime", rounded),
        .disableTime = number(value, "disableTime", rounded),
        .disappearTime = number(value, "disappearTime", rounded),
        .isSubtract = truthy(field(value, "isSubtract"), rounded),
        .rotateEvents = try arena.alloc(Rotate, rotate.len),
        .moveEvents = try arena.alloc(Move, move.len),
        .scaleEvents = try arena.alloc(Scale, scale.len),
    };
    for (rotate, b.rotateEvents) |e, *to| to.* = .{
        .anchor = vec(e, "anchor", rounded),
        .time = number(e, "time", rounded),
        .easeType = number(e, "easeType", rounded),
        .rotation = number(e, "rotation", rounded),
    };
    for (move, b.moveEvents) |e, *to| to.* = .{
        .endPosition = vec(e, "endPosition", rounded),
        .time = number(e, "time", rounded),
        .easeTypeX = number(e, "easeTypeX", rounded),
        .easeTypeY = number(e, "easeTypeY", rounded),
    };
    for (scale, b.scaleEvents) |e, *to| to.* = .{
        .anchor = vec(e, "anchor", rounded),
        .time = number(e, "time", rounded),
        .easeTypeX = number(e, "easeTypeX", rounded),
        .easeTypeY = number(e, "easeTypeY", rounded),
        .scale = vec(e, "scale", rounded),
    };
    return b;
}

/// BlockArea.Mirror, in place: runs before anything else
pub fn mirrorBlock(b: *Block) void {
    const right = b.topRightPercentage.x;
    b.topRightPercentage.x = 1 - b.bottomLeftPercentage.x;
    b.bottomLeftPercentage.x = 1 - right;
    for (b.rotateEvents) |*e| {
        e.anchor.x = 1 - e.anchor.x;
        e.rotation = -e.rotation;
    }
    for (b.moveEvents) |*e| e.endPosition.x = 1 - e.endPosition.x;
    for (b.scaleEvents) |*e| e.anchor.x = 1 - e.anchor.x;
}

pub fn visible(b: *const Block, t: f64) bool {
    return b.appearTime <= t and t < b.disappearTime;
}

pub fn enabled(b: *const Block, t: f64) bool {
    return b.enableTime <= t and t < b.disableTime;
}

// GetEase: 15 eases sampled at 101 points, read with linear interpolation. 0 is linear, then quad, cubic, quart and
// quint as in / out / in-out, 13 holds the start and 14 jumps to the end
const EASES = table: {
    @setEvalBranchQuota(10_000_000);
    var table: [15][101]f64 = undefined;
    for (&table, 0..) |*row, kind| for (row, 0..) |*v, k| {
        v.* = if (kind == 14) 1 else if (kind == 0) f(@as(f64, k) / 100) else 0;
    };
    for ([_]usize{ 1, 4, 7, 10 }) |g| {
        const p: f64 = g / 3 + 2;
        for (0..101) |k| {
            table[g][k] = f(libm.pow(f(@as(f64, k) / 100), p));
            table[g + 1][k] = f(1 - f(libm.pow(f(f(@as(f64, k) / -100) + 1), p)));
        }
        for (0..100) |k| table[g + 2][k] =
            if (k < 50) f(table[g][2 * k] * 0.5) else f(f(table[g + 1][2 * (k - 50)] * 0.5) + 0.5);
        table[g + 2][100] = 1;
    }
    break :table table;
};

// a type that names no ease is NaN, where js would throw
fn ease(kind: f64, progress: f64) f64 {
    if (!(kind >= 0 and kind <= 14 and @floor(kind) == kind)) return std.math.nan(f64);
    const row = &EASES[@as(usize, @trunc(kind))];
    const x = progress * 100;
    if (std.math.isNan(x)) return x;
    const i = @trunc(x);
    if (i >= 100) return row[100];
    if (i < 0) return row[0];
    const k: usize = @trunc(i);
    const v = row[k] + (x - i) * (row[k + 1] - row[k]);
    return if (v < 0) 0 else judge.jsMin(v, 1);
}

fn current(events: anytype, t: f64) isize {
    var i: isize = -1;
    while (i + 1 < @as(isize, @intCast(events.len)) and events[@intCast(i + 1)].time <= t) i += 1;
    return i;
}

fn safeDiv(n: f64, d: f64) f64 {
    return if (d == 0) 1 else n / d;
}

/// the block at t in a play area W by H, eased by the game's GetEase, which is not `ease`. scale and rotation move
/// the center around each event's anchor by the change since the previous event only, size and angle are absolute
pub fn blockPose(b: *const Block, t: f64, W: f64, H: f64) BlockPose {
    const Pose = struct {
        W: f64,
        H: f64,
        t: f64,
        c: Vec,

        fn world(s: *const @This(), p: Vec) Vec {
            return .{ .x = (p.x - 0.5) * s.W, .y = (p.y - 0.5) * s.H };
        }

        fn progress(s: *const @This(), a: f64, next: f64, kind: f64) f64 {
            return ease(kind, (s.t - a) / (next - a));
        }

        fn around(s: *@This(), anchor: Vec, sx: f64, sy: f64) void {
            const a = s.world(anchor);
            s.c = .{ .x = a.x + sx * (s.c.x - a.x), .y = a.y + sy * (s.c.y - a.y) };
        }

        fn turn(s: *@This(), anchor: Vec, deg: f64) void {
            if (deg == 0) return;
            const a = s.world(anchor);
            const r = deg * 0.017453292;
            const cos = libm.cos(r);
            const sin = libm.sin(r);
            const dx = s.c.x - a.x;
            const dy = s.c.y - a.y;
            s.c = .{ .x = a.x + dx * cos - dy * sin, .y = a.y + dx * sin + dy * cos };
        }
    };
    var s: Pose = .{ .W = W, .H = H, .t = t, .c = undefined };
    const tr = s.world(b.topRightPercentage);
    const bl = s.world(b.bottomLeftPercentage);
    const start: Vec = .{ .x = (tr.x + bl.x) / 2, .y = (tr.y + bl.y) / 2 };
    var size: Vec = .{ .x = tr.x - bl.x, .y = tr.y - bl.y };
    s.c = start;

    const se = b.scaleEvents;
    const si = current(se, t);
    if (si >= 0) {
        const n: usize = @intCast(si);
        for (1..n + 1) |j| s.around(
            se[j - 1].anchor,
            safeDiv(se[j].scale.x, se[j - 1].scale.x),
            safeDiv(se[j].scale.y, se[j - 1].scale.y),
        );
        const cur = se[n];
        var sc = cur.scale;
        if (n + 1 < se.len) {
            const next = se[n + 1];
            sc = .{
                .x = cur.scale.x + s.progress(cur.time, next.time, cur.easeTypeX) * (next.scale.x - cur.scale.x),
                .y = cur.scale.y + s.progress(cur.time, next.time, cur.easeTypeY) * (next.scale.y - cur.scale.y),
            };
            s.around(cur.anchor, safeDiv(sc.x, cur.scale.x), safeDiv(sc.y, cur.scale.y));
        }
        size = .{ .x = size.x * sc.x, .y = size.y * sc.y };
    }

    var rot: f64 = 0;
    const re = b.rotateEvents;
    const ri = current(re, t);
    if (ri >= 0) {
        const n: usize = @intCast(ri);
        for (1..n + 1) |j| s.turn(re[j - 1].anchor, re[j].rotation - re[j - 1].rotation);
        const cur = re[n];
        rot = cur.rotation;
        if (n + 1 < re.len) {
            const next = re[n + 1];
            rot = cur.rotation + s.progress(cur.time, next.time, cur.easeType) * (next.rotation - cur.rotation);
            s.turn(cur.anchor, rot - cur.rotation);
        }
    }

    var pos = s.c;
    const me = b.moveEvents;
    const mi = current(me, t);
    if (mi >= 0) {
        const n: usize = @intCast(mi);
        const cur = me[n];
        var m = cur.endPosition;
        if (n + 1 < me.len) {
            const next = me[n + 1];
            m = .{
                .x = m.x + s.progress(cur.time, next.time, cur.easeTypeX) * (next.endPosition.x - m.x),
                .y = m.y + s.progress(cur.time, next.time, cur.easeTypeY) * (next.endPosition.y - m.y),
            };
        }
        const w = s.world(m);
        pos = .{ .x = w.x + s.c.x - start.x, .y = w.y + s.c.y - start.y };
    }
    return .{ .x = pos.x, .y = pos.y, .w = @abs(size.x), .h = @abs(size.y), .rot = rot };
}

/// JudgeControl.TryGetBlockingBlock: subtract areas cut holes by parity, and both the drawn areas and the ones moved
/// by `inset` (normal shrunk, subtract grown) must block. areas are enabled at t but stand where they were at `drawn`
pub fn blocking(areas: []const Block, t: f64, drawn: f64, x: f64, y: f64, W: f64, H: f64, inset: f64) bool {
    var normal = false;
    var subtract: u32 = 0;
    var normalInset = false;
    var subtractInset: u32 = 0;
    for (areas) |*b| {
        // a hidden area is parked far off the play area
        if (!enabled(b, t) or !visible(b, drawn)) continue;
        const p = blockPose(b, drawn, W, H);
        if (p.w < 1e-4 or p.h < 1e-4) continue;
        const r = (-p.rot * std.math.pi) / 180;
        const dx = x - p.x;
        const dy = y - p.y;
        const lx = @abs((dx * libm.cos(r) - dy * libm.sin(r)) / p.w);
        const ly = @abs((dx * libm.sin(r) + dy * libm.cos(r)) / p.h);
        if (lx <= 0.5 and ly <= 0.5) {
            if (b.isSubtract) subtract += 1 else normal = true;
        }
        const sign: f64 = if (b.isSubtract) 1 else -1;
        if (lx <= judge.jsMax(0.5 + (sign * inset) / p.w, 0) and ly <= judge.jsMax(0.5 + (sign * inset) / p.h, 0)) {
            if (b.isSubtract) subtractInset += 1 else normalInset = true;
        }
    }
    return normal != (subtract % 2 == 1) and normalInset != (subtractInset % 2 == 1);
}
