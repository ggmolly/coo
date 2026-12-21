//! the wasm exports of replay
const std = @import("std");
const abi = @import("abi.zig");
const base = @import("base");
const replay = @import("replay");
const headers = replay.headers;

// what ts/replay.ts reads and writes by offset
comptime {
    const layouts = .{
        .{ replay.Frame, 16, .{ .t = 0, .dt = 4, .first = 8, .count = 12, .still = 14 } },
        .{ replay.Touch, 24, .{ .x = 0, .y = 8, .id = 16, .phase = 20 } },
        .{ replay.Clocks, 40, .{ .mono = 0, .dsp = 8, .udt = 16, .scale = 20, .real = 24, .music = 28, .focus = 32 } },
    };
    for (layouts) |layout| {
        std.debug.assert(@sizeOf(layout[0]) == layout[1]);
        for (std.meta.fieldNames(@TypeOf(layout[2]))) |name| std.debug.assert(@offsetOf(layout[0], name) == @field(layout[2], name));
    }
}

fn isFloat(comptime name: []const u8) bool {
    const T = @FieldType(replay.Header, name);
    return T == f32 or T == f64;
}

// where a float of the header sits in the f64 list before the json
fn floatAt(comptime name: []const u8) usize {
    var at: usize = 0;
    for (headers.NAMES) |other| {
        if (std.mem.eql(u8, other, name)) return at;
        if (isFloat(other)) at += 8;
    }
    unreachable;
}

// json loses -0 and the infinities: the header's floats cross as f64 (little-endian, in their order) before it
const FLOATS = floats: {
    var size: usize = 0;
    for (headers.NAMES) |name| if (isFloat(name)) {
        size += 8;
    };
    break :floats size;
};

/// the header's floats then the rest of it as json. a text that is not UTF-8 is refused
pub fn json(head: *const replay.Header, diag: *base.Diagnostic) base.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(abi.arena());
    const w = &out.writer;
    inline for (headers.NAMES) |name| if (comptime isFloat(name)) {
        const bits: u64 = @bitCast(@as(f64, @field(head, name)));
        w.writeAll(&std.mem.toBytes(std.mem.nativeToLittle(u64, bits))) catch return error.OutOfMemory;
    };
    inline for (headers.NAMES, 0..) |name, i| if (comptime !isFloat(name)) {
        const value = @field(head, name);
        w.writeAll((if (i == 0) "{\"" else ",\"") ++ name ++ "\":") catch return error.OutOfMemory;
        (if (@TypeOf(value) == []const u8) text: {
            if (!std.unicode.utf8ValidateSlice(value)) return diag.refuse(replay.MALFORMED);
            break :text std.json.Stringify.encodeJsonString(value, .{}, w);
        } else w.print("{d}", .{value})) catch return error.OutOfMemory;
    };
    w.writeByte('}') catch return error.OutOfMemory;
    return out.written();
}

/// replay bytes. slot 0: the header, as `json` writes it
export fn coo_replay_header(ptr: u32, len: u32) u32 {
    var diag: base.Diagnostic = .{};
    const head = replay.header(abi.arena(), abi.input(ptr, len), &diag) catch |err| return abi.fail(err, &diag);
    abi.out(0, json(&head, &diag) catch |err| return abi.fail(err, &diag));
    return 0;
}

/// replay bytes, `signed` not 0 when they end with an upload's 96 bytes. slot 0: the header, as `json` writes it,
/// slot 1: Frame[], slot 2: Touch[], slot 3: Clocks[] (packed, little-endian, replay's extern structs)
export fn coo_replay_decode(ptr: u32, len: u32, signed: u32) u32 {
    var diag: base.Diagnostic = .{};
    const data = abi.input(ptr, if (signed != 0) len -| replay.SIGNED else len);
    const play = replay.decode(abi.arena(), data, &diag) catch |err| return abi.fail(err, &diag);
    abi.out(0, json(&play.header, &diag) catch |err| return abi.fail(err, &diag));
    abi.out(1, std.mem.sliceAsBytes(play.frames));
    abi.out(2, std.mem.sliceAsBytes(play.touches));
    abi.out(3, std.mem.sliceAsBytes(play.clocks.?));
    return 0;
}

/// replay bytes with an upload's 96 bytes. slot 0: the replay without them, as replay.strip leaves it
export fn coo_replay_public(ptr: u32, len: u32) u32 {
    const arena = abi.arena();
    var diag: base.Diagnostic = .{};
    var play = replay.decode(arena, abi.input(ptr, len -| replay.SIGNED), &diag) catch |err| return abi.fail(err, &diag);
    replay.strip(&play, &diag) catch |err| return abi.fail(err, &diag);
    var out: std.ArrayList(u8) = .empty;
    replay.encode(arena, &play, &out, &diag) catch |err| return abi.fail(err, &diag);
    abi.out(0, out.items);
    return 0;
}

// the header as `json` writes it, as headers.gather's source
const Object = struct {
    floats: []const u8,
    map: base.Value,

    pub fn get(self: Object, comptime name: [:0]const u8) headers.Given {
        if (comptime isFloat(name))
            return .{ .float = @bitCast(std.mem.readInt(u64, self.floats[comptime floatAt(name)..][0..8], .little)) };
        const v = base.get(self.map, name);
        return switch (v) {
            .integer => |x| .{ .int = x },
            .float, .number_string => .{ .float = base.number(v).? },
            .string => |x| .{ .text = x },
            .null => .{ .other = "nil" },
            .bool => .{ .other = "boolean" },
            .array, .object => .{ .other = "table" },
        };
    }
};

// packed structs js wrote, copied where they are aligned
fn structs(comptime T: type, ptr: u32, len: u32) ?[]T {
    if (len % @sizeOf(T) != 0) return null;
    const all = abi.arena().alloc(T, len / @sizeOf(T)) catch return null;
    @memcpy(std.mem.sliceAsBytes(all), abi.input(ptr, len));
    return all;
}

/// the header as `json` writes it, Frame[], Touch[] and Clocks[] packed as coo_replay_decode leaves them, no clocks
/// for clocks as predicted from the delta times. slot 0: the replay bytes
export fn coo_replay_encode(header_ptr: u32, header_len: u32, frames_ptr: u32, frames_len: u32, touches_ptr: u32, touches_len: u32, clocks_ptr: u32, clocks_len: u32) u32 {
    const arena = abi.arena();
    var diag: base.Diagnostic = .{};
    const given = abi.input(header_ptr, header_len);
    if (given.len < FLOATS) return abi.refuse(replay.MALFORMED);
    const tree = base.parse(arena, given[FLOATS..]) catch return abi.refuse(replay.MALFORMED);
    if (tree != .object) return abi.refuse(replay.MALFORMED);
    const head = headers.gather(arena, Object{ .floats = given[0..FLOATS], .map = tree }, &diag) catch |err| return abi.fail(err, &diag);
    const frames = structs(replay.Frame, frames_ptr, frames_len) orelse return abi.refuse(replay.MALFORMED);
    const touches = structs(replay.Touch, touches_ptr, touches_len) orelse return abi.refuse(replay.MALFORMED);
    const clocks = if (clocks_len == 0) null else structs(replay.Clocks, clocks_ptr, clocks_len) orelse return abi.refuse(replay.MALFORMED);
    if (clocks) |all| if (all.len != frames.len) return abi.refuse(replay.MALFORMED);
    // a byte js wrote is not a bool
    for (frames) |*frame| frame.still = false;
    var out: std.ArrayList(u8) = .empty;
    replay.encodeAs(arena, &.{ .header = head, .frames = frames, .touches = touches, .clocks = clocks, .events = &.{} }, head.version, &out, &diag) catch |err|
        return abi.fail(err, &diag);
    abi.out(0, out.items);
    return 0;
}
