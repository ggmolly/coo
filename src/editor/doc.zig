//! the editor's document: a project of bpm points and lines of notes and events, lists kept sorted
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");

/// ticks per beat: 2^5 * 3^2 * 5 * 7, one official tick (1/32 beat) is 315
pub const TPB = 10080;

/// an interned string, Doc.ids gives its text
pub const Id = enum(u32) { meta, root, _ };
pub const Track = enum(u3) { x, y, rotate, alpha, speed };
pub const List = enum(u3) { bpm, lines, notes, x, y, rotate, alpha, speed };

pub const TRACKS = [_]Track{ .x, .y, .rotate, .alpha, .speed };
pub const CHILDREN = [_]List{ .notes, .x, .y, .rotate, .alpha, .speed };
/// a track's value when it has no event, by @intFromEnum(Track)
pub const BLANK = [5]f64{ 0.5, 0.5, 0, 1, 1 };
pub const LEVELS = [_][]const u8{ "EZ", "HD", "IN", "AT", "SP" };

/// type: 1 tap, 2 drag, 3 hold, 4 flick. x in line units, speed a multiplier
pub const Note = struct { id: Id, type: u8, beat: f64, hold: f64, x: f64, above: bool, speed: f64 };
/// ease is the RPE easing number
pub const Ev = struct { id: Id, start: f64, end: f64, from: f64, to: f64, ease: f64 };
pub const Bpm = struct { id: Id, beat: f64, bpm: f64 };
/// tracks by @intFromEnum(Track)
pub const Line = struct { id: Id, z: f64, notes: std.ArrayList(Note), tracks: [5]std.ArrayList(Ev) };
/// a line without its notes and events
pub const Head = struct { id: Id, z: f64 };

pub const Audio = struct { hash: []const u8, size: f64, type: []const u8 };

/// strings are owned by the document, but level: it is one of LEVELS itself. a null string is a key the project
/// lacks, as the old editors left it once set to nothing: it stays out of what is written
pub const Meta = struct {
    title: ?[]const u8 = "",
    composer: ?[]const u8 = "",
    charter: ?[]const u8 = "",
    illustrator: ?[]const u8 = "",
    level: []const u8 = "IN",
    difficulty: f64 = 0,
    bar: f64 = 4,
    audio: ?Audio = null,
    cover: ?[]const u8 = null,
};
pub const META: Meta = .{};

/// line is unused for bpm and lines
pub const Where = struct { line: u32, list: List, index: u32 };

/// the list a track's events are in
pub fn listOf(track: Track) List {
    return @fromBackingInt(@intCast(@as(u3, @backingInt(track)) + @backingInt(List.x)));
}

/// the track of an event list
pub fn trackOf(list: List) Track {
    return @fromBackingInt(@intCast(@backingInt(list) - @backingInt(List.x)));
}

// what an id names: its list, the line of a child (root for the others), and its index there
const Place = struct { list: List, in: Id, index: u32 };

fn rankOf(item: anytype) f64 {
    return switch (@TypeOf(item)) {
        Line => item.z,
        Bpm, Note => item.beat,
        Ev => item.start,
        else => @compileError("not an object of a list"),
    };
}

/// lists stay sorted by `before`: lines by z, bpm and notes by beat, events by start, then the id's text.
/// objects come and go through the add, remove, rerank and moveLine below only, which keep `where` right: a z, beat
/// or start is never changed in place
pub const Doc = struct {
    gpa: Allocator,
    /// the project's id, owned
    id: []const u8,
    meta: Meta = .{},
    offset: f64 = 0,
    bpm: std.ArrayList(Bpm) = .empty,
    lines: std.ArrayList(Line) = .empty,
    /// the block areas as json text, owned
    blocks: ?[]const u8 = null,
    /// the text of each Id by its number, "meta" and "root" first. an Id lives as long as the document
    ids: std.ArrayList([]const u8) = .empty,
    names: std.StringHashMapUnmanaged(Id) = .empty,
    /// by an Id's number: where the object of that id is, null when the document has none
    places: std.ArrayList(?Place) = .empty,
    texts: std.heap.ArenaAllocator,

    /// a project of nothing, as an id's first snapshot part starts from
    pub fn init(gpa: Allocator, id: []const u8) Allocator.Error!Doc {
        var self: Doc = .{ .gpa = gpa, .id = try gpa.dupe(u8, id), .texts = .init(gpa) };
        errdefer self.deinit();
        _ = try self.intern("meta");
        _ = try self.intern("root");
        return self;
    }

    pub fn deinit(self: *Doc) void {
        const gpa = self.gpa;
        for (self.lines.items) |*line| free(gpa, line);
        self.lines.deinit(gpa);
        self.bpm.deinit(gpa);
        self.places.deinit(gpa);
        self.names.deinit(gpa);
        self.ids.deinit(gpa);
        self.texts.deinit();
        for ([_]?[]const u8{ self.meta.title, self.meta.composer, self.meta.charter, self.meta.illustrator, self.meta.cover }) |owned| {
            if (owned) |held| gpa.free(held);
        }
        if (self.meta.audio) |audio| {
            gpa.free(audio.hash);
            gpa.free(audio.type);
        }
        if (self.blocks) |blocks| gpa.free(blocks);
        gpa.free(self.id);
        self.* = undefined;
    }

    fn free(gpa: Allocator, line: *Line) void {
        line.notes.deinit(gpa);
        for (&line.tracks) |*track| track.deinit(gpa);
    }

    /// puts a copy of `value` in an owned string of the document (its id, a meta string), freeing the one it held
    pub fn keep(self: *Doc, slot: *[]const u8, value: []const u8) Allocator.Error!void {
        const copy = try self.gpa.dupe(u8, value);
        self.gpa.free(slot.*);
        slot.* = copy;
    }

    /// the same for a meta string that may be absent
    pub fn hold(self: *Doc, slot: *?[]const u8, value: ?[]const u8) Allocator.Error!void {
        const copy = if (value) |v| try self.gpa.dupe(u8, v) else null;
        if (slot.*) |old| self.gpa.free(old);
        slot.* = copy;
    }

    pub fn intern(self: *Doc, name: []const u8) Allocator.Error!Id {
        if (self.names.get(name)) |id| return id;
        try self.ids.ensureUnusedCapacity(self.gpa, 1);
        try self.places.ensureUnusedCapacity(self.gpa, 1);
        try self.names.ensureUnusedCapacity(self.gpa, 1);
        const own = try self.texts.allocator().dupe(u8, name);
        const id: Id = @fromBackingInt(@intCast(self.ids.items.len));
        self.ids.appendAssumeCapacity(own);
        self.places.appendAssumeCapacity(null);
        self.names.putAssumeCapacityNoClobber(own, id);
        return id;
    }

    pub fn text(self: *const Doc, id: Id) []const u8 {
        return self.ids.items[@backingInt(id)];
    }

    /// which list and index holds that id
    pub fn where(self: *const Doc, id: Id) ?Where {
        const place = self.places.items[@backingInt(id)] orelse return null;
        const line = if (place.in == .root) 0 else self.places.items[@backingInt(place.in)].?.index;
        return .{ .line = line, .list = place.list, .index = place.index };
    }

    /// model.lua's order of two objects of a list: x and y are their z, beat or start
    pub fn before(self: *const Doc, x: f64, a: Id, y: f64, b: Id) bool {
        if (x != y) return x < y;
        return std.mem.lessThan(u8, self.text(a), self.text(b));
    }

    /// model.lua's find: the index in a sorted list where the object of that rank and id is, or would go
    pub fn find(self: *const Doc, comptime T: type, list: []const T, rank: f64, id: Id) u32 {
        return self.search(T, list, list.len, rank, id);
    }

    // find over the list without its object at `skip` (none past the end): the same probes a removal would see
    fn search(self: *const Doc, comptime T: type, list: []const T, skip: usize, rank: f64, id: Id) u32 {
        var lo: usize = 0;
        var hi = if (skip < list.len) list.len - 1 else list.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const item = list[if (mid < skip) mid else mid + 1];
            if (self.before(rankOf(item), item.id, rank, id)) lo = mid + 1 else hi = mid;
        }
        return @intCast(lo);
    }

    // tells the objects of list[lo..hi] their index
    fn number(self: *Doc, list: anytype, lo: usize, hi: usize) void {
        for (list[lo..hi], lo..) |item, i| self.places.items[@backingInt(item.id)].?.index = @intCast(i);
    }

    fn add(self: *Doc, comptime T: type, list: *std.ArrayList(T), kind: List, in: Id, item: T) Allocator.Error!u32 {
        const slot = &self.places.items[@backingInt(item.id)];
        std.debug.assert(slot.* == null and item.id != .meta and item.id != .root);
        const at = self.find(T, list.items, rankOf(item), item.id);
        try list.insert(self.gpa, at, item);
        slot.* = .{ .list = kind, .in = in, .index = at };
        self.number(list.items, at + 1, list.items.len);
        return at;
    }

    /// the four adds put an object whose id the document does not hold at its sorted place, and give its index
    pub fn addBpm(self: *Doc, v: Bpm) Allocator.Error!u32 {
        return self.add(Bpm, &self.bpm, .bpm, .root, v);
    }

    /// a line of no notes and no events
    pub fn addLine(self: *Doc, v: Head) Allocator.Error!u32 {
        const line: Line = .{ .id = v.id, .z = v.z, .notes = .empty, .tracks = @splat(.empty) };
        return self.add(Line, &self.lines, .lines, .root, line);
    }

    /// `line` is the line's index
    pub fn addNote(self: *Doc, line: u32, v: Note) Allocator.Error!u32 {
        const in = &self.lines.items[line];
        return self.add(Note, &in.notes, .notes, in.id, v);
    }

    pub fn addEv(self: *Doc, line: u32, track: Track, v: Ev) Allocator.Error!u32 {
        const in = &self.lines.items[line];
        return self.add(Ev, &in.tracks[@backingInt(track)], listOf(track), in.id, v);
    }

    // takes the object at `index` out of a list, giving its id
    fn cut(self: *Doc, comptime T: type, list: *std.ArrayList(T), index: u32) Id {
        const id = list.orderedRemove(index).id;
        self.number(list.items, index, list.items.len);
        return id;
    }

    /// takes out what `at` names. a line goes with its notes and events
    pub fn remove(self: *Doc, at: Where) void {
        const places = self.places.items;
        const id = switch (at.list) {
            .bpm => self.cut(Bpm, &self.bpm, at.index),
            .lines => id: {
                var line = self.lines.items[at.index];
                for (line.notes.items) |note| places[@backingInt(note.id)] = null;
                for (line.tracks) |track| for (track.items) |ev| {
                    places[@backingInt(ev.id)] = null;
                };
                free(self.gpa, &line);
                break :id self.cut(Line, &self.lines, at.index);
            },
            .notes => self.cut(Note, &self.lines.items[at.line].notes, at.index),
            .x, .y, .rotate, .alpha, .speed => |list| self.cut(Ev, &self.lines.items[at.line].tracks[@backingInt(trackOf(list))], at.index),
        };
        places[@backingInt(id)] = null;
    }

    /// gives the bpm point, note or event at `at` the values of v, of another beat or start maybe, as a remove then
    /// an add would. returns its new index
    pub fn rerank(self: *Doc, comptime T: type, at: Where, v: T) u32 {
        const list = switch (T) {
            Bpm => self.bpm.items,
            Line => self.lines.items,
            Note => self.lines.items[at.line].notes.items,
            Ev => self.lines.items[at.line].tracks[@backingInt(trackOf(at.list))].items,
            else => @compileError("not an object of a list"),
        };
        const from = at.index;
        const to = self.search(T, list, from, rankOf(v), v.id);
        if (to > from)
            std.mem.copyForwards(T, list[from..to], list[from + 1 .. to + 1])
        else
            std.mem.copyBackwards(T, list[to + 1 .. from + 1], list[to..from]);
        list[to] = v;
        self.number(list, @min(from, to), @max(from, to) + 1);
        return to;
    }

    /// gives the line at `index` another z, its notes and events staying in it. returns its new index
    pub fn moveLine(self: *Doc, index: u32, z: f64) u32 {
        var line = self.lines.items[index];
        line.z = z;
        return self.rerank(Line, .{ .line = 0, .list = .lines, .index = index }, line);
    }
};

pub fn head(line: *const Line) Head {
    return .{ .id = line.id, .z = line.z };
}

const DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz";

/// model.lua's newId: the prefix then the count in base 36, padded to 4 so ids sort as they were made
pub const Ids = struct {
    prefix: [4]u8,
    count: u32 = 0,

    pub fn next(self: *Ids, buf: *[16]u8) []const u8 {
        // a u32 is 7 digits at most
        var digits: [7]u8 = undefined;
        var from = digits.len;
        var n = self.count;
        self.count += 1;
        while (true) {
            from -= 1;
            digits[from] = DIGITS[n % 36];
            n /= 36;
            if (n == 0) break;
        }
        const text = digits[from..];
        const zeros = 4 -| text.len;
        buf[0..4].* = self.prefix;
        @memset(buf[4..][0..zeros], '0');
        @memcpy(buf[4 + zeros ..][0..text.len], text);
        return buf[0 .. 4 + zeros + text.len];
    }
};

// project.json read as std.json read it into structs: a value of the wrong type or a missing one is malformed, a
// number may be a string of one, what the old editors may leave out is optional
const Read = error{ Malformed, OutOfMemory };
const Value = base.Value;

fn need(v: Value, key: []const u8) error{Malformed}!Value {
    if (v != .object) return error.Malformed;
    return v.object.get(key) orelse error.Malformed;
}

// absent or null
fn maybe(v: Value, key: []const u8) ?Value {
    const got = v.object.get(key) orelse return null;
    return if (got == .null) null else got;
}

fn str(v: Value) error{Malformed}![]const u8 {
    return if (v == .string) v.string else error.Malformed;
}

fn num(v: Value) error{Malformed}!f64 {
    if (v == .string) return std.fmt.parseFloat(f64, v.string) catch error.Malformed;
    return base.number(v) orelse error.Malformed;
}

fn array(v: Value) error{Malformed}![]const Value {
    return if (v == .array) v.array.items else error.Malformed;
}

// the id of an object the document does not hold yet
fn fresh(doc: *Doc, v: Value) Read!Id {
    const id = try doc.intern(try str(try need(v, "id")));
    if (id == .meta or id == .root or doc.where(id) != null) return error.Malformed;
    return id;
}

fn read(gpa: Allocator, text: []const u8) Read!Doc {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const file = base.parse(arena.allocator(), text) catch |err| switch (err) {
        error.Json => return error.Malformed,
        error.OutOfMemory => return error.OutOfMemory,
    };
    var doc: Doc = try .init(gpa, try str(try need(file, "id")));
    errdefer doc.deinit();
    const meta = try need(file, "meta");
    if (meta != .object) return error.Malformed;
    inline for (.{ "title", "composer", "charter", "illustrator", "cover" }) |key| {
        try doc.hold(&@field(doc.meta, key), if (maybe(meta, key)) |v| try str(v) else null);
    }
    const level = try str(try need(meta, "level"));
    doc.meta.level = for (LEVELS) |known| {
        if (std.mem.eql(u8, known, level)) break known;
    } else return error.Malformed;
    doc.meta.difficulty = try num(try need(meta, "difficulty"));
    doc.meta.bar = try num(try need(meta, "bar"));
    if (maybe(meta, "audio")) |audio| {
        const size = try num(try need(audio, "size"));
        const kind = try str(try need(audio, "type"));
        const hash = try doc.gpa.dupe(u8, try str(try need(audio, "hash")));
        errdefer doc.gpa.free(hash);
        doc.meta.audio = .{ .hash = hash, .size = size, .type = try doc.gpa.dupe(u8, kind) };
    }
    doc.offset = try num(try need(file, "offset"));
    for (try array(try need(file, "bpm"))) |b| {
        _ = try doc.addBpm(.{ .id = try fresh(&doc, b), .beat = try num(try need(b, "beat")), .bpm = try num(try need(b, "bpm")) });
    }
    for (try array(try need(file, "lines"))) |l| {
        const line = try doc.addLine(.{ .id = try fresh(&doc, l), .z = try num(try need(l, "z")) });
        for (try array(try need(l, "notes"))) |n| {
            const t = try num(try need(n, "type"));
            if (!(t == 1 or t == 2 or t == 3 or t == 4)) return error.Malformed;
            const above = try need(n, "above");
            if (above != .bool) return error.Malformed;
            _ = try doc.addNote(line, .{
                .id = try fresh(&doc, n),
                .type = @intFromFloat(t),
                .beat = try num(try need(n, "beat")),
                .hold = try num(try need(n, "hold")),
                .x = try num(try need(n, "x")),
                .above = above.bool,
                .speed = try num(try need(n, "speed")),
            });
        }
        inline for (TRACKS) |track| for (try array(try need(l, @tagName(track)))) |e| {
            _ = try doc.addEv(line, track, .{
                .id = try fresh(&doc, e),
                .start = try num(try need(e, "start")),
                .end = try num(try need(e, "end")),
                .from = try num(try need(e, "from")),
                .to = try num(try need(e, "to")),
                .ease = try num(try need(e, "ease")),
            });
        };
    }
    if (maybe(file, "blocks")) |blocks| {
        _ = try array(blocks);
        doc.blocks = try std.json.Stringify.valueAlloc(doc.gpa, blocks, .{});
    }
    return doc;
}

/// project.json, refusing a value of the wrong type, a missing one and an id held twice. a list out of order is
/// sorted
pub fn parse(gpa: Allocator, text: []const u8, diag: *base.Diagnostic) base.Error!Doc {
    return read(gpa, text) catch |err| switch (err) {
        error.Malformed => diag.refuse("malformed"),
        error.OutOfMemory => error.OutOfMemory,
    };
}

// -0 as 0, as JSON.stringify writes it
fn plain(x: f64) f64 {
    return x + 0;
}

/// project.json, its keys in project.ts's declaration order
pub fn write(doc: *const Doc, w: *Writer) Writer.Error!void {
    var s: std.json.Stringify = .{ .writer = w, .options = .{ .emit_null_optional_fields = false } };
    const meta = &doc.meta;
    try s.beginObject();
    try s.objectField("v");
    try s.write(1);
    try s.objectField("id");
    try s.write(doc.id);
    try s.objectField("meta");
    try s.write(.{
        .title = meta.title,
        .composer = meta.composer,
        .charter = meta.charter,
        .illustrator = meta.illustrator,
        .level = meta.level,
        .difficulty = plain(meta.difficulty),
        .bar = plain(meta.bar),
        .audio = meta.audio,
        .cover = meta.cover,
    });
    try s.objectField("offset");
    try s.write(plain(doc.offset));
    try s.objectField("bpm");
    try s.beginArray();
    for (doc.bpm.items) |b| try s.write(.{ .id = doc.text(b.id), .beat = plain(b.beat), .bpm = plain(b.bpm) });
    try s.endArray();
    try s.objectField("lines");
    try s.beginArray();
    for (doc.lines.items) |*line| {
        try s.beginObject();
        try s.objectField("id");
        try s.write(doc.text(line.id));
        try s.objectField("z");
        try s.write(plain(line.z));
        try s.objectField("notes");
        try s.beginArray();
        for (line.notes.items) |n| try s.write(.{ .id = doc.text(n.id), .type = n.type, .beat = plain(n.beat), .hold = plain(n.hold), .x = plain(n.x), .above = n.above, .speed = plain(n.speed) });
        try s.endArray();
        inline for (TRACKS) |track| {
            try s.objectField(@tagName(track));
            try s.beginArray();
            for (line.tracks[@backingInt(track)].items) |e| try s.write(.{ .id = doc.text(e.id), .start = plain(e.start), .end = plain(e.end), .from = plain(e.from), .to = plain(e.to), .ease = plain(e.ease) });
            try s.endArray();
        }
        try s.endObject();
    }
    try s.endArray();
    if (doc.blocks) |blocks| {
        try s.objectField("blocks");
        try s.print("{s}", .{blocks});
    }
    try s.endObject();
}

fn same(a: *const Doc, b: *const Doc) !void {
    const t = std.testing;
    try t.expectEqualStrings(a.id, b.id);
    try t.expectEqualDeep(a.meta, b.meta);
    try t.expectEqual(a.offset, b.offset);
    try t.expectEqual(a.blocks == null, b.blocks == null);
    if (a.blocks) |blocks| try t.expectEqualStrings(blocks, b.blocks.?);
    try t.expectEqual(a.bpm.items.len, b.bpm.items.len);
    for (a.bpm.items, b.bpm.items) |x, y| {
        try t.expectEqualStrings(a.text(x.id), b.text(y.id));
        try t.expectEqual(x.beat, y.beat);
        try t.expectEqual(x.bpm, y.bpm);
    }
    try t.expectEqual(a.lines.items.len, b.lines.items.len);
    for (a.lines.items, b.lines.items) |*x, *y| {
        try t.expectEqualStrings(a.text(x.id), b.text(y.id));
        try t.expectEqual(x.z, y.z);
        try t.expectEqual(x.notes.items.len, y.notes.items.len);
        for (x.notes.items, y.notes.items) |n, m| {
            try t.expectEqualStrings(a.text(n.id), b.text(m.id));
            var other = m;
            other.id = n.id;
            try t.expectEqual(n, other);
        }
        for (x.tracks, y.tracks) |ta, tb| {
            try t.expectEqual(ta.items.len, tb.items.len);
            for (ta.items, tb.items) |e, f| {
                try t.expectEqualStrings(a.text(e.id), b.text(f.id));
                var other = f;
                other.id = e.id;
                try t.expectEqual(e, other);
            }
        }
    }
}

// every id is found where it is
fn placed(doc: *const Doc) !void {
    for (doc.bpm.items, 0..) |b, i| try std.testing.expectEqual(Where{ .line = 0, .list = .bpm, .index = @intCast(i) }, doc.where(b.id).?);
    for (doc.lines.items, 0..) |*line, l| {
        try std.testing.expectEqual(Where{ .line = 0, .list = .lines, .index = @intCast(l) }, doc.where(line.id).?);
        for (line.notes.items, 0..) |n, i| try std.testing.expectEqual(Where{ .line = @intCast(l), .list = .notes, .index = @intCast(i) }, doc.where(n.id).?);
        for (line.tracks, TRACKS) |track, name| for (track.items, 0..) |e, i| {
            try std.testing.expectEqual(Where{ .line = @intCast(l), .list = listOf(name), .index = @intCast(i) }, doc.where(e.id).?);
        };
    }
}

// tick, secOf(tick), tickOf of that: model.lua's over altale's bpm
const TIMES = [20][3]u64{
    .{ 0x413b57c200000000, 0x404da0ec396e418f, 0x413b57c200000000 },
    .{ 0x413a07b700000000, 0x404c34c98c98c98d, 0x413a07b700000000 },
    .{ 0x4148e3e58de604d4, 0x405af892e2e75e5c, 0x4148e3e580000000 },
    .{ 0x4130217325d59476, 0x40417aa9be434509, 0x4130217300000000 },
    .{ 0x414164cbcba392e6, 0x4052d90a57ec088f, 0x414164cc00000000 },
    .{ 0x413f419200000000, 0x4050ef3e0935e8b4, 0x413f419200000000 },
    .{ 0x412f8334fb53615d, 0x404112cddfab24c5, 0x412f833400000000 },
    .{ 0xc0dbc64b6ae4cd7a, 0xbfee18b33f012401, 0xc0dbc64000000000 },
    .{ 0x4148575500000000, 0x405a60421976ecc4, 0x4148575500000000 },
    .{ 0x4139b78027ec8e1f, 0x404bddde0920d6af, 0x4139b78000000000 },
    .{ 0x414dbe3d427eeae2, 0x40602b6428d5eac2, 0x414dbe3d80000000 },
    .{ 0x414a906d82c563c3, 0x405cc8eddc88f4a3, 0x414a906d80000000 },
    .{ 0x4141996080000000, 0x40531204559aaf00, 0x4141996080000000 },
    .{ 0x4143b89780000000, 0x40555ea4b4f5fa0a, 0x4143b89780000000 },
    .{ 0x414cd32219185931, 0x405f42cabf74fc6f, 0x414cd32200000000 },
    .{ 0x412f83f95fbe5c7e, 0x404113384760e828, 0x412f83fa00000000 },
    .{ 0x412313ad7dd5e8ae, 0x4034abf15cbd87ea, 0x412313ae00000000 },
    .{ 0x4143738957f10221, 0x405513d0b1a58752, 0x4143738980000000 },
    .{ 0x41273600936dcec6, 0x403926bdb63d03d2, 0x4127360000000000 },
    .{ 0x414393c22ca4d876, 0x405536bb1c0f00c6, 0x414393c200000000 },
};

test "a written project reads back the same, its lists follow what comes and goes, time is model.lua's" {
    const gpa = std.testing.allocator;
    var diag: base.Diagnostic = .{};
    var first = try parse(gpa, @import("fixtures").altale, &diag);
    defer first.deinit();
    try std.testing.expect(first.lines.items.len > 1 and first.lines.items[0].notes.items.len > 1);
    try placed(&first);

    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    try write(&first, &out.writer);
    var second = try parse(gpa, out.written(), &diag);
    defer second.deinit();
    try same(&first, &second);

    const time = @import("time.zig");
    const marks = try time.tempo(gpa, first.bpm.items);
    defer gpa.free(marks);
    for (TIMES) |bits| {
        const sec = time.secOf(marks, @bitCast(bits[0]));
        try std.testing.expectEqual(bits[1], @as(u64, @bitCast(sec)));
        try std.testing.expectEqual(bits[2], @as(u64, @bitCast(time.tickOf(marks, sec))));
    }

    // the first line goes last with what it holds, a note moves to the end, a bpm point and a line go
    const lines: u32 = @intCast(second.lines.items.len);
    try std.testing.expectEqual(lines - 1, second.moveLine(0, 1e9));
    var note = second.lines.items[lines - 1].notes.items[0];
    const notes: u32 = @intCast(second.lines.items[lines - 1].notes.items.len);
    second.remove(second.where(note.id).?);
    try std.testing.expectEqual(null, second.where(note.id));
    note.beat = 1e9;
    try std.testing.expectEqual(notes - 1, try second.addNote(lines - 1, note));
    second.remove(second.where(second.bpm.items[0].id).?);
    const gone = second.lines.items[0].notes.items[0].id;
    second.remove(.{ .line = 0, .list = .lines, .index = 0 });
    try std.testing.expectEqual(null, second.where(gone));
    try std.testing.expectEqual(lines - 1, second.lines.items.len);
    try placed(&second);
}
