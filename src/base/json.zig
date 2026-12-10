//! the reader of mod/phigrospp/lua/net.lua (parse), same leniency
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

pub const Value = union(enum) { nil, bool: bool, int: i64, float: f64, string: []const u8, list: []const Value, map: Map };

pub const Map = struct {
    keys: []const []const u8,
    values: []const Value,

    /// .nil when absent, the last of duplicate keys
    pub fn get(self: Map, key: []const u8) Value {
        _ = .{ self, key };
        @panic("unported");
    }
};

pub fn parse(arena: Allocator, text: []const u8) error{ Json, OutOfMemory }!Value {
    _ = .{ arena, text };
    @panic("unported");
}

/// int or float as f64, null otherwise
pub fn number(v: Value) ?f64 {
    _ = v;
    @panic("unported");
}

/// lua arithmetic: a number, or a string tonumber() reads
pub fn arith(v: Value) ?f64 {
    _ = v;
    @panic("unported");
}

/// ipairs: a list up to its first nil, empty for anything else
pub fn items(v: Value) []const Value {
    _ = v;
    @panic("unported");
}

/// a JSON string, JSON.stringify's escapes
pub fn string(w: *Writer, text: []const u8) Writer.Error!void {
    _ = .{ w, text };
    @panic("unported");
}
