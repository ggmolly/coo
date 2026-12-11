//! one LZMA-style carry coder for .phc and replays, written once for both directions: an encoding call takes the
//! value and returns it, a decoding call ignores it and returns what it read
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Direction = enum { encode, decode };

const TOP: u32 = 1 << 24;
// the slowest a model adapts is 1 / (RATE_LIMIT + 2)
const RATE_LIMIT = 30;

/// bits: probability precision (16 for phc, 15 for replays). floor: the clamp [floor, 2^bits - floor], 0 for none
pub fn Model(comptime bits: u5, comptime floor: u16) type {
    return struct {
        // the probability of a 0, then how many bits moved it
        p: u16 = 1 << (bits - 1),
        n: u8 = 0,

        pub const BITS = bits;
        pub const FLOOR = floor;

        const ONE: u32 = 1 << bits;

        inline fn bound(m: *const @This(), range: u32) u32 {
            return (range >> bits) * m.p;
        }

        // the n-th bit moves the probability by 1 / (n + 2), so a model learns fast then settles. without branches,
        // as a bit that can't be guessed would make the cpu throw work away
        inline fn update(m: *@This(), b: u1) void {
            const p: u32 = m.p;
            const mask = 0 -% @as(u32, b);
            const delta = over(((ONE - p) & ~mask) | (p & mask), RECIPROCALS[m.n]);
            // delta negated for a 1
            const next = p +% ((delta ^ mask) -% mask);
            m.p = @intCast(if (floor == 0) next else std.math.clamp(next, floor, ONE - floor));
            m.n = @min(m.n + 1, RATE_LIMIT);
        }
    };
}

// x / (n + 2) as x * RECIPROCALS[n] >> 32, exact for any x <= 2^16
const RECIPROCALS = reciprocals: {
    var all: [RATE_LIMIT + 1]u64 = undefined;
    for (&all, 2..) |*r, rate| r.* = ((1 << 32) + @as(u64, rate) - 1) / rate;
    break :reciprocals all;
};

inline fn over(x: u32, r: u64) u32 {
    return @intCast(x * r >> 32);
}

// the range left by a bit: bound for a 0, range - bound for a 1
inline fn split(range: u32, bound: u32, mask: u32) u32 {
    return bound +% ((range -% bound -% bound) & mask);
}

pub fn Coder(comptime dir: Direction, comptime M: type) type {
    return switch (dir) {
        .encode => struct {
            out: *std.ArrayList(u8),
            gpa: Allocator,
            range: u32 = 0xFFFFFFFF,
            // low passes 32 bits on a carry, which the bytes held back (cache, then held - 1 of 0xff) take
            low: u64 = 0,
            held: u64 = 1,
            cache: u8 = 0,
            failed: bool = false,

            const Self = @This();

            pub fn init(out: *std.ArrayList(u8), gpa: Allocator) Self {
                return .{ .out = out, .gpa = gpa };
            }

            fn shift(self: *Self) void {
                if (self.low < 0xFF000000 or self.low >> 32 != 0) {
                    const carry: u8 = @truncate(self.low >> 32);
                    const held: usize = @intCast(self.held);
                    if (self.out.ensureUnusedCapacity(self.gpa, held)) {
                        self.out.appendAssumeCapacity(self.cache +% carry);
                        for (1..held) |_| self.out.appendAssumeCapacity(0xFF +% carry);
                    } else |_| self.failed = true;
                    self.held = 0;
                    self.cache = @truncate(self.low >> 24);
                }
                self.held += 1;
                self.low = (self.low & 0xFFFFFF) << 8;
            }

            inline fn normalize(self: *Self) void {
                while (self.range < TOP) {
                    self.range <<= 8;
                    self.shift();
                }
            }

            /// one adaptive bit, bound = (range >> bits) * p
            pub fn bit(self: *Self, noalias m: *M, b: u1) u1 {
                const bound = m.bound(self.range);
                const mask = 0 -% @as(u32, b);
                self.low += bound & mask;
                self.range = split(self.range, bound, mask);
                self.normalize();
                m.update(b);
                return b;
            }

            /// n raw bits, most significant first
            pub fn direct(self: *Self, n: u6, v: u64) u64 {
                var out: u64 = 0;
                var k = n;
                while (k > 0) {
                    k -= 1;
                    self.range >>= 1;
                    const b = v >> k & 1;
                    if (b != 0) self.low += self.range;
                    out = out * 2 + b;
                    self.normalize();
                }
                return out;
            }

            /// 5 shifts. an allocation that failed while coding is reported here
            pub fn finish(self: *Self) Allocator.Error!void {
                for (0..5) |_| self.shift();
                if (self.failed) return error.OutOfMemory;
            }
        },
        .decode => struct {
            data: []const u8,
            // counts the bytes asked for, those past the end too
            pos: usize = 0,
            range: u32 = 0xFFFFFFFF,
            code: u32 = 0,

            const Self = @This();

            /// reads 5 bytes, bytes past the end are 0
            pub fn init(data: []const u8) Self {
                var self: Self = .{ .data = data };
                for (0..5) |_| self.next();
                return self;
            }

            inline fn next(self: *Self) void {
                const byte = if (self.pos < self.data.len) self.data[self.pos] else 0;
                self.pos += 1;
                self.code = self.code << 8 | byte;
            }

            inline fn normalize(self: *Self) void {
                while (self.range < TOP) {
                    self.range <<= 8;
                    self.next();
                }
            }

            pub fn bit(self: *Self, noalias m: *M, _: u1) u1 {
                const bound = m.bound(self.range);
                const b = @intFromBool(self.code >= bound);
                const mask = 0 -% @as(u32, b);
                self.code -= bound & mask;
                self.range = split(self.range, bound, mask);
                self.normalize();
                m.update(b);
                return b;
            }

            pub fn direct(self: *Self, n: u6, _: u64) u64 {
                var out: u64 = 0;
                for (0..n) |_| {
                    self.range >>= 1;
                    const b = @intFromBool(self.code >= self.range);
                    if (b != 0) self.code -= self.range;
                    out = out * 2 + b;
                    self.normalize();
                }
                return out;
            }

            /// more than 8 bytes were read past the end (corrupt input)
            pub fn overrun(self: *const Self) bool {
                return self.pos > self.data.len + 8;
            }
        },
    };
}

/// the mantissa models of `residual` as one table, for a small `adaptive` (64 << adaptive models)
pub fn Mantissa(comptime M: type, comptime adaptive: u5) type {
    return struct {
        models: [64 << adaptive]M = @splat(.{}),

        pub inline fn at(self: *@This(), n: u6, m: u32) *M {
            return &self.models[@as(usize, n) << adaptive | m];
        }
    };
}

/// a signed integer: its bit length through a 6-level tree (nodes 1..63 of `tree`), a sign (tree[0]), `adaptive`
/// bits under the leading one through mant(n, m) (m starts at 1), the rest direct.
/// `coder` is a pointer to a `Coder`, `tree` a `*[64]M`, and `mant` anything with `fn at(mant, n: u6, m: u32) *M`:
/// n is the bit length (1 to 63), m the bits read so far under a leading 1 (1 <= m < 2^adaptive), and the model
/// it returns must stay the same for the same (n, m). `Mantissa` is the dense one. the least integer codes as 0
pub fn residual(coder: anytype, tree: anytype, comptime adaptive: u5, mant: anytype, v: i64) i64 {
    const a: u64 = @abs(v);
    // 64 for the least integer, which the tree's 6 bits turn into 0 as both references do
    const length: u6 = @truncate(64 - @as(u7, @clz(a)));
    var node: u32 = 1;
    comptime var k: u6 = 6;
    inline while (k > 0) {
        k -= 1;
        node = node * 2 + coder.bit(&tree[node], @truncate(length >> k));
    }
    const n: u6 = @intCast(node - 64);
    if (n == 0) return 0;
    const negative = coder.bit(&tree[0], @intFromBool(v < 0));
    const below = n - 1;
    const top: u6 = @min(adaptive, below);
    var m: u64 = 1;
    for (1..@as(usize, top) + 1) |i| {
        m = m * 2 + coder.bit(mant.at(n, @intCast(m)), @truncate(a >> (below - @as(u6, @intCast(i)))));
    }
    const rest = below - top;
    if (rest > 0) m = m << rest | coder.direct(rest, a);
    const value: i64 = @intCast(m);
    return if (negative == 1) -value else value;
}

// the mantissa models of a large `adaptive`, made when first asked for as replays do
fn Sparse(comptime M: type) type {
    return struct {
        models: std.AutoHashMapUnmanaged(u32, M) = .empty,

        fn at(self: *@This(), n: u6, m: u32) *M {
            const found = self.models.getOrPut(std.testing.allocator, @as(u32, n) << 16 | m) catch @panic("oom");
            if (!found.found_existing) found.value_ptr.* = .{};
            return found.value_ptr;
        }
    };
}

fn roundTrip(comptime M: type, comptime adaptive: u5, comptime Mant: type) !void {
    const gpa = std.testing.allocator;
    const Call = struct { kind: u2, n: u6, v: i64 };
    const State = struct {
        models: [8]M = @splat(.{}),
        tree: [64]M = @splat(.{}),
        mant: Mant = .{},

        fn run(state: *@This(), coder: anytype, call: Call) i64 {
            return switch (call.kind) {
                0 => coder.bit(&state.models[call.n], @intCast(call.v)),
                1 => @bitCast(coder.direct(call.n, @bitCast(call.v))),
                else => residual(coder, &state.tree, adaptive, &state.mant, call.v),
            };
        }
    };

    var prng: std.Random.DefaultPrng = .init(0x636f6f);
    const random = prng.random();
    var calls: [10_000]Call = undefined;
    for (&calls) |*call| {
        const kind = random.uintLessThan(u2, 3);
        const n: u6 = if (kind == 0) random.uintLessThan(u6, 8) else random.intRangeAtMost(u6, 1, 32);
        call.* = .{
            .kind = kind,
            .n = n,
            .v = switch (kind) {
                // bits lean to one side so the models leave even odds
                0 => @intFromBool(random.uintLessThan(u8, 8) <= n),
                1 => random.int(u32) >> @intCast(32 - @as(u7, n)),
                else => value: {
                    const size = random.int(u64) >> random.intRangeAtMost(u6, 23, 63);
                    break :value if (random.boolean()) -@as(i64, @intCast(size)) else @intCast(size);
                },
            },
        };
    }

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var writing: State = .{};
    defer if (Mant == Sparse(M)) writing.mant.models.deinit(gpa);
    var encoder: Coder(.encode, M) = .init(&out, gpa);
    for (calls) |call| try std.testing.expectEqual(call.v, writing.run(&encoder, call));
    try encoder.finish();

    var reading: State = .{};
    defer if (Mant == Sparse(M)) reading.mant.models.deinit(gpa);
    var decoder: Coder(.decode, M) = .init(out.items);
    for (calls) |call| try std.testing.expectEqual(call.v, reading.run(&decoder, .{ .kind = call.kind, .n = call.n, .v = 0 }));
    try std.testing.expect(!decoder.overrun());
}

test "what is encoded decodes to the same values" {
    try roundTrip(Model(16, 32), 2, Mantissa(Model(16, 32), 2));
    try roundTrip(Model(15, 0), 16, Sparse(Model(15, 0)));
}

test "a reciprocal divides as the division does" {
    for (RECIPROCALS, 2..) |r, rate| {
        for (0..(1 << 16) + 1) |x| try std.testing.expectEqual(x / rate, over(@intCast(x), r));
    }
}
