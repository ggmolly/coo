//! a document from an official chart
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");
const json = base.json;
const f32r = base.num.f32r;
const phc = @import("phc");
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Ids = doc_zig.Ids;
const Track = doc_zig.Track;
const round = @import("time.zig").round;

const Seg = struct { s: f64, e: f64, a: f64, b: f64 };

// Math.max: NaN wins, 0 is above -0
fn jsMax(a: f64, b: f64) f64 {
    if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64);
    if (a == b) return if (std.math.signbit(a)) b else a;
    return @max(a, b);
}

// official time to ticks at the document's bpm
const Clock = struct {
    bpm: f64,
    line: f64,

    fn tick(self: Clock, t: f64) f64 {
        return round((t * 315 * self.bpm) / self.line);
    }
};

// the line's events of one track, made in import.ts's order
const Events = struct {
    doc: *Doc,
    ids: *Ids,
    line: u32,
    track: Track,
    clock: Clock,
    made: bool = false,
    cur: f64,

    fn push(self: *Events, s: f64, e: f64, from: f64, to: f64) Allocator.Error!void {
        var buf: [16]u8 = undefined;
        const id = try self.doc.intern(self.ids.next(&buf));
        _ = try self.doc.addEv(self.line, self.track, .{
            .id = id,
            .start = self.clock.tick(s),
            .end = self.clock.tick(e),
            .from = from,
            .to = to,
            .ease = 1,
        });
        self.made = true;
        self.cur = to;
    }

    fn jump(self: *Events, k: f64, v: f64, lead: f64) Allocator.Error!void {
        if (v != self.cur) try self.push(k, k, if (self.made) self.cur else lead, v);
    }

    /// import.ts's track: a track from official segments
    fn fill(self: *Events, segs: []const Seg) Allocator.Error!void {
        var lead: ?f64 = null;
        var end = if (segs.len > 0) segs[0].s else 0;
        for (segs) |seg| {
            var s = seg.s;
            var a = seg.a;
            const e = seg.e;
            const b = seg.b;
            // the game holds a segment's first value before it, so through a gap too
            const flat = e <= s or a == b;
            const held = if (flat) b else a;
            if (lead == null) lead = held;
            if (s > end) try self.jump(end, held, lead.?);
            // overlapping the previous segment, it starts where that one ends
            if (s < end and end < e) {
                a += ((b - a) * (end - s)) / (e - s);
                s = end;
            }
            if (flat) try self.jump(s, b, lead.?) else {
                // the first event's from is also the value before it
                if (!self.made and a != lead.?) try self.push(s, s, lead.?, a);
                try self.push(s, e, a, b);
            }
            end = jsMax(s, e);
        }
    }
};

/// the line speed right after official time t
fn speedAt(line: *const phc.Line, t: f64) f64 {
    var i = line.speed.len;
    while (i > 0) {
        i -= 1;
        if (line.speed[i].start <= t) return line.speed[i].a;
    }
    return if (line.speed.len > 0) line.speed[0].a else doc_zig.BLANK[@backingInt(Track.speed)];
}

// a json value written as JSON.stringify writes it, each number as f32 as phc.ts reads the block areas
fn frounded(w: *Writer, v: json.Value) Writer.Error!void {
    switch (v) {
        .nil => try w.writeAll("null"),
        .bool => |b| try w.writeAll(if (b) "true" else "false"),
        .int, .float => try base.fmt.shortest(w, f32r(json.number(v).?)),
        .string => |text| try json.string(w, text),
        .list => |items| {
            try w.writeByte('[');
            for (items, 0..) |item, i| {
                if (i > 0) try w.writeByte(',');
                try frounded(w, item);
            }
            try w.writeByte(']');
        },
        .map => |m| {
            try w.writeByte('{');
            for (m.keys, m.values, 0..) |key, item, i| {
                if (i > 0) try w.writeByte(',');
                try json.string(w, key);
                try w.writeByte(':');
                try frounded(w, item);
            }
            try w.writeByte('}');
        },
    }
}

/// the project's blocks from mode 5's tail `,"blockAreaList":[…]}`, as phc.ts spreads it over the chart and
/// import.ts keeps a truthy blockAreaList. `inner` is the chart's own, `[]` for shape 2
fn blocksOf(gpa: Allocator, tail: []const u8, inner: ?[]const u8) error{ Malformed, OutOfMemory }!?[]const u8 {
    if (tail.len == 0) return error.Malformed;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try std.mem.concat(arena.allocator(), u8, &.{ "{", tail[1..] });
    const root = json.parse(arena.allocator(), text) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Json => return error.Malformed,
    };
    if (root != .map) return error.Malformed;
    for (root.map.keys) |key| {
        if (std.mem.eql(u8, key, "blockAreaList")) break;
    } else return if (inner) |list| try gpa.dupe(u8, list) else null;
    const list = root.map.get("blockAreaList");
    const falsy = switch (list) {
        .nil => true,
        .bool => |b| !b,
        .int => |i| i == 0,
        .float => |f| f == 0 or std.math.isNan(f),
        .string => |s| s.len == 0,
        .list, .map => false,
    };
    if (falsy) return null;
    // a truthy value of no list is refused (parity/DISAGREEMENTS.md)
    if (list != .list) return error.Malformed;
    var out: Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    frounded(&out.writer, list) catch return error.OutOfMemory;
    return try out.toOwnedSlice();
}

/// import.ts's importChart: at the bpm of the chart's line with the most notes, every id from ids.
/// a chart of no lines, a level not of LEVELS or a broken block tail is refused, import.ts raising there
pub fn import(gpa: Allocator, chart: *const phc.Chart, meta: *const doc_zig.Meta, ids: *Ids, diag: *base.Diagnostic) base.Error!Doc {
    if (chart.lines.len == 0) return diag.refuse("malformed");
    var top = &chart.lines[0];
    for (chart.lines[1..]) |*line| if (line.above.len + line.below.len > top.above.len + top.below.len) {
        top = line;
    };
    const bpm: f64 = top.bpm;

    var doc = try Doc.init(gpa, "");
    errdefer doc.deinit();
    var buf: [16]u8 = undefined;
    for (chart.lines, 0..) |*line, z| {
        const clock: Clock = .{ .bpm = bpm, .line = line.bpm };
        const at = try doc.addLine(.{ .id = try doc.intern(ids.next(&buf)), .z = @floatFromInt(z) });
        for ([_][]const phc.Note{ line.above, line.below }, [_]bool{ true, false }) |list, above| for (list) |n| {
            const hold = n.type == 3;
            const t: f64 = @floatFromInt(n.time);
            const speed = speedAt(line, t);
            _ = try doc.addNote(at, .{
                .id = try doc.intern(ids.next(&buf)),
                .type = n.type,
                .beat = clock.tick(t),
                .hold = if (hold) clock.tick(t + n.hold) - clock.tick(t) else 0,
                .x = n.pos,
                .above = above,
                .speed = if (!hold) n.speed else if (speed == 0) 1 else n.speed / speed,
            });
        };
        inline for (doc_zig.TRACKS) |track| {
            const events = switch (track) {
                .x, .y => line.move,
                .rotate => line.rotate,
                .alpha => line.alpha,
                .speed => line.speed,
            };
            const segs = try gpa.alloc(Seg, events.len);
            defer gpa.free(segs);
            for (events, segs) |e, *seg| seg.* = .{ .s = e.start, .e = e.end, .a = value(chart, track, e, true), .b = value(chart, track, e, false) };
            var out: Events = .{ .doc = &doc, .ids = ids, .line = at, .track = track, .clock = clock, .cur = doc_zig.BLANK[@backingInt(track)] };
            try out.fill(segs);
        }
    }
    try doc.keep(&doc.id, ids.next(&buf));
    _ = try doc.addBpm(.{ .id = try doc.intern(ids.next(&buf)), .beat = 0, .bpm = bpm });

    doc.offset = chart.offset;
    const level = for (doc_zig.LEVELS) |known| {
        if (std.mem.eql(u8, known, meta.level)) break known;
    } else return diag.refuse("malformed");
    doc.meta = .{ .level = level, .difficulty = meta.difficulty, .bar = meta.bar };
    doc.meta.title = try gpa.dupe(u8, meta.title);
    doc.meta.composer = try gpa.dupe(u8, meta.composer);
    doc.meta.charter = try gpa.dupe(u8, meta.charter);
    doc.meta.illustrator = try gpa.dupe(u8, meta.illustrator);
    if (meta.cover) |cover| doc.meta.cover = try gpa.dupe(u8, cover);
    if (meta.audio) |audio| {
        const hash = try gpa.dupe(u8, audio.hash);
        errdefer gpa.free(hash);
        doc.meta.audio = .{ .hash = hash, .size = audio.size, .type = try gpa.dupe(u8, audio.type) };
    }
    const inner: ?[]const u8 = if (chart.shape == 2) "[]" else null;
    doc.blocks = if (chart.blocks) |tail| blocksOf(gpa, tail, inner) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Malformed => return diag.refuse("malformed"),
    } else if (inner) |list| try gpa.dupe(u8, list) else null;
    return doc;
}

// a segment's value at its start (or end) on a track. format 1 packs a move's x and y into one number:
// x.880.1000 + y.520
fn value(chart: *const phc.Chart, comptime track: Track, e: phc.Event, start: bool) f64 {
    const v: f64 = if (start) e.a else e.b;
    if (track == .speed) return e.a;
    if (track != .x and track != .y) return v;
    if (chart.version == 3) return if (track == .x) v else if (e.shape != 0) (if (start) e.a2 else e.b2) else 0;
    return if (track == .x) @floor(v / 1000) / 880 else @rem(v, 1000) / 520;
}

test "import.ts and verify.ts on fixtures/phc/tap.phc" {
    const t = std.testing;
    const editor_json = @import("json.zig");
    const verify = @import("verify.zig");
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var diag: base.Diagnostic = .{};
    const chart = try phc.decode(arena.allocator(), @import("fixtures").tap, &diag);
    var ids: Ids = .{ .prefix = "0000".* };
    var doc = try import(t.allocator, &chart, &.{}, &ids, &diag);
    defer doc.deinit();
    const issues = try verify.verify(arena.allocator(), &doc, 20, &diag);

    // the golden is JSON.stringify({ project, issues }) of a 20 s song, the project's lists sorted as a document keeps them
    var out: Writer.Allocating = .init(arena.allocator());
    const w = &out.writer;
    try w.writeAll("{\"project\":");
    try editor_json.write(&doc, w);
    try w.writeAll(",\"issues\":[");
    for (issues, 0..) |issue, i| {
        if (i > 0) try w.writeByte(',');
        try w.print("{{\"kind\":\"{s}\"", .{@tagName(issue.kind)});
        if (issue.line) |line| try w.print(",\"line\":\"{s}\"", .{doc.text(line)});
        try w.writeAll(",\"ids\":[");
        for (issue.ids, 0..) |id, j| try w.print("{s}\"{s}\"", .{ if (j > 0) "," else "", doc.text(id) });
        try w.writeByte(']');
        if (issue.tick) |tick| {
            try w.writeAll(",\"tick\":");
            try base.fmt.shortest(w, tick);
        }
        try w.writeByte('}');
    }
    try w.writeAll("]}");
    try t.expectEqualStrings(@import("fixtures").import, out.written());
}
