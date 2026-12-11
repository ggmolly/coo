//! the editor's document: a project of bpm points and lines of notes and events, lists kept sorted
const std = @import("std");
const Allocator = std.mem.Allocator;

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
