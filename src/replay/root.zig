//! the replay file ("PIGEON", versions 5 to 8) and the recorder a play feeds
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");

pub const headers = @import("header.zig");
pub const frames = @import("frames.zig");

pub const Error = base.Error;
pub const Diagnostic = base.Diagnostic;

pub const Header = struct {
    version: u8,
    id: []const u8,
    difficulty: []const u8,
    width: u16,
    height: u16,
    date: i64,
    score: i32,
    accuracy: f32,
    maxcombo: u16,
    perfect: u16,
    good: u16,
    bad: u16,
    miss: u16,
    early: u16,
    late: u16,
    duration: f32,
    game: u32,
    phigrospp: []const u8,
    device: []const u8,
    os: []const u8,
    refresh: f64,
    fps: i16,
    offset: f32,
    files: []const u8,
    dpi: f32,
    mirror: u8,
    challenge: u8,
    mods: u32 = 0,
    seed: u32 = 0,
    site: []const u8 = "",
    chart: []const u8 = "",
    hash: []const u8 = "",
    skin: []const u8 = "",
};

/// pixels, phase is Unity's TouchPhase
pub const Touch = extern struct { x: f64, y: f64, id: i32, phase: u8 };
pub const Clocks = extern struct { mono: i64, dsp: i64, udt: f32, scale: f32, real: f32, music: f32, focus: bool };
/// touches[first..][0..count]
pub const Frame = extern struct { t: f32, dt: f32, first: u32, count: u16, still: bool };
/// kind: 1 pause, 2 resume
pub const Event = extern struct { mono: i64, frame: u32, kind: u8 };
pub const Replay = struct { header: Header, frames: []Frame, touches: []Touch, clocks: ?[]Clocks, events: []Event };

/// key and signature after an upload
pub const SIGNED = 96;
pub const BEGAN = 0;
/// per file
pub const MAX_FRAMES = 1 << 22;
/// per frame
pub const MAX_TOUCHES = 64;

/// ended (3) or canceled (4)
pub fn lifted(phase: u8) bool {
    return phase == 3 or phase == 4;
}

/// "PIGEON" and a version of 5..8
pub fn current(data: []const u8) bool {
    _ = data;
    @panic("unported");
}

pub fn header(arena: Allocator, data: []const u8, diag: *Diagnostic) Error!Header {
    _ = .{ arena, data, diag };
    @panic("unported");
}

/// data without the 96 bytes of an upload. always fills clocks
pub fn decode(arena: Allocator, data: []const u8, diag: *Diagnostic) Error!Replay {
    _ = .{ arena, data, diag };
    @panic("unported");
}

/// writes the highest of versions 6, 7, 8 whose added field is set, else 5. without clocks, a zero residual for
/// every clock value and focus = 1
pub fn encode(gpa: Allocator, replay: *const Replay, out: *std.ArrayList(u8), diag: *Diagnostic) Error!void {
    _ = .{ gpa, replay, out, diag };
    @panic("unported");
}

/// what a play feeds frame by frame, then encodes whole or in chunks for a stream
pub const Recorder = struct {
    gpa: Allocator,
    frames: std.ArrayList(Frame) = .empty,
    touches: std.ArrayList(Touch) = .empty,
    clocks: std.ArrayList(Clocks) = .empty,
    events: std.ArrayList(Event) = .empty,

    pub fn init(gpa: Allocator) Recorder {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Recorder) void {
        _ = self;
        @panic("unported");
    }

    /// a frame with its touches. a position off the 1/1024 grid is refused with replayfile.lua's message
    pub fn push(self: *Recorder, frame: Frame, clocks: Clocks, touches: []const Touch, diag: *Diagnostic) Error!void {
        _ = .{ self, frame, clocks, touches, diag };
        @panic("unported");
    }

    /// a pause (1) or resume (2) after the last pushed frame
    pub fn event(self: *Recorder, kind: u8, mono: i64) Allocator.Error!void {
        _ = .{ self, kind, mono };
        @panic("unported");
    }

    pub fn encode(self: *const Recorder, head: *const Header, out: *std.ArrayList(u8), diag: *Diagnostic) Error!void {
        _ = .{ self, head, out, diag };
        @panic("unported");
    }

    /// the frames after the first `from` with their events moved, a whole file coded from fresh models.
    /// false when there is none
    pub fn chunk(self: *const Recorder, head: *const Header, from: u32, out: *std.ArrayList(u8), diag: *Diagnostic) Error!bool {
        _ = .{ self, head, from, out, diag };
        @panic("unported");
    }
};

test {
    _ = headers;
    _ = frames;
}
