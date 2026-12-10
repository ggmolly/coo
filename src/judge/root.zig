//! judges a replay on its chart as the game does, whole or fed live
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const phc = @import("phc");
const replay = @import("replay");
const rules = @import("rules");

pub const introsort = @import("introsort.zig");
pub const blocks = @import("blocks.zig");

/// what of a replay's header the judge reads
pub const Screen = struct { mods: u32, seed: u32, mirror: bool, challenge: u8, width: f64, height: f64, dpi: f64 };

/// judgement: 0 perfect, 1 good, 2 bad, 3 miss. hit: a hold's head hit, even if the hold is dropped later.
/// offset: seconds late, negative when early. hit and offset are NaN when the note has none
pub const Hit = extern struct {
    line: f64,
    below: bool,
    index: f64,
    judgement: u8,
    t: f64,
    hit: f64,
    offset: f64,
};

/// score is NaN for a chart without notes
pub const Result = struct {
    score: f64,
    maxcombo: f64,
    perfect: f64,
    good: f64,
    bad: f64,
    miss: f64,
    early: f64,
    late: f64,
    /// song time, combo, score after each frame that changed them
    timeline: []const [3]f64,
    hits: []const Hit,
};

pub const Judge = struct {
    /// clones the chart, then rules.modChart and the mirror
    pub fn init(gpa: Allocator, chart: *const phc.Chart, screen: Screen) Allocator.Error!Judge {
        _ = .{ gpa, chart, screen };
        @panic("unported");
    }

    /// allocates only when hits grows
    pub fn feed(self: *Judge, frames: []const replay.Frame, touches: []const replay.Touch) Allocator.Error!void {
        _ = .{ self, frames, touches };
        @panic("unported");
    }

    /// its slices live until the next feed
    pub fn result(self: *const Judge) Result {
        _ = self;
        @panic("unported");
    }

    pub fn deinit(self: *Judge) void {
        _ = self;
        @panic("unported");
    }
};

/// 100 when all hits are exactly on time, 0 when all are at the edge of a bad, null without a timed hit
pub fn timingAccuracy(hits: []const Hit, mods: u32) ?f64 {
    _ = .{ hits, mods };
    @panic("unported");
}

/// challenge mode's windows in seconds
pub const CHALLENGE = [3]f64{ 0.03999999910593033, 0.09000000357627869, 0.14000000059604645 };

test {
    _ = introsort;
    _ = blocks;
}
