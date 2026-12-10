//! the editor's gestures as ops: each reads the document and appends ops, changing nothing but its table of ids (a new
//! object's id is ids' next, interned). ops are appended with the document's allocator
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;
const Ids = doc_zig.Ids;
const Line = doc_zig.Line;
const List = doc_zig.List;
const Note = doc_zig.Note;
const Track = doc_zig.Track;
const apply_zig = @import("apply.zig");
const Item = apply_zig.Item;
const Key = apply_zig.Key;
const Op = apply_zig.Op;

const Error = base.Error;

/// a hold lasts at least one official tick (1/32 beat)
pub const HOLD_MIN = doc_zig.TPB / 32;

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

/// the value of a track of a line at a tick, as bake makes it (before the first event, its `from`)
pub fn valueAt(line: *const Line, track: Track, tick: f64) f64 {
    _ = .{ line, track, tick };
    @panic("unported");
}

/// a track's value can be set at a tick unless the tick is inside an event
pub fn editableAt(line: *const Line, track: Track, tick: f64) bool {
    _ = .{ line, track, tick };
    @panic("unported");
}

/// a note already on its spot is deleted
pub fn placeNote(doc: *Doc, ids: *Ids, line: Id, at: Place, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, line, at, out };
    @panic("unported");
}

pub fn setHold(doc: *Doc, ids: *Ids, id: Id, hold: f64, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, id, hold, out };
    @panic("unported");
}

/// moves the selection in time, what starts at or after tick 0 never before it.
/// notes also across (dx) and to another line
pub fn move(doc: *Doc, ids: *Ids, sel: []const Id, d_tick: f64, dx: f64, to: ?Id, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, sel, d_tick, dx, to, out };
    @panic("unported");
}

pub fn flipSide(doc: *Doc, ids: *Ids, sel: []const Id, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, sel, out };
    @panic("unported");
}

pub fn mirror(doc: *Doc, ids: *Ids, sel: []const Id, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, sel, out };
    @panic("unported");
}

pub fn setX(doc: *Doc, ids: *Ids, sel: []const Id, x: f64, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, sel, x, out };
    @panic("unported");
}

pub fn setSpeed(doc: *Doc, ids: *Ids, sel: []const Id, speed: f64, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, sel, speed, out };
    @panic("unported");
}

/// a hold needs a length, the others none
pub fn setType(doc: *Doc, ids: *Ids, sel: []const Id, @"type": u8, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, sel, @"type", out };
    @panic("unported");
}

/// the id is made when null
pub fn makeEvent(doc: *Doc, ids: *Ids, line: Id, track: Track, start: f64, end: f64, id: ?Id, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, line, track, start, end, id, out };
    @panic("unported");
}

/// one edge of an event, stopping at the other
pub fn moveEdge(doc: *Doc, ids: *Ids, id: Id, edge: Edge, tick: f64, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, id, edge, tick, out };
    @panic("unported");
}

/// k is .from, .to or .ease
pub fn setEvents(doc: *Doc, ids: *Ids, sel: []const Id, k: Key, v: f64, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, sel, k, v, out };
    @panic("unported");
}

/// a line dragged on the stage at the playhead, a value per track (by @intFromEnum(Track), null for none):
/// events ending or starting there follow, else a jump
pub fn setValueAt(doc: *Doc, ids: *Ids, line: Id, tick: f64, values: [5]?f64, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, line, tick, values, out };
    @panic("unported");
}

pub fn remove(doc: *Doc, ids: *Ids, sel: []const Id, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, sel, out };
    @panic("unported");
}

/// the clip's texts are the document's
pub fn copy(arena: Allocator, doc: *const Doc, sel: []const Id) Allocator.Error!Clip {
    _ = .{ arena, doc, sel };
    @panic("unported");
}

/// pastes at a tick: a clip from one line goes to `line`, else each object to its own line.
/// made takes the ids of the new objects, to select them
pub fn paste(doc: *Doc, ids: *Ids, clip: *const Clip, tick: f64, line: Id, made: *std.ArrayList(Id), out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, clip, tick, line, made, out };
    @panic("unported");
}

/// copies the selection to start `step` ticks after its last tick, on its own lines
pub fn clone(doc: *Doc, ids: *Ids, sel: []const Id, step: f64, made: *std.ArrayList(Id), out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, sel, step, made, out };
    @panic("unported");
}

/// the ids of every note and event of a line
pub fn selectAll(arena: Allocator, doc: *const Doc, line: Id) Allocator.Error![]Id {
    _ = .{ arena, doc, line };
    @panic("unported");
}

/// the notes touching a box, its ranges in order
pub fn notesIn(arena: Allocator, line: *const Line, t0: f64, t1: f64, x0: f64, x1: f64) Allocator.Error![]Id {
    _ = .{ arena, line, t0, t1, x0, x1 };
    @panic("unported");
}

/// a line after the last, returns its id
pub fn addLine(doc: *Doc, ids: *Ids, out: *std.ArrayList(Op)) Error!Id {
    _ = .{ doc, ids, out };
    @panic("unported");
}

pub fn removeLine(doc: *Doc, ids: *Ids, id: Id, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, id, out };
    @panic("unported");
}

/// moves a line to `index` among the others, with a z between its new neighbours
pub fn reorder(doc: *Doc, ids: *Ids, id: Id, index: usize, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, id, index, out };
    @panic("unported");
}

/// a bpm point fits at a beat strictly between its neighbours, the first point staying at the start.
/// id names the point being moved, null for a new one
pub fn bpmFits(doc: *const Doc, beat: f64, id: ?Id) bool {
    _ = .{ doc, beat, id };
    @panic("unported");
}

/// nothing where it does not fit. the id is made when null
pub fn addBpm(doc: *Doc, ids: *Ids, beat: f64, bpm: f64, keep: Keep, id: ?Id, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, beat, bpm, keep, id, out };
    @panic("unported");
}

pub fn moveBpm(doc: *Doc, ids: *Ids, id: Id, beat: f64, keep: Keep, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, id, beat, keep, out };
    @panic("unported");
}

pub fn setBpm(doc: *Doc, ids: *Ids, id: Id, bpm: f64, keep: Keep, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, id, bpm, keep, out };
    @panic("unported");
}

pub fn removeBpm(doc: *Doc, ids: *Ids, id: Id, keep: Keep, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, id, keep, out };
    @panic("unported");
}

pub fn setOffset(doc: *Doc, ids: *Ids, offset: f64, out: *std.ArrayList(Op)) Error!void {
    _ = .{ doc, ids, offset, out };
    @panic("unported");
}

/// the bpm of taps (ms) once there are four: the first two are ignored, the rest averaged
pub fn tapBpm(taps: []const f64) ?f64 {
    _ = taps;
    @panic("unported");
}

/// the clip in pasted text, null when the text is anything else
pub fn readClip(arena: Allocator, text: []const u8) Allocator.Error!?Clip {
    _ = .{ arena, text };
    @panic("unported");
}

/// edit.ts's clip as JSON.stringify writes it, without the ids of its notes and events
pub fn writeClip(clip: *const Clip, w: *Writer) Writer.Error!void {
    _ = .{ clip, w };
    @panic("unported");
}
