//! a document baked into the official chart, each line kept until it or the bpm list changes. a line of what the
//! official chart says bakes here, any other (Phira's) is converted as the fan chart it exports to
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const num = base.num;
const ease = @import("ease");
const phc = @import("phc");
const fan = @import("fan");
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;
const time = @import("time.zig");
const rpe = @import("rpe.zig");
const Mark = time.Mark;
const TPB = doc_zig.TPB;

// every list runs from FIRST to LAST: the game crashes on an empty list or past the last end
const FIRST: f64 = -999999;
const LAST: f64 = 1000000000;
/// the seconds a converted line is baked up to, the same whatever the chart holds so its bake stays kept
const END: f64 = 100000;

/// a line baked, its extras' object when it has any
const Baked = struct { line: phc.Line, extras: ?[]const u8 };

/// each line's baked phc.Line by its id, owned, good for one bpm list (bake.lua's bpmKey) and one base bpm, and the
/// chart's effects and videos as extras' keys. it lives with its document: ids of another mean nothing here
pub const Cache = struct {
    gpa: Allocator,
    /// the bpm list the lines were baked at
    key: std.ArrayList(doc_zig.Bpm) = .empty,
    base: f64 = 0,
    lines: std.AutoHashMapUnmanaged(Id, Baked) = .empty,
    /// the effects' and videos' keys, null until baked
    top: ?[]const u8 = null,
    curves: Curves,

    pub fn init(gpa: Allocator) Cache {
        return .{ .gpa = gpa, .curves = .{ .arena = .init(gpa) } };
    }

    pub fn deinit(self: *Cache) void {
        forget(self, null);
        self.curves.arena.deinit();
        self.lines.deinit(self.gpa);
        self.key.deinit(self.gpa);
    }

    fn free(self: *Cache, baked: Baked) void {
        inline for (.{ "speed", "above", "below", "move", "rotate", "alpha" }) |list| self.gpa.free(@field(baked.line, list));
        if (baked.extras) |text| self.gpa.free(text);
    }

    fn drop(self: *Cache, id: Id) void {
        if (self.lines.fetchRemove(id)) |kv| self.free(kv.value);
    }

    // bakeLine's hit: bpmKey's %.17g text of the list equal, and the base bpm by lua's == (a nan never hits)
    fn holds(self: *const Cache, bpm: []const doc_zig.Bpm, base_bpm: f64) bool {
        if (self.key.items.len != bpm.len or self.base != base_bpm) return false;
        for (self.key.items, bpm) |x, y| {
            if (!sameText(x.beat, y.beat) or !sameText(x.bpm, y.bpm)) return false;
        }
        return true;
    }
};

// whether %.17g writes x and y the same: by bits, a nan by its sign only (nan or -nan)
fn sameText(x: f64, y: f64) bool {
    if (std.math.isNan(x) and std.math.isNan(y)) return std.math.signbit(x) == std.math.signbit(y);
    return @as(u64, @bitCast(x)) == @as(u64, @bitCast(y));
}

/// the bpm lasting longest between tick 0 and the last note's end. marks are tempo(doc.bpm), never empty
pub fn baseBpm(marks: []const Mark, doc: *const Doc) f64 {
    if (marks.len == 1) return marks[0].bpm;
    var last: f64 = 0;
    for (doc.lines.items) |*line| {
        for (line.notes.items) |n| last = num.max(last, n.beat + n.hold);
    }
    // spent[k.bpm] of the lua: a bpm's total over the marks holding it
    const spent = struct {
        fn of(ms: []const Mark, lst: f64, bpm: f64) f64 {
            var sum: f64 = 0;
            for (ms, 0..) |k, i| {
                if (k.bpm != bpm) continue;
                const span = num.min(lst, if (i + 1 < ms.len) ms[i + 1].tick else lst) - num.max(0, k.tick);
                if (span > 0) {
                    sum = sum + (span * 60) / (TPB * k.bpm);
                }
            }
            return sum;
        }
    }.of;
    var best = marks[0].bpm;
    for (marks) |k| {
        if (spent(marks, last, k.bpm) > spent(marks, last, best)) best = k.bpm;
    }
    return best;
}

/// a tick in official time, the nearest 1/32 beat at `base_bpm`. marks are tempo(doc.bpm), never empty
pub fn officialClock(marks: []const Mark, base_bpm: f64, tick: f64) f64 {
    return time.round(if (marks.len == 1) tick / 315 else (time.secOf(marks, tick) * base_bpm) / 1.875);
}

/// forgets the lines of these ids (what apply gives as dirty), all of them when null. root among them forgets the
/// chart's extras and every converted line, which the stage and the files change
pub fn forget(cache: *Cache, dirty: ?[]const Id) void {
    const all: []const Id = dirty orelse &.{.root};
    for (all) |id| if (id == .root) {
        if (cache.top) |text| cache.gpa.free(text);
        cache.top = null;
        var it = cache.lines.iterator();
        while (it.next()) |kv| if (dirty == null or kv.value_ptr.extras != null) {
            cache.free(kv.value_ptr.*);
            cache.lines.removeByPtr(kv.key_ptr);
        };
    } else cache.drop(id);
}

/// whether a line says only what the official chart says, so it bakes here: no parent, texture, ui or control, layer
/// 0 events of an easing of 1 to 29 whole, no alpha below 0, notes looking as they do in the game
pub fn plain(doc: *const Doc, line: *const doc_zig.Line) bool {
    if (doc.stage.legacy or doc.stage.rpe < 170) return false;
    const blank: doc_zig.Head = .{ .id = line.id, .z = line.z, .name = line.name, .turns = line.turns };
    if (!std.meta.eql(doc_zig.head(line), blank)) return false;
    for (line.tracks[doc_zig.LAYERED..]) |track| if (track.items.len > 0) return false;
    for (line.tracks[0..doc_zig.LAYERED], 0..) |track, k| for (track.items) |e| {
        if (e.layer != 0 or e.left != 0 or e.right != 1 or !(e.ease >= 1 and e.ease <= ease.NAMES.len and @floor(e.ease) == e.ease)) return false;
        if (k == @backingInt(doc_zig.Track.alpha) and (e.from < 0 or e.to < 0)) return false;
    };
    for (line.notes.items) |n| {
        const looks: doc_zig.Note = .{ .id = n.id, .type = n.type, .beat = n.beat, .hold = n.hold, .x = n.x, .above = n.above, .speed = n.speed };
        if (!std.meta.eql(n, looks)) return false;
    }
    return true;
}

// whether the document holds a file of that name
fn hasFile(ctx: *anyopaque, name: []const u8) bool {
    const doc: *const Doc = @ptrCast(@alignCast(ctx));
    const id = doc.names.get(name) orelse return false;
    const at = doc.where(id) orelse return false;
    return at.list == .files;
}

// a line converted as the fan chart of it and the lines it follows, its lists and extras copied to gpa
fn convertLine(arena: Allocator, gpa: Allocator, doc: *const Doc, index: u32, base_bpm: f64) base.Error!Baked {
    var up: [doc_zig.LINEAGE]u32 = undefined;
    const above = doc.ancestors(index, &up);
    const chain = try arena.alloc(u32, above.len + 1);
    for (above, 0..) |a, i| chain[above.len - 1 - i] = a;
    chain[above.len] = index;
    var text: std.Io.Writer.Allocating = .init(arena);
    rpe.writeChart(doc, chain, &text.writer) catch return error.OutOfMemory;
    var diag: base.Diagnostic = .{};
    const source = base.parse(arena, text.written()) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Json => unreachable,
    };
    var fixed: fan.Fixed = .{ .bpm = base_bpm, .end = END };
    const files: fan.Files = .{ .ctx = @constCast(doc), .has = hasFile };
    const chart = try fan.convert(arena, source, &.{ .info = try rpe.info(arena, doc), .files = &files, .fixed = &fixed }, &diag);
    const l = chart.lines[chart.lines.len - 1];
    var out: Baked = .{ .line = l, .extras = null };
    var made: usize = 0;
    errdefer inline for (.{ "speed", "above", "below", "move", "rotate", "alpha" }, 0..) |list, i| {
        if (i < made) gpa.free(@field(out.line, list));
    };
    inline for (.{ "speed", "above", "below", "move", "rotate", "alpha" }) |list| {
        @field(out.line, list) = try gpa.dupe(@typeInfo(@TypeOf(@field(l, list))).pointer.child, @field(l, list));
        made += 1;
    }
    const extras = fixed.lines.items[fixed.lines.items.len - 1];
    if (!std.mem.eql(u8, extras, "{}")) out.extras = try gpa.dupe(u8, extras);
    return out;
}

// the chart's effects and videos as extras' keys, which the stage's keys follow
fn effectsOf(arena: Allocator, doc: *const Doc, base_bpm: f64) base.Error![]const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    if (!(rpe.writeExtra(doc, &text.writer) catch return error.OutOfMemory)) return "";
    var diag: base.Diagnostic = .{};
    const cx: fan.clock.Ctx = .{ .arena = arena, .diag = &diag };
    const files: fan.Files = .{ .ctx = @constCast(doc), .has = hasFile };
    const keys = try fan.extra.extraKeys(cx, text.written(), 1.875 / base_bpm, .{ .files = &files }, END);
    var top: fan.write.Out = .init(arena);
    try fan.bake.stage(&top, keys, .null, false);
    return top.since(0);
}

/// values are f32r where the lua packs a float, lines are the cache's until forget or the next bake. refuses what
/// the lua or phc.c refuse: no bpm, a time no integer, a value no f32 holds
pub fn bake(arena: Allocator, doc: *const Doc, cache: *Cache) base.Error!phc.Chart {
    if (doc.bpm.items.len == 0) return error.Refused;
    const marks = try time.tempo(arena, doc.bpm.items);
    const base_bpm = baseBpm(marks, doc);
    if (!cache.holds(doc.bpm.items, base_bpm)) {
        forget(cache, null);
        cache.key.clearRetainingCapacity();
        try cache.key.appendSlice(cache.gpa, doc.bpm.items);
        cache.base = base_bpm;
    }
    const all = doc.lines.items;
    // a line following one baked again is baked again
    for (all, 0..) |*line, i| if (line.parent != .none and cache.lines.contains(line.id)) {
        var up: [doc_zig.LINEAGE]u32 = undefined;
        for (doc.ancestors(@intCast(i), &up)) |a| if (!cache.lines.contains(all[a].id)) {
            cache.drop(line.id);
            break;
        };
    };
    const lines = try arena.alloc(phc.Line, all.len);
    const extras = try arena.alloc(?[]const u8, all.len);
    if (cache.curves.size > Curves.LIMIT) {
        _ = cache.curves.arena.reset(.free_all);
        cache.curves = .{ .arena = cache.curves.arena };
    }
    var any = false;
    var ui = false;
    for (all, lines, extras, 0..) |*line, *out, *extra, i| {
        ui = ui or line.ui != .none;
        const baked = cache.lines.get(line.id) orelse made: {
            const fresh: Baked = if (plain(doc, line))
                .{ .line = try bakeLine(arena, &cache.curves, cache.gpa, doc, line, marks, base_bpm), .extras = null }
            else
                try convertLine(arena, cache.gpa, doc, @intCast(i), base_bpm);
            cache.lines.put(cache.gpa, line.id, fresh) catch |err| {
                cache.free(fresh);
                return err;
            };
            break :made fresh;
        };
        out.* = baked.line;
        extra.* = baked.extras;
        any = any or baked.extras != null;
    }
    if (cache.top == null) cache.top = try cache.gpa.dupe(u8, try effectsOf(arena, doc, base_bpm));
    var stage: fan.write.Out = .init(arena);
    try stage.s(cache.top.?);
    try fan.bake.stage(&stage, .{}, try rpe.info(arena, doc), ui);
    var chart_extras: ?[]const u8 = null;
    if (any or stage.len() > 0) {
        var text: fan.write.Out = .init(arena);
        try text.s("{\"lines\":[");
        for (extras, 0..) |e, i| {
            if (i > 0) try text.s(",");
            try text.s(e orelse "{}");
        }
        try text.s("]");
        try text.s(stage.since(0));
        try text.s("}");
        chart_extras = text.since(0);
    }
    const blocks: ?[]const u8 = if (doc.blocks) |text|
        if (std.mem.eql(u8, text, "[]")) null else try std.mem.concat(arena, u8, &.{ ",\"blockAreaList\":", text, "}" })
    else
        null;
    return .{
        .version = 3,
        // a list of no block area is read back as one in phc.c
        .shape = if (doc.blocks != null and blocks == null) 2 else 0,
        .notes = 0,
        .offset = try float(doc.offset),
        .lines = lines,
        .blocks = blocks,
        .extras = chart_extras,
    };
}

// the lists ------------------------------------------------------------------------------------------------------

// f32 of a value the lua writes with %.9g: phc.c refuses inf and nan
fn float(x: f64) error{Refused}!f32 {
    const f: f32 = @floatCast(num.f32r(x));
    if (!std.math.isFinite(f)) return error.Refused;
    return f;
}

// a value the lua writes with %d, which raises for no integer
fn integer(x: f64) error{Refused}!f64 {
    if (@floor(x) != x or !(@abs(x) < 9223372036854775808.0)) return error.Refused;
    return x;
}

// an event in official ticks
const Knot = struct { s: f64, e: f64, from: f64, to: f64, ease: f64 };
// the values at its ends, or at its middle with `steps`, of up to two tracks
const Span = struct { s: f64, e: f64, a: [2]f64, b: [2]f64 };

// eases by easing and length, kept across bakes: charts repeat their phrases, and edits re-bake the same knots
const Curves = struct {
    /// values held before the next bake drops them all
    const LIMIT = 1 << 17;
    arena: std.heap.ArenaAllocator,
    tables: std.AutoHashMapUnmanaged(struct { n: u8, d: u32 }, []f64) = .empty,
    size: usize = 0,

    // the knot's table, null when its values are not kept (an easing not 1 to 29, a long or odd length)
    fn of(self: *Curves, p: Knot) Allocator.Error!?[]f64 {
        const d = p.e - p.s;
        if (!eases(p) or !(d >= 1 and d <= 1 << 16) or @floor(d) != d) return null;
        const arena = self.arena.allocator();
        const got = try self.tables.getOrPut(arena, .{ .n = @trunc(p.ease), .d = @trunc(d) });
        if (!got.found_existing) {
            got.value_ptr.* = arena.alloc(f64, @trunc(d)) catch |err| {
                self.tables.removeByPtr(got.key_ptr);
                return err;
            };
            @memset(got.value_ptr.*, std.math.nan(f64));
            self.size += got.value_ptr.len;
        }
        return got.value_ptr.*;
    }
};

// CURVES[p.ease] of the lua is nil, and calling it raises, for anything but 1 to 29
fn eases(p: Knot) bool {
    return p.ease >= 1 and p.ease <= ease.NAMES.len and @floor(p.ease) == p.ease;
}

// curve is the knot's table: official ticks are integers, so k - p.s is one of its indexes. p eases
inline fn value(p: Knot, curve: ?[]f64, k: f64) f64 {
    if (k >= p.e) return p.to;
    const y = if (curve) |c| y: {
        const slot = &c[@intFromFloat(k - p.s)];
        if (std.math.isNan(slot.*)) slot.* = ease.ease(@trunc(p.ease), (k - p.s) / (p.e - p.s));
        break :y slot.*;
    } else ease.ease(@trunc(p.ease), (k - p.s) / (p.e - p.s));
    return p.from + (p.to - p.from) * y;
}

fn same(comptime n: usize, x: [2]f64, y: [2]f64) bool {
    inline for (0..n) |j| {
        if (x[j] != y[j]) return false;
    }
    return true;
}

// a span as T: a Span, or the phc.Event of `n` tracks (a move event has start2 and end2, shape 1)
fn make(comptime T: type, comptime n: usize, s: f64, e: f64, a: [2]f64, b: [2]f64) error{Refused}!T {
    if (T == Span) return .{ .s = s, .e = e, .a = a, .b = b };
    return if (n > 1)
        .{ .start = @floatCast(s), .end = @floatCast(e), .a = try float(a[0]), .b = try float(b[0]), .a2 = try float(a[1]), .b2 = try float(b[1]), .shape = 1 }
    else
        .{ .start = @floatCast(s), .end = @floatCast(e), .a = try float(a[0]), .b = try float(b[0]), .a2 = 0, .b2 = 0, .shape = 0 };
}

/// cuts [first, LAST] at every event start and end of the tracks, and every tick where one bends (eases, or changes
/// at all with `steps`). the spans are gpa's
fn spans(comptime T: type, comptime n: usize, arena: Allocator, gpa: Allocator, curves: *Curves, tracks: [n][]const Knot, steps: bool, first: f64) base.Error![]T {
    var bounds: std.ArrayList(f64) = .empty;
    try bounds.appendSlice(arena, &.{ first, LAST });
    for (tracks) |t| {
        for (t) |p| {
            for ([2]f64{ p.s, p.e }) |k| {
                if (k > first and k < LAST) try bounds.append(arena, k);
            }
        }
    }
    // no nan passes the test above: a total order. sorting then dropping repeats gives the lua's seen set sorted
    std.sort.pdq(f64, bounds.items, {}, std.sort.asc(f64));
    var unique: usize = 1;
    for (bounds.items[1..]) |k| {
        if (k == bounds.items[unique - 1]) continue;
        bounds.items[unique] = k;
        unique += 1;
    }
    const ks = bounds.items[0..unique];

    var at: [n]usize = @splat(0);
    var out: std.ArrayList(T) = .empty;
    errdefer out.deinit(gpa);
    // the values of the last span
    var last_a = [2]f64{ 0, 0 };
    var last_b = [2]f64{ 0, 0 };
    for (ks[0 .. ks.len - 1], ks[1..]) |k0, k1| {
        // each track's event: the last started at or before k0 (later wins)
        var ps: [n]Knot = undefined;
        var bends = false;
        inline for (&tracks, &ps, &at) |t, *p, *i| {
            while (i.* + 1 < t.len and t[i.* + 1].s <= k0) i.* += 1;
            p.* = t[i.*];
            // the lua raises at the first value it takes inside the knot
            if (!(p.e <= k0) and !eases(p.*)) return error.Refused;
            bends = bends or p.e > k0 and p.from != p.to and (steps or p.ease != 1);
        }
        // a tick by tick walk keeps the eases it computes, a middle with `steps` being no table index
        var cs: [n]?[]f64 = @splat(null);
        if (bends and !steps) inline for (ps, &cs) |p, *c| {
            if (p.e > k0 and p.ease != 1) c.* = try curves.of(p);
        };
        // the values at s, those at the end of the span before
        var a = [2]f64{ 0, 0 };
        if (!steps) inline for (ps, cs, 0..) |p, c, j| {
            a[j] = num.f32r(value(p, c, k0));
        };
        var s = k0;
        while (s < k1) {
            const e = if (bends) num.min(s + 1, k1) else k1;
            var b = [2]f64{ 0, 0 };
            inline for (ps, cs, 0..) |p, c, j| {
                b[j] = num.f32r(value(p, c, if (steps) (s + e) / 2 else e));
            }
            if (steps) a = b;
            defer a = b;
            if (out.items.len > 0 and same(n, last_a, last_b) and same(n, last_b, a) and same(n, a, b)) {
                const last = &out.items[out.items.len - 1];
                if (T == Span) last.e = e else last.end = @floatCast(e);
                s = e;
                continue;
            }
            try out.append(gpa, try make(T, n, s, e, a, b));
            last_a = a;
            last_b = b;
            s = e;
        }
    }
    return out.toOwnedSlice(gpa);
}

// the line ---------------------------------------------------------------------------------------------------------

const Clock = struct {
    marks: []const Mark,
    base: f64,

    fn at(self: Clock, tick: f64) f64 {
        return officialClock(self.marks, self.base, tick);
    }
};

fn knots(arena: Allocator, line: *const doc_zig.Line, track: doc_zig.Track, ot: Clock) Allocator.Error![]Knot {
    const evs = line.tracks[@backingInt(track)].items;
    const lead = if (evs.len > 0) evs[0].from else doc_zig.BLANK[@backingInt(track)];
    const list = try arena.alloc(Knot, evs.len + 1);
    const inf = std.math.inf(f64);
    list[0] = .{ .s = -inf, .e = -inf, .from = lead, .to = lead, .ease = 1 };
    for (evs, list[1..]) |ev, *k| k.* = .{ .s = ot.at(ev.start), .e = ot.at(ev.end), .from = ev.from, .to = ev.to, .ease = ev.ease };
    return list;
}

fn segments(arena: Allocator, curves: *Curves, gpa: Allocator, line: *const doc_zig.Line, comptime names: []const doc_zig.Track, ot: Clock) base.Error![]phc.Event {
    var tracks: [names.len][]const Knot = undefined;
    inline for (names, &tracks) |name, *t| t.* = try knots(arena, line, name, ot);
    return spans(phc.Event, names.len, arena, gpa, curves, tracks, false, FIRST);
}

const Timed = struct { n: *const doc_zig.Note, time: f64, hold: f64 };
const Floor = struct { s: f64, e: f64, v: f64, fp: f64 };

/// one line in the official format, at `base_bpm`
fn bakeLine(arena: Allocator, curves: *Curves, gpa: Allocator, doc: *const Doc, line: *const doc_zig.Line, marks: []const Mark, base_bpm: f64) base.Error!phc.Line {
    const ot: Clock = .{ .marks = marks, .base = base_bpm };
    const bpm32 = try float(base_bpm);
    // the game sums the scroll from the first speed event's start, which official charts put at 0
    const speeds = try spans(Span, 1, arena, arena, curves, .{try knots(arena, line, .speed, ot)}, true, 0);
    const speed_events = try gpa.alloc(phc.Event, speeds.len);
    errdefer gpa.free(speed_events);
    for (speeds, speed_events) |g, *ev| ev.* = .{ .start = @floatCast(g.s), .end = @floatCast(g.e), .a = try float(g.a[0]), .b = 0, .a2 = 0, .b2 = 0, .shape = 0 };
    const line_bpm = num.f32r(base_bpm);

    // phc.ts speedFloor, its sums kept so each note costs a lookup
    const sec = struct {
        fn of(bpm: f64, t: f64) f64 {
            return (t * 1.875) / bpm;
        }
    }.of;
    const floors = try arena.alloc(Floor, speeds.len);
    var fp: f64 = 0;
    for (speeds, floors, 0..) |g, *f, i| {
        const s = num.max(0, sec(line_bpm, g.s));
        if (i > 0) fp = fp + (s - num.max(0, sec(line_bpm, speeds[i - 1].s))) * speeds[i - 1].a[0];
        f.* = .{ .s = s, .e = sec(line_bpm, g.e), .v = g.a[0], .fp = fp };
    }
    const notes = try arena.alloc(Timed, line.notes.items.len);
    var above_count: usize = 0;
    for (line.notes.items, notes) |*n, *e| {
        const t = ot.at(n.beat);
        e.* = .{ .n = n, .time = t, .hold = if (n.type == 3) num.max(1, ot.at(n.beat + n.hold) - t) else 0 };
        // %d of the lua raises first, and phc.c reads no time past 2^53 nor a type but 1 to 4
        if (n.type < 1 or n.type > 4 or @floor(t) != t or !(@abs(t) <= 9007199254740992.0)) return error.Refused;
        _ = try integer(e.hold);
        above_count += @intFromBool(n.above);
    }
    // ids are unique: a total order
    std.sort.pdq(Timed, notes, doc, struct {
        fn less(d: *const Doc, a: Timed, b: Timed) bool {
            if (a.time != b.time) return a.time < b.time;
            return std.mem.lessThan(u8, d.text(a.n.id), d.text(b.n.id));
        }
    }.less);
    const above = try gpa.alloc(phc.Note, above_count);
    errdefer gpa.free(above);
    const below = try gpa.alloc(phc.Note, notes.len - above_count);
    errdefer gpa.free(below);
    var j: usize = 0;
    var k: usize = 0;
    var up: usize = 0;
    var down: usize = 0;
    for (notes) |e| {
        const n = e.n;
        // the line's speed right after time scales a hold, the one up to it gives the floor position
        while (j + 1 < speeds.len and speeds[j + 1].s <= e.time) j += 1;
        const t = sec(line_bpm, e.time);
        while (k + 1 < floors.len and floors[k].e < t) k += 1;
        const g = floors[k];
        const speed = if (n.type == 3) n.speed * speeds[j].a[0] else n.speed;
        const note: phc.Note = .{
            .type = n.type,
            .time = @trunc(e.time),
            .pos = try float(n.x),
            .hold = try float(e.hold),
            .speed = try float(speed),
            .fp = try float(g.fp + (t - g.s) * g.v),
        };
        if (n.above) {
            above[up] = note;
            up += 1;
        } else {
            below[down] = note;
            down += 1;
        }
    }
    const move = try segments(arena, curves, gpa, line, &.{ .x, .y }, ot);
    errdefer gpa.free(move);
    const rotate = try segments(arena, curves, gpa, line, &.{.rotate}, ot);
    errdefer gpa.free(rotate);
    const alpha = try segments(arena, curves, gpa, line, &.{.alpha}, ot);
    return .{
        .bpm = bpm32,
        .counted = false,
        .counts = .{ 0, 0, 0 },
        .speed = speed_events,
        .above = above,
        .below = below,
        .move = move,
        .rotate = rotate,
        .alpha = alpha,
    };
}

test "altale's project bakes to the chart bake.lua gives, again from its cache" {
    const gpa = std.testing.allocator;
    const fixtures = @import("fixtures");
    var diag: base.Diagnostic = .{};
    var doc = try @import("doc.zig").parse(gpa, fixtures.altale, &diag);
    defer doc.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const want = try phc.decode(arena.allocator(), fixtures.altale_phc, &diag);
    var cache: Cache = .init(gpa);
    defer cache.deinit();
    try std.testing.expect(phc.eql(&want, &try bake(arena.allocator(), &doc, &cache)));
    forget(&cache, &.{doc.lines.items[0].id});
    try std.testing.expect(phc.eql(&want, &try bake(arena.allocator(), &doc, &cache)));
}
