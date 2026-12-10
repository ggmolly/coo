//! the pure parts of the editor's link between the game and a browser window.
//! sockets, signing, the song's transfer and the order of the handlers stay in each host
const std = @import("std");
const Allocator = std.mem.Allocator;
const Doc = @import("doc.zig").Doc;
const Op = @import("apply.zig").Op;

/// seconds between two ticks of the link
pub const TICK = 0.25;
/// seconds a playing follower may be off before it seeks
pub const JUMP = 0.25;
/// seconds the sound's owner may be off what it said before it corrects
pub const DRIFT = 0.02;
/// the least seconds between two playback states said
pub const SAY_EVERY = 0.1;
/// the bytes of json of the ops one message carries, an op longer than that goes alone
pub const TEXT = 12000;

/// id is "" for none, ahead counts the transactions the server didn't ack yet
pub const Have = struct { id: []const u8, name: []const u8, edited: f64, count: u32, n: u32, dirty: bool, ahead: u32 };

/// live, open by a side, ask (the project when the two ids differ, else the version) or snap from a side
pub const Outcome = struct {
    what: What,
    side: Side,

    pub const What = enum { live, open, ask, snap };
    pub const Side = enum { game, window, none };
};

/// what happens to the project once both ends said `have`, the same on both.
/// mine is the game's and theirs the window's, as link.lua's outcome(game, window)
pub fn outcome(mine: Have, theirs: Have) Outcome {
    _ = .{ mine, theirs };
    @panic("unported");
}

/// the whole project as ops that build it from an empty one
pub fn snapshot(arena: Allocator, doc: *const Doc) Allocator.Error![]Op {
    _ = .{ arena, doc };
    @panic("unported");
}

/// ops in parts of at most limit bytes of json (each op's and a comma), each valid alone.
/// the document gives the text of the ops' ids
pub fn cut(arena: Allocator, doc: *const Doc, ops: []const Op, limit: usize) Allocator.Error![]const []const Op {
    _ = .{ arena, doc, ops, limit };
    @panic("unported");
}

/// an end's own transactions the server didn't ack yet, in the order they were sent
pub const Pending = struct {
    gpa: Allocator,
    /// the number of the last part pushed
    sent: u32 = 0,
    parts: std.ArrayList(Part) = .empty,

    pub const Part = struct { i: u32, ops: []const Op };

    pub fn init(gpa: Allocator) Pending {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Pending) void {
        _ = self;
        @panic("unported");
    }

    /// keeps a copy of the ops, returns the part's number
    pub fn push(self: *Pending, ops: []const Op) Allocator.Error!u32 {
        _ = .{ self, ops };
        @panic("unported");
    }

    /// drops the first part when it is i. false when i is neither it nor the last snapshot: nothing to mark
    pub fn ack(self: *Pending, i: u32, last_snap: u32) bool {
        _ = .{ self, i, last_snap };
        @panic("unported");
    }

    /// every pending op in order
    pub fn own(self: *const Pending, arena: Allocator) Allocator.Error![]Op {
        _ = .{ self, arena };
        @panic("unported");
    }

    pub fn clear(self: *Pending) void {
        _ = self;
        @panic("unported");
    }
};

/// the song is at `at` seconds when the game's clock says `time` ms
pub const Transport = struct { v: u32, playing: bool, at: f64, time: f64, rate: f64 };

/// where the song should be
pub fn target(tr: Transport, now_ms: f64) f64 {
    _ = .{ tr, now_ms };
    @panic("unported");
}

/// whether the clock is further from the target than JUMP while playing, 0.001 paused
pub fn off(tr: Transport, clock: f64, now_ms: f64) bool {
    _ = .{ tr, clock, now_ms };
    @panic("unported");
}
