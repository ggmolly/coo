//! one LZMA-style carry coder for .phc and replays, written once for both directions: an encoding call takes the
//! value and returns it, a decoding call ignores it and returns what it read
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");

pub const Direction = enum { encode, decode };

/// bits: probability precision (16 for phc, 15 for replays). floor: the clamp [floor, 2^bits - floor], 0 for none
pub fn Model(comptime bits: u5, comptime floor: u16) type {
    return struct {
        p: u16 = 1 << (bits - 1),
        n: u8 = 0,

        pub const BITS = bits;
        pub const FLOOR = floor;
    };
}

pub fn Coder(comptime dir: Direction, comptime M: type) type {
    return switch (dir) {
        .encode => struct {
            const Self = @This();

            pub fn init(out: *std.ArrayList(u8), gpa: Allocator) Self {
                _ = .{ out, gpa };
                @panic("unported");
            }

            /// one adaptive bit, bound = (range >> bits) * p
            pub fn bit(self: *Self, m: *M, b: u1) u1 {
                _ = .{ self, m, b };
                @panic("unported");
            }

            /// n raw bits, most significant first
            pub fn direct(self: *Self, n: u6, v: u64) u64 {
                _ = .{ self, n, v };
                @panic("unported");
            }

            /// 5 shifts. an allocation that failed while coding is reported here
            pub fn finish(self: *Self) Allocator.Error!void {
                _ = self;
                @panic("unported");
            }
        },
        .decode => struct {
            const Self = @This();

            /// reads 5 bytes, bytes past the end are 0
            pub fn init(data: []const u8) Self {
                _ = data;
                @panic("unported");
            }

            pub fn bit(self: *Self, m: *M, b: u1) u1 {
                _ = .{ self, m, b };
                @panic("unported");
            }

            pub fn direct(self: *Self, n: u6, v: u64) u64 {
                _ = .{ self, n, v };
                @panic("unported");
            }

            /// more than 8 bytes were read past the end (corrupt input)
            pub fn overrun(self: *const Self) bool {
                _ = self;
                @panic("unported");
            }
        },
    };
}

/// a signed integer: its bit length through a 6-level tree (nodes 1..63 of `tree`), a sign (tree[0]), `adaptive`
/// bits under the leading one through mant(n, m) (m starts at 1), the rest direct
pub fn residual(coder: anytype, tree: anytype, comptime adaptive: u5, mant: anytype, v: i64) i64 {
    _ = .{ coder, tree, adaptive, mant, v };
    @panic("unported");
}
