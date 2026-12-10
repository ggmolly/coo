//! the modifiers a song can be played with: what they are and what they do to a score, a chart and a note
const base = @import("base");
const phc = @import("phc");

/// bit: the modifier in a replay's mods (osu!'s values), percent: what it makes of the score,
/// kind: 0 easier, 1 harder, 2 neither
pub const Mod = struct { bit: u32, id: []const u8, name: []const u8, percent: u16, kind: u2 };

pub const EZ: u32 = 2;
pub const HR: u32 = 16;
pub const HT: u32 = 256;
pub const NC: u32 = 512;
pub const HD: u32 = 8;
pub const FL: u32 = 1024;
pub const SD: u32 = 32;
pub const PF: u32 = 16384;
pub const RD: u32 = 2097152;

/// in modifiers.lua's order
pub const LIST = [9]Mod{
    .{ .bit = EZ, .id = "EZ", .name = "Easy", .percent = 50, .kind = 0 },
    .{ .bit = HR, .id = "HR", .name = "Hard Rock", .percent = 106, .kind = 1 },
    .{ .bit = HT, .id = "HT", .name = "Half Time", .percent = 30, .kind = 0 },
    .{ .bit = NC, .id = "NC", .name = "Nightcore", .percent = 112, .kind = 1 },
    .{ .bit = HD, .id = "HD", .name = "Hidden", .percent = 106, .kind = 1 },
    .{ .bit = FL, .id = "FL", .name = "Flashlight", .percent = 112, .kind = 1 },
    .{ .bit = SD, .id = "SD", .name = "Sudden Death", .percent = 100, .kind = 1 },
    .{ .bit = PF, .id = "PF", .name = "Perfect", .percent = 100, .kind = 1 },
    .{ .bit = RD, .id = "RD", .name = "Random", .percent = 100, .kind = 2 },
};

/// validMods: an integer of known bits, no pair of opposites, none in challenge mode
pub fn valid(mods: f64, challenge: f64) bool {
    _ = .{ mods, challenge };
    @panic("unported");
}

/// the score's multiplier as a fraction of integers: num, den
pub fn ratio(mods: u32) [2]u64 {
    _ = mods;
    @panic("unported");
}

pub fn multiplier(mods: u32) f64 {
    _ = mods;
    @panic("unported");
}

/// (score * num + den / 2) floor-divided by den
pub fn total(score: i64, mods: u32) i64 {
    _ = .{ score, mods };
    @panic("unported");
}

/// f32-rounded seconds: perfect, good, bad
pub fn windows(mods: u32) [3]f64 {
    _ = mods;
    @panic("unported");
}

/// the song's speed: 0.75, 1.25 or 1
pub fn rate(mods: u32) f64 {
    _ = mods;
    @panic("unported");
}

/// mulberry32, wrapping arithmetic
pub const Random = struct {
    a: u32,

    pub fn next(self: *Random) u32 {
        _ = self;
        @panic("unported");
    }
};

/// the shuffle of modChart: lanes[i] is the lane the notes of lane i go to
pub fn lanes(seed: u32) [5]u8 {
    _ = seed;
    @panic("unported");
}

/// moves positionX in place
pub fn modChart(chart: *phc.Chart, mods: u32, seed: u32, mirror: bool) void {
    _ = .{ chart, mods, seed, mirror };
    @panic("unported");
}

/// d is in screen heights from the line (a hold's head, 0 once held)
pub fn noteAlpha(mods: u32, d: f64, combo: u32) f64 {
    _ = .{ mods, d, combo };
    @panic("unported");
}
