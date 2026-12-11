//! the ops that change a document, applied in place with their inverse and a log a mirror replays
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");
const json = base.json;
const fmt = base.fmt;
const doc_zig = @import("doc.zig");
const project = @import("json.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;
const List = doc_zig.List;
const Where = doc_zig.Where;
const Note = doc_zig.Note;
const Ev = doc_zig.Ev;
const Bpm = doc_zig.Bpm;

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

/// a line put carries only its own fields. a set of id .meta or .root names the document's own.
/// the strings, lists and maps of a set's value are only read while the op is applied
pub const Op = union(enum) {
    put: struct { list: List, in: ?Id, v: Item },
    del: Id,
    set: struct { id: Id, k: Key, v: json.Value },
};

/// an object of a list and where it is (or was) at that moment
pub const Placed = struct { at: Where, id: Id };

/// a move (a put over a held object, a set that changes its index) is a remove then an insert of the same id,
/// next to each other. a deleted line has its notes and events removed first, last first
pub const Change = union(enum) { insert: Placed, remove: Placed, set: struct { at: Where, id: Id, k: Key }, meta: Key, root: Key, reset };

/// the ids of the lines whose content changed, in the order model.apply first touches them
pub const Dirty = std.AutoArrayHashMapUnmanaged(Id, void);

const META_KEYS = [_]Key{ .title, .composer, .charter, .illustrator, .level, .difficulty, .bar, .audio, .cover };

fn between(k: Key, first: Key, last: Key) bool {
    return @backingInt(k) >= @backingInt(first) and @backingInt(k) <= @backingInt(last);
}

// whether objects of that list have the key
fn owns(list: List, k: Key) bool {
    return switch (list) {
        .bpm => k == .beat or k == .bpm,
        .lines => k == .z,
        .notes => between(k, .type, .speed),
        .x, .y, .rotate, .alpha, .speed => between(k, .start, .ease),
    };
}

// no else prong: llvm's bitmap over a u3 loses value 7 when an else holds 3 or more results
fn rankKey(list: List) Key {
    return switch (list) {
        .bpm, .notes => .beat,
        .lines => .z,
        .x, .y, .rotate, .alpha, .speed => .start,
    };
}

fn level(text: []const u8) ?[]const u8 {
    for (doc_zig.LEVELS) |known| if (std.mem.eql(u8, known, text)) return known;
    return null;
}

fn noteType(v: f64) bool {
    return v == 1 or v == 2 or v == 3 or v == 4;
}

// whether v is a value of the key
fn fits(k: Key, v: json.Value) bool {
    return switch (k) {
        .type => if (json.number(v)) |n| noteType(n) else false,
        .above => v == .bool,
        .title, .composer, .charter, .illustrator, .cover => v == .nil or v == .string,
        .level => v == .string and level(v.string) != null,
        .audio => v == .nil or (v == .map and v.map.get("hash") == .string and
            json.number(v.map.get("size")) != null and v.map.get("type") == .string),
        .blocks => v == .nil or v == .list,
        .meta => v == .map and for (META_KEYS) |key| {
            if (!fits(key, v.map.get(@tagName(key)))) break false;
        } else true,
        else => json.number(v) != null,
    };
}

// what apply refuses whatever the document holds
fn shape(op: Op) bool {
    return switch (op) {
        .del => true,
        .put => |p| idOf(p.v) != .meta and idOf(p.v) != .root and switch (p.list) {
            .bpm => p.in == null and p.v == .bpm,
            .lines => p.in == null and p.v == .line,
            .notes => p.in != null and p.v == .note and noteType(@floatFromInt(p.v.note.type)),
            .x, .y, .rotate, .alpha, .speed => p.in != null and p.v == .ev,
        },
        .set => |s| fits(s.k, s.v) and switch (s.id) {
            .meta => between(s.k, .title, .cover),
            .root => between(s.k, .meta, .blocks),
            else => between(s.k, .type, .z),
        },
    };
}

fn idOf(v: Item) Id {
    return switch (v) {
        inline else => |item| item.id,
    };
}

// the value of an object's key as an op carries it. the object has the key
fn read(item: Item, k: Key) json.Value {
    return switch (item) {
        inline else => |o| switch (k) {
            inline else => |key| if (!@hasField(@TypeOf(o), @tagName(key))) unreachable else {
                const x = @field(o, @tagName(key));
                return switch (@TypeOf(x)) {
                    bool => .{ .bool = x },
                    u8 => .{ .float = @floatFromInt(x) },
                    else => .{ .float = x },
                };
            },
        },
    };
}

// v fits the key, which the object has
fn write(item: *Item, k: Key, v: json.Value) void {
    switch (item.*) {
        inline else => |*o| switch (k) {
            inline else => |key| if (!@hasField(@TypeOf(o.*), @tagName(key))) unreachable else {
                const slot = &@field(o.*, @tagName(key));
                slot.* = switch (@TypeOf(slot.*)) {
                    bool => v.bool,
                    u8 => @trunc(json.number(v).?),
                    else => json.number(v).?,
                };
            },
        },
    }
}

// model.lua's same: every field equal, so a NaN never is
fn same(a: anytype, b: @TypeOf(a)) bool {
    inline for (@typeInfo(@TypeOf(a)).@"struct".field_names) |name| {
        if (!(@field(a, name) == @field(b, name))) return false;
    }
    return true;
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

    // the line a child at w is in
    fn lineOf(self: *Run, w: Where) Id {
        return self.doc.lines.items[w.line].id;
    }

    fn itemAt(self: *Run, w: Where) Item {
        const doc = self.doc;
        return switch (w.list) {
            .bpm => .{ .bpm = doc.bpm.items[w.index] },
            .lines => .{ .line = doc_zig.head(&doc.lines.items[w.index]) },
            .notes => .{ .note = doc.lines.items[w.line].notes.items[w.index] },
            .x, .y, .rotate, .alpha, .speed => |list| .{ .ev = doc.lines.items[w.line].tracks[@backingInt(doc_zig.trackOf(list))].items[w.index] },
        };
    }

    fn add(self: *Run, list: List, line: u32, v: Item) Allocator.Error!Where {
        const doc = self.doc;
        return switch (list) {
            .bpm => .{ .line = 0, .list = list, .index = try doc.addBpm(v.bpm) },
            .lines => .{ .line = 0, .list = list, .index = try doc.addLine(v.line) },
            .notes => .{ .line = line, .list = list, .index = try doc.addNote(line, v.note) },
            .x, .y, .rotate, .alpha, .speed => .{ .line = line, .list = list, .index = try doc.addEv(line, doc_zig.trackOf(list), v.ev) },
        };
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
        if (in) |id| {
            const w = doc.where(id) orelse return;
            if (w.list != .lines) return;
            line = w.index;
        }
        const id = idOf(v);
        const old = doc.where(id);
        if (old) |w| if ((w.list == .lines) != (list == .lines)) return error.Refused;
        if (list == .lines) {
            const z = v.line.z;
            if (old) |w| {
                const was = doc.lines.items[w.index].z;
                try self.give(.{ .put = .{ .list = .lines, .in = null, .v = .{ .line = .{ .id = id, .z = was } } } });
                try self.note(.{ .remove = .{ .at = w, .id = id } });
                const at = doc.moveLine(w.index, z);
                try self.note(.{ .insert = .{ .at = .{ .line = 0, .list = .lines, .index = at }, .id = id } });
                if (!(was == z)) try self.touch(id);
            } else {
                try self.give(.{ .del = id });
                const at = try self.add(.lines, 0, v);
                try self.note(.{ .insert = .{ .at = at, .id = id } });
                try self.touch(id);
            }
            return;
        }
        var changed = true;
        if (old) |w| {
            const was = self.itemAt(w);
            const from = if (w.list == .bpm) null else self.lineOf(w);
            changed = !(w.list == list and from == in and switch (was) {
                .line => unreachable,
                inline else => |item, tag| v == tag and same(item, @field(v, @tagName(tag))),
            });
            try self.give(.{ .put = .{ .list = w.list, .in = from, .v = was } });
            try self.note(.{ .remove = .{ .at = w, .id = id } });
            doc.remove(w);
            if (changed) if (from) |l| try self.touch(l);
        } else try self.give(.{ .del = id });
        const at = try self.add(list, line, v);
        try self.note(.{ .insert = .{ .at = at, .id = id } });
        if (changed) if (in) |l| try self.touch(l);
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
                    const child = self.itemAt(at);
                    try self.give(.{ .put = .{ .list = list, .in = id, .v = child } });
                    try self.note(.{ .remove = .{ .at = at, .id = idOf(child) } });
                }
            }
            try self.give(.{ .put = .{ .list = .lines, .in = null, .v = .{ .line = doc_zig.head(line) } } });
            try self.note(.{ .remove = .{ .at = w, .id = id } });
            doc.remove(w);
            try self.touch(id);
            return;
        }
        const from = if (w.list == .bpm) null else self.lineOf(w);
        try self.give(.{ .put = .{ .list = w.list, .in = from, .v = self.itemAt(w) } });
        try self.note(.{ .remove = .{ .at = w, .id = id } });
        doc.remove(w);
        if (from) |l| try self.touch(l);
    }

    fn set(self: *Run, id: Id, k: Key, v: json.Value) base.Error!void {
        const doc = self.doc;
        const w = doc.where(id) orelse return;
        if (!owns(w.list, k)) return error.Refused;
        var item = self.itemAt(w);
        const old = read(item, k);
        try self.give(.{ .set = .{ .id = id, .k = k, .v = old } });
        if (if (old == .bool) old.bool == v.bool else old.float == json.number(v).?) return;
        const line = if (w.list == .lines) id else if (w.list == .bpm) null else self.lineOf(w);
        write(&item, k, v);
        // its place in the list may depend on the key
        if (k == rankKey(w.list)) {
            const at: Where = .{ .line = w.line, .list = w.list, .index = switch (item) {
                .line => |o| doc.moveLine(w.index, o.z),
                inline else => |o| doc.rerank(@TypeOf(o), w, o),
            } };
            if (at.index == w.index) {
                try self.note(.{ .set = .{ .at = at, .id = id, .k = k } });
            } else {
                try self.note(.{ .remove = .{ .at = w, .id = id } });
                try self.note(.{ .insert = .{ .at = at, .id = id } });
            }
        } else {
            switch (item) {
                .line => unreachable,
                .bpm => |o| doc.bpm.items[w.index] = o,
                .note => |o| doc.lines.items[w.line].notes.items[w.index] = o,
                .ev => |o| doc.lines.items[w.line].tracks[@backingInt(doc_zig.trackOf(w.list))].items[w.index] = o,
            }
            try self.note(.{ .set = .{ .at = w, .id = id, .k = k } });
        }
        if (line) |l| try self.touch(l);
    }

    fn keep(self: *Run, text: []const u8) Allocator.Error![]const u8 {
        return self.values.dupe(u8, text);
    }

    // a meta key's value as an op carries it, its strings copied
    fn metaValue(self: *Run, k: Key) Allocator.Error!json.Value {
        const meta = &self.doc.meta;
        return switch (k) {
            .level => .{ .string = meta.level },
            .difficulty => .{ .float = meta.difficulty },
            .bar => .{ .float = meta.bar },
            .audio => if (meta.audio) |audio| map: {
                const keys = try self.values.dupe([]const u8, &.{ "hash", "size", "type" });
                const values = try self.values.dupe(json.Value, &.{ .{ .string = try self.keep(audio.hash) }, .{ .float = audio.size }, .{ .string = try self.keep(audio.type) } });
                break :map .{ .map = .{ .keys = keys, .values = values } };
            } else .nil,
            inline .title, .composer, .charter, .illustrator, .cover => |key| if (@field(meta, @tagName(key))) |held| .{ .string = try self.keep(held) } else .nil,
            else => unreachable,
        };
    }

    // v fits k
    fn writeMeta(self: *Run, k: Key, v: json.Value) Allocator.Error!void {
        const doc = self.doc;
        const gpa = doc.gpa;
        const meta = &doc.meta;
        switch (k) {
            .level => meta.level = level(v.string).?,
            .difficulty => meta.difficulty = json.number(v).?,
            .bar => meta.bar = json.number(v).?,
            .audio => {
                var audio: ?doc_zig.Audio = null;
                if (v == .map) {
                    const hash = try gpa.dupe(u8, v.map.get("hash").string);
                    errdefer gpa.free(hash);
                    audio = .{ .hash = hash, .size = json.number(v.map.get("size")).?, .type = try gpa.dupe(u8, v.map.get("type").string) };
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

    fn setMeta(self: *Run, k: Key, v: json.Value) Allocator.Error!void {
        try self.give(.{ .set = .{ .id = .meta, .k = k, .v = try self.metaValue(k) } });
        try self.writeMeta(k, v);
        try self.note(.{ .meta = k });
    }

    fn setRoot(self: *Run, k: Key, v: json.Value) Allocator.Error!void {
        const doc = self.doc;
        const arena = self.values;
        switch (k) {
            .offset => {
                try self.give(.{ .set = .{ .id = .root, .k = k, .v = .{ .float = doc.offset } } });
                doc.offset = json.number(v).?;
            },
            .blocks => {
                // the parsed value points into the text it reads
                const old: json.Value = if (doc.blocks) |text| json.parse(arena, try self.keep(text)) catch |err| switch (err) {
                    error.Json => unreachable,
                    error.OutOfMemory => return error.OutOfMemory,
                } else .nil;
                try self.give(.{ .set = .{ .id = .root, .k = k, .v = old } });
                var blocks: ?[]const u8 = null;
                if (v == .list) {
                    var out: Writer.Allocating = .init(doc.gpa);
                    errdefer out.deinit();
                    project.value(&out.writer, v) catch return error.OutOfMemory;
                    blocks = try out.toOwnedSlice();
                }
                if (doc.blocks) |text| doc.gpa.free(text);
                doc.blocks = blocks;
            },
            .meta => {
                var keys: std.ArrayList([]const u8) = try .initCapacity(arena, META_KEYS.len);
                var values: std.ArrayList(json.Value) = try .initCapacity(arena, META_KEYS.len);
                inline for (META_KEYS) |key| {
                    const was = try self.metaValue(key);
                    if (was != .nil) {
                        keys.appendAssumeCapacity(@tagName(key));
                        values.appendAssumeCapacity(was);
                    }
                }
                try self.give(.{ .set = .{ .id = .root, .k = k, .v = .{ .map = .{ .keys = keys.items, .values = values.items } } } });
                inline for (META_KEYS) |key| try self.writeMeta(key, v.map.get(@tagName(key)));
            },
            else => unreachable,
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
fn own(arena: Allocator, v: json.Value) Allocator.Error!json.Value {
    return switch (v) {
        .nil, .bool, .int, .float => v,
        .string => |text| .{ .string = try arena.dupe(u8, text) },
        .list => |items| list: {
            const out = try arena.alloc(json.Value, items.len);
            for (items, out) |item, *slot| slot.* = try own(arena, item);
            break :list .{ .list = out };
        },
        .map => |m| map: {
            const keys = try arena.alloc([]const u8, m.keys.len);
            const out = try arena.alloc(json.Value, m.values.len);
            for (m.keys, keys) |key, *slot| slot.* = try arena.dupe(u8, key);
            for (m.values, out) |item, *slot| slot.* = try own(arena, item);
            break :map .{ .map = .{ .keys = keys, .values = out } };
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

fn number(v: json.Value) Malformed!f64 {
    return json.number(v) orelse error.Malformed;
}

fn string(v: json.Value) Malformed![]const u8 {
    return if (v == .string) v.string else error.Malformed;
}

fn readItem(doc: *Doc, list: List, v: json.Value) (Malformed || Allocator.Error)!Item {
    if (v != .map) return error.Malformed;
    const m = v.map;
    const id = try doc.intern(try string(m.get("id")));
    return switch (list) {
        .lines => .{ .line = .{ .id = id, .z = try number(m.get("z")) } },
        .bpm => .{ .bpm = .{ .id = id, .beat = try number(m.get("beat")), .bpm = try number(m.get("bpm")) } },
        .notes => note: {
            const kind = try number(m.get("type"));
            const above = m.get("above");
            if (!noteType(kind) or above != .bool) return error.Malformed;
            break :note .{ .note = .{
                .id = id,
                .type = @trunc(kind),
                .beat = try number(m.get("beat")),
                .hold = try number(m.get("hold")),
                .x = try number(m.get("x")),
                .above = above.bool,
                .speed = try number(m.get("speed")),
            } };
        },
        .x, .y, .rotate, .alpha, .speed => .{ .ev = .{
            .id = id,
            .start = try number(m.get("start")),
            .end = try number(m.get("end")),
            .from = try number(m.get("from")),
            .to = try number(m.get("to")),
            .ease = try number(m.get("ease")),
        } },
    };
}

fn readOp(doc: *Doc, v: json.Value) (Malformed || Allocator.Error)!Op {
    if (v != .map) return error.Malformed;
    const m = v.map;
    const kind = try string(m.get("op"));
    const op: Op = if (std.mem.eql(u8, kind, "put")) put: {
        const list = std.meta.stringToEnum(List, try string(m.get("list"))) orelse return error.Malformed;
        const in: ?Id = switch (m.get("in")) {
            .nil => null,
            .string => |text| try doc.intern(text),
            .bool, .int, .float, .list, .map => return error.Malformed,
        };
        break :put .{ .put = .{ .list = list, .in = in, .v = try readItem(doc, list, m.get("v")) } };
    } else if (std.mem.eql(u8, kind, "del"))
        .{ .del = try doc.intern(try string(m.get("id"))) }
    else if (std.mem.eql(u8, kind, "set")) .{ .set = .{
        .id = try doc.intern(try string(m.get("id"))),
        .k = std.meta.stringToEnum(Key, try string(m.get("k"))) orelse return error.Malformed,
        .v = m.get("v"),
    } } else return error.Malformed;
    return if (shape(op)) op else error.Malformed;
}

/// ops as the json the two hosts and the link exchange: a list of `{ op, list, in, id, k, v }`. ids are interned
/// in the document, a malformed op refuses the whole text. values live in the arena and the text
pub fn readOps(arena: std.mem.Allocator, doc: *Doc, text: []const u8, diag: *base.Diagnostic) base.Error![]Op {
    const root = json.parse(arena, text) catch |err| switch (err) {
        error.Json => return diag.refuse("malformed"),
        error.OutOfMemory => return error.OutOfMemory,
    };
    if (root != .list) return diag.refuse("malformed");
    const ops = try arena.alloc(Op, root.list.len);
    for (root.list, ops) |item, *op| op.* = readOp(doc, item) catch |err| switch (err) {
        error.Malformed => return diag.refuse("malformed"),
        error.OutOfMemory => return error.OutOfMemory,
    };
    return ops;
}

fn field(w: *Writer, comptime key: []const u8, x: f64) Writer.Error!void {
    try w.writeAll("," ++ key ++ ":");
    try fmt.shortest(w, x);
}

fn writeItem(doc: *const Doc, v: Item, w: *Writer) Writer.Error!void {
    try w.writeAll("{\"id\":");
    try json.string(w, doc.text(idOf(v)));
    switch (v) {
        .line => |o| try field(w, "\"z\"", o.z),
        .bpm => |o| {
            try field(w, "\"beat\"", o.beat);
            try field(w, "\"bpm\"", o.bpm);
        },
        .note => |o| {
            try field(w, "\"type\"", @floatFromInt(o.type));
            try field(w, "\"beat\"", o.beat);
            try field(w, "\"hold\"", o.hold);
            try field(w, "\"x\"", o.x);
            try w.writeAll(if (o.above) ",\"above\":true" else ",\"above\":false");
            try field(w, "\"speed\"", o.speed);
        },
        .ev => |o| {
            try field(w, "\"start\"", o.start);
            try field(w, "\"end\"", o.end);
            try field(w, "\"from\"", o.from);
            try field(w, "\"to\"", o.to);
            try field(w, "\"ease\"", o.ease);
        },
    }
    try w.writeByte('}');
}

/// an op's json, its keys in project.ts's order. a set to nothing has no v
pub fn writeOp(doc: *const Doc, op: Op, w: *Writer) Writer.Error!void {
    switch (op) {
        .put => |p| {
            try w.writeAll("{\"op\":\"put\",\"list\":\"");
            try w.writeAll(@tagName(p.list));
            if (p.in) |in| {
                try w.writeAll("\",\"in\":");
                try json.string(w, doc.text(in));
                try w.writeAll(",\"v\":");
            } else try w.writeAll("\",\"v\":");
            try writeItem(doc, p.v, w);
        },
        .del => |id| {
            try w.writeAll("{\"op\":\"del\",\"id\":");
            try json.string(w, doc.text(id));
        },
        .set => |s| {
            try w.writeAll("{\"op\":\"set\",\"id\":");
            try json.string(w, doc.text(s.id));
            try w.writeAll(",\"k\":\"");
            try w.writeAll(@tagName(s.k));
            try w.writeByte('"');
            if (s.v != .nil) {
                try w.writeAll(",\"v\":");
                try project.value(w, s.v);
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
