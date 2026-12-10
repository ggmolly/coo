//! PEC text read into the tree of an RPE chart, as pec.lua builds it
const std = @import("std");
const base = @import("base");
const json = base.json;

pub const Error = base.Error;
pub const Diagnostic = base.Diagnostic;

/// errors: pec.lua's messages
pub fn parse(arena: std.mem.Allocator, text: []const u8, diag: *Diagnostic) Error!json.Value {
    _ = .{ arena, text, diag };
    @panic("unported");
}
