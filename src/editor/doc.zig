//! the editor's document: a project of bpm points, lines of notes and events, and the chart's effects, videos and
//! files, lists kept sorted. it holds what Re:PhiEdit and Phira charts say, each object in its own units
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");
const Value = base.Value;

/// ticks per beat: 2^5 * 3^2 * 5 * 7, one official tick (1/32 beat) is 315
pub const TPB = 10080;

/// an interned string, Doc.ids gives its text. none is "", what a reference holds when it names nothing
pub const Id = enum(u32) { meta, root, none, _ };
pub const Track = enum(u4) { x, y, rotate, alpha, speed, scaleX, scaleY, color, text, incline, paint, gif };
pub const List = enum(u5) { bpm, lines, notes, x, y, rotate, alpha, speed, scaleX, scaleY, color, text, incline, paint, gif, effects, videos, vars, files };

pub const TRACKS = [_]Track{ .x, .y, .rotate, .alpha, .speed, .scaleX, .scaleY, .color, .text, .incline, .paint, .gif };
pub const CHILDREN = [_]List{ .notes, .x, .y, .rotate, .alpha, .speed, .scaleX, .scaleY, .color, .text, .incline, .paint, .gif };
/// the lists of the document itself, in the order a snapshot puts them
pub const ROOTS = [_]List{ .bpm, .lines, .effects, .videos, .vars, .files };
/// the tracks before this one take events on LAYERS layers, which add up: layer 0 starts from BLANK, the others from 0
pub const LAYERED = 5;
pub const LAYERS = 5;
/// a track's value when it has no event, by @intFromEnum(Track). colours are 0xRRGGBB, a text an Id's number
pub const BLANK = [TRACKS.len]f64{ 0.5, 0.5, 0, 1, 1, 1, 1, 0xFFFFFF, @backingInt(Id.none), 0, 0, 0 };
pub const LEVELS = [_][]const u8{ "EZ", "HD", "IN", "AT", "SP" };

/// type: 1 tap, 2 drag, 3 hold, 4 flick. x in line units, speed a multiplier. the rest is Phira's: a fake note is
/// never judged, visible is how many seconds before its time it shows, yOffset in RPE pixels, tint and hitTint
/// 0xRRGGBB (hitTint -1 for none), reach scales the width it is judged over, sound a file
pub const Note = struct {
    id: Id,
    type: u8,
    beat: f64,
    hold: f64,
    x: f64,
    above: bool,
    speed: f64,
    fake: bool = false,
    alpha: f64 = 1,
    size: f64 = 1,
    visible: f64 = 999999,
    yOffset: f64 = 0,
    tint: f64 = 0xFFFFFF,
    hitTint: f64 = -1,
    reach: f64 = 1,
    sound: Id = .none,
};
/// ease is the RPE easing number, 0 for the bezier of x1 y1 x2 y2. left and right crop the easing's curve
pub const Ev = struct {
    id: Id,
    start: f64,
    end: f64,
    from: f64,
    to: f64,
    ease: f64,
    layer: u8 = 0,
    left: f64 = 0,
    right: f64 = 1,
    x1: f64 = 0,
    y1: f64 = 0,
    x2: f64 = 1,
    y2: f64 = 1,
};
pub const Bpm = struct { id: Id, beat: f64, bpm: f64 };
/// a line without its notes and events. parent is the line it moves with (turning with it when `turns`), texture a
/// file drawn instead of the line, ui the part of the screen it carries, covers hides the notes under it, controls
/// Phira's control lists as json text
pub const Head = struct {
    id: Id,
    z: f64,
    parent: Id = .none,
    turns: bool = false,
    texture: Id = .none,
    ui: Id = .none,
    covers: bool = true,
    name: Id = .none,
    controls: Id = .none,
};
/// Head's fields then its notes and events, tracks by @intFromEnum(Track)
pub const Line = struct {
    id: Id,
    z: f64,
    parent: Id = .none,
    turns: bool = false,
    texture: Id = .none,
    ui: Id = .none,
    covers: bool = true,
    name: Id = .none,
    controls: Id = .none,
    notes: std.ArrayList(Note),
    tracks: [TRACKS.len]std.ArrayList(Ev),
};
/// a shader over the chart (or under the ui when not global) from start to end: a preset's name or a file
pub const Effect = struct { id: Id, start: f64, end: f64, shader: Id, global: bool = false };
/// scale: 0 crops to the screen, 1 fits inside it, 2 stretches
pub const Video = struct { id: Id, beat: f64, file: Id, scale: f64 = 0 };
/// a number, a vec2 or a vec4 (a colour)
pub const Vec = struct { n: u8 = 1, v: [4]f64 = @splat(0) };
/// a value of an effect's uniform or of a video (alpha, dim) going from `from` to `to` over its time, held around it
pub const Var = struct { id: Id, of: Id, name: Id, start: f64, end: f64, from: Vec, to: Vec, ease: f64 = 1, left: f64 = 0, right: f64 = 1 };
/// a file of the project, its id its name: a texture, a shader, a video, a hit sound
pub const File = struct { id: Id, hash: Id, size: f64, mime: Id };

/// an object of a list, a line without its notes and events
pub const Item = union(enum) { line: Head, bpm: Bpm, note: Note, ev: Ev, effect: Effect, video: Video, variable: Var, file: File };
pub const Kind = std.meta.Tag(Item);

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

/// how the chart shows: the background's dim, the screen's aspect (forced or the widest), the ui fix of Phira for
/// lines carrying the ui, speed as RPE before 1.7 (legacy) and the RPE version a .pez says
pub const Stage = struct { dim: f64 = 0.6, aspect: f64 = 16.0 / 9.0, forceAspect: bool = false, uiFix: bool = false, legacy: bool = false, rpe: f64 = 170 };

/// line is unused for the document's own lists
pub const Where = struct { line: u32, list: List, index: u32 };

pub fn isTrack(list: List) bool {
    return @backingInt(list) >= @backingInt(List.x) and @backingInt(list) <= @backingInt(List.gif);
}

/// the list a track's events are in
pub fn listOf(track: Track) List {
    return @fromBackingInt(@intCast(@as(u5, @backingInt(track)) + @backingInt(List.x)));
}

/// the track of an event list
pub fn trackOf(list: List) Track {
    return @fromBackingInt(@intCast(@backingInt(list) - @backingInt(List.x)));
}

/// the kind of a list's objects
pub fn kindOf(list: List) Kind {
    if (isTrack(list)) return .ev;
    return switch (list) {
        .bpm => .bpm,
        .lines => .line,
        .notes => .note,
        .effects => .effect,
        .videos => .video,
        .vars => .variable,
        .files => .file,
        .x, .y, .rotate, .alpha, .speed, .scaleX, .scaleY, .color, .text, .incline, .paint, .gif => unreachable,
    };
}

/// whether objects of that list sit in a line
pub fn child(list: List) bool {
    return list == .notes or isTrack(list);
}

pub fn TypeOf(comptime kind: Kind) type {
    return @FieldType(Item, @tagName(kind));
}

// what a list holds: lines with their notes and events
fn Stored(comptime kind: Kind) type {
    return if (kind == .line) Line else TypeOf(kind);
}

pub fn idOf(v: Item) Id {
    return switch (v) {
        inline else => |o| o.id,
    };
}

// what an id names: its list, the line of a child (root for the others), and its index there
const Place = struct { list: List, in: Id, index: u32 };

/// the value a list is sorted by: lines by z, bpm, notes and videos by beat, events, effects and vars by start
pub fn rankOf(item: anytype) f64 {
    return switch (@TypeOf(item)) {
        Line, Head => item.z,
        Bpm, Note, Video => item.beat,
        Ev, Effect, Var => item.start,
        File => 0,
        else => @compileError("not an object of a list"),
    };
}

pub fn head(line: *const Line) Head {
    var out: Head = undefined;
    inline for (@typeInfo(Head).@"struct".field_names) |name| @field(out, name) = @field(line, name);
    return out;
}

fn behead(line: *Line, h: Head) void {
    inline for (@typeInfo(Head).@"struct".field_names) |name| @field(line, name) = @field(h, name);
}

/// lists stay sorted by `before`: by rankOf, then the id's text. objects come and go through put, remove, rerank and
/// replace below only, which keep `where` right: a rank is never changed in place
pub const Doc = struct {
    gpa: Allocator,
    /// the project's id, owned
    id: []const u8,
    meta: Meta = .{},
    offset: f64 = 0,
    stage: Stage = .{},
    bpm: std.ArrayList(Bpm) = .empty,
    lines: std.ArrayList(Line) = .empty,
    effects: std.ArrayList(Effect) = .empty,
    videos: std.ArrayList(Video) = .empty,
    vars: std.ArrayList(Var) = .empty,
    files: std.ArrayList(File) = .empty,
    /// the block areas as json text, owned
    blocks: ?[]const u8 = null,
    /// the text of each Id by its number, "meta", "root" and "" first. an Id lives as long as the document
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
        _ = try self.intern("");
        return self;
    }

    pub fn deinit(self: *Doc) void {
        const gpa = self.gpa;
        for (self.lines.items) |*line| free(gpa, line);
        self.lines.deinit(gpa);
        self.bpm.deinit(gpa);
        self.effects.deinit(gpa);
        self.videos.deinit(gpa);
        self.vars.deinit(gpa);
        self.files.deinit(gpa);
        self.places.deinit(gpa);
        self.names.deinit(gpa);
        self.ids.deinit(gpa);
        self.texts.deinit();
        for ([_]?[]const u8{ self.meta.title, self.meta.composer, self.meta.charter, self.meta.illustrator, self.meta.cover }) |slot| {
            if (slot) |held| gpa.free(held);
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

    /// the text of a text event's value, an Id's number
    pub fn said(self: *const Doc, x: f64) []const u8 {
        // a text event's value is an id, which a gesture working out a value in between makes no more
        if (!(x >= 0 and x < @as(f64, @floatFromInt(self.ids.items.len)) and @floor(x) == x)) return "";
        return self.text(@fromBackingInt(@as(u32, @intFromFloat(x))));
    }

    /// which list and index holds that id
    pub fn where(self: *const Doc, id: Id) ?Where {
        const place = self.places.items[@backingInt(id)] orelse return null;
        const line = if (place.in == .root) 0 else self.places.items[@backingInt(place.in)].?.index;
        return .{ .line = line, .list = place.list, .index = place.index };
    }

    /// the index of a line
    pub fn lineAt(self: *const Doc, id: Id) ?u32 {
        const at = self.where(id) orelse return null;
        return if (at.list == .lines) at.index else null;
    }

    /// model.lua's order of two objects of a list: x and y are their rank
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

    /// the list of `kind` that `list` names, in the line at index `line` for a child
    pub fn of(self: *Doc, comptime kind: Kind, list: List, line: u32) *std.ArrayList(Stored(kind)) {
        return switch (kind) {
            .line => &self.lines,
            .bpm => &self.bpm,
            .note => &self.lines.items[line].notes,
            .ev => &self.lines.items[line].tracks[@backingInt(trackOf(list))],
            .effect => &self.effects,
            .video => &self.videos,
            .variable => &self.vars,
            .file => &self.files,
        };
    }

    /// how many objects `list` holds (of the line at index `line` for a child)
    pub fn count(self: *const Doc, list: List, line: u32) usize {
        return switch (kindOf(list)) {
            inline else => |kind| @constCast(self).of(kind, list, line).items.len,
        };
    }

    pub fn itemAt(self: *const Doc, at: Where) Item {
        const doc: *Doc = @constCast(self);
        return switch (kindOf(at.list)) {
            inline else => |kind| it: {
                const o = doc.of(kind, at.list, at.line).items[at.index];
                break :it @unionInit(Item, @tagName(kind), if (kind == .line) head(&o) else o);
            },
        };
    }

    /// puts an object whose id the document does not hold at its sorted place in `list` (of the line at index
    /// `line` for a child), a line without notes and events. gives its index
    pub fn put(self: *Doc, list: List, line: u32, v: Item) Allocator.Error!u32 {
        switch (v) {
            inline else => |o, kind| {
                const items = self.of(kind, list, line);
                const in: Id = if (child(list)) self.lines.items[line].id else .root;
                const slot = &self.places.items[@backingInt(o.id)];
                std.debug.assert(slot.* == null and o.id != .meta and o.id != .root and o.id != .none);
                const stored: Stored(kind) = if (kind == .line) blank: {
                    var l: Line = .{ .id = o.id, .z = o.z, .notes = .empty, .tracks = @splat(.empty) };
                    behead(&l, o);
                    break :blank l;
                } else o;
                const at = self.find(Stored(kind), items.items, rankOf(o), o.id);
                try items.insert(self.gpa, at, stored);
                slot.* = .{ .list = list, .in = in, .index = at };
                self.number(items.items, at + 1, items.items.len);
                return at;
            },
        }
    }

    /// takes out what `at` names. a line goes with its notes and events
    pub fn remove(self: *Doc, at: Where) void {
        const places = self.places.items;
        switch (kindOf(at.list)) {
            inline else => |kind| {
                const items = self.of(kind, at.list, at.line);
                if (kind == .line) {
                    var line = items.items[at.index];
                    for (line.notes.items) |n| places[@backingInt(n.id)] = null;
                    for (line.tracks) |track| for (track.items) |e| {
                        places[@backingInt(e.id)] = null;
                    };
                    free(self.gpa, &line);
                }
                const id = items.orderedRemove(at.index).id;
                self.number(items.items, at.index, items.items.len);
                places[@backingInt(id)] = null;
            },
        }
    }

    /// gives the object at `at` the values of v, of another rank maybe, as a remove then a put would (a line keeps
    /// its notes and events). returns its new index
    pub fn rerank(self: *Doc, at: Where, v: Item) u32 {
        switch (v) {
            inline else => |o, kind| {
                const list = self.of(kind, at.list, at.line).items;
                var stored = list[at.index];
                if (kind == .line) behead(&stored, o) else stored = o;
                const from = at.index;
                const to = self.search(Stored(kind), list, from, rankOf(o), o.id);
                if (to > from)
                    std.mem.copyForwards(Stored(kind), list[from..to], list[from + 1 .. to + 1])
                else
                    std.mem.copyBackwards(Stored(kind), list[to + 1 .. from + 1], list[to..from]);
                list[to] = stored;
                self.number(list, @min(from, to), @max(from, to) + 1);
                return to;
            },
        }
    }

    /// the lines a line moves with, nearest first, until one names no line or comes back
    pub fn ancestors(self: *const Doc, line: u32, out: *[LINEAGE]u32) []u32 {
        var n: usize = 0;
        var at = line;
        while (n < LINEAGE) {
            const up = self.lineAt(self.lines.items[at].parent) orelse break;
            if (up == line or std.mem.findScalar(u32, out[0..n], up) != null) break;
            out[n] = up;
            n += 1;
            at = up;
        }
        return out[0..n];
    }

    /// whether giving line `id` the parent `parent` makes a loop
    pub fn loops(self: *const Doc, id: Id, parent: Id) bool {
        var at = parent;
        for (0..self.lines.items.len + 1) |_| {
            if (at == id) return true;
            const i = self.lineAt(at) orelse return false;
            at = self.lines.items[i].parent;
        }
        return true;
    }
};

/// the most parents a line follows
pub const LINEAGE = 32;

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

// json -------------------------------------------------------------------------------------------------------------

// project.json and ops read as std.json read them into structs: a value of the wrong type or a missing one is
// malformed, a number may be a string of one, what the old editors may leave out is optional
pub const Read = error{ Malformed, OutOfMemory };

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

fn number(v: Value) ?f64 {
    if (v == .string) return std.fmt.parseFloat(f64, v.string) catch null;
    return base.number(v);
}

fn num(v: Value) error{Malformed}!f64 {
    return number(v) orelse error.Malformed;
}

fn array(v: Value) error{Malformed}![]const Value {
    return if (v == .array) v.array.items else error.Malformed;
}

// a text event's values are strings
fn textual(list: List, comptime name: []const u8) bool {
    return list == .text and (comptime std.mem.eql(u8, name, "from") or std.mem.eql(u8, name, "to"));
}

/// a vector of 1 to 4 numbers, a number alone being one
pub fn vec(v: Value) ?Vec {
    if (number(v)) |x| return .{ .n = 1, .v = .{ x, 0, 0, 0 } };
    if (v != .array or v.array.items.len < 1 or v.array.items.len > 4) return null;
    var out: Vec = .{ .n = @intCast(v.array.items.len) };
    for (v.array.items, 0..) |x, i| out.v[i] = number(x) orelse return null;
    return out;
}

/// a field's value from json, null when it is of the wrong type. strings are interned
pub fn readValue(doc: *Doc, list: List, comptime F: type, comptime name: []const u8, v: Value) Allocator.Error!?F {
    return switch (F) {
        f64 => if (textual(list, name))
            (if (v == .string) @floatFromInt(@backingInt(try doc.intern(v.string))) else null)
        else
            number(v),
        bool => if (v == .bool) v.bool else null,
        u8 => if (number(v)) |n| (if (@floor(n) == n and n >= 0 and n <= 255) @intFromFloat(n) else null) else null,
        Id => if (v == .string) try doc.intern(v.string) else null,
        Vec => vec(v),
        else => @compileError("no json for " ++ @typeName(F)),
    };
}

/// a field's value as an op carries it, a vector's list in the arena
pub fn valueOf(arena: Allocator, doc: *const Doc, list: List, comptime name: []const u8, x: anytype) Allocator.Error!Value {
    return switch (@TypeOf(x)) {
        f64 => if (textual(list, name)) .{ .string = doc.said(x) } else .{ .float = x },
        bool => .{ .bool = x },
        u8 => .{ .float = @floatFromInt(x) },
        Id => .{ .string = doc.text(x) },
        Vec => if (x.n == 1) .{ .float = x.v[0] } else list: {
            const out = try arena.alloc(Value, x.n);
            for (out, x.v[0..x.n]) |*o, c| o.* = .{ .float = c };
            break :list base.list(out);
        },
        else => @compileError("no json for " ++ @typeName(@TypeOf(x))),
    };
}

/// whether two values of a field are the same, a NaN never
pub fn eql(a: anytype, b: @TypeOf(a)) bool {
    if (@TypeOf(a) == Vec) {
        if (a.n != b.n) return false;
        for (a.v[0..a.n], b.v[0..a.n]) |x, y| if (!(x == y)) return false;
        return true;
    }
    return a == b;
}

/// what no object may hold: a note type but 1 to 4, a layer on a track without layers, vectors of two sizes
pub fn valid(list: List, v: Item) bool {
    return switch (v) {
        .note => |n| n.type >= 1 and n.type <= 4,
        .ev => |e| e.layer == 0 or (e.layer < LAYERS and @backingInt(trackOf(list)) < LAYERED),
        .variable => |x| x.from.n == x.to.n,
        .line, .bpm, .effect, .video, .file => true,
    };
}

/// whether an object may have that id: the document's own and none are no object's
pub fn owned(id: Id) bool {
    return id != .meta and id != .root and id != .none;
}

/// an object of the list from json, its id interned whether the document holds it or not, or `id` when given (a
/// clip's objects have none). a key it lacks takes its default, a required one missing is malformed
pub fn readItem(doc: *Doc, list: List, v: Value, id: ?Id) Read!Item {
    if (v != .object) return error.Malformed;
    switch (kindOf(list)) {
        inline else => |kind| {
            const T = TypeOf(kind);
            const info = @typeInfo(T).@"struct";
            var o: T = undefined;
            inline for (info.field_names, info.field_types, 0..) |name, F, i| {
                if (comptime std.mem.eql(u8, name, "id")) {
                    o.id = id orelse try doc.intern(try str(maybe(v, name) orelse return error.Malformed));
                } else if (maybe(v, name)) |got| {
                    @field(o, name) = try readValue(doc, list, F, name, got) orelse return error.Malformed;
                } else @field(o, name) = info.field_attrs[i].defaultValue(F) orelse return error.Malformed;
            }
            const item = @unionInit(Item, @tagName(kind), o);
            return if (valid(list, item) and (id != null or owned(o.id))) item else error.Malformed;
        },
    }
}

fn quote(text: []const u8, w: *Writer) Writer.Error!void {
    return std.json.Stringify.encodeJsonString(text, .{}, w);
}

/// a field's value as json
pub fn writeValue(doc: *const Doc, list: List, comptime name: []const u8, x: anytype, w: *Writer) Writer.Error!void {
    switch (@TypeOf(x)) {
        f64 => if (textual(list, name)) try quote(doc.said(x), w) else try base.writeNumber(w, x),
        bool => try w.writeAll(if (x) "true" else "false"),
        u8 => try w.print("{d}", .{x}),
        Id => try quote(doc.text(x), w),
        Vec => if (x.n == 1) try base.writeNumber(w, x.v[0]) else {
            try w.writeByte('[');
            for (x.v[0..x.n], 0..) |c, i| {
                if (i > 0) try w.writeByte(',');
                try base.writeNumber(w, c);
            }
            try w.writeByte(']');
        },
        else => @compileError("no json for " ++ @typeName(@TypeOf(x))),
    }
}

// an object's json without its closing brace: its id unless `bare`, then its fields but those at their default
fn writeFields(doc: *const Doc, list: List, o: anytype, w: *Writer, comptime bare: bool) Writer.Error!void {
    const T = @TypeOf(o);
    const info = @typeInfo(T).@"struct";
    var first = bare;
    try w.writeByte('{');
    if (!bare) {
        try w.writeAll("\"id\":");
        try quote(doc.text(o.id), w);
    }
    inline for (info.field_names, info.field_types, 0..) |name, F, i| {
        if (comptime std.mem.eql(u8, name, "id")) continue;
        const x = @field(o, name);
        const blank = if (info.field_attrs[i].defaultValue(F)) |d| eql(x, d) else false;
        if (!blank) {
            try w.writeAll(if (first) "\"" ++ name ++ "\":" else ",\"" ++ name ++ "\":");
            first = false;
            try writeValue(doc, list, name, x, w);
        }
    }
}

/// an object as json, in its declaration's order, without the fields at their default, and without its id when
/// `bare` (a clip's)
pub fn writeItem(doc: *const Doc, list: List, v: Item, w: *Writer, comptime bare: bool) Writer.Error!void {
    switch (v) {
        inline else => |o| try writeFields(doc, list, o, w, bare),
    }
    try w.writeByte('}');
}

/// project.ts's Meta, its optional keys left out when absent
pub fn writeMeta(meta: *const Meta, w: *Writer) Writer.Error!void {
    try w.writeByte('{');
    inline for (.{ "title", "composer", "charter", "illustrator" }) |key| {
        if (@field(meta, key)) |held| {
            try w.writeAll("\"" ++ key ++ "\":");
            try quote(held, w);
            try w.writeByte(',');
        }
    }
    try w.writeAll("\"level\":");
    try quote(meta.level, w);
    try w.writeAll(",\"difficulty\":");
    try base.writeNumber(w, meta.difficulty);
    try w.writeAll(",\"bar\":");
    try base.writeNumber(w, meta.bar);
    if (meta.audio) |audio| {
        try w.writeAll(",\"audio\":{\"hash\":");
        try quote(audio.hash, w);
        try w.writeAll(",\"size\":");
        try base.writeNumber(w, audio.size);
        try w.writeAll(",\"type\":");
        try quote(audio.type, w);
        try w.writeByte('}');
    }
    if (meta.cover) |cover| {
        try w.writeAll(",\"cover\":");
        try quote(cover, w);
    }
    try w.writeByte('}');
}

// the id of an object the document does not hold yet
fn fresh(doc: *Doc, list: List, v: Value) Read!Item {
    const item = try readItem(doc, list, v, null);
    if (doc.where(idOf(item)) != null) return error.Malformed;
    return item;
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
    inline for (@typeInfo(Stage).@"struct".field_names, @typeInfo(Stage).@"struct".field_types) |name, F| {
        if (maybe(file, name)) |v| @field(doc.stage, name) = try readValue(&doc, .bpm, F, name, v) orelse return error.Malformed;
    }
    for (ROOTS) |list| {
        const given = if (list == .bpm or list == .lines) try need(file, @tagName(list)) else maybe(file, @tagName(list)) orelse continue;
        for (try array(given)) |o| {
            const at = try doc.put(list, 0, try fresh(&doc, list, o));
            if (list != .lines) continue;
            for (CHILDREN) |c| {
                // the tracks after speed came later
                const items = if (@backingInt(c) <= @backingInt(List.speed)) try need(o, @tagName(c)) else maybe(o, @tagName(c)) orelse continue;
                for (try array(items)) |v| _ = try doc.put(c, at, try fresh(&doc, c, v));
            }
        }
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

/// project.json, its keys in project.ts's order. what a v1 project lacks (the lists after the five tracks, the
/// effects, videos, vars and files, the stage) is only written when not empty or default, but all of it with `full`
pub fn writeDoc(doc: *const Doc, w: *Writer, full: bool) Writer.Error!void {
    try w.writeAll("{\"v\":1,\"id\":");
    try quote(doc.id, w);
    try w.writeAll(",\"meta\":");
    try writeMeta(&doc.meta, w);
    try w.writeAll(",\"offset\":");
    try base.writeNumber(w, doc.offset);
    inline for (ROOTS) |list| {
        const items = @field(doc, @tagName(list)).items;
        if (full or list == .bpm or list == .lines or items.len > 0) {
            try w.writeAll(",\"" ++ @tagName(list) ++ "\":[");
            for (items, 0..) |*o, i| {
                if (i > 0) try w.writeByte(',');
                if (list != .lines) {
                    try writeItem(doc, list, @unionInit(Item, @tagName(kindOf(list)), o.*), w, false);
                    continue;
                }
                try writeFields(doc, .lines, head(o), w, false);
                inline for (CHILDREN) |c| {
                    const of = if (c == .notes) o.notes.items else o.tracks[@backingInt(trackOf(c))].items;
                    if (full or @backingInt(c) <= @backingInt(List.speed) or of.len > 0) {
                        try w.writeAll(",\"" ++ @tagName(c) ++ "\":[");
                        for (of, 0..) |x, k| {
                            if (k > 0) try w.writeByte(',');
                            try writeItem(doc, c, @unionInit(Item, if (c == .notes) "note" else "ev", x), w, false);
                        }
                        try w.writeByte(']');
                    }
                }
                try w.writeByte('}');
            }
            try w.writeByte(']');
        }
    }
    const blank: Stage = .{};
    inline for (@typeInfo(Stage).@"struct".field_names) |name| {
        const x = @field(doc.stage, name);
        if (full or !eql(x, @field(blank, name))) {
            try w.writeAll(",\"" ++ name ++ "\":");
            try writeValue(doc, .bpm, name, x, w);
        }
    }
    if (doc.blocks) |blocks| {
        try w.writeAll(",\"blocks\":");
        try w.writeAll(blocks);
    }
    try w.writeByte('}');
}

pub fn write(doc: *const Doc, w: *Writer) Writer.Error!void {
    return writeDoc(doc, w, false);
}

fn written(doc: *const Doc) ![]u8 {
    var out: Writer.Allocating = .init(std.testing.allocator);
    errdefer out.deinit();
    try write(doc, &out.writer);
    return out.toOwnedSlice();
}

// every id is found where it is
fn placed(doc: *const Doc) !void {
    inline for (ROOTS) |list| for (@field(doc, @tagName(list)).items, 0..) |o, i| {
        try std.testing.expectEqual(Where{ .line = 0, .list = list, .index = @intCast(i) }, doc.where(o.id).?);
    };
    for (doc.lines.items, 0..) |*line, l| {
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

    const text = try written(&first);
    defer gpa.free(text);
    var second = try parse(gpa, text, &diag);
    defer second.deinit();
    const again = try written(&second);
    defer gpa.free(again);
    try std.testing.expectEqualStrings(text, again);
    // a v1 project has none of what came later
    try std.testing.expect(std.mem.find(u8, text, "scaleX") == null and std.mem.find(u8, text, "effects") == null);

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
    var moved = second.itemAt(.{ .line = 0, .list = .lines, .index = 0 });
    moved.line.z = 1e9;
    try std.testing.expectEqual(lines - 1, second.rerank(.{ .line = 0, .list = .lines, .index = 0 }, moved));
    var note = second.lines.items[lines - 1].notes.items[0];
    const notes: u32 = @intCast(second.lines.items[lines - 1].notes.items.len);
    second.remove(second.where(note.id).?);
    try std.testing.expectEqual(null, second.where(note.id));
    note.beat = 1e9;
    try std.testing.expectEqual(notes - 1, try second.put(.notes, lines - 1, .{ .note = note }));
    second.remove(second.where(second.bpm.items[0].id).?);
    const gone = second.lines.items[0].notes.items[0].id;
    second.remove(.{ .line = 0, .list = .lines, .index = 0 });
    try std.testing.expectEqual(null, second.where(gone));
    try std.testing.expectEqual(lines - 1, second.lines.items.len);
    try placed(&second);
}

const V2 =
    \\{"v":1,"id":"p","meta":{"level":"SP","difficulty":0,"bar":4},"offset":0,"bpm":[{"id":"b","beat":0,"bpm":120}],
    \\"lines":[{"id":"l","z":0,"parent":"m","texture":"a.png","covers":false,"notes":[{"id":"n","type":1,"beat":0,"hold":0,
    \\"x":0,"above":true,"speed":1,"fake":true,"tint":255,"sound":"hit.ogg"}],"x":[{"id":"e","start":0,"end":10080,"from":0,
    \\"to":1,"ease":0,"layer":2,"x1":0.5}],"y":[],"rotate":[],"alpha":[],"speed":[],"text":[{"id":"t","start":0,"end":10080,
    \\"from":"","to":"hello","ease":1}]},{"id":"m","z":1,"notes":[],"x":[],"y":[],"rotate":[],"alpha":[],"speed":[]}],
    \\"effects":[{"id":"f","start":0,"end":20160,"shader":"glitch","global":true}],"videos":[{"id":"v","beat":0,"file":"bg.mp4"}],
    \\"vars":[{"id":"u","of":"f","name":"color","start":0,"end":10080,"from":[1,0,0,1],"to":[0,0,1,1],"ease":3}],
    \\"files":[{"id":"a.png","hash":"00","size":3,"mime":"image/png"}],"dim":0.2,"legacy":true}
;

test "what Phira charts say reads back the same, refused when malformed" {
    const gpa = std.testing.allocator;
    var diag: base.Diagnostic = .{};
    var doc = try parse(gpa, std.mem.trim(u8, V2, "\n"), &diag);
    defer doc.deinit();
    try placed(&doc);
    try std.testing.expectEqualStrings("hello", doc.said(doc.lines.items[0].tracks[@backingInt(Track.text)].items[0].to));
    try std.testing.expectEqual(2, doc.lines.items[0].tracks[0].items[0].layer);
    try std.testing.expect(doc.loops(doc.lines.items[1].id, doc.lines.items[0].id));
    const text = try written(&doc);
    defer gpa.free(text);
    var again = try parse(gpa, text, &diag);
    defer again.deinit();
    const back = try written(&again);
    defer gpa.free(back);
    try std.testing.expectEqualStrings(text, back);
    // a layer on a track without layers, vectors of two sizes
    for ([_][]const u8{ "\"to\":\"hello\",\"ease\":1", "\"to\":[0,0,1,1]" }, [_][]const u8{ "\"to\":\"hello\",\"ease\":1,\"layer\":1", "\"to\":[0,0,1]" }) |good, bad| {
        const broken = try std.mem.replaceOwned(u8, gpa, text, good, bad);
        defer gpa.free(broken);
        try std.testing.expectError(error.Refused, parse(gpa, broken, &diag));
    }
}
