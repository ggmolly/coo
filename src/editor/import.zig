//! a document from an official chart
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const phc = @import("phc");
const doc_zig = @import("doc.zig");

/// import.ts's importChart: at the bpm of the chart's line with the most notes, every id from ids
pub fn import(gpa: Allocator, chart: *const phc.Chart, meta: *const doc_zig.Meta, ids: *doc_zig.Ids) base.Error!doc_zig.Doc {
    _ = .{ gpa, chart, meta, ids };
    @panic("unported");
}
