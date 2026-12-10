//! the game's block areas (GameInformation.BlockArea): positions are fractions of the play area with y up,
//! times are seconds on the notes' clock
const std = @import("std");
const base = @import("base");
const json = base.json;

pub const Error = base.Error;
pub const Diagnostic = base.Diagnostic;

pub const Vec = extern struct { x: f64, y: f64 };
/// the centre, the size and the angle in degrees, counterclockwise, in a play area centred on the origin
pub const BlockPose = extern struct { x: f64, y: f64, w: f64, h: f64, rot: f64 };

pub const Rotate = struct { anchor: Vec, time: f64, easeType: f64, rotation: f64 };
pub const Move = struct { endPosition: Vec, time: f64, easeTypeX: f64, easeTypeY: f64 };
pub const Scale = struct { anchor: Vec, time: f64, easeTypeX: f64, easeTypeY: f64, scale: Vec };

pub const Block = struct {
    topRightPercentage: Vec,
    bottomLeftPercentage: Vec,
    appearTime: f64,
    enableTime: f64,
    disableTime: f64,
    disappearTime: f64,
    isSubtract: bool,
    rotateEvents: []Rotate,
    moveEvents: []Move,
    scaleEvents: []Scale,
};

/// one entry of a blockAreaList, its numbers rounded with f32r
pub fn parse(arena: std.mem.Allocator, value: json.Value, diag: *Diagnostic) Error!Block {
    _ = .{ arena, value, diag };
    @panic("unported");
}

/// BlockArea.Mirror, in place: runs before anything else
pub fn mirrorBlock(b: *Block) void {
    _ = b;
    @panic("unported");
}

pub fn visible(b: *const Block, t: f64) bool {
    _ = .{ b, t };
    @panic("unported");
}

pub fn enabled(b: *const Block, t: f64) bool {
    _ = .{ b, t };
    @panic("unported");
}

/// the block at t in a play area W by H, eased by the game's GetEase, which is not `ease`
pub fn blockPose(b: *const Block, t: f64, W: f64, H: f64) BlockPose {
    _ = .{ b, t, W, H };
    @panic("unported");
}
