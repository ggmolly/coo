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

/// strings are owned by the document. level is one of LEVELS
pub const Meta = struct {
    title: []const u8 = "",
    composer: []const u8 = "",
    charter: []const u8 = "",
    illustrator: []const u8 = "",
    level: []const u8 = "IN",
    difficulty: f64 = 0,
    bar: f64 = 4,
    audio: ?Audio = null,
    cover: ?[]const u8 = null,
};
pub const META: Meta = .{};

/// line is unused for bpm and lines
pub const Where = struct { line: u32, list: List, index: u32 };

/// lists stay sorted by `before`: lines by z, bpm and notes by beat, events by start, then the id's text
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
    /// the text of each Id by its number, "meta" and "root" first
    ids: std.ArrayList([]const u8) = .empty,
    names: std.StringHashMapUnmanaged(Id) = .empty,

    /// a project of nothing, as an id's first snapshot part starts from
    pub fn init(gpa: Allocator, id: []const u8) Allocator.Error!Doc {
        _ = .{ gpa, id };
        @panic("unported");
    }

    pub fn deinit(self: *Doc) void {
        _ = self;
        @panic("unported");
    }

    pub fn intern(self: *Doc, name: []const u8) Allocator.Error!Id {
        _ = .{ self, name };
        @panic("unported");
    }

    pub fn text(self: *const Doc, id: Id) []const u8 {
        _ = .{ self, id };
        @panic("unported");
    }

    /// which list and index holds that id
    pub fn where(self: *const Doc, id: Id) ?Where {
        _ = .{ self, id };
        @panic("unported");
    }

    /// model.lua's order of two objects of a list: x and y are their z, beat or start
    pub fn before(self: *const Doc, x: f64, a: Id, y: f64, b: Id) bool {
        _ = .{ self, x, a, y, b };
        @panic("unported");
    }
};

pub fn head(line: *const Line) Head {
    return .{ .id = line.id, .z = line.z };
}

/// model.lua's newId: the prefix then the count in base 36, padded to 4 so ids sort as they were made
pub const Ids = struct {
    prefix: [4]u8,
    count: u32 = 0,

    pub fn next(self: *Ids, buf: *[16]u8) []const u8 {
        _ = .{ self, buf };
        @panic("unported");
    }
};
