//! rpe.lua's line events baked to official segments, and its `convert` that puts the whole chart together
const std = @import("std");
const base = @import("base");
const phc = @import("phc");
const root = @import("root.zig");

/// rpe.lua's M.convert: what root.convert forwards to
pub fn convert(arena: std.mem.Allocator, chart: base.json.Value, pkg: *const root.Package, diag: *base.Diagnostic) base.Error!phc.Chart {
    _ = .{ arena, chart, pkg, diag };
    @panic("unported");
}
