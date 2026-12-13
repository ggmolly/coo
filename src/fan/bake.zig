//! rpe.lua's line events baked to official segments, and its `convert` that puts the whole chart together
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const Value = base.Value;
const phc = @import("phc");
const root = @import("root.zig");
const clock = @import("clock.zig");
const curves = @import("curves.zig");
const speed = @import("speed.zig");
const notes = @import("notes.zig");
const text = @import("text.zig");
const extra = @import("extra.zig");
const write = @import("write.zig");

const Ctx = clock.Ctx;
const Error = clock.Error;
const Clock = clock.Clock;
const Channel = curves.Channel;
const Layer = curves.Layer;
const Line = curves.Line;
const Out = write.Out;
const Fit = write.Fit;
const get = base.get;
const truthy = clock.truthy;
const max = base.num.max;
const min = base.num.min;
const f32r = base.num.f32r;

/// RPE canvas
pub const W: f64 = 1350;
pub const H: f64 = 900;
/// the most a baked event is off by: px, degrees, alpha, a colour's 0 to 255 and a scale
pub const TOL = .{ .x = @as(f64, 0.5), .y = @as(f64, 0.5), .r = @as(f64, 0.1), .a = @as(f64, 0.004), .c = @as(f64, 1), .s = @as(f64, 0.005) };
/// every list runs from FIRST to LAST: the game crashes on an empty list or past the last end
pub const FIRST: f64 = -999999;
pub const LAST: f64 = 1000000000;

/// the package's files as rpe.lua asks for them: has(name) is true without a package or its list of files
pub const Has = struct {
    files: ?*const root.Files,

    pub fn has(h: Has, name: Value) bool {
        const f = h.files orelse return true;
        const ask = f.has orelse return true;
        return name == .string and ask(f.ctx, name.string);
    }

    pub fn always(h: Has) bool {
        return h.files == null;
    }
};

/// what a value is as the key of a lua table: numbers by value, strings by their bytes, a table by itself (the
/// mark `i` it's the bpm of). nil is no key: lua raises
fn tableKey(cx: Ctx, v: Value, i: usize) Error![]const u8 {
    return switch (v) {
        .null => cx.malformed(),
        .bool => |b| if (b) "t" else "f",
        .integer, .float, .number_string => key: {
            const x = base.number(v).?;
            const bits: u64 = @bitCast(if (x == 0) 0 else x);
            break :key try std.mem.concat(cx.arena, u8, &.{ "n", std.mem.asBytes(&bits) });
        },
        .string => |bytes| try std.mem.concat(cx.arena, u8, &.{ "s", bytes }),
        .array, .object => try std.mem.concat(cx.arena, u8, &.{ "i", std.mem.asBytes(&i) }),
    };
}

/// a linear segment from va at a to vb at b, n values each (n of its bake)
pub const Seg = struct { a: f64, b: f64, va: [4]f64, vb: [4]f64 };
pub const Segs = struct { list: []Seg, n: usize };

fn lessThan(_: void, a: f64, b: f64) bool {
    return a < b;
}

/// linear segments following f.at(t, left) (n values) within tol, merged when collinear. a `relative` tol grows
/// with values past 1: a scale of billions is baked within its size, not 0.005
pub fn bake(cx: Ctx, f: anytype, n: usize, times: []f64, tol: [4]f64, relative: bool) Error!Segs {
    const Bake = struct {
        cx: Ctx,
        f: @TypeOf(f),
        n: usize,
        tol: [4]f64,
        relative: bool,
        segs: std.ArrayList(Seg) = .empty,
        // the slopes the last segment's merged run allows
        lo: [4]f64 = undefined,
        hi: [4]f64 = undefined,
        budget: f64,

        fn room(b: *const @This(), i: usize, v: f64) f64 {
            return if (b.relative) b.tol[i] * max(1, @abs(v)) else b.tol[i];
        }

        // if f's values vt at t leave the line from va at a to vb at b by more than room allows
        fn off(b: *const @This(), a: f64, bb: f64, va: [4]f64, vb: [4]f64, t: f64, vt: [4]f64) bool {
            for (0..b.n) |i| {
                const x = va[i];
                const v = x + (vb[i] - x) * (t - a) / (bb - a);
                if (@abs(vt[i] - v) > b.room(i, v)) return true;
            }
            return false;
        }

        fn add(b: *@This(), a: f64, bb: f64, va: [4]f64, vb: [4]f64) Error!void {
            var fits = true;
            if (b.segs.items.len > 0) {
                const p = &b.segs.items[b.segs.items.len - 1];
                for (0..b.n) |i| {
                    const x = p.va[i];
                    // the slopes from x passing within room / 4 of every point the run has merged, so a long run
                    // can't drift
                    const near = b.room(i, p.vb[i]) / 4;
                    b.lo[i] = max(b.lo[i], (p.vb[i] - near - x) / (p.b - p.a));
                    b.hi[i] = min(b.hi[i], (p.vb[i] + near - x) / (p.b - p.a));
                    const slope = (vb[i] - x) / (bb - p.a);
                    fits = fits and @abs(p.vb[i] - va[i]) <= near and b.lo[i] <= slope and slope <= b.hi[i];
                }
                if (fits) {
                    p.b, p.vb = .{ bb, vb };
                    return;
                }
            }
            try b.segs.append(b.cx.arena, .{ .a = a, .b = bb, .va = va, .vb = vb });
            b.lo, b.hi = .{ @splat(-std.math.inf(f64)), @splat(std.math.inf(f64)) };
        }

        // [a, b] with f's values at its ends and at m, its middle, halved until each part follows f. a part's
        // middle is one of its whole's quarters, so each part costs f two calls
        fn split(b: *@This(), a: f64, m: f64, bb: f64, va: [4]f64, vm: [4]f64, vb: [4]f64) Error!void {
            if (bb - a > 0.002 and b.budget > 0) {
                const p, const q = .{ (a + m) / 2, (m + bb) / 2 };
                const vp, const vq = .{ b.f.at(p, false), b.f.at(q, false) };
                if (b.off(a, bb, va, vb, p, vp) or b.off(a, bb, va, vb, m, vm) or b.off(a, bb, va, vb, q, vq)) {
                    b.budget = b.budget - 1;
                    try b.split(a, p, m, va, vp, vm);
                    return b.split(m, q, bb, vm, vq, vb);
                }
            }
            try b.add(a, bb, va, vb);
        }
    };
    // numbers only: a total order but for NaN
    std.sort.pdq(f64, times, {}, lessThan);
    var b: Bake = .{ .cx = cx, .f = f, .n = n, .tol = tol, .relative = relative, .budget = curves.SPLITS * @as(f64, @floatFromInt(times.len)) };
    for (1..times.len) |i| {
        const a, const bb = .{ times[i - 1], times[i] };
        if (a < bb) try b.split(a, (a + bb) / 2, bb, f.at(a, false), f.at((a + bb) / 2, false), f.at(bb, true));
    }
    // everything holds after the last key: one with no length there jumps to its value
    const last = times[times.len - 1];
    const v = f.at(last, false);
    if (b.segs.items.len == 0) {
        const held = try cx.arena.alloc(Seg, 1);
        held[0] = .{ .a = 0, .b = 1, .va = v, .vb = v };
        return .{ .list = held, .n = n };
    }
    const p = b.segs.getLast();
    for (0..n) |i| {
        if (@abs(v[i] - p.vb[i]) > b.room(i, v[i])) {
            try b.segs.append(cx.arena, .{ .a = last, .b = last, .va = v, .vb = v });
            break;
        }
    }
    return .{ .list = b.segs.items, .n = n };
}

pub fn flat(g: Seg, n: usize) bool {
    for (0..n) |i| {
        if (g.va[i] != g.vb[i]) return false;
    }
    return true;
}

/// what official() writes of each segment: rpe.lua's SEGMENT with pair(), TINT with rgb(), LISTS with numbers()
/// of the values divided by d, MOVE with position()
pub const Form = union(enum) { segment, tint, lists: f64, move };

// segments as official() lists them: a sloped end gets a flat one to stretch
const Stretched = struct {
    segs: []const Seg,
    pre: bool,
    post: bool,

    fn of(segs: Segs) Stretched {
        return .{ .segs = segs.list, .pre = !flat(segs.list[0], segs.n), .post = !flat(segs.list[segs.list.len - 1], segs.n) };
    }

    fn len(s: Stretched) usize {
        return s.segs.len + @intFromBool(s.pre) + @intFromBool(s.post);
    }

    fn at(s: Stretched, i: usize) Seg {
        if (s.pre and i == 0) {
            const first = s.segs[0];
            return .{ .a = first.a, .b = first.a, .va = first.va, .vb = first.va };
        }
        const j = i - @intFromBool(s.pre);
        if (j == s.segs.len) {
            const last = s.segs[s.segs.len - 1];
            return .{ .a = last.b, .b = last.b, .va = last.vb, .vb = last.vb };
        }
        return s.segs[j];
    }
};

/// segments as official events, in ticks, their values through the form. a list runs from FIRST to LAST: a flat end
/// is stretched there, a sloped one gets a flat event to stretch. this writes them, joined, into the extras
pub fn official(o: *Out, segs: Segs, tick: f64, form: Form) Error!void {
    const s: Stretched = .of(segs);
    const n = s.len();
    for (0..n) |i| {
        const g = s.at(i);
        if (i > 0) try o.s(",");
        try o.s("{\"startTime\":");
        try o.num(if (i == 0) FIRST else g.a / tick);
        try o.s(",\"endTime\":");
        try o.num(if (i == n - 1) LAST else g.b / tick);
        switch (form) {
            .segment => {
                try o.s(",\"start\":");
                try o.num(g.va[0]);
                try o.s(",\"end\":");
                try o.num(g.vb[0]);
            },
            .tint => {
                try o.s(",\"start\":[");
                try o.num(g.va[0] / 255);
                try o.s(",");
                try o.num(g.va[1] / 255);
                try o.s(",");
                try o.num(g.va[2] / 255);
                try o.s("],\"end\":[");
                try o.num(g.vb[0] / 255);
                try o.s(",");
                try o.num(g.vb[1] / 255);
                try o.s(",");
                try o.num(g.vb[2] / 255);
                try o.s("]");
            },
            .lists => |d| {
                try o.s(",\"start\":");
                try write.numbers(o, g.va[0..segs.n], d);
                try o.s(",\"end\":");
                try write.numbers(o, g.vb[0..segs.n], d);
            },
            .move => unreachable,
        }
        try o.s("}");
    }
}

/// official() into the chart's own events, read back as tophc reads the text: MOVE with position(), SEGMENT with
/// pair()
pub fn officialEvents(t: *Fit, segs: Segs, tick: f64, comptime form: Form) Error![]phc.Event {
    const s: Stretched = .of(segs);
    const n = s.len();
    const out = try t.cx.arena.alloc(phc.Event, n);
    for (out, 0..) |*e, i| {
        const g = s.at(i);
        e.* = std.mem.zeroes(phc.Event);
        e.start = t.float(if (i == 0) FIRST else g.a / tick);
        e.end = t.float(if (i == n - 1) LAST else g.b / tick);
        switch (form) {
            .move => {
                e.a = t.float(g.va[0] / W + 0.5);
                e.b = t.float(g.vb[0] / W + 0.5);
                e.a2 = t.float(g.va[1] / H + 0.5);
                e.b2 = t.float(g.vb[1] / H + 0.5);
                e.shape = 1;
            },
            .segment => {
                e.a = t.float(g.va[0]);
                e.b = t.float(g.vb[0]);
            },
            else => comptime unreachable,
        }
    }
    return out;
}

pub const Span = struct { s: f64, e: f64 };

/// the times a line's notes aren't drawn, from its alpha baked in 0 to 255: Phira draws none while it's below 0
pub fn hidden(cx: Ctx, segs: Segs) Error![]Span {
    var list: std.ArrayList(Span) = .empty;
    const inf = std.math.inf(f64);
    for (segs.list, 0..) |g, i| {
        const va, const vb = .{ g.va[0], g.vb[0] };
        if (va < 0 or vb < 0) {
            const cut = g.a + (g.b - g.a) * va / (va - vb);
            const s = if (va < 0) (if (i == 0) -inf else g.a) else cut;
            const e = if (vb < 0) (if (i == segs.list.len - 1) inf else g.b) else cut;
            if (list.items.len > 0 and list.items[list.items.len - 1].e == s) {
                list.items[list.items.len - 1].e = e;
            } else {
                try list.append(cx.arena, .{ .s = s, .e = e });
            }
        }
    }
    return list.items;
}

/// SPAN of rpe.lua, the spans joined
pub fn spans(o: *Out, list: []const Span, tick: f64) Error!void {
    const inf = std.math.inf(f64);
    for (list, 0..) |p, i| {
        if (i > 0) try o.s(",");
        try o.s("{\"startTime\":");
        try o.num(if (p.s == -inf) FIRST else p.s / tick);
        try o.s(",\"endTime\":");
        try o.num(if (p.e == inf) LAST else p.e / tick);
        try o.s("}");
    }
}

// the samplers bake() follows
const One = struct {
    ev: *Channel,
    run: bool,

    pub fn at(s: One, t: f64, left: bool) [4]f64 {
        return .{ if (s.run) curves.bounded(s.ev, t, left) else curves.at(s.ev, t, left), 0, 0, 0 };
    }
};

/// each channel bounded, a value each
pub const Each = struct {
    list: []Channel,

    pub fn at(s: Each, t: f64, left: bool) [4]f64 {
        var v: [4]f64 = @splat(0);
        for (s.list, 0..) |*ev, c| v[c] = curves.bounded(ev, t, left);
        return v;
    }
};

pub fn one(ev: *Channel, run: bool) One {
    return .{ .ev = ev, .run = run };
}

const Fade = struct {
    alpha: []Channel,
    scale: ?f64,

    pub fn at(s: Fade, t: f64, left: bool) [4]f64 {
        const sum = curves.total(s.alpha, t, left);
        return .{ if (s.scale) |k| sum * k else min(1, max(0, sum)), 0, 0, 0 };
    }
};

// a step of a line's speed: its height gained over [a, b] by its length, and the height before it
pub const Step = struct { a: f64, b: f64, v: f64, fp: f64 = 0 };

const ZERO = [_]Seg{.{ .a = 0, .b = 1, .va = @splat(0), .vb = @splat(0) }};

/// convert's lines with their moves and turns, as its turn(), place() and lineage() read them. those recurse up a
/// line's parents: here a line's chain (it, its parent... its root) is folded from the root in the same order
const Family = struct {
    lines: []const Line,
    xs: [][]Channel,
    ys: [][]Channel,
    rot: [][]Channel,
    fathers: []?usize,
    /// rotateWithFather of each line
    follows: []bool,

    /// the line and the lines above it, the root last
    fn chain(f: *const Family, cx: Ctx, i: usize) Error![]usize {
        var n: usize = 1;
        var at = i;
        while (f.fathers[at]) |father| : (at = father) n += 1;
        const out = try cx.arena.alloc(usize, n);
        at = i;
        for (out) |*c| {
            c.* = at;
            at = f.fathers[at] orelse break;
        }
        return out;
    }

    // a line's angle as turn() makes it, its parent's added when it turns with it
    fn turnOf(f: *const Family, j: usize, above: ?f64, t: f64, left: bool) f64 {
        const own = curves.total(f.rot[j], t, left);
        if (above) |father| if (f.follows[j]) return own + father;
        return own;
    }

    fn turn(f: *const Family, line: []const usize, t: f64, left: bool) f64 {
        var k = line.len - 1;
        var angle = f.turnOf(line[k], null, t, left);
        while (k > 0) {
            k -= 1;
            angle = f.turnOf(line[k], angle, t, left);
        }
        return angle;
    }

    // a line's place in RPE pixels as place() makes it: a child moves in its parent's rotated frame
    fn place(f: *const Family, line: []const usize, t: f64, left: bool) [2]f64 {
        var k = line.len - 1;
        var x = curves.total(f.xs[line[k]], t, left);
        var y = curves.total(f.ys[line[k]], t, left);
        if (k == 0) return .{ x, y };
        var angle = f.turnOf(line[k], null, t, left);
        while (k > 0) {
            k -= 1;
            const j = line[k];
            const cx, const cy = .{ curves.total(f.xs[j], t, left), curves.total(f.ys[j], t, left) };
            const r = angle * (@as(f64, std.math.pi) / 180.0);
            const cos, const sin = .{ @cos(r), @sin(r) };
            x, y = .{ x + cx * cos - cy * sin, y + cx * sin + cy * cos };
            if (k > 0) angle = f.turnOf(j, angle, t, left);
        }
        return .{ x, y };
    }

    // when a line or one above it starts or ends a move or a turn
    fn lineage(f: *const Family, cx: Ctx, line: []const usize, times: *std.ArrayList(f64)) Error!void {
        for (line) |j| {
            try curves.stamps(cx, f.rot[j], times);
            try curves.stamps(cx, f.ys[j], times);
            try curves.stamps(cx, f.xs[j], times);
        }
    }

    /// line i's moves, turns and parent as convert reads them
    fn read(f: *const Family, cv: *Convert, i: usize, fathers: []f64) Error!void {
        const l = &f.lines[i];
        f.xs[i] = try cv.channels(l, "moveXEvents", 1);
        f.ys[i] = try cv.channels(l, "moveYEvents", 1);
        // RPE turns clockwise, the official format counterclockwise
        f.rot[i] = try cv.channels(l, "rotateEvents", -1);
        // as Phira, a line without one has none
        fathers[i] = try cv.cx.num(clock.either(get(l.v, "father"), .{ .integer = -1 })) + 1;
        f.follows[i] = truthy(get(l.v, "rotateWithFather"));
    }
};

const Move = struct {
    family: *const Family,
    line: []const usize,

    pub fn at(s: Move, t: f64, left: bool) [4]f64 {
        const p = s.family.place(s.line, t, left);
        return .{ p[0], p[1], 0, 0 };
    }
};

const Turn = struct {
    family: *const Family,
    line: []const usize,

    pub fn at(s: Turn, t: f64, left: bool) [4]f64 {
        return .{ s.family.turn(s.line, t, left), 0, 0, 0 };
    }
};

// a holder of event lists, which the lua writes the timed lists back into: a table
fn layer(cx: Ctx, holder: Value) Error!Layer {
    if (holder != .object and holder != .array) return cx.malformed();
    var out: Layer = .{};
    inline for (curves.TIMED, 0..) |key, i| {
        const list = get(holder, key);
        if (truthy(list)) out.lists[i] = try curves.timed(cx, list);
    }
    return out;
}

// a line's bezier easings added to the chart's, then the latest end of its moves, turns, fades, scales and texts
fn early(cx: Ctx, bez: *curves.Curves, l: *const Line, clk: Clock, ends: *f64) Error!void {
    try curves.beziers(cx, bez, l);
    for (l.layers) |*ly| {
        inline for (.{ "alphaEvents", "moveXEvents", "moveYEvents", "rotateEvents" }) |key| {
            for (ly.events(key)) |e| ends.* = max(ends.*, try clk.sec(get(e, "endTime"), cx.diag));
        }
    }
    inline for (.{ "scaleXEvents", "scaleYEvents", "textEvents" }) |key| {
        for (l.ext.events(key)) |e| ends.* = max(ends.*, try clk.sec(get(e, "endTime"), cx.diag));
    }
}

/// rpe.lua's M.convert: the chart (RPE json, decoded) as the official chart with its extras' json, null for none.
/// `pkg` is the .pez it came in (none when its `info` is nil), its `offset` added to the chart's
pub fn convert(arena: Allocator, chart: Value, pkg: *const root.Package, diag: *base.Diagnostic) base.Error!phc.Chart {
    const cx: Ctx = .{ .arena = arena, .diag = diag };
    const bpmList = try curves.timed(cx, try clock.field(cx, chart, "BPMList"));
    const all = try clock.ipairs(cx, get(chart, "judgeLineList"));
    // the lua reads the clock after the lines, both refusing only "malformed": which comes first can't show
    const clk = try clock.newClock(arena, base.list(bpmList), diag);
    const marks = clk.marks;
    const lines = try arena.alloc(Line, all.len);
    var bez: curves.Curves = .empty;
    var cv: Convert = .{ .cx = cx, .clk = clk, .curves = &bez, .tick = undefined, .maxTime = undefined };
    const family: Family = .{
        .lines = lines,
        .xs = try arena.alloc([]Channel, lines.len),
        .ys = try arena.alloc([]Channel, lines.len),
        .rot = try arena.alloc([]Channel, lines.len),
        .fathers = try arena.alloc(?usize, lines.len),
        .follows = try arena.alloc(bool, lines.len),
    };
    const fathers = try arena.alloc(f64, lines.len);
    var finish: f64 = 0;
    var real = false;
    // the latest end of a move, turn, fade, scale or text
    var ends = -std.math.inf(f64);
    // a line's events are read once while they are in cache. what the lua reads of them later only refuses as
    // "malformed" where it does: late before the end of the chart, later before the parents
    var late = false;
    var later = false;
    for (all, lines, 0..) |l, *line, i| {
        // the lua writes the timed notes back into the line
        if (l != .object and l != .array) return cx.malformed();
        const own = get(l, "notes");
        const timedNotes = if (truthy(own)) try curves.timed(cx, own) else &.{};
        const holders = try curves.layersOf(cx, l);
        const layers = try arena.alloc(Layer, holders.len);
        for (holders, layers) |h, *out| out.* = try layer(cx, h);
        const ext = get(l, "extended");
        line.* = .{ .v = l, .notes = timedNotes, .layers = layers, .ext = try layer(cx, if (truthy(ext)) ext else base.list(&.{})) };
        for (line.notes) |n| {
            finish = max(finish, try clk.sec(get(n, "endTime"), diag));
            real = real or !clock.is(get(n, "isFake"), 1);
        }
        if (!late) early(cx, &bez, line, clk, &ends) catch |err| switch (err) {
            error.Refused => late = true,
            else => |e| return e,
        };
        if (!late and !later) family.read(&cv, i, fathers) catch |err| switch (err) {
            error.Refused => later = true,
            else => |e| return e,
        };
    }
    if (!real and pkg.fixed == null) return diag.refuse("This chart has no notes");
    // the game bursts a held note every half beat of its line's bpm, so lines get the song's longest-lasting bpm,
    // which also sets the time unit notes are rounded to (1/32 beat)
    var spent: std.StringHashMapUnmanaged(f64) = .empty;
    const named = try arena.alloc([]const u8, marks.len);
    for (marks, named, 0..) |m, *key, i| key.* = try tableKey(cx, m.bpm, i);
    for (marks, named, 0..) |m, key, i| {
        const slot = try spent.getOrPutValue(arena, key, 0);
        slot.value_ptr.* = slot.value_ptr.* + max(0, (if (i + 1 < marks.len) marks[i + 1].sec else finish) - m.sec);
    }
    var best: usize = 0;
    for (named, 0..) |key, i| {
        if (spent.get(key).? > spent.get(named[best]).?) best = i;
    }
    const bpm = if (pkg.fixed) |f| f.bpm else try marks[best].tempo(diag);
    const tick = 1.875 / bpm;

    // whether the package has a file the chart names, which isn't shown without it
    const own = truthy(pkg.info);
    const has: Has = .{ .files = if (own) pkg.files else null };

    if (late) return cx.malformed();
    // Phira eases an RPE chart's speed events only when the package asks, the speed itself from RPE 1.7 on and the
    // height before
    const info: Value = if (own) pkg.info else .null;
    const easedSpeed = clock.yes(get(info, "useRpe170Speed")) and !pkg.pec;
    const meta = get(chart, "META");
    if (meta != .object and meta != .string and meta != .array) return cx.malformed();
    const modern = clock.version(get(meta, "RPEVersion")) >= 170;
    // Phira's end of the chart (max_time): a second past the last note, move, turn, fade, scale or text. lua's
    // math.max keeps the first of its largest, as max(finish, ends) of the same events does
    const maxTime = if (pkg.fixed) |f| f.end else max(finish, ends) + 1;
    var top: Out = .init(arena);
    var effects: extra.Keys = .{};
    if (own) if (pkg.extra) |source| {
        effects = try extra.extraKeys(cx, source, tick, has, maxTime);
    };
    cv.tick, cv.maxTime = .{ tick, maxTime };
    if (later) return cx.malformed();
    // as Phira, a parent must be a line and no line may be its own parent's parent
    const walked = try arena.alloc(usize, lines.len);
    @memset(walked, std.math.maxInt(usize));
    for (lines, 0..) |_, i| {
        walked[i] = i;
        var f = fathers[i];
        while (f != 0) {
            if (!(f >= 1 and f <= @as(f64, @floatFromInt(lines.len)) and f == @floor(f))) return diag.refuse("a line's parent isn't one of its lines");
            const j: usize = @intFromFloat(f - 1);
            if (walked[j] == i) return diag.refuse("its lines are their own parents");
            walked[j] = i;
            f = fathers[j];
        }
    }
    for (fathers, family.fathers) |f, *father| father.* = if (f == 0) null else @intFromFloat(f - 1);

    var ex: Out = .init(arena);
    try ex.s("{\"lines\":[");
    var looks: Out = .init(arena);
    var seen: Out = .init(arena);
    var any = false;
    var ui = false;
    // the lines' text, counted from where it starts: the offset before it is read last, as the lua does
    var t: Fit = .{ .cx = cx };
    var out: std.ArrayList(phc.Line) = .empty;
    // what a line is made of dies with it: its memory is taken again by the next line
    var line_arena: std.heap.ArenaAllocator = .init(arena);
    const scratch = line_arena.allocator();
    const lc: Ctx = .{ .arena = scratch, .diag = diag };
    cv.cx = lc;
    for (lines, 0..) |*l, i| {
        _ = line_arena.reset(.retain_capacity);
        seen.cut(0);
        const ext = &l.ext;
        // an image the package lacks or an empty text draws nothing, a text is only on a plain line, and a paint
        // line (Phira's brush) only stamps while its radius is above 0
        const tex = get(l.v, "Texture");
        var texture: ?Value = if (truthy(tex) and !(tex == .string and std.mem.eql(u8, tex.string, "line.png"))) tex else null;
        const lost = texture != null and !has.has(texture.?);
        if (lost) texture = null;
        const paints: ?[]const Value = if (texture == null and !lost) ext.list("paintEvents") else null;
        var brush: ?Segs = if (paints) |p| try cv.extended(p, TOL.x, -1, -1) else null;
        var positive = false;
        if (brush) |b| for (b.list) |g| {
            positive = positive or g.va[0] > 0 or g.vb[0] > 0;
        };
        if (!positive) brush = null;
        const textEvents = ext.list("textEvents");
        const blank = lost or paints != null and brush == null or
            texture == null and paints == null and textEvents != null and (textEvents.?.len == 0 or !truthy(textEvents.?[0]));
        const words: ?[]const Value = if (texture == null and !blank and paints == null) textEvents else null;
        var tint: ?Segs = null;
        var wide: ?Segs = null;
        var tall: ?Segs = null;
        if (!blank) {
            tint = try cv.extended(ext.list("colorEvents"), TOL.c, 255, 255);
            wide = try cv.extended(ext.list("scaleXEvents"), TOL.s, 1, null);
            tall = try cv.extended(ext.list("scaleYEvents"), TOL.s, 1, null);
        }
        // a GIF's frames are read where it is drawn, its length here
        var gif: ?i64 = null;
        if (texture != null and ext.list("gifEvents") != null and own) if (pkg.files) |files| if (files.read) |read| {
            if (texture.? != .string) return lc.malformed();
            gif = text.length(read(files.ctx, texture.?.string, scratch) orelse return lc.malformed());
        };
        const attach = get(l.v, "attachUI");
        // the game can only draw a plain line, so such a line is hidden there and the extras say how it shows
        const drawn = texture != null or words != null or brush != null or truthy(attach) or tint != null or wide != null or tall != null;
        const alpha = try cv.channels(l, "alphaEvents", @as(f64, 1) / 255);
        var stamped: std.ArrayList(f64) = .empty;
        try stamped.append(scratch, 0);
        try curves.stamps(lc, alpha, &stamped);
        const fades = try bake(lc, Fade{ .alpha = alpha, .scale = null }, 1, try scratch.dupe(f64, stamped.items), .{ TOL.a, 0, 0, 0 }, false);
        var hide: []const Span = try hidden(lc, try bake(lc, Fade{ .alpha = alpha, .scale = 255 }, 1, stamped.items, .{ 0.5, 0, 0, 0 }, false));
        var shown = false;
        for (fades.list) |g| shown = shown or !blank and (g.va[0] != 0 or g.vb[0] != 0);

        // the line's speed as steps whose value is Phira's height gained over them by their length, so notes are
        // where it puts them: one step where the speed holds, else 50 ms ones. past the end nothing moves
        var speeds: std.ArrayList([]const Value) = .empty;
        for (l.layers) |*ly| {
            const list = ly.events("speedEvents");
            if (list.len > 0 and truthy(list[0])) try speeds.append(scratch, list);
        }
        const heights = if (easedSpeed)
            try speed.easedHeights(lc, speeds.items, clk, maxTime, &bez, modern)
        else
            try speed.legacyHeights(lc, speeds.items, clk, maxTime);
        const sp = try steps(lc, heights, maxTime);
        // the game reads an event's ticks and speed as floats and sums the line's scroll from them: notes are
        // placed on the same sums, or one resting on its line sits below it by the rounding and isn't drawn
        var fp: f64 = 0;
        const stepTimes = try scratch.alloc([2]f64, sp.len);
        for (sp, stepTimes) |*g, *st| {
            const s, const e = .{ f32r(g.a / tick), f32r(g.b / tick) };
            g.a, g.b, g.v = .{ s * tick, e * tick, f32r(g.v) };
            g.fp, fp = .{ fp, fp + (g.b - g.a) * g.v };
            st.* = .{ s, e };
        }

        var above: std.ArrayList(notes.Note) = .empty;
        var below: std.ArrayList(notes.Note) = .empty;
        var fakeAbove: std.ArrayList(notes.Note) = .empty;
        var fakeBelow: std.ArrayList(notes.Note) = .empty;
        for (l.notes, 1..) |n, k| {
            const note = try notes.note(lc, n, k, clk, tick, sp, has, &seen);
            const list = if (clock.is(get(n, "above"), 1))
                (if (note.fake) &fakeAbove else &above)
            else if (note.fake) &fakeBelow else &below;
            try list.append(scratch, note);
        }

        const any_notes = above.items.len > 0 or below.items.len > 0 or fakeAbove.items.len > 0 or fakeBelow.items.len > 0;
        if (!(any_notes or shown or truthy(attach)) and pkg.fixed == null) continue;
        var times: std.ArrayList(f64) = .empty;
        try times.append(scratch, 0);
        const chain = try family.chain(lc, i);
        try family.lineage(lc, chain, &times);
        // both bake the list the lua sorts once, in place
        const moves = try bake(lc, Move{ .family = &family, .line = chain }, 2, times.items, .{ TOL.x, TOL.y, 0, 0 }, false);
        const turns = try bake(lc, Turn{ .family = &family, .line = chain }, 1, times.items, .{ TOL.r, 0, 0, 0 }, false);
        const incline = try cv.extended(ext.list("inclineEvents"), TOL.r, 0, 0);
        if (out.items.len > 0) try ex.s(",");
        const lineFrom = ex.len();
        try ex.s("{");
        const more = ex.len();
        const lookFrom = looks.len();
        try notes.texts(above.items, &looks, lookFrom, &seen, 1);
        try notes.texts(below.items, &looks, lookFrom, &seen, 0);
        // Phira draws no note of a line standing for a part of the screen
        if (truthy(attach) and any_notes) hide = &.{.{ .s = -std.math.inf(f64), .e = std.math.inf(f64) }};
        if (fakeAbove.items.len > 0) {
            try ex.comma(more);
            try ex.s("\"fakeAbove\":[");
            try notes.fakes(&ex, fakeAbove.items, &seen);
            try ex.s("]");
        }
        if (fakeBelow.items.len > 0) {
            try ex.comma(more);
            try ex.s("\"fakeBelow\":[");
            try notes.fakes(&ex, fakeBelow.items, &seen);
            try ex.s("]");
        }
        const looked = looks.since(lookFrom);
        if (looked.len > 0) {
            try ex.comma(more);
            try ex.s("\"looks\":[");
            try ex.s(looked);
            try ex.s("]");
        }
        looks.cut(lookFrom);
        if (texture) |name| {
            if (name != .string) return lc.malformed();
            try ex.comma(more);
            try ex.s("\"texture\":");
            try ex.quote(name.string);
        }
        if (words) |list| {
            try ex.comma(more);
            try ex.s("\"text\":[");
            try text.says(lc, &ex, list, clk, tick, &bez);
            try ex.s("]");
        }
        if (brush) |segs| try add(&ex, more, "brush", segs, tick, .segment);
        if (truthy(attach)) {
            if (attach != .string) return lc.malformed();
            try ex.comma(more);
            try ex.s("\"ui\":");
            try ex.quote(attach.string);
        }
        const z = get(l.v, "zOrder");
        if (truthy(z) and !clock.is(z, 0)) {
            try ex.comma(more);
            try ex.s("\"z\":");
            try ex.num(try lc.num(z));
        }
        if (tint) |segs| try add(&ex, more, "color", segs, tick, .tint);
        if (wide) |segs| try add(&ex, more, "scaleX", segs, tick, .segment);
        if (tall) |segs| try add(&ex, more, "scaleY", segs, tick, .segment);
        if (drawn) try add(&ex, more, "alpha", fades, tick, .segment);
        if (hide.len > 0) {
            try ex.comma(more);
            try ex.s("\"hide\":[");
            try spans(&ex, hide, tick);
            try ex.s("]");
        }
        const cover = get(l.v, "isCover");
        if (any_notes and truthy(cover) and !clock.is(cover, 1)) {
            try ex.comma(more);
            try ex.s("\"below\":1");
        }
        if (gif) |long| if (long > 0) {
            var ev = try text.played(lc, ext.events("gifEvents"), clk, &bez, long);
            var at: std.ArrayList(f64) = .empty;
            try at.append(scratch, 0);
            try curves.stamps(lc, (&ev)[0..1], &at);
            const segs = try bake(lc, one(&ev, false), 1, at.items, .{ 0.001, 0, 0, 0 }, false);
            try add(&ex, more, "gif", segs, tick, .segment);
        };
        if (incline) |segs| try add(&ex, more, "incline", segs, tick, .segment);
        const controlFrom = ex.len();
        try ex.comma(more);
        try ex.s("\"control\":{");
        const inner = ex.len();
        inline for (CONTROLS) |c| {
            const from = ex.len();
            try ex.comma(inner);
            try ex.s("\"" ++ c[2] ++ "\":");
            if (!try text.control(lc, &ex, get(l.v, c[0]), c[1], c[3], c[4])) ex.cut(from);
        }
        if (ex.len() == inner) ex.cut(controlFrom) else try ex.s("}");
        any = any or ex.len() != more;
        ui = ui or truthy(attach);
        try ex.s("}");
        if (pkg.fixed) |f| try f.lines.append(arena, try arena.dupe(u8, ex.since(lineFrom)));

        try out.append(arena, try cv.line(&t, bpm, above.items, below.items, sp, stepTimes, moves, turns, if (drawn or blank) .{ .list = @constCast(&ZERO), .n = 1 } else fades));
    }
    var offset = try cx.num(get(meta, "offset")) / 1000;
    if (pkg.offset) |shift| {
        // library.lua adds it to the number its text gives, which "-inf" and "-nan" have none of
        if (std.math.isFinite(offset)) {
            offset = write.g9(offset) + shift;
        } else if (std.math.signbit(offset)) return cx.malformed();
    }
    const chartOffset = t.float(offset);
    var items: u64 = out.items.len;
    for (out.items) |ln| items += ln.speed.len + ln.above.len + ln.below.len + ln.move.len + ln.rotate.len + ln.alpha.len;
    if (t.bad or items > phc.MAX_COUNT) return t.refuse();

    try stage(&top, effects, info, ui);
    var extras: ?[]const u8 = null;
    if (any or top.len() > 0) {
        try ex.s("]");
        try ex.s(top.since(0));
        try ex.s("}");
        extras = ex.since(0);
    }
    return .{ .version = 3, .shape = 0, .notes = 0, .offset = chartOffset, .lines = out.items, .blocks = null, .extras = extras };
}

/// the chart's own keys of its extras: extra.json's effects and videos, then the manifest's when they aren't
/// Phira's defaults. `ui` tells a line carries a part of the screen
pub fn stage(top: *Out, effects: extra.Keys, info: Value, ui: bool) Error!void {
    if (effects.effects.len > 0) {
        try top.s(",\"effects\":[");
        try top.s(effects.effects);
        try top.s("]");
    }
    if (effects.videos.len > 0) {
        try top.s(",\"videos\":[");
        try top.s(effects.videos);
        try top.s("]");
    }
    const dim = clock.number(get(info, "backgroundDim")) orelse 0.6;
    if (dim != 0.6) {
        try top.s(",\"dim\":");
        try top.num(dim);
    }
    const ratio = @as(f64, 16) / 9;
    const aspect = clock.number(get(info, "aspectRatio")) orelse ratio;
    const forced = clock.yes(get(info, "forceAspectRatio"));
    if (forced or aspect < ratio - 1e-4) {
        try top.s(",\"aspect\":");
        try top.num(aspect);
    }
    if (forced) try top.s(",\"forceAspect\":1");
    if (ui and clock.yes(get(info, "useAttachUiFix"))) try top.s(",\"uiFix\":1");
}

/// a line's control lists (posControl...) as { list, value key, extras key, tol, relative }
const CONTROLS = .{
    .{ "alphaControl", "alpha", "alpha", TOL.a, false },
    .{ "sizeControl", "size", "size", TOL.s, true },
    .{ "posControl", "pos", "x", TOL.s, true },
    .{ "yControl", "y", "speed", TOL.s, true },
};

// add(key, "[" .. official(segs, tick, form) .. "]")
fn add(ex: *Out, more: usize, comptime key: []const u8, segs: Segs, tick: f64, form: Form) Error!void {
    try ex.comma(more);
    try ex.s("\"" ++ key ++ "\":[");
    try official(ex, segs, tick, form);
    try ex.s("]");
}

/// the steps of a line's speed, from the heights its speed events give
fn steps(cx: Ctx, heights: []Channel, maxTime: f64) Error![]Step {
    var bounds: std.ArrayList(f64) = .empty;
    try bounds.appendSlice(cx.arena, &.{ 0, maxTime });
    for (heights) |ev| {
        for (ev.keys) |k| {
            if (k.t < maxTime) try bounds.append(cx.arena, k.t);
        }
    }
    std.sort.pdq(f64, bounds.items, {}, lessThan);
    var sp: std.ArrayList(Step) = .empty;
    const Steps = struct {
        fn height(all: []Channel, t: f64, left: bool) f64 {
            var sum: f64 = 0;
            for (all) |*ev| sum = sum + curves.at(ev, t, left);
            return sum;
        }

        fn step(c: Ctx, all: []Channel, list: *std.ArrayList(Step), a: f64, b: f64) Error!void {
            const v = (height(all, b, true) - height(all, a, false)) / (b - a);
            if (list.items.len > 0 and list.items[list.items.len - 1].v == v) {
                list.items[list.items.len - 1].b = b;
            } else {
                try list.append(c.arena, .{ .a = a, .b = b, .v = v });
            }
        }
    };
    const b_ = bounds.items;
    var budget = curves.SPLITS * @as(f64, @floatFromInt(b_.len));
    for (1..b_.len) |k| {
        const a, const b = .{ b_[k - 1], b_[k] };
        var steady = true;
        for (heights) |*ev| {
            const j = curves.cursor(ev, (a + b) / 2, false);
            const y = ev.keys[j].y;
            steady = steady and (j + 1 >= ev.keys.len or y == null or y.?.linear());
        }
        const n: f64 = if (steady) 1 else min(@ceil((b - a) / 0.05), max(1, budget));
        budget = budget - n;
        var j: f64 = 0;
        const last: f64 = if (a < b) n - 1 else -1;
        while (j <= last) : (j += 1) try Steps.step(cx, heights, &sp, a + (b - a) * j / n, a + (b - a) * (j + 1) / n);
    }
    try Steps.step(cx, heights, &sp, maxTime, maxTime + 1000);
    return sp.items;
}

/// how far the line has scrolled at t: the steps before t's summed, then what its own adds
pub fn floor(sp: []const Step, t: f64) f64 {
    var lo: usize = 0;
    var hi: usize = sp.len - 1;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (t <= sp[mid].b) hi = mid else lo = mid + 1;
    }
    const g = sp[lo];
    return g.fp + (min(t, g.b) - g.a) * g.v;
}

/// what convert's local functions share
const Convert = struct {
    cx: Ctx,
    clk: Clock,
    curves: *const curves.Curves,
    tick: f64,
    maxTime: f64,

    /// a line's event lists of one kind, one per layer that has some
    fn channels(cv: *Convert, l: *const Line, comptime key: []const u8, scale: f64) Error![]Channel {
        var out: std.ArrayList(Channel) = .empty;
        for (l.layers) |*ly| {
            const events = ly.events(key);
            if (events.len > 0 and truthy(events[0])) try out.append(cv.cx.arena, try curves.channel(f64, cv.cx, events, cv.clk, scale, cv.curves, null, null));
        }
        return out.items;
    }

    /// an extended event list as baked segments, null when it never leaves `rest`: a scale (rest 1), an angle (0) or
    /// a colour's three values (255). `lead` is held from 0 to the first event
    fn extended(cv: *Convert, events: ?[]const Value, tol: f64, rest: f64, lead: ?f64) Error!?Segs {
        const list = events orelse return null;
        if (list.len == 0 or !truthy(list[0])) return null;
        const start = get(list[0], "start");
        const parts: usize = if (start == .object or start == .array) 3 else 1;
        const chans = try cv.cx.arena.alloc(Channel, parts);
        for (chans, 1..) |*c, k| c.* = try curves.channel(f64, cv.cx, list, cv.clk, 1, cv.curves, lead, if (parts == 3) k else null);
        var times: std.ArrayList(f64) = .empty;
        try times.append(cv.cx.arena, 0);
        try curves.stamps(cv.cx, chans, &times);
        const segs = try bake(cv.cx, Each{ .list = chans }, parts, times.items, .{ tol, tol, tol, 0 }, rest == 1);
        for (segs.list) |g| {
            for (0..parts) |c| {
                if (g.va[c] != rest or g.vb[c] != rest) return segs;
            }
        }
        return null;
    }

    /// LINE of rpe.lua as tophc reads it
    fn line(cv: *Convert, t: *Fit, bpm: f64, above: []const notes.Note, below: []const notes.Note, sp: []const Step, at: []const [2]f64, moves: Segs, turns: Segs, alpha: Segs) Error!phc.Line {
        var l: phc.Line = .{ .bpm = 0, .counted = false, .counts = .{ 0, 0, 0 }, .speed = &.{}, .above = &.{}, .below = &.{}, .move = &.{}, .rotate = &.{}, .alpha = &.{} };
        l.bpm = t.float(bpm);
        l.above = try notes.emit(t, above);
        l.below = try notes.emit(t, below);
        const speeds = try t.cx.arena.alloc(phc.Event, sp.len);
        for (sp, at, speeds, 0..) |g, se, *e, k| {
            e.* = std.mem.zeroes(phc.Event);
            e.start = t.float(se[0]);
            e.end = t.float(if (k == sp.len - 1) LAST else se[1]);
            e.a = t.float(g.v);
        }
        l.speed = speeds;
        l.move = try officialEvents(t, moves, cv.tick, .move);
        l.rotate = try officialEvents(t, turns, cv.tick, .segment);
        l.alpha = try officialEvents(t, alpha, cv.tick, .segment);
        return l;
    }
};
