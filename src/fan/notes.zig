//! rpe.lua's notes: their official values, how one looks when it isn't the default, and their text
const std = @import("std");
const base = @import("base");
const json = base.json;
const Value = json.Value;
const phc = @import("phc");
const clock = @import("clock.zig");
const bake = @import("bake.zig");
const write = @import("write.zig");

const Ctx = clock.Ctx;
const Error = clock.Error;
const Out = write.Out;
const Text = write.Text;
const get = clock.get;
const idx = clock.idx;
const truthy = clock.truthy;

/// RPE tap, hold, flick, drag
const TYPES = [_]u8{ 1, 3, 4, 2 };
/// Phira's own hit sounds, and the one each RPE note type has
const BUILTIN = [_][2][]const u8{ .{ "tap.mp3", "tap" }, .{ "drag.mp3", "drag" }, .{ "flick.mp3", "flick" } };
const OWN = [_][]const u8{ "tap", "tap", "flick", "drag" };

/// a note of a line: its time in ticks, its place in the line's notes (from 1), its official values, and its look
/// as the keys written in convert's look buffer from look[0] to look[1]
pub const Note = struct { time: i64, i: usize, kind: u8, x: f64, hold: i64, rate: f64, from: f64, fake: bool, look: [2]usize };

fn byTime(_: void, x: Note, y: Note) bool {
    if (x.time != y.time) return x.time < y.time;
    return x.i < y.i;
}

/// the notes in time order, a real note that looks its own way added to looks by its place in it. (time, i) is a
/// total order: times are whole. looks' list starts at `from`
pub fn texts(notes: []Note, looks: *Out, from: usize, seen: *Out, above: u8) Error!void {
    std.sort.pdq(Note, notes, {}, byTime);
    for (notes, 0..) |n, i| {
        if (n.look[0] == n.look[1]) continue;
        try looks.comma(from);
        try looks.s("{\"above\":");
        try looks.int(above);
        try looks.s(",\"i\":");
        try looks.int(@intCast(i));
        try looks.s(seen.a.written()[n.look[0]..n.look[1]]);
        try looks.s("}");
    }
}

/// texts() of fake notes: each one's NOTE text with its look
pub fn fakes(out: *Out, notes: []Note, seen: *Out) Error!void {
    std.sort.pdq(Note, notes, {}, byTime);
    for (notes, 0..) |n, i| {
        if (i > 0) try out.s(",");
        try out.s("{\"type\":");
        try out.int(n.kind);
        try out.s(",\"time\":");
        try out.int(n.time);
        try out.s(",\"positionX\":");
        try out.g9(n.x);
        try out.s(",\"holdTime\":");
        try out.int(n.hold);
        try out.s(",\"speed\":");
        try out.g9(n.rate);
        try out.s(",\"floorPosition\":");
        try out.g9(n.from);
        try out.s(seen.a.written()[n.look[0]..n.look[1]]);
        try out.s("}");
    }
}

/// the real notes, sorted by texts(), as the chart's: NOTE of rpe.lua read back as tophc reads it
pub fn emit(t: *Text, notes: []const Note) Error![]phc.Note {
    const out = try t.cx.arena.alloc(phc.Note, notes.len);
    for (notes, out, 0..) |n, *q, i| {
        if (i > 0) t.lit(",");
        t.lit("{\"type\":");
        q.type = @intCast(t.int(n.kind));
        t.lit(",\"time\":");
        q.time = t.int(n.time);
        t.lit(",\"positionX\":");
        q.pos = t.float(n.x);
        t.lit(",\"holdTime\":");
        q.hold = t.whole(n.hold);
        t.lit(",\"speed\":");
        q.speed = t.float(n.rate);
        t.lit(",\"floorPosition\":");
        q.fp = t.float(n.from);
        t.lit("}");
    }
    return out;
}

/// `x ~= v` of lua for a value that defaults to v
fn other(x: Value, v: f64) bool {
    return truthy(x) and !clock.is(x, v);
}

/// how a note at sec looks when it isn't the default, as keys after its own. yOffset is px of a 900 high screen at
/// the note's speed (a floor unit is 540). a fake has no hit tint, reach or sound, a sound the package lacks none
pub fn look(cx: Ctx, o: *Out, n: Value, sec: f64, fake: bool, has: bake.Has) Error!void {
    // `<` and math.max compare: a number only
    const alpha = get(n, "alpha");
    if (truthy(alpha) and (json.number(alpha) orelse return cx.malformed()) < 255) {
        try o.s(",\"alpha\":");
        try o.g9(base.num.max(0, json.number(alpha).?) / 255);
    }
    const size = get(n, "size");
    if (other(size, 1)) {
        try o.s(",\"size\":");
        try o.g9(try cx.num(size));
    }
    const visible = get(n, "visibleTime");
    if (truthy(visible) and (json.number(visible) orelse return cx.malformed()) < sec) {
        try o.s(",\"visibleTime\":");
        try o.g9(try cx.num(visible));
    }
    const yOffset = get(n, "yOffset");
    if (other(yOffset, 0)) {
        try o.s(",\"yOffset\":");
        try o.g9(try cx.num(yOffset) * try cx.num(get(n, "speed")) / 540);
    }
    const tint = get(n, "tint");
    if (truthy(tint) and (!clock.is(try clock.index(cx, tint, 1), 255) or !clock.is(idx(tint, 2), 255) or !clock.is(idx(tint, 3), 255))) {
        try o.s(",\"tint\":");
        try write.numbersOf(cx, o, tint, 255);
    }
    if (fake) return;
    const hit = get(n, "tintHitEffects");
    if (truthy(hit)) {
        try o.s(",\"hitTint\":");
        try write.numbersOf(cx, o, hit, 255);
    }
    const reach = get(n, "judgeArea");
    if (other(reach, 1)) {
        try o.s(",\"reach\":");
        try o.g9(try cx.num(reach));
    }
    const hitsound = get(n, "hitsound");
    if (!truthy(hitsound)) return;
    var sound: ?Value = null;
    if (hitsound == .string) for (BUILTIN) |b| {
        if (std.mem.eql(u8, hitsound.string, b[0])) sound = .{ .string = b[1] };
    };
    if (sound == null and has.has(hitsound)) sound = hitsound;
    const s = sound orelse return;
    if (s != .string) return cx.malformed();
    const kind = json.number(get(n, "type"));
    if (kind) |k| if (k >= 1 and k <= 4 and k == @floor(k)) {
        if (std.mem.eql(u8, s.string, OWN[@intFromFloat(k - 1)])) return;
    };
    try o.s(",\"sound\":");
    try o.quote(s.string);
}

/// a note of convert's loop over a line's notes, k its place in them
pub fn note(cx: Ctx, n: Value, k: usize, clk: clock.Clock, tick: f64, sp: []const bake.Step, has: bake.Has, seen: *Out) Error!Note {
    // round() gives lua integers, so the hold's length wraps as the lua's does
    const t0 = clock.round(try clk.sec(get(n, "startTime"), cx.diag) / tick);
    const t1 = clock.round(try clk.sec(get(n, "endTime"), cx.diag) / tick);
    const type_ = json.number(get(n, "type"));
    const kind: ?u8 = if (type_) |x| (if (x >= 1 and x <= 4 and x == @floor(x)) TYPES[@intFromFloat(x - 1)] else null) else null;
    const from = bake.floor(sp, clock.float(t0) * tick);
    const hold: clock.Number = if (kind == 3) clock.sub(t1, t0) else .{ .int = 0 };
    // an official hold's speed is its body's length per second: the line's mean speed over it
    const rate = if (clock.float(hold) != 0) (bake.floor(sp, clock.float(t1) * tick) - from) / (clock.float(hold) * tick) * try cx.num(get(n, "speed")) else try cx.num(get(n, "speed"));
    const fake = clock.is(get(n, "isFake"), 1);
    const x = try cx.num(get(n, "positionX")) / (bake.W * 0.05625);
    const k_ = kind orelse return cx.diag.refuse("bad argument #1 to 'format' (number expected, got nil)");
    const time = try write.integer(cx, t0, 2);
    const whole = try write.integer(cx, hold, 4);
    const from_look = seen.len();
    try look(cx, seen, n, try clk.sec(get(n, "startTime"), cx.diag), fake, has);
    return .{ .time = time, .i = k, .kind = k_, .x = x, .hold = whole, .rate = rate, .from = from, .fake = fake, .look = .{ from_look, seen.len() } };
}
