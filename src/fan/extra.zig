//! rpe.lua's reading of extra.json: effects and videos
const std = @import("std");
const base = @import("base");
const json = base.json;
const Value = json.Value;
const clock = @import("clock.zig");
const curves = @import("curves.zig");
const bake = @import("bake.zig");
const write = @import("write.zig");

const Ctx = clock.Ctx;
const Error = clock.Error;
const Clock = clock.Clock;
const Channel = curves.Channel;
const Out = write.Out;
const get = clock.get;
const idx = clock.idx;
const truthy = clock.truthy;
const fmod = base.num.fmod;

const PRESETS = [_][]const u8{ "chromatic", "circleBlur", "fisheye", "glitch", "grayscale", "noise", "pixel", "radialBlur", "shockwave", "vignette" };

/// the effects and videos of the extras, each list's items joined
pub const Keys = struct { effects: []const u8 = "", videos: []const u8 = "" };

fn table(v: Value) bool {
    return v == .list or v == .map;
}

/// what a value of extra.json is to Phira, tried in its order: 1 a number, 2 a vec2, 4 a colour (0 to 255 each)
fn shape(v: Value) ?usize {
    if (json.number(v) != null) return 1;
    if (!table(v)) return null;
    const list = json.items(v);
    for (list) |x| {
        if (json.number(x) == null) return null;
    }
    if (list.len == 2) return 2;
    for (list) |item| {
        const x = json.number(item).?;
        if (fmod(x, 1) != 0 or x < 0 or x > 255) return null;
    }
    return if (list.len == 4) 4 else null;
}

const Var = struct {
    name: []const u8,
    value: Value,

    fn lessThan(_: void, a: Var, b: Var) bool {
        return std.mem.lessThan(u8, a.name, b.name);
    }
};

const Extra = struct {
    cx: Ctx,
    clk: Clock,
    tick: f64,
    maxTime: f64,

    fn invalid(x: *const Extra) Error {
        return x.cx.diag.refuse("its extra.json is invalid");
    }

    // a time as Phira takes it: three whole numbers, the last two not below 0
    fn triple(x: *const Extra, t: Value) Error!Value {
        if (!table(t) or json.items(t).len != 3) return x.invalid();
        for (1..4) |i| {
            const n = json.number(idx(t, i)) orelse return x.invalid();
            if (fmod(n, 1) != 0 or i > 1 and n < 0) return x.invalid();
        }
        return t;
    }

    // a time Phira makes NaN of (0 / 0)
    fn none(t: Value) bool {
        return clock.is(idx(t, 2), 0) and clock.is(idx(t, 3), 0);
    }

    fn sec(x: *const Extra, t: Value) Error!f64 {
        return x.clk.sec(try x.triple(t), x.cx.diag);
    }

    // events of values of kind k, which Phira takes only whole. false when one is at no time: Phira's value is NaN
    // around it, so the value is left out
    fn checked(x: *const Extra, list: Value, k: usize) Error!bool {
        var fine = true;
        for (json.items(list)) |e| {
            if (!table(e) or shape(get(e, "start")) != k or shape(get(e, "end")) != k or json.number(get(e, "easingType")) == null) {
                return x.invalid();
            }
            fine = fine and !none(try x.triple(get(e, "startTime"))) and !none(try x.triple(get(e, "endTime")));
        }
        return fine;
    }

    // the times to bake a channel at from s to f, the chart's end at most
    fn within(x: *const Extra, ev: Channel, s: f64, f0: f64) Error![]f64 {
        const f = base.num.max(s, base.num.min(f0, x.maxTime));
        var times: std.ArrayList(f64) = try .initCapacity(x.cx.arena, ev.keys.len + 2);
        times.appendSliceAssumeCapacity(&.{ s, f });
        for (ev.keys) |key| {
            if (key.t > s and key.t < f) times.appendAssumeCapacity(key.t);
        }
        return times.items;
    }

    // an effect's var from s to f: a fixed value or official events, false for none
    fn variable(x: *const Extra, o: *Out, v: Value, s: f64, f: f64) Error!bool {
        const cx = x.cx;
        if (shape(v)) |k| {
            if (k == 1) try o.g9(json.number(v).?) else try write.numbersOf(cx, o, v, if (k == 4) 255 else 1);
            return true;
        }
        if (v == .nil) return false;
        if (!table(v)) return x.invalid();
        const first = idx(v, 1);
        if (!truthy(first)) return false;
        if (!table(first)) return x.invalid();
        const k = shape(get(first, "start")) orelse return x.invalid();
        // an effect that never shows has its vars checked only
        if (!(try x.checked(v, k) and s < f)) return false;
        const list = try cx.arena.alloc(Channel, k);
        for (list, 1..) |*c, part| c.* = try curves.extraChannel(cx, json.items(v), x.clk, if (k > 1) part else null, null);
        const tol: f64 = if (k == 4) 1 else 0.001;
        const segs = try bake.bake(cx, bake.Each{ .list = list }, k, try x.within(list[0], s, f), @splat(tol), k != 4);
        try o.s("[");
        try bake.official(o, segs, x.tick, if (k == 1) .segment else .{ .lists = if (k == 4) 255 else 1 });
        try o.s("]");
        return true;
    }

    // the alpha or dim of a video playing from s: a number or official events, false at `rest`, which is held
    // before them
    fn level(x: *const Extra, o: *Out, comptime key: []const u8, v: Value, rest: f64, s: f64) Error!void {
        if (v == .nil or clock.is(v, rest)) return;
        if (json.number(v)) |n| {
            try o.s(",\"" ++ key ++ "\":");
            return o.g9(n);
        }
        if (!table(v)) return x.invalid();
        if (!(try x.checked(v, 1) and truthy(idx(v, 1)) and s < std.math.inf(f64))) return;
        var ev = try curves.extraChannel(x.cx, json.items(v), x.clk, null, rest);
        const segs = try bake.bake(x.cx, bake.one(&ev, true), 1, try x.within(ev, s, x.maxTime), .{ bake.TOL.a, 0, 0, 0 }, false);
        for (segs.list) |g| {
            if (g.va[0] != rest or g.vb[0] != rest) {
                try o.s(",\"" ++ key ++ "\":[");
                try bake.official(o, segs, x.tick, .segment);
                return o.s("]");
            }
        }
    }
};

/// extra.json's effects and videos as the chart's keys, failing where Phira does. its times are beats of its own
/// bpm, in ticks here, baked up to maxTime. an effect or a video whose file the package lacks is left out
pub fn extraKeys(cx: Ctx, text: []const u8, tick: f64, has: bake.Has, maxTime: f64) Error!Keys {
    const parsed = json.parse(cx.arena, text) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Json => null,
    };
    var x: Extra = .{ .cx = cx, .clk = undefined, .tick = tick, .maxTime = maxTime };
    const extra = parsed orelse return x.invalid();
    const bpm, const effects, const videos = .{ get(extra, "bpm"), get(extra, "effects"), get(extra, "videos") };
    if (!table(extra) or json.number(bpm) == null and !table(bpm) or effects != .nil and !table(effects) or videos != .nil and !table(videos)) {
        return x.invalid();
    }
    var marks: []clock.Mark = undefined;
    if (table(bpm)) {
        const list = json.items(bpm);
        marks = try cx.arena.alloc(clock.Mark, list.len);
        for (list, marks, 0..) |b, *m, i| {
            const at = get(b, "bpm");
            if (!table(b) or json.number(at) == null) return x.invalid();
            const time = try x.triple(get(b, "time"));
            if (clock.is(idx(time, 3), 0)) return x.invalid();
            const beat = try clock.beat(time, cx.diag);
            const s = if (i > 0) marks[i - 1].sec + (beat - marks[i - 1].beat) * 60 / marks[i - 1].num.? else 0.0;
            m.* = .{ .beat = beat, .sec = s, .bpm = at, .num = json.number(at).? };
        }
        if (marks.len == 0) return x.invalid();
    } else {
        marks = try cx.arena.alloc(clock.Mark, 1);
        marks[0] = .{ .beat = 0, .sec = 0, .bpm = bpm, .num = json.number(bpm).? };
    }
    x.clk = .{ .marks = marks };

    var fx: Out = .init(cx.arena);
    var one: Out = .init(cx.arena);
    for (json.items(effects)) |e| {
        const shader = get(e, "shader");
        if (!table(e) or shader != .string) return x.invalid();
        const s = try x.sec(get(e, "start"));
        const f = try x.sec(get(e, "end"));
        const name = shader.string;
        const file: ?[]const u8 = if (name.len > 0 and name[0] == '/') name[1..] else null;
        one.cut(0);
        try one.s("{");
        if (file) |path| {
            try one.s("\"file\":");
            try one.quote(path);
        } else {
            for (PRESETS) |preset| {
                if (std.mem.eql(u8, preset, name)) break;
            } else return cx.diag.refusef(cx.arena, "it uses the unknown shader {s}", .{name});
            try one.s("\"shader\":");
            try one.quote(name);
        }
        // an end at no time (n / 0) is never reached
        try one.s(",\"start\":");
        try one.g9(s / tick);
        try one.s(",\"end\":");
        try one.g9(base.num.min(f / tick, bake.LAST));
        const global = get(e, "global");
        if (global == .bool and global.bool) try one.s(",\"global\":1");
        try vars(&x, &one, get(e, "vars"), s, f);
        try one.s("}");
        // Phira shows an effect from its start until its end: one ending first or at NaN never shows
        if (s < f and (file == null or has.has(.{ .string = file.? }))) {
            try fx.comma(0);
            try fx.s(one.since(0));
        }
    }
    const effectsText = fx.since(0);

    var vx: Out = .init(cx.arena);
    for (json.items(videos)) |v| {
        if (!table(v)) return x.invalid();
        const scale = clock.either(get(v, "scale"), .{ .string = "cropCenter" });
        const path = get(v, "path");
        if (path != .string or scale != .string) return x.invalid();
        const sc = scale.string;
        if (!std.mem.eql(u8, sc, "cropCenter") and !std.mem.eql(u8, sc, "inside") and !std.mem.eql(u8, sc, "fit")) return x.invalid();
        // a path from the root is the same file, as Phira reads a shader's
        const file = if (path.string.len > 0 and path.string[0] == '/') path.string[1..] else path.string;
        const default: Value = .{ .list = &.{ .{ .int = 0 }, .{ .int = 0 }, .{ .int = 1 } } };
        const from = try x.sec(clock.either(get(v, "time"), default));
        one.cut(0);
        try one.s("{\"file\":");
        try one.quote(file);
        try one.s(",\"time\":");
        try one.g9(from / tick);
        if (!std.mem.eql(u8, sc, "cropCenter")) {
            try one.s(",\"scale\":");
            try one.quote(sc);
        }
        try x.level(&one, "alpha", get(v, "alpha"), 1, from);
        try x.level(&one, "dim", get(v, "dim"), 0, from);
        try one.s("}");
        // one starting at NaN or never doesn't play
        if (from < std.math.inf(f64) and has.has(.{ .string = file })) {
            try vx.comma(0);
            try vx.s(one.since(0));
        }
    }
    return .{ .effects = effectsText, .videos = vx.since(0) };
}

// an effect's vars by name, sorted, those with a value in "vars":{...}
fn vars(x: *const Extra, o: *Out, all: Value, s: f64, f: f64) Error!void {
    const cx = x.cx;
    const start = o.len();
    try o.s(",\"vars\":{");
    const from = o.len();
    switch (all) {
        .map => |m| {
            // the names pairs() gives, each with its last value: none whose last value is null
            var seen: std.StringHashMapUnmanaged(void) = .empty;
            try seen.ensureTotalCapacity(cx.arena, std.math.cast(u32, m.keys.len) orelse return error.OutOfMemory);
            var vars_: std.ArrayList(Var) = try .initCapacity(cx.arena, m.keys.len);
            var i = m.keys.len;
            while (i > 0) {
                i -= 1;
                if (seen.getOrPutAssumeCapacity(m.keys[i]).found_existing or m.values[i] == .nil) continue;
                vars_.appendAssumeCapacity(.{ .name = m.keys[i], .value = m.values[i] });
            }
            // names are unique: a total order
            std.sort.pdq(Var, vars_.items, {}, Var.lessThan);
            for (vars_.items) |v| {
                const at = o.len();
                try o.comma(from);
                try o.quote(v.name);
                try o.s(":");
                if (!try x.variable(o, v.value, s, f)) o.cut(at);
            }
        },
        .list => |list| for (list) |v| {
            if (v == .nil) continue;
            var scratch: Out = .init(cx.arena);
            // a var named by a number: lua's quote() can't index it
            if (try x.variable(&scratch, v, s, f)) return cx.malformed();
        },
        else => {},
    }
    if (o.len() == from) o.cut(start) else try o.s("}");
}
