//! fan charts (RPE json, PEC text) converted to the official chart with their extras
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const json = base.json;
const ease = @import("ease");
const phc = @import("phc");

pub const clock = @import("clock.zig");
pub const curves = @import("curves.zig");
pub const speed = @import("speed.zig");
pub const bake = @import("bake.zig");
pub const notes = @import("notes.zig");
pub const text = @import("text.zig");
pub const extra = @import("extra.zig");
pub const pec = @import("pec.zig");
pub const write = @import("write.zig");

pub const Error = base.Error;
pub const Diagnostic = base.Diagnostic;

/// the .pez a chart came in. pec: a PEC chart, which a site may say without a package.
/// offset: written over the chart's own
pub const Package = struct {
    pec: bool = false,
    offset: ?f64 = null,
    /// the manifest's table
    info: json.Value = .nil,
    /// extra.json's text
    extra: ?[]const u8 = null,
    files: ?*const Files = null,
};

/// the package's other files: whether it has one, and one's bytes in the arena, null for none
pub const Files = struct {
    ctx: *anyopaque,
    has: *const fn (ctx: *anyopaque, name: []const u8) bool,
    read: *const fn (ctx: *anyopaque, name: []const u8, arena: Allocator) ?[]const u8,
};

/// the chart (RPE json) as an official chart with its extras: rpe.lua's convert, whole
pub fn convert(arena: Allocator, chart: json.Value, pkg: *const Package, diag: *Diagnostic) Error!phc.Chart {
    _ = .{ arena, chart, pkg, diag };
    @panic("unported");
}

/// library.lua's official: the BOM, PEC or "META" or an official chart passed through phc.parseJson,
/// then pkg.offset written over its offset
pub fn official(arena: Allocator, source: []const u8, pkg: *const Package, diag: *Diagnostic) Error!phc.Chart {
    _ = .{ arena, source, pkg, diag };
    @panic("unported");
}

/// the files the chart's extras name
pub fn names(arena: Allocator, chart: *const phc.Chart) Error![]const []const u8 {
    _ = .{ arena, chart };
    @panic("unported");
}

test {
    _ = clock;
    _ = curves;
    _ = speed;
    _ = bake;
    _ = notes;
    _ = text;
    _ = extra;
    _ = pec;
    _ = write;
}
