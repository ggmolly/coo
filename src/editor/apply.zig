//! the ops that change a document, applied in place with their inverse and a log a mirror replays
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");
const Value = base.Value;
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;
const List = doc_zig.List;
const Where = doc_zig.Where;

pub const Item = doc_zig.Item;

/// every key a set can name: of the objects of the lists, of meta, then of the root
pub const Key = enum {
    type,
    beat,
    hold,
    x,
    above,
    speed,
    fake,
    alpha,
    size,
    visible,
    yOffset,
    tint,
    hitTint,
    reach,
    sound,
    start,
    end,
    from,
    to,
    ease,
    layer,
    left,
    right,
    x1,
    y1,
    x2,
    y2,
    bpm,
    z,
    parent,
    turns,
    texture,
    ui,
    covers,
    name,
    controls,
    shader,
    global,
    file,
    scale,
    of,
    hash,
    mime,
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
    dim,
    aspect,
    forceAspect,
    uiFix,
    legacy,
    rpe,
};

comptime {
    // a field of an object is a key
    for (@typeInfo(Item).@"union".field_types) |T| for (@typeInfo(T).@"struct".field_names) |name| {
        if (!std.mem.eql(u8, name, "id") and !@hasField(Key, name)) @compileError("no key for " ++ name);
    };
}

/// a line put carries only its own fields. a set of id .meta or .root names the document's own.
/// the strings, lists and maps of a set's value are only read while the op is applied
pub const Op = union(enum) {
    put: struct { list: List, in: ?Id, v: Item },
    del: Id,
    set: struct { id: Id, k: Key, v: Value },
};

/// an object of a list and where it is (or was) at that moment
pub const Placed = struct { at: Where, id: Id };

/// a move (a put over a held object, a set that changes its index) is a remove then an insert of the same id,
/// next to each other. a deleted line has its notes and events removed first, last first
pub const Change = union(enum) { insert: Placed, remove: Placed, set: struct { at: Where, id: Id, k: Key }, meta: Key, root: Key, reset };

/// the ids of the lines whose content changed, in the order model.apply first touches them, and .root when the
/// effects, videos, vars, files or stage did
pub const Dirty = std.AutoArrayHashMapUnmanaged(Id, void);

const META_KEYS = [_]Key{ .title, .composer, .charter, .illustrator, .level, .difficulty, .bar, .audio, .cover };
const STAGE = @typeInfo(doc_zig.Stage).@"struct";

fn between(k: Key, first: Key, last: Key) bool {
    return @backingInt(k) >= @backingInt(first) and @backingInt(k) <= @backingInt(last);
}

fn level(text: []const u8) ?[]const u8 {
    for (doc_zig.LEVELS) |known| if (std.mem.eql(u8, known, text)) return known;
    return null;
}

// whether v is a value of the meta key
fn fits(k: Key, v: Value) bool {
    return switch (k) {
        .title, .composer, .charter, .illustrator, .cover => v == .null or v == .string,
        .level => v == .string and level(v.string) != null,
        .difficulty, .bar => base.number(v) != null,
        .audio => v == .null or (v == .object and base.get(v, "hash") == .string and
            base.number(base.get(v, "size")) != null and base.get(v, "type") == .string),
        else => false,
    };
}

// whether v is a value of the root key
fn fitsRoot(k: Key, v: Value) bool {
    return switch (k) {
        .offset, .dim, .aspect, .rpe => base.number(v) != null,
        .forceAspect, .uiFix, .legacy => v == .bool,
        .blocks => v == .null or v == .array,
        .meta => v == .object and for (META_KEYS) |key| {
            if (!fits(key, base.get(v, @tagName(key)))) break false;
        } else true,
        else => false,
    };
}

// what apply refuses whatever the document holds
fn shape(op: Op) bool {
    return switch (op) {
        .del => true,
        .put => |p| doc_zig.valid(p.list, p.v) and doc_zig.owned(doc_zig.idOf(p.v)) and doc_zig.kindOf(p.list) == std.meta.activeTag(p.v) and (p.in != null) == doc_zig.child(p.list),
        .set => |s| switch (s.id) {
            .meta => fits(s.k, s.v),
            .root => fitsRoot(s.k, s.v),
            else => between(s.k, .type, .mime),
        },
    };
}

// model.lua's same: every field equal, so a NaN never is
fn same(a: anytype, b: @TypeOf(a)) bool {
    inline for (@typeInfo(@TypeOf(a)).@"struct".field_names) |name| {
        if (!doc_zig.eql(@field(a, name), @field(b, name))) return false;
    }
    return true;
}

fn sameItem(a: Item, b: Item) bool {
    return switch (a) {
        inline else => |o, tag| b == tag and same(o, @field(b, @tagName(tag))),
    };
}

const Run = struct {
    doc: *Doc,
    /// where the inverse ops' strings, lists and maps go
    values: Allocator,
    /// null while taking ops back
    inv: ?*std.ArrayList(Op),
    dirty: ?*Dirty,
    log: ?*std.ArrayList(Change),

    inline fn give(self: *Run, op: Op) Allocator.Error!void {
        // written in place: a copy through append stalls on the op just stored
        if (self.inv) |inv| (try inv.addOne(self.doc.gpa)).* = op;
    }

    inline fn note(self: *Run, change: Change) Allocator.Error!void {
        if (self.log) |log| (try log.addOne(self.doc.gpa)).* = change;
    }

    fn touch(self: *Run, line: Id) Allocator.Error!void {
        const dirty = self.dirty orelse return;
        // ops come line by line: the last one touched needs no hashing
        const lines = dirty.keys();
        if (lines.len == 0 or lines[lines.len - 1] != line) try dirty.put(self.doc.gpa, line, {});
    }

    // what an object at w dirties: the line it is in, the line itself, the root for the chart's extras. a bpm point
    // nothing, the cache being of one bpm list
    fn owner(self: *Run, w: Where, id: Id) ?Id {
        if (doc_zig.child(w.list)) return self.doc.lines.items[w.line].id;
        return switch (w.list) {
            .lines => id,
            .bpm => null,
            else => .root,
        };
    }

    fn dirties(self: *Run, w: Where, id: Id) Allocator.Error!void {
        if (self.owner(w, id)) |o| try self.touch(o);
    }

    // the inverse ops of an op are given last first: apply reverses the whole batch's at the end
    fn one(self: *Run, op: Op) base.Error!void {
        switch (op) {
            .put => |p| try self.put(p.list, p.in, p.v),
            .del => |id| try self.del(id),
            .set => |s| switch (s.id) {
                .meta => try self.setMeta(s.k, s.v),
                .root => try self.setRoot(s.k, s.v),
                else => try self.set(s.id, s.k, s.v),
            },
        }
    }

    fn put(self: *Run, list: List, in: ?Id, v: Item) base.Error!void {
        const doc = self.doc;
        var line: u32 = 0;
        if (in) |id| line = doc.lineAt(id) orelse return;
        const id = doc_zig.idOf(v);
        const old = doc.where(id);
        if (old) |w| if ((w.list == .lines) != (list == .lines)) return error.Refused;
        if (list == .lines) {
            if (doc.loops(id, v.line.parent)) return error.Refused;
            if (old) |w| {
                const was = doc.itemAt(w);
                try self.give(.{ .put = .{ .list = .lines, .in = null, .v = was } });
                try self.note(.{ .remove = .{ .at = w, .id = id } });
                const at = doc.rerank(w, v);
                try self.note(.{ .insert = .{ .at = .{ .line = 0, .list = .lines, .index = at }, .id = id } });
                if (!sameItem(was, v)) try self.touch(id);
            } else {
                try self.give(.{ .del = id });
                const at = try doc.put(.lines, 0, v);
                try self.note(.{ .insert = .{ .at = .{ .line = 0, .list = .lines, .index = at }, .id = id } });
                try self.touch(id);
            }
            return;
        }
        var changed = true;
        if (old) |w| {
            const was = doc.itemAt(w);
            const from: ?Id = if (doc_zig.child(w.list)) doc.lines.items[w.line].id else null;
            changed = !(w.list == list and from == in and sameItem(was, v));
            try self.give(.{ .put = .{ .list = w.list, .in = from, .v = was } });
            try self.note(.{ .remove = .{ .at = w, .id = id } });
            if (changed) try self.dirties(w, id);
            doc.remove(w);
        } else try self.give(.{ .del = id });
        const index = try doc.put(list, line, v);
        const at: Where = .{ .line = line, .list = list, .index = index };
        try self.note(.{ .insert = .{ .at = at, .id = id } });
        if (changed) try self.dirties(at, id);
    }

    fn del(self: *Run, id: Id) base.Error!void {
        const doc = self.doc;
        const w = doc.where(id) orelse return;
        if (w.list == .lines) {
            // its children go first, last first, so a mirror tells a deleted line from a moved one
            const line = &doc.lines.items[w.index];
            var i: usize = doc_zig.CHILDREN.len;
            while (i > 0) {
                i -= 1;
                const list = doc_zig.CHILDREN[i];
                const count = if (list == .notes) line.notes.items.len else line.tracks[@backingInt(doc_zig.trackOf(list))].items.len;
                var j = count;
                while (j > 0) {
                    j -= 1;
                    const at: Where = .{ .line = w.index, .list = list, .index = @intCast(j) };
                    const child = doc.itemAt(at);
                    try self.give(.{ .put = .{ .list = list, .in = id, .v = child } });
                    try self.note(.{ .remove = .{ .at = at, .id = doc_zig.idOf(child) } });
                }
            }
        }
        const from: ?Id = if (doc_zig.child(w.list)) doc.lines.items[w.line].id else null;
        try self.give(.{ .put = .{ .list = w.list, .in = from, .v = doc.itemAt(w) } });
        try self.note(.{ .remove = .{ .at = w, .id = id } });
        try self.dirties(w, id);
        doc.remove(w);
    }

    fn set(self: *Run, id: Id, k: Key, v: Value) base.Error!void {
        const doc = self.doc;
        const w = doc.where(id) orelse return;
        var item = doc.itemAt(w);
        const old: Value = switch (item) {
            inline else => |*o| old: {
                const info = @typeInfo(@TypeOf(o.*)).@"struct";
                inline for (info.field_names, info.field_types) |name, F| {
                    if (comptime std.mem.eql(u8, name, "id")) continue;
                    if (k == @field(Key, name)) {
                        const x = try doc_zig.readValue(doc, w.list, F, name, v) orelse return error.Refused;
                        const was = @field(o.*, name);
                        @field(o.*, name) = x;
                        break :old try doc_zig.valueOf(self.values, doc, w.list, name, was);
                    }
                }
                return error.Refused;
            },
        };
        if (!doc_zig.valid(w.list, item)) return error.Refused;
        if (k == .parent and doc.loops(id, item.line.parent)) return error.Refused;
        try self.give(.{ .set = .{ .id = id, .k = k, .v = old } });
        if (sameItem(item, doc.itemAt(w))) return;
        // its place in the list may depend on the key
        const at: Where = .{ .line = w.line, .list = w.list, .index = doc.rerank(w, item) };
        if (at.index == w.index) {
            try self.note(.{ .set = .{ .at = at, .id = id, .k = k } });
        } else {
            try self.note(.{ .remove = .{ .at = w, .id = id } });
            try self.note(.{ .insert = .{ .at = at, .id = id } });
        }
        try self.dirties(w, id);
    }

    fn keep(self: *Run, text: []const u8) Allocator.Error![]const u8 {
        return self.values.dupe(u8, text);
    }

    // a meta key's value as an op carries it, its strings copied
    fn metaValue(self: *Run, k: Key) Allocator.Error!Value {
        const meta = &self.doc.meta;
        return switch (k) {
            .level => .{ .string = meta.level },
            .difficulty => .{ .float = meta.difficulty },
            .bar => .{ .float = meta.bar },
            .audio => if (meta.audio) |audio|
                try base.object(self.values, &.{ "hash", "size", "type" }, &.{ .{ .string = try self.keep(audio.hash) }, .{ .float = audio.size }, .{ .string = try self.keep(audio.type) } })
            else
                .null,
            inline .title, .composer, .charter, .illustrator, .cover => |key| if (@field(meta, @tagName(key))) |held| .{ .string = try self.keep(held) } else .null,
            else => unreachable,
        };
    }

    // v fits k
    fn writeMeta(self: *Run, k: Key, v: Value) Allocator.Error!void {
        const doc = self.doc;
        const gpa = doc.gpa;
        const meta = &doc.meta;
        switch (k) {
            .level => meta.level = level(v.string).?,
            .difficulty => meta.difficulty = base.number(v).?,
            .bar => meta.bar = base.number(v).?,
            .audio => {
                var audio: ?doc_zig.Audio = null;
                if (v == .object) {
                    const hash = try gpa.dupe(u8, base.get(v, "hash").string);
                    errdefer gpa.free(hash);
                    audio = .{ .hash = hash, .size = base.number(base.get(v, "size")).?, .type = try gpa.dupe(u8, base.get(v, "type").string) };
                }
                if (meta.audio) |old| {
                    gpa.free(old.hash);
                    gpa.free(old.type);
                }
                meta.audio = audio;
            },
            inline .title, .composer, .charter, .illustrator, .cover => |key| try doc.hold(&@field(meta, @tagName(key)), if (v == .string) v.string else null),
            else => unreachable,
        }
    }

    fn setMeta(self: *Run, k: Key, v: Value) Allocator.Error!void {
        try self.give(.{ .set = .{ .id = .meta, .k = k, .v = try self.metaValue(k) } });
        try self.writeMeta(k, v);
        try self.note(.{ .meta = k });
    }

    fn setRoot(self: *Run, k: Key, v: Value) Allocator.Error!void {
        const doc = self.doc;
        const arena = self.values;
        switch (k) {
            .offset => {
                try self.give(.{ .set = .{ .id = .root, .k = k, .v = .{ .float = doc.offset } } });
                doc.offset = base.number(v).?;
            },
            .blocks => {
                // the parsed value points into the text it reads
                const old: Value = if (doc.blocks) |text| base.parse(arena, try self.keep(text)) catch |err| switch (err) {
                    error.Json => unreachable,
                    error.OutOfMemory => return error.OutOfMemory,
                } else .null;
                try self.give(.{ .set = .{ .id = .root, .k = k, .v = old } });
                var blocks: ?[]const u8 = null;
                if (v == .array) {
                    var out: Writer.Allocating = .init(doc.gpa);
                    errdefer out.deinit();
                    std.json.Stringify.value(v, .{}, &out.writer) catch return error.OutOfMemory;
                    blocks = try out.toOwnedSlice();
                }
                if (doc.blocks) |text| doc.gpa.free(text);
                doc.blocks = blocks;
            },
            .meta => {
                var keys: std.ArrayList([]const u8) = try .initCapacity(arena, META_KEYS.len);
                var values: std.ArrayList(Value) = try .initCapacity(arena, META_KEYS.len);
                inline for (META_KEYS) |key| {
                    const was = try self.metaValue(key);
                    if (was != .null) {
                        keys.appendAssumeCapacity(@tagName(key));
                        values.appendAssumeCapacity(was);
                    }
                }
                try self.give(.{ .set = .{ .id = .root, .k = k, .v = try base.object(arena, keys.items, values.items) } });
                inline for (META_KEYS) |key| try self.writeMeta(key, base.get(v, @tagName(key)));
            },
            else => inline for (STAGE.field_names) |name| if (k == @field(Key, name)) {
                const slot = &@field(doc.stage, name);
                try self.give(.{ .set = .{ .id = .root, .k = k, .v = try doc_zig.valueOf(arena, doc, .bpm, name, slot.*) } });
                slot.* = if (@TypeOf(slot.*) == bool) v.bool else base.number(v).?;
                try self.touch(.root);
            },
        }
        try self.note(.{ .root = k });
    }
};

/// model.apply's inverse ops and dirty lines, changes logged with their index then. an op it cannot take refuses
/// the whole batch, unchanged. inv's strings, lists and maps live in `values`
pub fn apply(doc: *Doc, values: Allocator, ops: []const Op, inv: *std.ArrayList(Op), dirty: *Dirty, log: ?*std.ArrayList(Change)) base.Error!void {
    for (ops) |op| if (!shape(op)) return error.Refused;
    const first = inv.items.len;
    const logged = if (log) |l| l.items.len else 0;
    const touched = dirty.count();
    var run: Run = .{ .doc = doc, .values = values, .inv = inv, .dirty = dirty, .log = log };
    for (ops) |op| run.one(op) catch |err| {
        // the inverse ops given so far, last first, take back what the ops before this one did
        var back: Run = .{ .doc = doc, .values = values, .inv = null, .dirty = null, .log = null };
        var i = inv.items.len;
        while (i > first) {
            i -= 1;
            try back.one(inv.items[i]);
        }
        inv.shrinkRetainingCapacity(first);
        if (log) |l| l.shrinkRetainingCapacity(logged);
        dirty.shrinkRetainingCapacity(touched);
        return err;
    };
    // not std.mem.reverse: it swaps an Op byte by byte
    const given = inv.items[first..];
    for (0..given.len / 2) |i| {
        const op = given[i];
        given[i] = given[given.len - 1 - i];
        given[given.len - 1 - i] = op;
    }
}

// a set's value copied into the arena
fn own(arena: Allocator, v: Value) Allocator.Error!Value {
    return switch (v) {
        .null, .bool, .integer, .float => v,
        .string => |text| .{ .string = try arena.dupe(u8, text) },
        .number_string => |text| .{ .number_string = try arena.dupe(u8, text) },
        .array => |list| list: {
            const out = try arena.alloc(Value, list.items.len);
            for (list.items, out) |item, *slot| slot.* = try own(arena, item);
            break :list base.list(out);
        },
        .object => |m| map: {
            const out = try arena.alloc(base.Map.Entry, m.entries.len);
            for (m.entries, out) |e, *slot| slot.* = .{ .key = try arena.dupe(u8, e.key), .value = try own(arena, e.value) };
            break :map .{ .object = .{ .entries = out } };
        },
    };
}

/// ops and the strings, lists and maps of their values copied into the arena
pub fn copy(arena: Allocator, ops: []const Op) Allocator.Error![]Op {
    const out = try arena.dupe(Op, ops);
    for (out) |*op| if (op.* == .set) {
        op.set.v = try own(arena, op.set.v);
    };
    return out;
}

// what readOps calls malformed
const Malformed = error{Malformed};

fn string(v: Value) Malformed![]const u8 {
    return if (v == .string) v.string else error.Malformed;
}

fn readOp(doc: *Doc, m: Value) doc_zig.Read!Op {
    if (m != .object) return error.Malformed;
    const kind = try string(base.get(m, "op"));
    const op: Op = if (std.mem.eql(u8, kind, "put")) put: {
        const list = std.meta.stringToEnum(List, try string(base.get(m, "list"))) orelse return error.Malformed;
        const in: ?Id = switch (base.get(m, "in")) {
            .null => null,
            .string => |text| try doc.intern(text),
            else => return error.Malformed,
        };
        break :put .{ .put = .{ .list = list, .in = in, .v = try doc_zig.readItem(doc, list, base.get(m, "v"), null) } };
    } else if (std.mem.eql(u8, kind, "del"))
        .{ .del = try doc.intern(try string(base.get(m, "id"))) }
    else if (std.mem.eql(u8, kind, "set")) .{ .set = .{
        .id = try doc.intern(try string(base.get(m, "id"))),
        .k = std.meta.stringToEnum(Key, try string(base.get(m, "k"))) orelse return error.Malformed,
        .v = base.get(m, "v"),
    } } else return error.Malformed;
    return if (shape(op)) op else error.Malformed;
}

/// ops as the json the two hosts and the link exchange: a list of `{ op, list, in, id, k, v }`. ids are interned
/// in the document, a malformed op refuses the whole text. values live in the arena and the text
pub fn readOps(arena: std.mem.Allocator, doc: *Doc, text: []const u8, diag: *base.Diagnostic) base.Error![]Op {
    const root = base.parse(arena, text) catch |err| switch (err) {
        error.Json => return diag.refuse("malformed"),
        error.OutOfMemory => return error.OutOfMemory,
    };
    if (root != .array) return diag.refuse("malformed");
    const ops = try arena.alloc(Op, root.array.items.len);
    for (root.array.items, ops) |item, *op| op.* = readOp(doc, item) catch |err| switch (err) {
        error.Malformed => return diag.refuse("malformed"),
        error.OutOfMemory => return error.OutOfMemory,
    };
    return ops;
}

/// an op's json, its keys in project.ts's order. a set to nothing has no v
pub fn writeOp(doc: *const Doc, op: Op, w: *Writer) Writer.Error!void {
    switch (op) {
        .put => |p| {
            try w.writeAll("{\"op\":\"put\",\"list\":\"");
            try w.writeAll(@tagName(p.list));
            if (p.in) |in| {
                try w.writeAll("\",\"in\":");
                try std.json.Stringify.encodeJsonString(doc.text(in), .{}, w);
                try w.writeAll(",\"v\":");
            } else try w.writeAll("\",\"v\":");
            try doc_zig.writeItem(doc, p.list, p.v, w, false);
        },
        .del => |id| {
            try w.writeAll("{\"op\":\"del\",\"id\":");
            try std.json.Stringify.encodeJsonString(doc.text(id), .{}, w);
        },
        .set => |s| {
            try w.writeAll("{\"op\":\"set\",\"id\":");
            try std.json.Stringify.encodeJsonString(doc.text(s.id), .{}, w);
            try w.writeAll(",\"k\":\"");
            try w.writeAll(@tagName(s.k));
            try w.writeByte('"');
            if (s.v != .null) {
                try w.writeAll(",\"v\":");
                try std.json.Stringify.value(s.v, .{}, w);
            }
        },
    }
    try w.writeByte('}');
}

pub fn writeOps(doc: *const Doc, ops: []const Op, w: *Writer) Writer.Error!void {
    try w.writeByte('[');
    for (ops, 0..) |op, i| {
        if (i > 0) try w.writeByte(',');
        try writeOp(doc, op, w);
    }
    try w.writeByte(']');
}
