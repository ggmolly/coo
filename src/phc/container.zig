//! the file around the model: a mode byte, LEB128 lengths, and the deflated text modes 5 and 6 add (phc.c's decode,
//! wrap and l_tophc)
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const flate = std.compress.flate;
const rangecoder = @import("rangecoder");
const phc = @import("root.zig");
const model = @import("model.zig");

const BROKEN = "broken .phc file";

fn varint(data: []const u8, at: *usize) u64 {
    var n: u64 = 0;
    var shift: u7 = 0;
    while (at.* < data.len and shift < 64) : (shift += 7) {
        const b = data[at.*];
        at.* += 1;
        n |= @as(u64, b & 0x7f) << @intCast(shift);
        if (b < 0x80) break;
    }
    return n;
}

fn putVarint(gpa: Allocator, out: *std.ArrayList(u8), at: usize, length: usize) Allocator.Error!void {
    var buffer: [10]u8 = undefined;
    var used: usize = 0;
    var n = length;
    while (n > 127) : (n >>= 7) {
        buffer[used] = @as(u8, @truncate(n & 0x7f)) | 0x80;
        used += 1;
    }
    buffer[used] = @truncate(n);
    try out.insertSlice(gpa, at, buffer[0 .. used + 1]);
}

// a deflated text, which says its size first: the text may be shorter than it says (tinf gives what it wrote), never
// longer. with a window of its own the decompressor fills it, and `stream` only copies out of it up to our limit
fn inflated(arena: Allocator, data: []const u8, from: usize, diag: *phc.Diagnostic) phc.Error![]const u8 {
    var at = from;
    const said = varint(data, &at);
    if (said > phc.MAX_TAIL) return diag.refuse(BROKEN);
    const size: u32 = @intCast(said);
    var in: std.Io.Reader = .fixed(data[at..]);
    var inflate: flate.Decompress = .init(&in, .raw, try arena.alloc(u8, flate.max_window_len));
    var text: Writer.Allocating = .init(arena);
    var left: u64 = @as(u64, size) + 1;
    while (left > 0) {
        left -= inflate.reader.stream(&text.writer, .limited64(left)) catch |err| switch (err) {
            error.EndOfStream => return text.written(),
            error.WriteFailed => return error.OutOfMemory,
            error.ReadFailed => break,
        };
    }
    return diag.refuse(BROKEN);
}

/// modes 2 and 4 carry a patch that only restores how some numbers were written in the raw text, the values don't
/// need it. modes 5 and 6 are another mode's chart then a deflated text: its block areas (5) or its extras (6)
pub fn decode(arena: Allocator, data: []const u8, diag: *phc.Diagnostic) phc.Error!phc.Chart {
    const mode: i32 = if (data.len > 0) data[0] else -1;
    var at: usize = 1;
    var length: u64 = data.len -| 1;
    if (mode == 5 or mode == 6) {
        length = varint(data, &at);
        if (length > data.len - at or length == 0 or data[at] >= mode) return diag.refuse(BROKEN);
        const inner: usize = @intCast(length);
        var chart = try decode(arena, data[at..][0..inner], diag);
        const text = try inflated(arena, data, at + inner, diag);
        if (mode == 5) chart.blocks = text else chart.extras = text;
        return chart;
    }
    if (mode == 2 or mode == 4) {
        length = @min(varint(data, &at), data.len - at);
    } else if (mode != 1 and mode != 3) {
        return diag.refusef(arena, "unsupported .phc mode {d}", .{mode});
    }
    const models = try arena.alloc(model.M, model.MODELS);
    @memset(models, .{});
    var coder: rangecoder.Coder(.decode, model.M) = .init(data[at..][0..@intCast(length)]);
    var chart: phc.Chart = .{ .version = 0, .shape = 0, .notes = 0, .offset = 0, .lines = &.{}, .blocks = null, .extras = null };
    model.chart(&coder, &chart, models, arena) catch |err| switch (err) {
        error.Broken => return diag.refuse(BROKEN),
        error.OutOfMemory => |oom| return oom,
    };
    return chart;
}

// the file of `mode`: its inner file with its length, then the text's length and the text deflated
fn wrap(gpa: Allocator, chart: *const phc.Chart, mode: u8, text: []const u8, out: *std.ArrayList(u8)) Allocator.Error!void {
    try out.append(gpa, mode);
    const at = out.items.len;
    try write(gpa, chart, mode - 1, out);
    try putVarint(gpa, out, at, out.items.len - at);
    try putVarint(gpa, out, out.items.len, text.len);

    const Deflate = struct { state: flate.Compress, window: [flate.max_window_len]u8 };
    const deflate = try gpa.create(Deflate);
    defer gpa.destroy(deflate);
    try out.ensureUnusedCapacity(gpa, 64);
    var packed_text: Writer.Allocating = .fromArrayList(gpa, out);
    defer out.* = packed_text.toArrayList();
    deflate.state = flate.Compress.init(&packed_text.writer, &deflate.window, .raw, .default) catch return error.OutOfMemory;
    deflate.state.writer.writeAll(text) catch return error.OutOfMemory;
    deflate.state.finish() catch return error.OutOfMemory;
}

// mode 6 when `top` allows it and the chart has extras, else 5 when it has block areas, else 1
fn write(gpa: Allocator, chart: *const phc.Chart, top: u8, out: *std.ArrayList(u8)) Allocator.Error!void {
    if (top >= 6) if (chart.extras) |extras| return wrap(gpa, chart, 6, extras, out);
    if (top >= 5) if (chart.blocks) |blocks| return wrap(gpa, chart, 5, blocks, out);
    try out.append(gpa, 1);
    const models = try gpa.alloc(model.M, model.MODELS);
    defer gpa.free(models);
    @memset(models, .{});
    var coder: rangecoder.Coder(.encode, model.M) = .init(out, gpa);
    model.chart(&coder, chart, models, gpa) catch |err| switch (err) {
        error.Broken => unreachable,
        error.OutOfMemory => |oom| return oom,
    };
    try coder.finish();
}

pub fn encode(gpa: Allocator, chart: *const phc.Chart, out: *std.ArrayList(u8)) Allocator.Error!void {
    return write(gpa, chart, 6, out);
}
