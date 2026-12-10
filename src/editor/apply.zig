//! the ops that change a document, applied in place with their inverse and a log a mirror replays
const std = @import("std");
const base = @import("base");
const json = base.json;
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;
const List = doc_zig.List;
const Where = doc_zig.Where;

pub const Item = union(enum) { line: doc_zig.Head, bpm: doc_zig.Bpm, note: doc_zig.Note, ev: doc_zig.Ev };

/// every key a set can name: of notes, events, bpm points, lines, meta, then root
pub const Key = enum {
    type,
    beat,
    hold,
    x,
    above,
    speed,
    start,
    end,
    from,
    to,
    ease,
    bpm,
    z,
    title,
    composer,
    charter,
    illustrator,
    level,
    difficulty,
    bar,
    audio,
    cover,
    meta,
    offset,
    blocks,
};

/// a line put carries only its own fields. a set of id .meta or .root names the document's own
pub const Op = union(enum) {
    put: struct { list: List, in: ?Id, v: Item },
    del: Id,
    set: struct { id: Id, k: Key, v: json.Value },
};

pub const Change = union(enum) { insert: Where, remove: Where, set: struct { at: Where, k: Key }, meta: Key, root: Key, reset };

/// the ids of the lines whose content changed, in the order model.apply first touches them
pub const Dirty = std.AutoArrayHashMapUnmanaged(Id, void);

/// gives the inverse ops and dirty line ids model.apply gives, in its order. changes are logged with the index
/// each had at that moment, a set that moves an object in its sorted list as remove then insert.
/// an op naming an unknown id, list or key, or a value of the wrong type, refuses the whole batch before
/// anything changes. inv, dirty and log grow with the document's allocator
pub fn apply(doc: *Doc, ops: []const Op, inv: *std.ArrayList(Op), dirty: *Dirty, log: ?*std.ArrayList(Change)) base.Error!void {
    _ = .{ doc, ops, inv, dirty, log };
    @panic("unported");
}

/// ops as the json the two hosts and the link exchange: a list of `{ op, list, in, id, k, v }`. ids are interned
/// in the document, a malformed op refuses the whole text
pub fn readOps(arena: std.mem.Allocator, doc: *Doc, text: []const u8, diag: *base.Diagnostic) base.Error![]Op {
    _ = .{ arena, doc, text, diag };
    @panic("unported");
}

pub fn writeOp(doc: *const Doc, op: Op, w: *std.Io.Writer) std.Io.Writer.Error!void {
    _ = .{ doc, op, w };
    @panic("unported");
}

pub fn writeOps(doc: *const Doc, ops: []const Op, w: *std.Io.Writer) std.Io.Writer.Error!void {
    _ = .{ doc, ops, w };
    @panic("unported");
}
