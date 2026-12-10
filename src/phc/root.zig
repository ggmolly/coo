//! the .phc chart file and the chart every package shares
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");

pub const model = @import("model.zig");
pub const container = @import("container.zig");
pub const json = @import("json.zig");

/// type: 1 tap, 2 drag, 3 hold, 4 flick
pub const Note = extern struct { time: i64, pos: f32, hold: f32, speed: f32, fp: f32, type: u8 };

/// a judge event: a, b = start, end and a2, b2 = start2, end2 (shape 1 when the file has them).
/// a speed event: a = value, b = floorPosition (shape 1 when the file has it)
pub const Event = extern struct { start: f32, end: f32, a: f32, b: f32, a2: f32, b2: f32, shape: u8 };

pub const Line = struct {
    bpm: f32,
    counted: bool,
    /// numOfNotes, numOfNotesAbove, numOfNotesBelow when counted
    counts: [3]i64,
    speed: []Event,
    above: []Note,
    below: []Note,
    move: []Event,
    rotate: []Event,
    alpha: []Event,
};

pub const Chart = struct {
    version: i64,
    /// 0 plain, 1 with numOfNotes, 2 with an empty blockAreaList
    shape: u2,
    notes: i64,
    offset: f32,
    lines: []Line,
    /// mode 5's tail as stored: `,"blockAreaList":[…]}`
    blocks: ?[]const u8,
    /// mode 6's json text
    extras: ?[]const u8,
};

pub const Error = base.Error;
pub const Diagnostic = base.Diagnostic;
pub const MAX_COUNT = 1 << 24;

/// every slice of the chart lives in the arena
pub fn decode(arena: Allocator, data: []const u8, diag: *Diagnostic) Error!Chart {
    _ = .{ arena, data, diag };
    @panic("unported");
}

pub fn encode(gpa: Allocator, chart: *const Chart, out: *std.ArrayList(u8)) Allocator.Error!void {
    _ = .{ gpa, chart, out };
    @panic("unported");
}

/// phc.c read_chart's rules
pub fn parseJson(arena: Allocator, text: []const u8, diag: *Diagnostic) Error!Chart {
    _ = .{ arena, text, diag };
    @panic("unported");
}

/// phc.c put_chart's text
pub fn writeJson(chart: *const Chart, w: *Writer) Writer.Error!void {
    _ = .{ chart, w };
    @panic("unported");
}

pub fn clone(arena: Allocator, chart: *const Chart) Allocator.Error!Chart {
    _ = .{ arena, chart };
    @panic("unported");
}

test {
    _ = model;
    _ = container;
    _ = json;
}
