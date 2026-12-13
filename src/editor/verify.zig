//! what is wrong with a document before it is published
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;
const Note = doc_zig.Note;
const Ev = doc_zig.Ev;
const TPB = doc_zig.TPB;
const time = @import("time.zig");
const bake = @import("bake.zig");
const edit = @import("edit.zig");
const js = @import("js.zig");

pub const Kind = enum {
    shortHold,
    duplicate,
    pastEnd,
    beforeStart,
    offGrid,
    drifts,
    overlap,
    backwards,
    badBpm,
    sameBeatBpm,
    tooManyLines,
    missingFile,
    unknownShader,
    parentLoop,
    noTitle,
    noComposer,
    noCharter,
    noAudio,
    noCover,
};

/// the objects at fault, one issue per kind and line: the ui seeks to `tick` and selects `ids`
pub const Issue = struct { kind: Kind, line: ?Id, ids: []const Id, tick: ?f64 };

const MAX_LINES = 100;
/// what the bake may move a note by, in seconds: it rounds to 1/32 beat, 5 ms at most at 180 bpm
const DRIFT = 0.01;

// a note or an event at fault: its id and startOf
const Hit = struct { id: Id, start: f64 };

const Verifier = struct {
    arena: Allocator,
    issues: std.ArrayList(Issue) = .empty,
    hits: std.ArrayList(Hit) = .empty,
    seen: std.AutoArrayHashMapUnmanaged(Id, void) = .empty,

    // push: ids without repeats in their first order, nothing when there are none
    fn push(self: *Verifier, kind: Kind, ids: []const Id, tick: ?f64, line: ?Id) Allocator.Error!void {
        if (ids.len == 0) return;
        self.seen.clearRetainingCapacity();
        for (ids) |id| try self.seen.put(self.arena, id, {});
        try self.issues.append(self.arena, .{ .kind = kind, .line = line, .ids = try self.arena.dupe(Id, self.seen.keys()), .tick = tick });
    }

    // found: the hits gathered since the last call, at the first start of them
    fn found(self: *Verifier, kind: Kind, line: Id) Allocator.Error!void {
        defer self.hits.clearRetainingCapacity();
        var tick = std.math.inf(f64);
        const ids = try self.arena.alloc(Id, self.hits.items.len);
        for (self.hits.items, ids) |hit, *id| {
            tick = js.min(tick, hit.start);
            id.* = hit.id;
        }
        try self.push(kind, ids, tick, line);
    }

    fn note(self: *Verifier, n: Note) Allocator.Error!void {
        try self.hits.append(self.arena, .{ .id = n.id, .start = n.beat });
    }

    fn ev(self: *Verifier, e: Ev) Allocator.Error!void {
        try self.hits.append(self.arena, .{ .id = e.id, .start = e.start });
    }
};

// a reference to a file the project lacks
fn lost(doc: *const Doc, file: Id) bool {
    if (file == .none) return false;
    const at = doc.where(file) orelse return true;
    return at.list != .files;
}

// String.prototype.trim() gives "": only the white space and line ends of ECMAScript
fn blank(held: ?[]const u8) bool {
    const text = held orelse return true;
    const view = std.unicode.Utf8View.init(text) catch return false;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| switch (cp) {
        0x09...0x0d, 0x20, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff => {},
        else => return false,
    };
    return true;
}

// the key of Map.groupBy(notes, spot): `${beat}/${above}` gives -0 and 0 one text
const SpotKey = struct { bits: u64, above: bool };

fn spotKey(n: Note) SpotKey {
    const s = edit.spot(n);
    const beat = if (s.beat == 0) 0 else if (std.math.isNan(s.beat)) std.math.nan(f64) else s.beat;
    return .{ .bits = @bitCast(beat), .above = s.above };
}

/// in verify.ts's order, with its own 10 grids. song_seconds is the song's length when known.
/// an empty bpm list is refused, verify.ts raising there
pub fn verify(arena: Allocator, doc: *const Doc, song_seconds: ?f64, diag: *base.Diagnostic) base.Error![]Issue {
    var v: Verifier = .{ .arena = arena };

    const meta = doc.meta;
    const missing = [_]struct { Kind, bool }{
        .{ .noTitle, blank(meta.title) },
        .{ .noComposer, blank(meta.composer) },
        .{ .noCharter, blank(meta.charter) },
        .{ .noAudio, meta.audio == null },
        .{ .noCover, meta.cover == null or meta.cover.?.len == 0 },
    };
    for (missing) |m| if (m[1]) try v.issues.append(arena, .{ .kind = m[0], .line = null, .ids = &.{}, .tick = null });

    if (doc.bpm.items.len == 0) return diag.refuse("malformed");
    const lines = doc.lines.items;
    const marks = try time.tempo(arena, doc.bpm.items);
    const base_bpm = bake.baseBpm(marks, doc);
    // chart time 0 is `offset` seconds into the music
    const last = if (song_seconds) |s| time.tickOf(marks, s - doc.offset) else std.math.inf(f64);
    const moved = struct {
        fn at(ms: []const time.Mark, b: f64, t: f64) bool {
            return @abs((bake.officialClock(ms, b, t) * 1.875) / b - time.secOf(ms, t)) > DRIFT;
        }
    }.at;

    var groups: std.AutoArrayHashMapUnmanaged(SpotKey, std.ArrayList(Note)) = .empty;
    for (doc.lines.items) |*line| {
        const notes = line.notes.items;

        for (notes) |n| if (n.type == 3 and n.hold < edit.HOLD_MIN) try v.note(n);
        try v.found(.shortHold, line.id);

        groups.clearRetainingCapacity();
        for (notes) |n| {
            const g = try groups.getOrPut(arena, spotKey(n));
            if (!g.found_existing) g.value_ptr.* = .empty;
            try g.value_ptr.append(arena, n);
        }
        for (groups.values()) |g| for (g.items, 0..) |n, i| {
            for (g.items, 0..) |o, j| if (i != j and edit.sameSpot(o, n)) {
                try v.note(n);
                break;
            };
        };
        try v.found(.duplicate, line.id);

        for (notes) |n| if (edit.endOf(.{ .note = n }) > last) try v.note(n);
        for (line.tracks) |track| for (track.items) |e| if (e.start > last) try v.ev(e);
        try v.found(.pastEnd, line.id);

        // events start before 0 in every official chart: only notes can be lost there
        for (notes) |n| if (n.beat < 0) try v.note(n);
        try v.found(.beforeStart, line.id);

        // % of JS, NaN being no remainder
        for (notes) |n| {
            const off = for (time.DIVISORS) |d| {
                const r = @rem(n.beat, TPB / d);
                if (r == 0 or std.math.isNan(r)) break false;
            } else true;
            if (off) try v.note(n);
        }
        try v.found(.offGrid, line.id);

        for (notes) |n| if (moved(marks, base_bpm, n.beat) or moved(marks, base_bpm, edit.endOf(.{ .note = n }))) try v.note(n);
        try v.found(.drifts, line.id);

        for (line.tracks) |track| for (track.items) |e| if (e.end < e.start) try v.ev(e);
        try v.found(.backwards, line.id);

        for (line.tracks) |track| for (0..doc_zig.LAYERS) |layer| {
            var reach: ?Ev = null;
            for (track.items) |e| {
                if (e.layer != layer) continue;
                if (reach) |r| if (e.start < r.end) {
                    try v.ev(r);
                    try v.ev(e);
                };
                if (reach == null or e.end > reach.?.end) reach = e;
            }
        };
        try v.found(.overlap, line.id);

        for (line.notes.items) |n| if (lost(doc, n.sound)) try v.note(n);
        try v.found(.missingFile, line.id);
    }

    var bad: std.ArrayList(Id) = .empty;
    var first: ?f64 = null;
    for (doc.bpm.items) |b| if (!(b.bpm > 0)) {
        if (first == null) first = b.beat;
        try bad.append(arena, b.id);
    };
    try v.push(.badBpm, bad.items, first, null);
    const bpm = doc.bpm.items;
    for (1..bpm.len) |i| {
        const a = bpm[i - 1];
        const b = bpm[i];
        if (a.beat == b.beat) try v.push(.sameBeatBpm, &.{ a.id, b.id }, b.beat, null);
    }
    var files: std.ArrayList(Id) = .empty;
    var shaders: std.ArrayList(Id) = .empty;
    for (lines) |*l| if (lost(doc, l.texture)) try files.append(arena, l.id);
    for (doc.videos.items) |x| if (lost(doc, x.file)) try files.append(arena, x.id);
    for (doc.effects.items) |e| if (edit.preset(doc.text(e.shader)) == null and doc.where(e.shader) == null) try shaders.append(arena, e.id);
    try v.push(.missingFile, files.items, null, null);
    try v.push(.unknownShader, shaders.items, if (shaders.items.len > 0) doc.effects.items[doc.where(shaders.items[0]).?.index].start else null, null);
    var loops: std.ArrayList(Id) = .empty;
    for (lines) |*l| if (l.parent != .none and doc.loops(l.id, l.parent)) try loops.append(arena, l.id);
    try v.push(.parentLoop, loops.items, null, if (loops.items.len > 0) loops.items[0] else null);
    // the first line too many is the one to go to
    if (lines.len > MAX_LINES) {
        const extra = try arena.alloc(Id, lines.len - MAX_LINES);
        for (lines[MAX_LINES..], extra) |l, *id| id.* = l.id;
        try v.push(.tooManyLines, extra, null, extra[0]);
    }
    return v.issues.items;
}
