//! the document as a Re:PhiEdit chart with Phira's extra.json and info.yml, and back: what a .pez holds. the
//! bake converts a line through it as a fan chart, so a line previews as its exported chart plays
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");
const Value = base.Value;
const get = base.get;
const fan = @import("fan");
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;
const Ev = doc_zig.Ev;
const Note = doc_zig.Note;
const Vec = doc_zig.Vec;
const Track = doc_zig.Track;
const List = doc_zig.List;
const TPB = doc_zig.TPB;
const time = @import("time.zig");
const edit = @import("edit.zig");

/// RPE's screen in pixels, and a note's x unit in them
const W = fan.bake.W;
const H = fan.bake.H;
const NOTE_X = W * 0.05625;
/// RPE's speed in official units
const SPEED = @as(f64, 2) / 9;
/// the RPE event lists of the tracks, the first five in eventLayers, the others in extended
const KEYS = [_][]const u8{ "moveXEvents", "moveYEvents", "rotateEvents", "alphaEvents", "speedEvents", "scaleXEvents", "scaleYEvents", "colorEvents", "textEvents", "inclineEvents", "paintEvents", "gifEvents" };
/// doc's note types by RPE's (tap, hold, flick, drag), and back
const FROM_RPE = [_]u8{ 1, 3, 4, 2 };
const TO_RPE = [_]u8{ 1, 4, 2, 3 };
const SCALES = [_][]const u8{ "cropCenter", "inside", "fit" };
const CONTROLS = [_][2][]const u8{ .{ "alphaControl", "alpha" }, .{ "sizeControl", "size" }, .{ "posControl", "pos" }, .{ "yControl", "y" } };

/// a track's value in RPE's units: pixels from the middle (an offset on the layers past 0), clockwise degrees,
/// alpha to 255
pub fn toRpe(track: Track, layer: u8, v: f64) f64 {
    const centre: f64 = if (layer == 0) 0.5 else 0;
    return switch (track) {
        .x => (v - centre) * W,
        .y => (v - centre) * H,
        .rotate => -v,
        .alpha => v * 255,
        .speed => v / SPEED,
        else => v,
    };
}

pub fn fromRpe(track: Track, layer: u8, v: f64) f64 {
    const centre: f64 = if (layer == 0) 0.5 else 0;
    return switch (track) {
        .x => v / W + centre,
        .y => v / H + centre,
        .rotate => -v,
        .alpha => v / 255,
        .speed => v * SPEED,
        else => v,
    };
}

fn quote(text: []const u8, w: *Writer) Writer.Error!void {
    return std.json.Stringify.encodeJsonString(text, .{}, w);
}

// a tick as RPE's [beat, numerator, denominator]
fn triple(w: *Writer, tick: f64) Writer.Error!void {
    const t = time.round(tick);
    const whole = @floor(t / TPB);
    try w.print("[{d},{d},{d}]", .{ whole, t - whole * TPB, TPB });
}

fn rgb(w: *Writer, c: f64) Writer.Error!void {
    const n: u32 = if (c >= 0 and c <= 0xFFFFFF) @intFromFloat(c) else 0xFFFFFF;
    try w.print("[{d},{d},{d}]", .{ n >> 16, (n >> 8) & 255, n & 255 });
}

fn key(w: *Writer, comptime name: []const u8, x: f64) Writer.Error!void {
    try w.writeAll(",\"" ++ name ++ "\":");
    try base.writeNumber(w, x);
}

fn value(doc: *const Doc, track: Track, layer: u8, v: f64, w: *Writer) Writer.Error!void {
    switch (track) {
        .color => try rgb(w, v),
        .text => try quote(doc.said(v), w),
        else => try base.writeNumber(w, toRpe(track, layer, v)),
    }
}

fn event(doc: *const Doc, track: Track, e: Ev, w: *Writer) Writer.Error!void {
    try w.writeAll("{\"startTime\":");
    try triple(w, e.start);
    try w.writeAll(",\"endTime\":");
    try triple(w, e.end);
    try w.writeAll(",\"start\":");
    try value(doc, track, e.layer, e.from, w);
    try w.writeAll(",\"end\":");
    try value(doc, track, e.layer, e.to, w);
    try key(w, "easingType", if (e.ease == 0) 1 else e.ease);
    if (e.left != 0 or e.right != 1) {
        try key(w, "easingLeft", e.left);
        try key(w, "easingRight", e.right);
    }
    if (e.ease == 0) {
        try w.writeAll(",\"bezier\":1,\"bezierPoints\":[");
        for ([_]f64{ e.x1, e.y1, e.x2, e.y2 }, 0..) |p, i| {
            if (i > 0) try w.writeByte(',');
            try base.writeNumber(w, p);
        }
        try w.writeByte(']');
    }
    try w.writeAll(",\"linkgroup\":0}");
}

// a layer's events of a track, nothing when it has none: an empty list is not none to Phira (no text blanks the
// line). the document holds the first event's value before it, RPE a rest value for some: an event holding it
// leads. layer 0 of alpha and speed is 0 in RPE without events, 1 in the document
fn events(doc: *const Doc, l: *const doc_zig.Line, track: Track, layer: u8, w: *Writer) Writer.Error!void {
    var first = true;
    for (l.tracks[@backingInt(track)].items) |e| {
        if (e.layer != layer) continue;
        try w.writeAll(if (first) "," else "");
        if (first) try w.print("\"{s}\":[", .{KEYS[@backingInt(track)]});
        if (first and e.start > 0) {
            try event(doc, track, .{ .id = .none, .start = 0, .end = e.start, .from = e.from, .to = e.from, .ease = 1, .layer = layer }, w);
            try w.writeByte(',');
        } else if (!first) try w.writeByte(',');
        first = false;
        try event(doc, track, e, w);
    }
    if (first and layer == 0 and (track == .alpha or track == .speed)) {
        const blank = doc_zig.BLANK[@backingInt(track)];
        try w.print(",\"{s}\":[", .{KEYS[@backingInt(track)]});
        try event(doc, track, .{ .id = .none, .start = 0, .end = TPB, .from = blank, .to = blank, .ease = 1 }, w);
        first = false;
    }
    if (!first) try w.writeByte(']');
}

fn note(doc: *const Doc, n: Note, w: *Writer) Writer.Error!void {
    try w.print("{{\"type\":{d},\"startTime\":", .{TO_RPE[n.type - 1]});
    try triple(w, n.beat);
    try w.writeAll(",\"endTime\":");
    try triple(w, n.beat + n.hold);
    try key(w, "positionX", n.x * NOTE_X);
    try w.print(",\"above\":{d},\"isFake\":{d}", .{ @as(u8, if (n.above) 1 else 2), @intFromBool(n.fake) });
    try key(w, "speed", n.speed);
    try key(w, "size", n.size);
    try key(w, "alpha", n.alpha * 255);
    try key(w, "visibleTime", n.visible);
    try key(w, "yOffset", n.yOffset);
    if (n.reach != 1) try key(w, "judgeArea", n.reach);
    if (n.tint != 0xFFFFFF) {
        try w.writeAll(",\"tint\":");
        try rgb(w, n.tint);
    }
    if (n.hitTint >= 0) {
        try w.writeAll(",\"tintHitEffects\":");
        try rgb(w, n.hitTint);
    }
    if (n.sound != .none) {
        try w.writeAll(",\"hitsound\":");
        try quote(doc.text(n.sound), w);
    }
    try w.writeByte('}');
}

fn writeLine(doc: *const Doc, l: *const doc_zig.Line, father: ?usize, z: ?usize, notes: bool, w: *Writer) Writer.Error!void {
    try w.writeAll("{\"Name\":");
    try quote(if (l.name != .none) doc.text(l.name) else "", w);
    try w.writeAll(",\"Texture\":");
    try quote(if (l.texture != .none) doc.text(l.texture) else "line.png", w);
    try w.print(",\"father\":{d},\"rotateWithFather\":{},\"isCover\":{d},\"bpmfactor\":1.0,\"Group\":0", .{ if (father) |f| @as(i64, @intCast(f)) else -1, l.turns, @intFromBool(l.covers) });
    if (z) |order| try w.print(",\"zOrder\":{d}", .{order});
    if (l.ui != .none) {
        try w.writeAll(",\"attachUI\":");
        try quote(doc.text(l.ui), w);
    }
    // the control lists' own keys, as they came
    if (l.controls != .none) {
        const text = doc.text(l.controls);
        if (text.len > 2) {
            try w.writeByte(',');
            try w.writeAll(text[1 .. text.len - 1]);
        }
    }
    var layers: u8 = 1;
    for (l.tracks[0..doc_zig.LAYERED]) |track| for (track.items) |e| {
        layers = @max(layers, e.layer + 1);
    };
    try w.writeAll(",\"eventLayers\":[");
    for (0..layers) |layer| {
        if (layer > 0) try w.writeByte(',');
        // each list writes its comma before it: the key after the brace takes it
        try w.writeAll("{\"layer\":");
        try w.print("{d}", .{layer});
        for (doc_zig.TRACKS[0..doc_zig.LAYERED]) |track| try events(doc, l, track, @intCast(layer), w);
        try w.writeByte('}');
    }
    try w.writeAll("],\"extended\":{\"layer\":0");
    for (doc_zig.TRACKS[doc_zig.LAYERED..]) |track| try events(doc, l, track, 0, w);
    try w.writeAll("},\"notes\":[");
    if (notes) for (l.notes.items, 0..) |n, i| {
        if (i > 0) try w.writeByte(',');
        try note(doc, n, w);
    };
    try w.writeAll("],\"numOfNotes\":");
    try w.print("{d}}}", .{if (notes) l.notes.items.len else 0});
}

/// the chart as RPE json: all its lines, or the lines at `only` in that order (each one's father its place there)
/// with the notes of the last only. a line's father is the line it follows, its zOrder its place
pub fn writeChart(doc: *const Doc, only: ?[]const u32, w: *Writer) Writer.Error!void {
    const meta = &doc.meta;
    try w.print("{{\"META\":{{\"RPEVersion\":{d}", .{doc.stage.rpe});
    try key(w, "offset", doc.offset * 1000);
    inline for (.{ .{ "name", "title" }, .{ "charter", "charter" }, .{ "composer", "composer" } }) |pair| {
        try w.writeAll(",\"" ++ pair[0] ++ "\":");
        try quote(@field(meta, pair[1]) orelse "", w);
    }
    try w.writeAll(",\"level\":");
    try w.print("\"{s} Lv.{d}\"", .{ meta.level, @floor(meta.difficulty) });
    try w.writeAll(",\"id\":");
    try quote(doc.id, w);
    try w.writeAll("},\"BPMList\":[");
    for (doc.bpm.items, 0..) |b, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"startTime\":");
        try triple(w, if (i == 0) 0 else b.beat);
        try key(w, "bpm", b.bpm);
        try w.writeByte('}');
    }
    try w.writeAll("],\"judgeLineGroup\":[\"Default\"],\"judgeLineList\":[");
    const lines = doc.lines.items;
    if (only) |picked| {
        for (picked, 0..) |at, i| {
            if (i > 0) try w.writeByte(',');
            const father = if (doc.lineAt(lines[at].parent)) |p| std.mem.findScalar(u32, picked[0..i], p) else null;
            try writeLine(doc, &lines[at], father, null, i + 1 == picked.len, w);
        }
    } else for (lines, 0..) |*l, i| {
        if (i > 0) try w.writeByte(',');
        try writeLine(doc, l, if (doc.lineAt(l.parent)) |p| p else null, i, true, w);
    }
    try w.writeAll("]}");
}

fn vec(v: Vec, w: *Writer) Writer.Error!void {
    if (v.n == 1) return base.writeNumber(w, v.v[0]);
    try w.writeByte('[');
    for (v.v[0..v.n], 0..) |c, i| {
        if (i > 0) try w.writeByte(',');
        try base.writeNumber(w, c);
    }
    try w.writeByte(']');
}

// the vars of an effect or a video by name, each a value when held, else its events
fn vars(doc: *const Doc, of: Id, comptime names: ?[]const []const u8, w: *Writer) Writer.Error!void {
    var seen: [32]Id = undefined;
    var count: usize = 0;
    var first = true;
    for (doc.vars.items) |x| {
        if (x.of != of or std.mem.findScalar(Id, seen[0..count], x.name) != null or count == seen.len) continue;
        if (names) |only| for (only) |n| {
            if (std.mem.eql(u8, n, doc.text(x.name))) break;
        } else continue;
        seen[count] = x.name;
        count += 1;
        if (!first or names != null) try w.writeByte(',');
        first = false;
        try quote(doc.text(x.name), w);
        try w.writeByte(':');
        var all: usize = 0;
        for (doc.vars.items) |y| all += @intFromBool(y.of == of and y.name == x.name);
        if (all == 1 and doc_zig.eql(x.from, x.to)) {
            try vec(x.from, w);
            continue;
        }
        try w.writeByte('[');
        var k: usize = 0;
        for (doc.vars.items) |y| {
            if (y.of != of or y.name != x.name) continue;
            if (k > 0) try w.writeByte(',');
            k += 1;
            try w.writeAll("{\"startTime\":");
            try triple(w, y.start);
            try w.writeAll(",\"endTime\":");
            try triple(w, y.end);
            try w.writeAll(",\"start\":");
            try vec(y.from, w);
            try w.writeAll(",\"end\":");
            try vec(y.to, w);
            try key(w, "easingType", y.ease);
            try key(w, "easingLeft", y.left);
            try key(w, "easingRight", y.right);
            try w.writeByte('}');
        }
        try w.writeByte(']');
    }
}

/// Phira's extra.json of the chart's effects and videos, its times beats of the chart's own bpm list. null when it
/// has neither
pub fn writeExtra(doc: *const Doc, w: *Writer) Writer.Error!bool {
    if (doc.effects.items.len == 0 and doc.videos.items.len == 0) return false;
    try w.writeAll("{\"bpm\":[");
    for (doc.bpm.items, 0..) |b, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"time\":");
        try triple(w, if (i == 0) 0 else b.beat);
        try key(w, "bpm", b.bpm);
        try w.writeByte('}');
    }
    try w.writeAll("],\"effects\":[");
    for (doc.effects.items, 0..) |e, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"start\":");
        try triple(w, e.start);
        try w.writeAll(",\"end\":");
        try triple(w, e.end);
        try w.writeAll(",\"shader\":");
        // a file is named from the package's root, one the project lacks too: only its effect is left out
        const shader = doc.text(e.shader);
        try w.writeAll(if (doc.where(e.shader) != null or edit.preset(shader) == null) "\"/" else "\"");
        try std.json.Stringify.encodeJsonStringChars(shader, .{}, w);
        try w.writeByte('"');
        try w.print(",\"global\":{},\"vars\":{{", .{e.global});
        try vars(doc, e.id, null, w);
        try w.writeAll("}}");
    }
    try w.writeAll("],\"videos\":[");
    for (doc.videos.items, 0..) |v, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"path\":");
        try quote(doc.text(v.file), w);
        try w.writeAll(",\"time\":");
        try triple(w, v.beat);
        try w.print(",\"scale\":\"{s}\"", .{SCALES[if (v.scale >= 0 and v.scale <= 2) @intFromFloat(v.scale) else 0]});
        try vars(doc, v.id, &.{ "alpha", "dim" }, w);
        try w.writeByte('}');
    }
    try w.writeAll("]}");
    return true;
}

/// what Phira's manifest says of the stage, as convert reads it
pub fn info(arena: Allocator, doc: *const Doc) Allocator.Error!Value {
    const s = doc.stage;
    return base.object(arena, &.{ "useRpe170Speed", "backgroundDim", "aspectRatio", "forceAspectRatio", "useAttachUiFix" }, &.{
        .{ .bool = !s.legacy }, .{ .float = s.dim }, .{ .float = s.aspect }, .{ .bool = s.forceAspect }, .{ .bool = s.uiFix },
    });
}

/// the files a .pez names in its manifest, by their name in it
pub const Names = struct { chart: []const u8 = "chart.json", song: []const u8, picture: []const u8 };

/// Phira's info.yml, its strings in json's quotes (which yaml reads)
pub fn writeInfo(doc: *const Doc, names: Names, w: *Writer) Writer.Error!void {
    const meta = &doc.meta;
    const s = doc.stage;
    try w.writeAll("id: ");
    try quote(doc.id, w);
    inline for (.{ .{ "name", "title" }, .{ "charter", "charter" }, .{ "composer", "composer" }, .{ "illustrator", "illustrator" } }) |pair| {
        try w.writeAll("\n" ++ pair[0] ++ ": ");
        try quote(@field(meta, pair[1]) orelse "", w);
    }
    try w.print("\nlevel: \"{s} Lv.{d}\"\ndifficulty: ", .{ meta.level, @floor(meta.difficulty) });
    try base.writeNumber(w, meta.difficulty);
    inline for (.{ "chart", "song", "picture" }, .{ "chart", "music", "illustration" }) |field, name| {
        try w.writeAll("\n" ++ name ++ ": ");
        try quote(@field(names, field), w);
    }
    try w.writeAll("\naspectRatio: ");
    try base.writeNumber(w, s.aspect);
    try w.writeAll("\nbackgroundDim: ");
    try base.writeNumber(w, s.dim);
    try w.print("\nforceAspectRatio: {}\nuseAttachUiFix: {}\nuseRpe170Speed: {}\n", .{ s.forceAspect, s.uiFix, !s.legacy });
}

// open -------------------------------------------------------------------------------------------------------------

const Malformed = error{ Malformed, OutOfMemory };

fn number(v: Value, or_: f64) f64 {
    return base.arith(v) orelse or_;
}

fn beatOf(t: Value) Malformed!f64 {
    const den = number(fan.clock.idx(t, 3), 0);
    if (den == 0) return error.Malformed;
    return number(fan.clock.idx(t, 1), 0) + number(fan.clock.idx(t, 2), 0) / den;
}

fn tickOf(t: Value) Malformed!f64 {
    return time.round(try beatOf(t) * TPB);
}

fn colour(v: Value) f64 {
    const r, const g, const b = .{ number(fan.clock.idx(v, 1), 255), number(fan.clock.idx(v, 2), 255), number(fan.clock.idx(v, 3), 255) };
    const byte = struct {
        fn of(x: f64) u32 {
            return @intFromFloat(std.math.clamp(@round(x), 0, 255));
        }
    }.of;
    return @floatFromInt(byte(r) << 16 | byte(g) << 8 | byte(b));
}

const Open = struct {
    doc: *Doc,
    ids: *doc_zig.Ids,

    fn id(self: *Open) Allocator.Error!Id {
        var buf: [16]u8 = undefined;
        return self.doc.intern(self.ids.next(&buf));
    }

    fn text(self: *Open, v: Value) Allocator.Error!Id {
        return if (v == .string and v.string.len > 0) self.doc.intern(v.string) else .none;
    }

    fn put(self: *Open, list: List, line: u32, v: doc_zig.Item) Allocator.Error!void {
        _ = try self.doc.put(list, line, v);
    }

    // the value of an event's end in the document
    fn valueOf(self: *Open, track: Track, layer: u8, v: Value) Allocator.Error!f64 {
        return switch (track) {
            .color => colour(v),
            .text => @floatFromInt(@backingInt(try self.doc.intern(if (v == .string) v.string else ""))),
            else => fromRpe(track, layer, number(v, 0)),
        };
    }

    // a list of events of a layer, `rest` held before the first where Phira holds it there
    fn events(self: *Open, at: u32, track: Track, layer: u8, list: Value, rest: ?f64) Malformed!void {
        const all = base.items(list);
        const in = doc_zig.listOf(track);
        for (all, 0..) |e, i| {
            const start = try tickOf(get(e, "startTime"));
            if (i == 0) if (rest) |r| if (start > 0) {
                const v = fromRpe(track, layer, r);
                try self.put(in, at, .{ .ev = .{ .id = try self.id(), .start = 0, .end = start, .from = v, .to = v, .ease = 1, .layer = layer } });
            };
            var ev: Ev = .{
                .id = try self.id(),
                .start = start,
                .end = try tickOf(get(e, "endTime")),
                .from = try self.valueOf(track, layer, get(e, "start")),
                .to = try self.valueOf(track, layer, get(e, "end")),
                .ease = number(get(e, "easingType"), 1),
                .layer = layer,
                .left = number(get(e, "easingLeft"), 0),
                .right = number(get(e, "easingRight"), 1),
            };
            if (!(ev.ease >= 1 and ev.ease <= 29 and @floor(ev.ease) == ev.ease)) ev.ease = 1;
            if (number(get(e, "bezier"), 0) == 1) {
                const p = get(e, "bezierPoints");
                ev.ease = 0;
                ev.x1, ev.y1, ev.x2, ev.y2 = .{ number(fan.clock.idx(p, 1), 0), number(fan.clock.idx(p, 2), 0), number(fan.clock.idx(p, 3), 1), number(fan.clock.idx(p, 4), 1) };
            }
            try self.put(in, at, .{ .ev = ev });
        }
        // what RPE is without events and the document is not
        if (all.len == 0 and layer == 0 and (track == .alpha or track == .speed)) {
            try self.put(in, at, .{ .ev = .{ .id = try self.id(), .start = 0, .end = TPB, .from = 0, .to = 0, .ease = 1 } });
        }
    }

    fn note(self: *Open, at: u32, n: Value) Malformed!void {
        const kind = number(get(n, "type"), 1);
        if (!(kind >= 1 and kind <= 4 and @floor(kind) == kind)) return error.Malformed;
        const t: u8 = FROM_RPE[@intFromFloat(kind - 1)];
        const beat = try tickOf(get(n, "startTime"));
        const hit = get(n, "tintHitEffects");
        try self.put(.notes, at, .{ .note = .{
            .id = try self.id(),
            .type = t,
            .beat = beat,
            .hold = if (t == 3) @max(0, try tickOf(get(n, "endTime")) - beat) else 0,
            .x = number(get(n, "positionX"), 0) / NOTE_X,
            .above = number(get(n, "above"), 1) == 1,
            .speed = number(get(n, "speed"), 1),
            .fake = number(get(n, "isFake"), 0) == 1,
            .alpha = number(get(n, "alpha"), 255) / 255,
            .size = number(get(n, "size"), 1),
            .visible = number(get(n, "visibleTime"), 999999),
            .yOffset = number(get(n, "yOffset"), 0),
            .tint = if (get(n, "tint") == .array) colour(get(n, "tint")) else 0xFFFFFF,
            .hitTint = if (hit == .array) colour(hit) else -1,
            .reach = number(get(n, "judgeArea"), 1),
            .sound = try self.text(get(n, "hitsound")),
        } });
    }

    // a line's control lists as json, none when each holds its rest value
    fn controls(self: *Open, l: Value) Allocator.Error!Id {
        var any = false;
        for (CONTROLS) |c| for (base.items(get(l, c[0]))) |x| {
            any = any or number(get(x, c[1]), 1) != 1;
        };
        if (!any) return .none;
        var out: Writer.Allocating = .init(self.doc.gpa);
        defer out.deinit();
        const w = &out.writer;
        w.writeByte('{') catch return error.OutOfMemory;
        for (CONTROLS, 0..) |c, i| {
            if (i > 0) w.writeByte(',') catch return error.OutOfMemory;
            w.print("\"{s}\":", .{c[0]}) catch return error.OutOfMemory;
            std.json.Stringify.value(get(l, c[0]), .{}, w) catch return error.OutOfMemory;
        }
        w.writeByte('}') catch return error.OutOfMemory;
        return self.doc.intern(out.written());
    }
};

const Order = struct { z: f64, i: usize };

fn byZ(_: void, a: Order, b: Order) bool {
    return a.z < b.z or a.z == b.z and a.i < b.i;
}

// extra.json's times are beats of its own bpm: through seconds to the chart's ticks
const Extra = struct {
    clock: fan.clock.Clock,
    marks: []const time.Mark,
    diag: *base.Diagnostic,

    fn tick(self: Extra, t: Value) base.Error!f64 {
        return time.tickOf(self.marks, try self.clock.sec(t, self.diag));
    }
};

fn vecOf(v: Value) ?Vec {
    if (base.arith(v)) |x| return .{ .n = 1, .v = .{ x, 0, 0, 0 } };
    const list = base.items(v);
    if (list.len < 1 or list.len > 4) return null;
    var out: Vec = .{ .n = @intCast(list.len) };
    for (list, 0..) |x, i| out.v[i] = base.arith(x) orelse return null;
    return out;
}

// the vars of an effect or a video: a held value over its span, or events
fn varsOf(o: *Open, x: Extra, of: Id, name: []const u8, v: Value, span: [2]f64) base.Error!void {
    const named = try o.doc.intern(name);
    if (vecOf(v)) |held| {
        return o.put(.vars, 0, .{ .variable = .{ .id = try o.id(), .of = of, .name = named, .start = span[0], .end = span[1], .from = held, .to = held } });
    }
    for (base.items(v)) |e| {
        const from = vecOf(get(e, "start")) orelse continue;
        const to = vecOf(get(e, "end")) orelse continue;
        if (from.n != to.n) continue;
        try o.put(.vars, 0, .{ .variable = .{
            .id = try o.id(),
            .of = of,
            .name = named,
            .start = try x.tick(get(e, "startTime")),
            .end = try x.tick(get(e, "endTime")),
            .from = from,
            .to = to,
            .ease = number(get(e, "easingType"), 1),
            .left = number(get(e, "easingLeft"), 0),
            .right = number(get(e, "easingRight"), 1),
        } });
    }
}

fn extraOf(o: *Open, arena: Allocator, text: []const u8, diag: *base.Diagnostic) base.Error!void {
    const doc = o.doc;
    const extra = base.parse(arena, text) catch return diag.refuse("its extra.json is invalid");
    const bpm = get(extra, "bpm");
    var marks: []fan.clock.Mark = undefined;
    if (bpm == .array) {
        const list = base.items(bpm);
        if (list.len == 0) return diag.refuse("its extra.json is invalid");
        marks = try arena.alloc(fan.clock.Mark, list.len);
        for (list, marks, 0..) |b, *m, i| {
            const at = beatOf(get(b, "time")) catch return diag.refuse("its extra.json is invalid");
            const s = if (i > 0) marks[i - 1].sec + (at - marks[i - 1].beat) * 60 / marks[i - 1].num.? else 0.0;
            m.* = .{ .beat = at, .sec = s, .bpm = get(b, "bpm"), .num = base.arith(get(b, "bpm")) orelse return diag.refuse("its extra.json is invalid") };
        }
    } else {
        marks = try arena.alloc(fan.clock.Mark, 1);
        marks[0] = .{ .beat = 0, .sec = 0, .bpm = bpm, .num = base.arith(bpm) orelse return diag.refuse("its extra.json is invalid") };
    }
    const x: Extra = .{ .clock = .of(marks), .marks = try time.tempo(arena, doc.bpm.items), .diag = diag };
    for (base.items(get(extra, "effects"))) |e| {
        const shader = get(e, "shader");
        if (shader != .string) continue;
        const name = if (shader.string.len > 0 and shader.string[0] == '/') shader.string[1..] else shader.string;
        const span = [2]f64{ try x.tick(get(e, "start")), try x.tick(get(e, "end")) };
        const id = try o.id();
        const global = get(e, "global");
        try o.put(.effects, 0, .{ .effect = .{ .id = id, .start = span[0], .end = span[1], .shader = try doc.intern(name), .global = global == .bool and global.bool } });
        if (get(e, "vars") == .object) for (get(e, "vars").object.entries) |v| try varsOf(o, x, id, v.key, v.value, span);
    }
    for (base.items(get(extra, "videos"))) |v| {
        const path = get(v, "path");
        if (path != .string) continue;
        const file = if (path.string.len > 0 and path.string[0] == '/') path.string[1..] else path.string;
        const t = get(v, "time");
        const beat = if (t == .null) 0 else try x.tick(t);
        const scale = get(v, "scale");
        var s: f64 = 0;
        if (scale == .string) for (SCALES, 0..) |name, i| {
            if (std.mem.eql(u8, name, scale.string)) s = @floatFromInt(i);
        };
        const id = try o.id();
        try o.put(.videos, 0, .{ .video = .{ .id = id, .beat = beat, .file = try doc.intern(file), .scale = s } });
        inline for (.{ "alpha", "dim" }) |name| if (get(v, name) != .null) try varsOf(o, x, id, name, get(v, name), .{ beat, beat });
    }
}

/// a chart.json's text as open takes it: RPE json, or PEC text through fan.pec, a BOM taken off
pub fn chartOf(arena: Allocator, text: []const u8, diag: *base.Diagnostic) base.Error!Value {
    const body = if (std.mem.startsWith(u8, text, "\xef\xbb\xbf")) text[3..] else text;
    if (!std.mem.startsWith(u8, std.mem.trimStart(u8, body, " \t\r\n"), "{")) return fan.pec.parse(arena, body, diag);
    return base.parse(arena, body) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Json => diag.refuse("malformed"),
    };
}

/// a document of an RPE chart (a PEC one parsed by fan.pec), its manifest's table (.null for none) and extra.json.
/// files the chart names are the caller's to put. ids are made by `ids`
pub fn open(gpa: Allocator, chart: Value, manifest: Value, extra: ?[]const u8, ids: *doc_zig.Ids, diag: *base.Diagnostic) base.Error!Doc {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    var doc: Doc = try .init(gpa, "");
    errdefer doc.deinit();
    var buf: [16]u8 = undefined;
    try doc.keep(&doc.id, ids.next(&buf));
    var o: Open = .{ .doc = &doc, .ids = ids };
    read(&o, chart, manifest) catch |err| return switch (err) {
        error.Malformed => diag.refuse("malformed"),
        error.OutOfMemory => error.OutOfMemory,
    };
    if (extra) |text| try extraOf(&o, arena, text, diag);
    return doc;
}

fn read(o: *Open, chart: Value, manifest: Value) Malformed!void {
    const doc = o.doc;
    const meta = get(chart, "META");
    doc.offset = number(get(meta, "offset"), 0) / 1000;
    doc.stage.rpe = fan.clock.version(get(meta, "RPEVersion"));
    const strings = .{ .{ "title", "name" }, .{ "charter", "charter" }, .{ "composer", "composer" }, .{ "illustrator", "illustrator" } };
    inline for (strings) |pair| {
        const given = get(manifest, pair[1]);
        const v = if (given == .string) given else get(meta, pair[1]);
        try doc.hold(&@field(doc.meta, pair[0]), if (v == .string) v.string else "");
    }
    // "IN Lv.12" or a level of its own
    const level = get(manifest, "level");
    const said = if (level == .string) level.string else if (get(meta, "level") == .string) get(meta, "level").string else "";
    for (doc_zig.LEVELS) |known| if (std.mem.startsWith(u8, said, known)) {
        doc.meta.level = known;
    };
    if (std.mem.findLast(u8, said, ".")) |dot| doc.meta.difficulty = std.fmt.parseFloat(f64, std.mem.trim(u8, said[dot + 1 ..], " ")) catch 0;
    if (base.arith(get(manifest, "difficulty"))) |d| doc.meta.difficulty = d;
    if (fan.clock.number(get(manifest, "backgroundDim"))) |d| doc.stage.dim = d;
    if (fan.clock.number(get(manifest, "aspectRatio"))) |a| doc.stage.aspect = a;
    doc.stage.forceAspect = fan.clock.yes(get(manifest, "forceAspectRatio"));
    doc.stage.uiFix = fan.clock.yes(get(manifest, "useAttachUiFix"));
    doc.stage.legacy = !fan.clock.yes(get(manifest, "useRpe170Speed"));

    for (base.items(get(chart, "BPMList")), 0..) |b, i| {
        const beat = if (i == 0) 0 else try tickOf(get(b, "startTime"));
        try o.put(.bpm, 0, .{ .bpm = .{ .id = try o.id(), .beat = beat, .bpm = number(get(b, "bpm"), 120) } });
    }
    if (doc.bpm.items.len == 0) return error.Malformed;

    const all = base.items(get(chart, "judgeLineList"));
    const gpa = doc.gpa;
    const order = try gpa.alloc(Order, all.len);
    defer gpa.free(order);
    for (order, all, 0..) |*x, l, i| x.* = .{ .z = number(get(l, "zOrder"), 0), .i = i };
    std.sort.pdq(Order, order, {}, byZ);
    // a line's id by its index in the chart, made before any line names one as its father
    const made = try gpa.alloc(Id, all.len);
    defer gpa.free(made);
    for (made) |*id| id.* = try o.id();
    for (order, 0..) |x, z| {
        const l = all[x.i];
        const father = number(get(l, "father"), -1);
        const tex = get(l, "Texture");
        const at: u32 = @intCast(try doc.put(.lines, 0, .{ .line = .{
            .id = made[x.i],
            .z = @floatFromInt(z),
            .parent = if (father >= 0 and father < @as(f64, @floatFromInt(all.len)) and @floor(father) == father) made[@intFromFloat(father)] else .none,
            .turns = fan.clock.truthy(get(l, "rotateWithFather")),
            .texture = if (tex == .string and !std.mem.eql(u8, tex.string, "line.png")) try o.text(tex) else .none,
            .ui = try o.text(get(l, "attachUI")),
            .covers = number(get(l, "isCover"), 1) == 1,
            .name = try o.text(get(l, "Name")),
            .controls = try o.controls(l),
        } }));
        var layer: u8 = 0;
        for (base.items(get(l, "eventLayers"))) |ly| {
            if (ly == .null) continue;
            if (layer == doc_zig.LAYERS) break;
            for (doc_zig.TRACKS[0..doc_zig.LAYERED]) |track| try o.events(at, track, layer, get(ly, KEYS[@backingInt(track)]), null);
            layer += 1;
        }
        if (layer == 0) for ([_]Track{ .alpha, .speed }) |track| try o.events(at, track, 0, .null, null);
        const ext = get(l, "extended");
        for (doc_zig.TRACKS[doc_zig.LAYERED..]) |track| {
            const rest: ?f64 = switch (track) {
                .color => 0xFFFFFF,
                .incline => 0,
                .paint => -1,
                else => null,
            };
            try o.events(at, track, 0, get(ext, KEYS[@backingInt(track)]), rest);
        }
        for (base.items(get(l, "notes"))) |n| try o.note(at, n);
    }
}

// Phira runs an event back before its start, which the document holds instead: the first events start at 0
test "a chart opened then written converts as the chart itself" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: base.Diagnostic = .{};
    const source =
        \\{"META":{"RPEVersion":170,"offset":-20,"name":"t","level":"AT Lv.15"},"BPMList":[{"startTime":[0,0,1],"bpm":150},{"startTime":[8,0,1],"bpm":75}],
        \\"judgeLineList":[{"Texture":"line.png","father":-1,"isCover":1,"zOrder":0,"eventLayers":[{"moveXEvents":[{"startTime":[0,0,1],"endTime":[2,1,2],"start":-200,"end":300,"easingType":4,"easingLeft":0.2,"easingRight":0.9}],
        \\"alphaEvents":[{"startTime":[0,0,1],"endTime":[1,0,1],"start":255,"end":-10,"easingType":1}],"speedEvents":[{"startTime":[0,0,1],"endTime":[4,0,1],"start":10,"end":5,"easingType":2}]},
        \\{"rotateEvents":[{"startTime":[0,0,1],"endTime":[3,0,1],"start":0,"end":90,"easingType":1,"bezier":1,"bezierPoints":[0.2,0.1,0.8,0.9]}]}],
        \\"extended":{"scaleXEvents":[{"startTime":[0,0,1],"endTime":[3,0,1],"start":1,"end":2,"easingType":1}],"colorEvents":[{"startTime":[1,0,1],"endTime":[2,0,1],"start":[255,0,0],"end":[0,0,255],"easingType":1}]},
        \\"notes":[{"type":1,"startTime":[1,0,1],"endTime":[1,0,1],"positionX":100,"above":1,"isFake":0,"speed":1,"size":1.5,"alpha":255,"visibleTime":999999,"yOffset":0},
        \\{"type":2,"startTime":[2,0,1],"endTime":[4,0,1],"positionX":-300,"above":2,"isFake":0,"speed":1.2,"size":1,"alpha":128,"visibleTime":999999,"yOffset":10}]},
        \\{"Texture":"line.png","father":0,"rotateWithFather":true,"isCover":1,"zOrder":1,"eventLayers":[{"moveYEvents":[{"startTime":[0,0,1],"endTime":[2,0,1],"start":0,"end":100,"easingType":3}],
        \\"alphaEvents":[{"startTime":[0,0,1],"endTime":[1,0,1],"start":255,"end":255,"easingType":1}],"speedEvents":[{"startTime":[0,0,1],"endTime":[1,0,1],"start":7,"end":7,"easingType":1}]}],
        \\"notes":[{"type":4,"startTime":[3,1,4],"endTime":[3,1,4],"positionX":0,"above":1,"isFake":1,"speed":1,"size":1,"alpha":255,"visibleTime":999999,"yOffset":0}]}]}
    ;
    const extra =
        \\{"bpm":150,"effects":[{"start":[0,0,1],"end":[4,0,1],"shader":"glitch","global":false,"vars":{"power":0.1,"rate":[{"startTime":[0,0,1],"endTime":[2,0,1],"start":0,"end":1,"easingType":1}]}}]}
    ;
    const manifest = try base.parse(a, "{\"useRpe170Speed\":true,\"backgroundDim\":0.3}");
    const chart = try base.parse(a, source);
    var ids: doc_zig.Ids = .{ .prefix = "test".* };
    var doc = try open(gpa, chart, manifest, extra, &ids, &diag);
    defer doc.deinit();
    try std.testing.expectEqual(2, doc.lines.items.len);
    try std.testing.expectEqualStrings("AT", doc.meta.level);
    try std.testing.expectEqual(0.3, doc.stage.dim);
    var text: Writer.Allocating = .init(a);
    try writeChart(&doc, null, &text.writer);
    var more: Writer.Allocating = .init(a);
    try std.testing.expect(try writeExtra(&doc, &more.writer));
    const want = try fan.convert(a, chart, &.{ .info = manifest, .extra = extra }, &diag);
    const got = try fan.convert(a, try base.parse(a, text.written()), &.{ .info = try info(a, &doc), .extra = more.written() }, &diag);
    const phc = @import("phc");
    try std.testing.expectEqualStrings(want.extras.?, got.extras.?);
    try std.testing.expect(phc.eql(&want, &got));

    // the bake converts its lines the same, at the document's bpm and end
    const baking = @import("bake.zig");
    var cache: baking.Cache = .init(gpa);
    defer cache.deinit();
    const baked = try baking.bake(a, &doc, &cache);
    try std.testing.expectEqual(2, baked.lines.len);
    try std.testing.expect(std.mem.find(u8, baked.extras.?, "\"looks\":[{\"above\":1,\"i\":0,\"size\":1.5}") != null);
    try std.testing.expect(std.mem.find(u8, baked.extras.?, "\"shader\":\"glitch\"") != null);
    try std.testing.expectEqual(want.lines[1].above.len + want.lines[1].below.len, baked.lines[1].above.len + baked.lines[1].below.len);

    // an effect whose shader's file is gone is left out alone
    try doc.effects.append(gpa, .{ .id = try doc.intern("gone"), .start = 0, .end = 960, .shader = try doc.intern("gone.glsl") });
    baking.forget(&cache, null);
    try std.testing.expectEqualStrings(baked.extras.?, (try baking.bake(a, &doc, &cache)).extras.?);
}
