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

        inline fn bound(p: u32, range: u32) u32 {
            return (range >> bits) * p;
        }

        // the n-th bit moves the probability by 1 / (n + 2), so a model learns fast then settles. x, the odds of
        // the other bit, shrinks the same way for both bits and the clamp only ever stops it at the floor
        inline fn update(m: *@This(), p: u32, b: u1) void {
            const x = if (b == 1) p else ONE - p;
            const y = @max(x - over(x, RECIPROCALS[m.n]), floor);
            m.p = @intCast(if (b == 1) y else ONE - y);
            m.n += @intFromBool(m.n < RATE_LIMIT);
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

pub fn Coder(comptime dir: Direction, comptime M: type) type {
    return switch (dir) {
        .encode => struct {
            out: *std.ArrayList(u8),
            gpa: Allocator,
            range: u32 = 0xFFFFFFFF,
            // a carry passes 32 bits, the bytes written take it
            low: u64 = 0,
            failed: bool = false,

            const Self = @This();

            /// the first byte is always 0
            pub fn init(out: *std.ArrayList(u8), gpa: Allocator) Self {
                var self: Self = .{ .out = out, .gpa = gpa };
                self.shift();
                return self;
            }

            inline fn shift(self: *Self) void {
                // a carry adds one to the bytes written, turning those of 0xff to 0
                if (self.low >> 32 != 0 and !self.failed) {
                    const items = self.out.items;
                    var i = items.len - 1;
                    while (items[i] == 0xFF) : (i -= 1) items[i] = 0;
                    items[i] += 1;
                }
                self.out.append(self.gpa, @truncate(self.low >> 24)) catch {
                    self.failed = true;
                };
                self.low = (self.low & 0xFFFFFF) << 8;
            }

            inline fn normalize(self: *Self) void {
                while (self.range < TOP) {
                    @branchHint(.unlikely);
                    self.range <<= 8;
                    self.shift();
                }
            }

            /// one adaptive bit, bound = (range >> bits) * p
            pub inline fn bit(self: *Self, noalias m: *M, b: u1) u1 {
                return self.bitOf(m, m.p, b);
            }

            /// `bit` with m.p read already
            pub inline fn bitOf(self: *Self, noalias m: *M, p: u32, b: u1) u1 {
                const bound = M.bound(p, self.range);
                // the update in each branch knows its bit
                if (b == 1) {
                    self.low += bound;
                    self.range -= bound;
                    m.update(p, 1);
                } else {
                    self.range = bound;
                    m.update(p, 0);
                }
                self.normalize();
                return b;
            }

            /// n raw bits, most significant first
            pub fn direct(self: *Self, n: u6, v: u64) u64 {
                var k = n;
                while (k > 0) {
                    k -= 1;
                    self.range >>= 1;
                    self.low += self.range & -%@as(u32, @truncate(v >> k & 1));
                    // a halved range is 2^23 at least: one shift brings it back
                    if (self.range < TOP) {
                        self.range <<= 8;
                        self.shift();
                    }
                }
                return v & (@as(u64, 1) << n) - 1;
            }

            /// 4 shifts, as LZMA's 5 that keep the last byte back. an allocation that failed while coding is
            /// reported here
            pub fn finish(self: *Self) Allocator.Error!void {
                for (0..4) |_| self.shift();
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

            pub inline fn bit(self: *Self, noalias m: *M, b: u1) u1 {
                return self.bitOf(m, m.p, b);
            }

            pub inline fn bitOf(self: *Self, noalias m: *M, p: u32, _: u1) u1 {
                const bound = M.bound(p, self.range);
                const b = @intFromBool(self.code >= bound);
                self.code -= if (b == 1) bound else 0;
                self.range = if (b == 1) self.range - bound else bound;
                self.normalize();
                m.update(p, b);
                return b;
            }

            pub fn direct(self: *Self, n: u6, _: u64) u64 {
                var out: u64 = 0;
                for (0..n) |_| {
                    self.range >>= 1;
                    const b: u32 = @intFromBool(self.code >= self.range);
                    self.code -= self.range & -%b;
                    out = out * 2 + b;
                    if (self.range < TOP) {
                        self.range <<= 8;
                        self.next();
                    }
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

        pub inline fn kids(self: *@This(), n: u6, m: u32) *[2]M {
            return self.models[@as(usize, n) << adaptive | 2 * m ..][0..2];
        }
    };
}

/// a signed integer: its bit length through a 6-level tree (nodes 1..63 of `tree`), a sign (tree[0]), `adaptive`
/// bits under the leading one, the rest direct. `coder` is a pointer to a `Coder`, `tree` a `*[64]M`, and `mant`
/// anything with `fn kids(mant, n: u6, m: u32) *[2]M`: the models of the bits after m and its next bit, m the
/// bits read so far under a leading 1 (0 is before it, whose kids[1] codes nothing yet) and n the bit length (1 to
/// 63). kids(n, m) is asked for m = 0 then each m the last one with a bit more, and must give the same models for
/// the same (n, m). `Mantissa` is the dense one. the least integer codes as 0
pub fn residual(coder: anytype, tree: anytype, comptime adaptive: u5, mant: anytype, v: i64) i64 {
    // the coder's state held in registers: through the pointer, every model store would reload it
    var local = coder.*;
    defer coder.* = local;
    const rc = &local;
    // a decoder knows a bit only once it's read: the models that bit picks between are read before it
    const decoding = @hasField(@TypeOf(local), "code");
    const a: u64 = @abs(v);
    // 64 for the least integer, which the tree's 6 bits turn into 0 as both references do
    const length: u6 = @truncate(64 - @as(u7, @clz(a)));
    var node: u32 = 1;
    var p: u32 = tree[1].p;
    comptime var k: u6 = 6;
    inline while (k > 0) {
        k -= 1;
        // both children's probabilities are read before the bit that picks one is known
        const children: [2]u32 = if (decoding and k > 0) .{ tree[node * 2].p, tree[node * 2 + 1].p } else undefined;
        const b = rc.bitOf(&tree[node], p, @truncate(length >> k));
        node = node * 2 + b;
        if (k > 0) p = if (!decoding) tree[node].p else if (b == 1) children[1] else children[0];
    }
    const n: u6 = @intCast(node - 64);
    if (n == 0) return 0;
    const negative = rc.bit(&tree[0], @intFromBool(v < 0));
    const below = n - 1;
    const top: u6 = @min(adaptive, below);
    var m: u64 = 1;
    if (top > 0) {
        var model = &mant.kids(n, 0)[1];
        p = model.p;
        // unrolled: a runtime loop spills its state on every bit
        inline for (1..@as(usize, adaptive) + 1) |i| {
            if (i > top) break;
            const last = i == top;
            const kids = if (last) undefined else mant.kids(n, @intCast(m));
            const pair: [2]u32 = if (decoding and !last) .{ kids[0].p, kids[1].p } else undefined;
            const b = rc.bitOf(model, p, @truncate(a >> (below - @as(u6, @intCast(i)))));
            m = m * 2 + b;
            if (last) break;
            model = &kids[b];
            p = if (!decoding) model.p else if (b == 1) pair[1] else pair[0];
        }
    }
    const rest = below - top;
    if (rest > 0) m = m << rest | rc.direct(rest, a);
    const value: i64 = @intCast(m);
    return if (negative == 1) -value else value;
}

// the mantissa models of a large `adaptive`, made when first asked for as replays do
fn Sparse(comptime M: type) type {
    return struct {
        // boxed: a pair stays where it is while others are made
        models: std.AutoHashMapUnmanaged(u32, *[2]M) = .empty,

        fn kids(self: *@This(), n: u6, m: u32) *[2]M {
            const gpa = std.testing.allocator;
            const found = self.models.getOrPut(gpa, @as(u32, n) << 16 | m) catch @panic("oom");
            if (!found.found_existing) {
                found.value_ptr.* = gpa.create([2]M) catch @panic("oom");
                found.value_ptr.*.* = @splat(.{});
            }
            return found.value_ptr.*;
        }

        fn deinit(self: *@This()) void {
            var pairs = self.models.valueIterator();
            while (pairs.next()) |pair| std.testing.allocator.destroy(pair.*);
            self.models.deinit(std.testing.allocator);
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
    defer if (Mant == Sparse(M)) writing.mant.deinit();
    var encoder: Coder(.encode, M) = .init(&out, gpa);
    for (calls) |call| try std.testing.expectEqual(call.v, writing.run(&encoder, call));
    try encoder.finish();

    var reading: State = .{};
    defer if (Mant == Sparse(M)) reading.mant.deinit();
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
