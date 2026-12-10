//! what every package shares: exact numbers, C's number formatting, one libm and the game's json reader
const std = @import("std");

pub const num = @import("num.zig");
pub const fmt = @import("fmt.zig");
pub const libm = @import("libm.zig");
pub const json = @import("json.zig");

pub const Error = error{ Refused, OutOfMemory };

/// why a call returned error.Refused, in the words the player or a log reads
pub const Diagnostic = struct {
    message: []const u8 = "",

    pub fn refuse(self: *Diagnostic, message: []const u8) Error {
        self.message = message;
        return error.Refused;
    }

    pub fn refusef(self: *Diagnostic, arena: std.mem.Allocator, comptime format: []const u8, args: anytype) Error {
        return self.refuse(try arena.print(format, args));
    }
};

test {
    _ = num;
    _ = fmt;
    _ = libm;
    _ = json;
}
