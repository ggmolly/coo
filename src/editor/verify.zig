//! what is wrong with a document before it is published
const std = @import("std");
const Allocator = std.mem.Allocator;
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;

pub const Kind = enum {
    shortHold,
    duplicate,
    pastEnd,
    beforeStart,
    offGrid,
    drifts,
    overlap,
    backwards,
    badBpm,
    sameBeatBpm,
    tooManyLines,
    noTitle,
    noComposer,
    noCharter,
    noAudio,
    noCover,
};

/// the objects at fault, one issue per kind and line: the ui seeks to `tick` and selects `ids`
pub const Issue = struct { kind: Kind, line: ?Id, ids: []const Id, tick: ?f64 };

/// in verify.ts's order, with its own 10 grids. song_seconds is the song's length when known
pub fn verify(arena: Allocator, doc: *const Doc, song_seconds: ?f64) Allocator.Error![]Issue {
    _ = .{ arena, doc, song_seconds };
    @panic("unported");
}
