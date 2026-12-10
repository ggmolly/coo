//! the editor's gestures as ops: each reads the document and appends ops, changing nothing but its table of ids (a new
//! object's id is ids' next, interned). ops are appended with the document's allocator
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");
const num = base.num;
const json = base.json;
const fmt = base.fmt;
const easing = @import("ease");
const js = @import("js.zig");
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;
const Ids = doc_zig.Ids;
const Line = doc_zig.Line;
const List = doc_zig.List;
const Note = doc_zig.Note;
const Ev = doc_zig.Ev;
const Bpm = doc_zig.Bpm;
const Track = doc_zig.Track;
const Where = doc_zig.Where;
const time = @import("time.zig");
const apply_zig = @import("apply.zig");
const Item = apply_zig.Item;
const Key = apply_zig.Key;
const Op = apply_zig.Op;

const Error = base.Error;

/// a hold lasts at least one official tick (1/32 beat)
pub const HOLD_MIN = doc_zig.TPB / 32;
// a new hold, a quarter beat
const HOLD = doc_zig.TPB / 4;

/// a note or an event of a clip with its line's id as text. v's own id means nothing
pub const Entry = struct { list: List, line: []const u8, v: Item };
/// origin is the first start of its items
pub const Clip = struct { origin: f64, items: []const Entry };
/// what a bpm change leaves where it was: the notes' beats, or their time in seconds
pub const Keep = enum { beat, time };
pub const Edge = enum { start, end };
/// notes on one tick and side are on one spot when their x are about the same
pub const Spot = struct { beat: f64, above: bool };
/// a note of speed 1. hold counts for type 3 only, the id is made when null
pub const Place = struct { type: u8, beat: f64, x: f64, above: bool, hold: f64 = 0, id: ?Id = null };

// x is kept to 4 places: moved and mirrored notes would gather float noise
fn fixX(x: f64) f64 {
    return @floor(x * 1e4 + 0.5) / 1e4;
}

/// of a note or an event
pub fn startOf(v: Item) f64 {
    return switch (v) {
        .note => |n| n.beat,
        .ev => |e| e.start,
        .line, .bpm => unreachable,
    };
}

pub fn endOf(v: Item) f64 {
    return switch (v) {
        .note => |n| n.beat + n.hold,
        .ev => |e| e.end,
        .line, .bpm => unreachable,
    };
}

pub fn spot(n: Note) Spot {
    return .{ .beat = n.beat, .above = n.above };
}

pub fn sameSpot(a: Note, b: Note) bool {
    return a.beat == b.beat and a.above == b.above and @abs(a.x - b.x) < 1e-3;
}

fn newId(doc: *Doc, ids: *Ids) Allocator.Error!Id {
    var buf: [16]u8 = undefined;
    return doc.intern(ids.next(&buf));
}

// the index of a line
fn lineAt(doc: *const Doc, id: Id) ?u32 {
    const at = doc.where(id) orelse return null;
    return if (at.list == .lines) at.index else null;
}

fn itemAt(doc: *const Doc, at: Where) Item {
    const line = &doc.lines.items[at.line];
    return if (at.list == .notes)
        .{ .note = line.notes.items[at.index] }
    else
        .{ .ev = line.tracks[@backingInt(doc_zig.trackOf(at.list))].items[at.index] };
}

// the document's order of its notes and events (line, list, index): a total order
fn earlier(_: void, a: Where, b: Where) bool {
    if (a.line != b.line) return a.line < b.line;
    if (a.list != b.list) return @backingInt(a.list) < @backingInt(b.list);
    return a.index < b.index;
}

// where the notes and events of sel are, in the document's order, each once (edit.lua's items)
fn items(gpa: Allocator, doc: *const Doc, sel: []const Id) Allocator.Error!std.ArrayList(Where) {
    var found: std.ArrayList(Where) = try .initCapacity(gpa, sel.len);
    for (sel) |id| {
        const at = doc.where(id) orelse continue;
        if (at.list != .bpm and at.list != .lines) found.appendAssumeCapacity(at);
    }
    std.sort.pdq(Where, found.items, {}, earlier);
    var kept: usize = 0;
    for (found.items) |at| {
        if (kept > 0 and std.meta.eql(found.items[kept - 1], at)) continue;
        found.items[kept] = at;
        kept += 1;
    }
    found.shrinkRetainingCapacity(kept);
    return found;
}

fn value(x: anytype) json.Value {
    return switch (@TypeOf(x)) {
        bool => .{ .bool = x },
        u8 => .{ .float = @floatFromInt(x) },
        else => .{ .float = x },
    };
}

// a set of the field when it changes (edit.lua's sets, one field)
fn set(doc: *Doc, out: *std.ArrayList(Op), id: Id, k: Key, old: anytype, v: @TypeOf(old)) Allocator.Error!void {
    if (old != v) try out.append(doc.gpa, .{ .set = .{ .id = id, .k = k, .v = value(v) } });
}

// deletes the notes of a line where `landing` notes are going
fn cleared(doc: *Doc, line: u32, landing: []const Note, out: *std.ArrayList(Op)) Allocator.Error!void {
    for (doc.lines.items[line].notes.items) |old| {
        for (landing) |n| if (sameSpot(old, n)) {
            try out.append(doc.gpa, .{ .del = old.id });
            break;
        };
    }
}

// the event's easing when it is one, else the TS raises (CURVES[n - 1] is not a function)
fn curve(e: Ev, t: f64) error{Refused}!f64 {
    if (!(e.ease >= 1 and e.ease <= easing.NAMES.len and @floor(e.ease) == e.ease)) return error.Refused;
    const n: u8 = @trunc(e.ease);
    return easing.ease(n, t);
}

fn valueOf(line: *const Line, track: Track, tick: f64) error{Refused}!f64 {
    const evs = line.tracks[@backingInt(track)].items;
    var lo: usize = 0;
    var hi = evs.len;
    while (lo < hi) {
        const mid = (lo + hi) >> 1;
        if (evs[mid].start <= tick) lo = mid + 1 else hi = mid;
    }
    if (lo == 0) return if (evs.len > 0) evs[0].from else doc_zig.BLANK[@backingInt(track)];
    const e = evs[lo - 1];
    if (tick >= e.end) return e.to;
    return e.from + (e.to - e.from) * try curve(e, (tick - e.start) / (e.end - e.start));
}

/// the value of a track of a line at a tick, as bake makes it (before the first event, its `from`)
pub fn valueAt(line: *const Line, track: Track, tick: f64) f64 {
    return valueOf(line, track, tick) catch std.math.nan(f64);
}

/// a track's value can be set at a tick unless the tick is inside an event
pub fn editableAt(line: *const Line, track: Track, tick: f64) bool {
    for (line.tracks[@backingInt(track)].items) |e| if (e.start < tick and tick < e.end) return false;
    return true;
}

// notes ------------------------------------------------------------------------------------------------------------

/// a note already on its spot is deleted
pub fn placeNote(doc: *Doc, ids: *Ids, line: Id, at: Place, out: *std.ArrayList(Op)) Error!void {
    const note: Note = .{
        .id = at.id orelse try newId(doc, ids),
        .type = at.type,
        .beat = at.beat,
        .x = at.x,
        .above = at.above,
        .hold = if (at.type == 3) num.max(HOLD_MIN, at.hold) else 0,
        .speed = 1,
    };
    try cleared(doc, lineAt(doc, line) orelse return error.Refused, &.{note}, out);
    try out.append(doc.gpa, .{ .put = .{ .list = .notes, .in = line, .v = .{ .note = note } } });
}

pub fn setHold(doc: *Doc, ids: *Ids, id: Id, hold: f64, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    const at = doc.where(id) orelse return;
    if (at.list != .notes) return;
    const n = itemAt(doc, at).note;
    try set(doc, out, n.id, .hold, n.hold, num.max(HOLD_MIN, hold));
}

/// moves the selection in time, what starts at or after tick 0 never before it.
/// notes also across (dx) and to another line
pub fn move(doc: *Doc, ids: *Ids, sel: []const Id, d_tick: f64, dx: f64, to: ?Id, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    var found = try items(doc.gpa, doc, sel);
    defer found.deinit(doc.gpa);
    var first = std.math.inf(f64);
    for (found.items) |at| {
        const start = startOf(itemAt(doc, at));
        if (start >= 0) first = num.min(first, start);
    }
    const d = num.max(d_tick, -first);
    for (found.items) |at| switch (itemAt(doc, at)) {
        .note => |v| {
            var n = v;
            n.beat = v.beat + d;
            n.x = fixX(v.x + dx);
            if (to == null or to.? == doc.lines.items[at.line].id) {
                try set(doc, out, v.id, .beat, v.beat, n.beat);
                try set(doc, out, v.id, .x, v.x, n.x);
            } else try out.append(doc.gpa, .{ .put = .{ .list = .notes, .in = to, .v = .{ .note = n } } });
        },
        .ev => |v| {
            try set(doc, out, v.id, .start, v.start, v.start + d);
            try set(doc, out, v.id, .end, v.end, v.end + d);
        },
        .line, .bpm => unreachable,
    };
}

const Patch = enum { flip, mirror, x, speed, type };

// a set of each note of sel for what `patch` changes
fn each(doc: *Doc, sel: []const Id, patch: Patch, v: f64, out: *std.ArrayList(Op)) Error!void {
    var found = try items(doc.gpa, doc, sel);
    defer found.deinit(doc.gpa);
    for (found.items) |at| {
        if (at.list != .notes) continue;
        const n = itemAt(doc, at).note;
        switch (patch) {
            .flip => try set(doc, out, n.id, .above, n.above, !n.above),
            .mirror => try set(doc, out, n.id, .x, n.x, fixX(-n.x)),
            .x => try set(doc, out, n.id, .x, n.x, fixX(v)),
            .speed => try set(doc, out, n.id, .speed, n.speed, v),
            .type => {
                try set(doc, out, n.id, .type, @as(f64, @floatFromInt(n.type)), v);
                try set(doc, out, n.id, .hold, n.hold, if (v == 3) num.max(n.hold, HOLD) else 0);
            },
        }
    }
}

pub fn flipSide(doc: *Doc, ids: *Ids, sel: []const Id, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    try each(doc, sel, .flip, 0, out);
}

pub fn mirror(doc: *Doc, ids: *Ids, sel: []const Id, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    try each(doc, sel, .mirror, 0, out);
}

pub fn setX(doc: *Doc, ids: *Ids, sel: []const Id, x: f64, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    try each(doc, sel, .x, x, out);
}

pub fn setSpeed(doc: *Doc, ids: *Ids, sel: []const Id, speed: f64, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    try each(doc, sel, .speed, speed, out);
}

/// a hold needs a length, the others none
pub fn setType(doc: *Doc, ids: *Ids, sel: []const Id, @"type": u8, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    try each(doc, sel, .type, @floatFromInt(@"type"), out);
}

// events -----------------------------------------------------------------------------------------------------------

// a flat linear event holding the track's value at its start, or going to `to`
fn born(doc: *Doc, line: u32, track: Track, start: f64, end: f64, id: Id, to: ?f64, out: *std.ArrayList(Op)) Error!void {
    const in = &doc.lines.items[line];
    const from = try valueOf(in, track, start);
    const v: Ev = .{ .id = id, .start = start, .end = end, .from = from, .to = to orelse from, .ease = 1 };
    try out.append(doc.gpa, .{ .put = .{ .list = doc_zig.listOf(track), .in = in.id, .v = .{ .ev = v } } });
}

/// the id is made when null
pub fn makeEvent(doc: *Doc, ids: *Ids, line: Id, track: Track, start: f64, end: f64, id: ?Id, out: *std.ArrayList(Op)) Error!void {
    const made = id orelse try newId(doc, ids);
    const at = lineAt(doc, line) orelse return error.Refused;
    try born(doc, at, track, js.min(start, end), js.max(start, end), made, null, out);
}

/// one edge of an event, stopping at the other
pub fn moveEdge(doc: *Doc, ids: *Ids, id: Id, edge: Edge, tick: f64, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    const at = doc.where(id) orelse return;
    if (at.list == .bpm or at.list == .lines or at.list == .notes) return;
    const e = itemAt(doc, at).ev;
    switch (edge) {
        .start => try set(doc, out, e.id, .start, e.start, js.min(tick, e.end)),
        .end => try set(doc, out, e.id, .end, e.end, js.max(tick, e.start)),
    }
}

/// k is .from, .to or .ease
pub fn setEvents(doc: *Doc, ids: *Ids, sel: []const Id, k: Key, v: f64, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    if (k != .from and k != .to and k != .ease) return error.Refused;
    var found = try items(doc.gpa, doc, sel);
    defer found.deinit(doc.gpa);
    for (found.items) |at| {
        if (at.list == .notes) continue;
        const e = itemAt(doc, at).ev;
        try set(doc, out, e.id, k, if (k == .from) e.from else if (k == .to) e.to else e.ease, v);
    }
}

/// a line dragged on the stage at the playhead, a value per track (by @intFromEnum(Track), null for none):
/// events ending or starting there follow, else a jump
pub fn setValueAt(doc: *Doc, ids: *Ids, line: Id, tick: f64, values: [5]?f64, out: *std.ArrayList(Op)) Error!void {
    for (values, doc_zig.TRACKS) |given, track| {
        const v = given orelse continue;
        const at = lineAt(doc, line) orelse return error.Refused;
        var edges = false;
        for (doc.lines.items[at].tracks[@backingInt(track)].items) |e| {
            if (e.start != tick and e.end != tick) continue;
            edges = true;
            if (e.end == tick) try set(doc, out, e.id, .to, e.to, v);
            if (e.start == tick and e.start < e.end) try set(doc, out, e.id, .from, e.from, v);
        }
        if (edges) continue;
        const in = &doc.lines.items[at];
        if (!editableAt(in, track, tick) or try valueOf(in, track, tick) == v) continue;
        try born(doc, at, track, tick, tick, try newId(doc, ids), v, out);
    }
}

// both kinds ---------------------------------------------------------------------------------------------------------

pub fn remove(doc: *Doc, ids: *Ids, sel: []const Id, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    var found = try items(doc.gpa, doc, sel);
    defer found.deinit(doc.gpa);
    try out.ensureUnusedCapacity(doc.gpa, found.items.len);
    for (found.items) |at| out.appendAssumeCapacity(.{ .del = switch (itemAt(doc, at)) {
        inline .note, .ev => |v| v.id,
        .line, .bpm => unreachable,
    } });
}

/// the clip's texts are the document's
pub fn copy(arena: Allocator, doc: *const Doc, sel: []const Id) Allocator.Error!Clip {
    return clipOf(arena, doc, sel, num.min);
}

// edit.lua's copy takes math.min, clone of edit.ts Math.min
fn clipOf(arena: Allocator, doc: *const Doc, sel: []const Id, comptime min: fn (f64, f64) f64) Allocator.Error!Clip {
    var found = try items(arena, doc, sel);
    const entries = try arena.alloc(Entry, found.items.len);
    var origin = std.math.inf(f64);
    for (found.items, entries) |at, *entry| {
        entry.* = .{ .list = at.list, .line = doc.text(doc.lines.items[at.line].id), .v = itemAt(doc, at) };
        origin = min(origin, startOf(entry.v));
    }
    found.deinit(arena);
    return .{ .origin = origin, .items = entries };
}

// a new object of a clip, `to` its line's index
const Made = struct { list: List, to: u32, v: Item };

// puts the clip's objects `shift` later, each on `onto` or its own line when null, if that line exists
fn place(doc: *Doc, ids: *Ids, clip: *const Clip, shift: f64, onto: ?Id, made_ids: *std.ArrayList(Id), out: *std.ArrayList(Op)) Error!void {
    const gpa = doc.gpa;
    var made: std.ArrayList(Made) = try .initCapacity(gpa, clip.items.len);
    defer made.deinit(gpa);
    // the landing lines in the order their first note comes
    var order: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    defer order.deinit(gpa);
    for (clip.items) |i| {
        const line = onto orelse doc.names.get(i.line) orelse continue;
        const to = lineAt(doc, line) orelse continue;
        var v = i.v;
        switch (v) {
            .note => |*n| {
                n.beat = n.beat + shift;
                n.id = try newId(doc, ids);
            },
            .ev => |*e| {
                e.start = e.start + shift;
                e.end = e.end + shift;
                e.id = try newId(doc, ids);
            },
            .line, .bpm => unreachable,
        }
        made.appendAssumeCapacity(.{ .list = i.list, .to = to, .v = v });
        if (i.list == .notes) try order.put(gpa, to, {});
    }
    var landing: std.ArrayList(Note) = .empty;
    defer landing.deinit(gpa);
    for (order.keys()) |line| {
        landing.clearRetainingCapacity();
        for (made.items) |m| if (m.list == .notes and m.to == line) try landing.append(gpa, m.v.note);
        try cleared(doc, line, landing.items, out);
    }
    try out.ensureUnusedCapacity(gpa, made.items.len);
    try made_ids.ensureUnusedCapacity(gpa, made.items.len);
    for (made.items) |m| {
        out.appendAssumeCapacity(.{ .put = .{ .list = m.list, .in = doc.lines.items[m.to].id, .v = m.v } });
        made_ids.appendAssumeCapacity(switch (m.v) {
            inline .note, .ev => |v| v.id,
            .line, .bpm => unreachable,
        });
    }
}

/// pastes at a tick: a clip from one line goes to `line`, else each object to its own line.
/// made takes the ids of the new objects, to select them
pub fn paste(doc: *Doc, ids: *Ids, clip: *const Clip, tick: f64, line: Id, made: *std.ArrayList(Id), out: *std.ArrayList(Op)) Error!void {
    const one = clip.items.len > 0 and for (clip.items[1..]) |i| {
        if (!std.mem.eql(u8, i.line, clip.items[0].line)) break false;
    } else true;
    try place(doc, ids, clip, tick - clip.origin, if (one) line else null, made, out);
}

/// copies the selection to start `step` ticks after its last tick, on its own lines
pub fn clone(doc: *Doc, ids: *Ids, sel: []const Id, step: f64, made: *std.ArrayList(Id), out: *std.ArrayList(Op)) Error!void {
    var scratch: std.heap.ArenaAllocator = .init(doc.gpa);
    defer scratch.deinit();
    const clip = try clipOf(scratch.allocator(), doc, sel, js.min);
    var last = -std.math.inf(f64);
    for (clip.items) |i| last = js.max(last, endOf(i.v));
    try place(doc, ids, &clip, last - clip.origin + step, null, made, out);
}

/// the ids of every note and event of a line, refused for a line the document lacks
pub fn selectAll(arena: Allocator, doc: *const Doc, line: Id) Error![]Id {
    const in = &doc.lines.items[lineAt(doc, line) orelse return error.Refused];
    var count = in.notes.items.len;
    for (in.tracks) |track| count += track.items.len;
    const out = try arena.alloc(Id, count);
    var i: usize = 0;
    for (in.notes.items) |n| {
        out[i] = n.id;
        i += 1;
    }
    for (in.tracks) |track| for (track.items) |e| {
        out[i] = e.id;
        i += 1;
    };
    return out;
}

/// the notes touching a box, its ranges in order
pub fn notesIn(arena: Allocator, line: *const Line, t0: f64, t1: f64, x0: f64, x1: f64) Allocator.Error![]Id {
    var out: std.ArrayList(Id) = .empty;
    for (line.notes.items) |n| {
        if (n.beat <= t1 and endOf(.{ .note = n }) >= t0 and n.x >= x0 and n.x <= x1) try out.append(arena, n.id);
    }
    return out.items;
}

// lines and timing ---------------------------------------------------------------------------------------------------

/// a line after the last, returns its id
pub fn addLine(doc: *Doc, ids: *Ids, out: *std.ArrayList(Op)) Error!Id {
    const id = try newId(doc, ids);
    const lines = doc.lines.items;
    const z = (if (lines.len > 0) lines[lines.len - 1].z else -1) + 1;
    try out.append(doc.gpa, .{ .put = .{ .list = .lines, .in = null, .v = .{ .line = .{ .id = id, .z = z } } } });
    return id;
}

pub fn removeLine(doc: *Doc, ids: *Ids, id: Id, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    try out.append(doc.gpa, .{ .del = id });
}

/// moves a line to `index` among the others, with a z between its new neighbours
pub fn reorder(doc: *Doc, ids: *Ids, id: Id, index: usize, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    const lines = doc.lines.items;
    const self = lineAt(doc, id) orelse return error.Refused;
    // rest, the lines without it: rest[i] is lines[i] before it, lines[i + 1] from it on
    const rest = lines.len - 1;
    const before: ?f64 = if (index >= 1 and index - 1 < rest) lines[skip(self, index - 1)].z else null;
    const after: ?f64 = if (index < rest) lines[skip(self, index)].z else null;
    const to = if (before != null and after != null)
        (before.? + after.?) / 2
    else if (before) |b| b + 1 else (after orelse 1) - 1;
    try set(doc, out, id, .z, lines[self].z, to);
}

fn skip(self: u32, i: usize) usize {
    return if (i < self) i else i + 1;
}

// with `next` as the bpm list, sets every note, event and later bpm point to the tick that keeps its time in seconds.
// `edited` is the point the caller changed, which keeps what it was given. next is sorted and changed
fn keepTime(doc: *Doc, next: []Bpm, edited: ?Id, out: *std.ArrayList(Op)) Error!void {
    const gpa = doc.gpa;
    const old = try time.tempo(gpa, doc.bpm.items);
    defer gpa.free(old);
    const secs = try gpa.alloc(f64, doc.bpm.items.len);
    defer gpa.free(secs);
    for (doc.bpm.items, secs) |b, *sec| sec.* = time.secOf(old, b.beat);
    // sortSet, a total order but for two points of one id (sort.block is stable as the TS's sort)
    std.sort.block(Bpm, next, doc, struct {
        fn lessThan(d: *Doc, a: Bpm, b: Bpm) bool {
            return a.beat < b.beat or (a.beat == b.beat and std.mem.lessThan(u8, d.text(a.id), d.text(b.id)));
        }
    }.lessThan);
    // the marks of next[0..j] are marks[0..j], made as its beats are set
    const marks = try gpa.alloc(time.Mark, next.len);
    defer gpa.free(marks);
    for (next, 0..) |*b, j| {
        if (j == 0) {
            marks[0] = .{ .tick = 0, .sec = 0, .bpm = b.bpm };
            continue;
        }
        if (b.id != edited) {
            var sec = std.math.nan(f64);
            for (doc.bpm.items, secs) |o, s| if (o.id == b.id) {
                sec = s;
            };
            const beat = time.tickOf(marks[0..j], sec);
            try set(doc, out, b.id, .beat, b.beat, beat);
            b.beat = beat;
        }
        marks[j] = .{ .tick = b.beat, .sec = time.secOf(marks[0..j], b.beat), .bpm = b.bpm };
    }
    const At = struct {
        old: []const time.Mark,
        marks: []const time.Mark,
        // markAt of the TS reads a mark of an empty list and raises
        fn of(self: @This(), tick: f64) error{Refused}!f64 {
            if (self.old.len == 0 or self.marks.len == 0) return error.Refused;
            return time.tickOf(self.marks, time.secOf(self.old, tick));
        }
    };
    const at: At = .{ .old = old, .marks = marks };
    for (doc.lines.items) |*line| {
        for (line.notes.items) |n| {
            const beat = try at.of(n.beat);
            // js `n.hold && …`: 0 and NaN stay
            const hold = if (n.hold == 0 or std.math.isNan(n.hold)) n.hold else try at.of(n.beat + n.hold) - beat;
            try set(doc, out, n.id, .beat, n.beat, beat);
            try set(doc, out, n.id, .hold, n.hold, hold);
        }
        for (line.tracks) |track| for (track.items) |e| {
            const start = try at.of(e.start);
            const end = try at.of(e.end);
            try set(doc, out, e.id, .start, e.start, start);
            try set(doc, out, e.id, .end, e.end, end);
        };
    }
}

// a bpm change: keepTime when keep is .time, of the document's points as `change(next, len)` leaves them (next has
// room for one more point, change gives the count)
fn retimed(doc: *Doc, keep: Keep, edited: ?Id, out: *std.ArrayList(Op), change: anytype, arg: anytype) Error!void {
    if (keep != .time) return;
    const next = try doc.gpa.alloc(Bpm, doc.bpm.items.len + 1);
    defer doc.gpa.free(next);
    @memcpy(next[0..doc.bpm.items.len], doc.bpm.items);
    try keepTime(doc, next[0..change(next, doc.bpm.items.len, arg)], edited, out);
}

fn added(next: []Bpm, len: usize, b: Bpm) usize {
    next[len] = b;
    return len + 1;
}

fn moved(next: []Bpm, len: usize, b: Bpm) usize {
    for (next[0..len]) |*o| if (o.id == b.id) {
        o.beat = b.beat;
    };
    return len;
}

fn retuned(next: []Bpm, len: usize, b: Bpm) usize {
    for (next[0..len]) |*o| if (o.id == b.id) {
        o.bpm = b.bpm;
    };
    return len;
}

fn dropped(next: []Bpm, len: usize, id: Id) usize {
    var n: usize = 0;
    for (next[0..len]) |o| if (o.id != id) {
        next[n] = o;
        n += 1;
    };
    return n;
}

/// a bpm point fits at a beat strictly between its neighbours, the first point staying at the start.
/// id names the point being moved, null for a new one
pub fn bpmFits(doc: *const Doc, beat: f64, id: ?Id) bool {
    const bpm = doc.bpm.items;
    // i is a js index: -1 for an unknown id
    var i: isize = -1;
    if (id) |want| {
        for (bpm, 0..) |b, k| if (b.id == want) {
            i = @intCast(k);
            break;
        };
    } else {
        var k = bpm.len;
        while (k > 0) : (k -= 1) if (bpm[k - 1].beat < beat) break;
        i = @intCast(k);
    }
    if (i < 1) return false;
    const before = bpm[@intCast(i - 1)];
    const a: usize = @intCast(if (id == null) i else i + 1);
    return beat > before.beat and (a >= bpm.len or beat < bpm[a].beat);
}

/// nothing where it does not fit. the id is made when null
pub fn addBpm(doc: *Doc, ids: *Ids, beat: f64, bpm: f64, keep: Keep, id: ?Id, out: *std.ArrayList(Op)) Error!void {
    const b: Bpm = .{ .id = id orelse try newId(doc, ids), .beat = beat, .bpm = bpm };
    if (!bpmFits(doc, beat, null)) return;
    try out.append(doc.gpa, .{ .put = .{ .list = .bpm, .in = null, .v = .{ .bpm = b } } });
    try retimed(doc, keep, b.id, out, added, b);
}

pub fn moveBpm(doc: *Doc, ids: *Ids, id: Id, beat: f64, keep: Keep, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    if (!bpmFits(doc, beat, id)) return;
    try out.append(doc.gpa, .{ .set = .{ .id = id, .k = .beat, .v = .{ .float = beat } } });
    try retimed(doc, keep, id, out, moved, Bpm{ .id = id, .beat = beat, .bpm = 0 });
}

pub fn setBpm(doc: *Doc, ids: *Ids, id: Id, bpm: f64, keep: Keep, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    try out.append(doc.gpa, .{ .set = .{ .id = id, .k = .bpm, .v = .{ .float = bpm } } });
    try retimed(doc, keep, id, out, retuned, Bpm{ .id = id, .beat = 0, .bpm = bpm });
}

pub fn removeBpm(doc: *Doc, ids: *Ids, id: Id, keep: Keep, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    try out.append(doc.gpa, .{ .del = id });
    try retimed(doc, keep, null, out, dropped, id);
}

pub fn setOffset(doc: *Doc, ids: *Ids, offset: f64, out: *std.ArrayList(Op)) Error!void {
    _ = ids;
    if (offset == doc.offset) return;
    try out.append(doc.gpa, .{ .set = .{ .id = .root, .k = .offset, .v = .{ .float = offset } } });
}

/// the bpm of taps (ms) once there are four: the first two are ignored, the rest averaged
pub fn tapBpm(taps: []const f64) ?f64 {
    if (taps.len < 4) return null;
    const n: f64 = @floatFromInt(taps.len - 3);
    return (60000 * n) / (taps[taps.len - 1] - taps[2]);
}

// clips --------------------------------------------------------------------------------------------------------------

// the clip is read as strictly as JSON.parse reads it, numbers rounded once from their text
const Json = std.json.Value;

fn field(o: Json, key: []const u8) ?Json {
    return if (o == .object) o.object.get(key) else null;
}

fn finite(v: ?Json) ?f64 {
    const j = v orelse return null;
    if (j != .number_string) return null;
    const x = std.fmt.parseFloat(f64, j.number_string) catch return null;
    return if (std.math.isFinite(x)) x else null;
}

fn string(v: ?Json) ?[]const u8 {
    const j = v orelse return null;
    return if (j == .string) j.string else null;
}

// valibot's schema of edit.ts: an object of the fields, other keys left out
fn readEntry(v: Json) ?Entry {
    const list = std.meta.stringToEnum(List, string(field(v, "list")) orelse return null) orelse return null;
    if (list == .bpm or list == .lines) return null;
    const line = string(field(v, "line")) orelse return null;
    const o = field(v, "v") orelse return null;
    if (o != .object) return null;
    const item: Item = if (list == .notes) note: {
        const t = finite(field(o, "type")) orelse return null;
        if (t != 1 and t != 2 and t != 3 and t != 4) return null;
        const above = field(o, "above") orelse return null;
        if (above != .bool) return null;
        break :note .{ .note = .{
            .id = .root,
            .type = @trunc(t),
            .beat = finite(field(o, "beat")) orelse return null,
            .hold = finite(field(o, "hold")) orelse return null,
            .x = finite(field(o, "x")) orelse return null,
            .above = above.bool,
            .speed = finite(field(o, "speed")) orelse return null,
        } };
    } else .{ .ev = .{
        .id = .root,
        .start = finite(field(o, "start")) orelse return null,
        .end = finite(field(o, "end")) orelse return null,
        .from = finite(field(o, "from")) orelse return null,
        .to = finite(field(o, "to")) orelse return null,
        .ease = finite(field(o, "ease")) orelse return null,
    } };
    return .{ .list = list, .line = line, .v = item };
}

/// the clip in pasted text, null when the text is anything else
pub fn readClip(arena: Allocator, text: []const u8) Allocator.Error!?Clip {
    const root = std.json.parseFromSliceLeaky(Json, arena, text, .{
        .duplicate_field_behavior = .use_last,
        .parse_numbers = false,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    const origin = finite(field(root, "origin")) orelse return null;
    const list = field(root, "items") orelse return null;
    if (list != .array) return null;
    const entries = try arena.alloc(Entry, list.array.items.len);
    for (list.array.items, entries) |v, *entry| entry.* = readEntry(v) orelse return null;
    return .{ .origin = origin, .items = entries };
}

fn number(w: *Writer, comptime key: []const u8, x: f64) Writer.Error!void {
    try w.writeAll(key ++ ":");
    try fmt.shortest(w, x);
}

/// edit.ts's clip as JSON.stringify writes it, without the ids of its notes and events
pub fn writeClip(clip: *const Clip, w: *Writer) Writer.Error!void {
    try number(w, "{\"origin\"", clip.origin);
    try w.writeAll(",\"items\":[");
    for (clip.items, 0..) |i, k| {
        if (k > 0) try w.writeByte(',');
        try w.print("{{\"list\":\"{s}\",\"line\":", .{@tagName(i.list)});
        try json.string(w, i.line);
        switch (i.v) {
            .note => |n| {
                try number(w, ",\"v\":{\"type\"", @floatFromInt(n.type));
                try number(w, ",\"beat\"", n.beat);
                try number(w, ",\"hold\"", n.hold);
                try number(w, ",\"x\"", n.x);
                try w.writeAll(if (n.above) ",\"above\":true" else ",\"above\":false");
                try number(w, ",\"speed\"", n.speed);
            },
            .ev => |e| {
                try number(w, ",\"v\":{\"start\"", e.start);
                try number(w, ",\"end\"", e.end);
                try number(w, ",\"from\"", e.from);
                try number(w, ",\"to\"", e.to);
                try number(w, ",\"ease\"", e.ease);
            },
            .line, .bpm => unreachable,
        }
        try w.writeAll("}}");
    }
    try w.writeAll("]}");
}
