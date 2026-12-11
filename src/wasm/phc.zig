//! the wasm exports of phc
const std = @import("std");
const Allocator = std.mem.Allocator;
const phc = @import("phc");
const abi = @import("abi.zig");

/// leaves a decoded chart as coo_phc_decode gives it (abi.zig says the packing of the 4 slots)
pub fn give(chart: *const phc.Chart) u32 {
    return pack(chart) catch abi.refuse("out of memory");
}

fn pack(chart: *const phc.Chart) Allocator.Error!u32 {
    const arena = abi.arena();
    const blocks = chart.blocks orelse "";
    var notes: usize = 0;
    var events: usize = 0;
    for (chart.lines) |l| {
        notes += NOTE * (l.above.len + l.below.len);
        events += SPEED * l.speed.len + EVENT * (l.move.len + l.rotate.len + l.alpha.len);
    }
    const head = try arena.alloc(f64, HEAD + LINE * chart.lines.len);
    const note = try arena.alloc(f64, notes);
    const event = try arena.alloc(f32, events);
    head[0..HEAD].* = .{ @floatFromInt(chart.version), chart.offset, @floatFromInt(chart.lines.len), @floatFromInt(blocks.len) };
    var n: usize = 0;
    var e: usize = 0;
    for (chart.lines, 0..) |l, j| {
        head[HEAD + LINE * j ..][0..LINE].* = .{
            l.bpm,                      @floatFromInt(l.speed.len), @floatFromInt(l.above.len),  @floatFromInt(l.below.len),
            @floatFromInt(l.move.len), @floatFromInt(l.rotate.len), @floatFromInt(l.alpha.len),
        };
        for ([_][]const phc.Note{ l.above, l.below }) |list| for (list) |q| {
            note[n..][0..NOTE].* = .{ @floatFromInt(q.type), @floatFromInt(q.time), q.pos, q.hold, q.speed, q.fp };
            n += NOTE;
        };
        for (l.speed) |s| {
            event[e..][0..SPEED].* = .{ s.start, s.end, s.a, s.b };
            e += SPEED;
        }
        for ([_][]const phc.Event{ l.move, l.rotate, l.alpha }) |list| for (list) |s| {
            event[e..][0..EVENT].* = .{ s.start, s.end, s.a, s.b, s.a2, s.b2 };
            e += EVENT;
        };
    }
    abi.out(0, std.mem.sliceAsBytes(head));
    abi.out(1, std.mem.sliceAsBytes(note));
    abi.out(2, std.mem.sliceAsBytes(event));
    abi.out(3, if (chart.extras) |extras| try std.mem.concat(arena, u8, &.{ blocks, extras }) else blocks);
    return 0;
}

// how many numbers the head, a line of it, a note, a speed event and a line event take
const HEAD = 4;
const LINE = 7;
const NOTE = 6;
const SPEED = 4;
const EVENT = 6;

/// .phc bytes. the chart in the 4 slots, packed as abi.zig says
export fn coo_phc_decode(ptr: u32, len: u32) u32 {
    var diag: phc.Diagnostic = .{};
    const chart = phc.decode(abi.arena(), abi.input(ptr, len), &diag) catch |err| return abi.fail(err, &diag);
    return give(&chart);
}

// the numbers the wrapper packed, read in order: past their end or not a value of its kind is a bad chart
fn Numbers(comptime T: type) type {
    return struct {
        left: []align(1) const T,

        const Self = @This();

        fn of(ptr: u32, len: u32) error{Bad}!Self {
            if (len % @sizeOf(T) != 0) return error.Bad;
            return .{ .left = std.mem.bytesAsSlice(T, abi.input(ptr, len)) };
        }

        fn take(self: *Self, n: usize) error{Bad}![]align(1) const T {
            if (n > self.left.len) return error.Bad;
            defer self.left = self.left[n..];
            return self.left[0..n];
        }
    };
}

// phc.c's read_f32 and read_int
fn float(x: f64) error{Bad}!f32 {
    const f: f32 = @floatCast(x);
    return if (std.math.isFinite(f)) f else error.Bad;
}

fn int(x: f64) error{Bad}!i64 {
    return if (x == @floor(x) and @abs(x) <= 9007199254740992.0) @trunc(x) else error.Bad;
}

const Unpacker = struct {
    arena: Allocator,
    head: Numbers(f64),
    note: Numbers(f64),
    event: Numbers(f32),
    // lines and list items so far
    items: usize = 0,

    fn count(u: *Unpacker, x: f64) error{Bad}!usize {
        if (!(x >= 0 and x <= phc.MAX_COUNT)) return error.Bad;
        u.items += @trunc(x);
        return if (u.items > phc.MAX_COUNT) error.Bad else @trunc(x);
    }

    fn notes(u: *Unpacker, n: f64) error{ Bad, OutOfMemory }![]phc.Note {
        const from = try u.note.take(NOTE * try u.count(n));
        const list = try u.arena.alloc(phc.Note, from.len / NOTE);
        for (list, 0..) |*q, i| {
            const v = from[NOTE * i ..][0..NOTE];
            const kind = try int(v[0]);
            if (kind < 1 or kind > 4) return error.Bad;
            q.* = .{ .type = @intCast(kind), .time = try int(v[1]), .pos = try float(v[2]), .hold = try float(v[3]), .speed = try float(v[4]), .fp = try float(v[5]) };
        }
        return list;
    }

    // `width` values then the event's shape
    fn events(u: *Unpacker, n: f64, comptime width: usize) error{ Bad, OutOfMemory }![]phc.Event {
        const from = try u.event.take((width + 1) * try u.count(n));
        const list = try u.arena.alloc(phc.Event, from.len / (width + 1));
        for (list, 0..) |*e, i| {
            const v = from[(width + 1) * i ..][0 .. width + 1];
            for (v) |x| if (!std.math.isFinite(x)) return error.Bad;
            e.* = .{ .start = v[0], .end = v[1], .a = v[2], .b = v[3], .a2 = 0, .b2 = 0, .shape = @intFromBool(v[width] != 0) };
            if (width == EVENT) {
                e.a2 = v[4];
                e.b2 = v[5];
            }
        }
        return list;
    }

    fn chart(u: *Unpacker) error{ Bad, OutOfMemory }!phc.Chart {
        const top = try u.head.take(HEAD + 1);
        const shape = try int(top[3]);
        if (shape < 0 or shape > 2) return error.Bad;
        const lines = try u.arena.alloc(phc.Line, try u.count(top[2]));
        for (lines) |*l| {
            const v = try u.head.take(LINE + 4);
            l.* = .{
                .bpm = try float(v[0]),
                .speed = try u.events(v[1], SPEED),
                .above = try u.notes(v[2]),
                .below = try u.notes(v[3]),
                .move = try u.events(v[4], EVENT),
                .rotate = try u.events(v[5], EVENT),
                .alpha = try u.events(v[6], EVENT),
                .counted = v[7] != 0,
                .counts = .{ try int(v[8]), try int(v[9]), try int(v[10]) },
            };
        }
        return .{ .version = try int(top[0]), .offset = try float(top[1]), .lines = lines, .shape = @intCast(shape), .notes = try int(top[4]), .blocks = null, .extras = null };
    }
};

/// a chart packed as abi.zig says, its block areas' text and its extras' text (length 0 for none).
/// slot 0: the .phc bytes
export fn coo_phc_encode(head: u32, head_len: u32, note: u32, note_len: u32, event: u32, event_len: u32, blocks: u32, blocks_len: u32, extras: u32, extras_len: u32) u32 {
    const arena = abi.arena();
    var chart = unpack(arena, head, head_len, note, note_len, event, event_len) catch |err| switch (err) {
        error.Bad => return abi.refuse("bad chart"),
        error.OutOfMemory => return abi.refuse("out of memory"),
    };
    if (blocks_len != 0) chart.blocks = abi.input(blocks, blocks_len);
    if (extras_len != 0) chart.extras = abi.input(extras, extras_len);
    var out: std.ArrayList(u8) = .empty;
    phc.encode(arena, &chart, &out) catch return abi.refuse("out of memory");
    abi.out(0, out.items);
    return 0;
}

fn unpack(arena: Allocator, head: u32, head_len: u32, note: u32, note_len: u32, event: u32, event_len: u32) error{ Bad, OutOfMemory }!phc.Chart {
    var unpacker: Unpacker = .{ .arena = arena, .head = try .of(head, head_len), .note = try .of(note, note_len), .event = try .of(event, event_len) };
    return unpacker.chart();
}
