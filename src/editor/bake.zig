//! a document baked into the official chart, each line kept until it or the bpm list changes
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const phc = @import("phc");
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;

/// each line's baked phc.Line by its id, owned, good for one bpm list (bake.lua's bpmKey) and one base bpm.
/// it lives with its document: ids of another mean nothing here
pub const Cache = struct {
    gpa: Allocator,
    /// the bpm list the lines were baked at
    key: std.ArrayList(doc_zig.Bpm) = .empty,
    base: f64 = 0,
    lines: std.AutoHashMapUnmanaged(Id, phc.Line) = .empty,

    pub fn init(gpa: Allocator) Cache {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Cache) void {
        _ = self;
        @panic("unported");
    }
};

/// forgets the lines of these ids (what apply gives as dirty), all of them when null
pub fn forget(cache: *Cache, dirty: ?[]const Id) void {
    _ = .{ cache, dirty };
    @panic("unported");
}

/// values are rounded with f32r where the lua packs a float. the chart's lines are the cache's: they live
/// until forget names them or the next bake
pub fn bake(arena: Allocator, doc: *const Doc, cache: *Cache) base.Error!phc.Chart {
    _ = .{ arena, doc, cache };
    @panic("unported");
}
