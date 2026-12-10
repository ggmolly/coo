//! a document baked into the official chart, each line kept until it or the bpm list changes
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const phc = @import("phc");
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;
const time = @import("time.zig");
const Mark = time.Mark;
const TPB = doc_zig.TPB;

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

/// the bpm lasting longest between tick 0 and the last note's end. marks are tempo(doc.bpm), never empty
pub fn baseBpm(marks: []const Mark, doc: *const Doc) f64 {
    if (marks.len == 1) return marks[0].bpm;
    var last: f64 = 0;
    for (doc.lines.items) |*line| {
        for (line.notes.items) |n| last = base.num.max(last, n.beat + n.hold);
    }
    // spent[k.bpm] of the lua: a bpm's total over the marks holding it
    const spent = struct {
        fn of(ms: []const Mark, lst: f64, bpm: f64) f64 {
            var sum: f64 = 0;
            for (ms, 0..) |k, i| {
                if (k.bpm != bpm) continue;
                const span = base.num.min(lst, if (i + 1 < ms.len) ms[i + 1].tick else lst) - base.num.max(0, k.tick);
                if (span > 0) {
                    sum = sum + (span * 60) / (TPB * k.bpm);
                }
            }
            return sum;
        }
    }.of;
    var best = marks[0].bpm;
    for (marks) |k| {
        if (spent(marks, last, k.bpm) > spent(marks, last, best)) best = k.bpm;
    }
    return best;
}

/// a tick in official time, the nearest 1/32 beat at `base_bpm`. marks are tempo(doc.bpm), never empty
pub fn officialClock(marks: []const Mark, base_bpm: f64, tick: f64) f64 {
    return time.round(if (marks.len == 1) tick / 315 else (time.secOf(marks, tick) * base_bpm) / 1.875);
}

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
