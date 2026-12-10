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

// the header as json. a float that is not finite is null, a text that is not UTF-8 is refused
fn json(head: *const replay.Header, diag: *base.Diagnostic) base.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(abi.arena());
    const w = &out.writer;
    inline for (headers.NAMES, 0..) |name, i| {
        const value = @field(head, name);
        w.writeAll((if (i == 0) "{\"" else ",\"") ++ name ++ "\":") catch return error.OutOfMemory;
        (switch (@TypeOf(value)) {
            []const u8 => text: {
                if (!std.unicode.utf8ValidateSlice(value)) return diag.refuse(replay.MALFORMED);
                break :text base.json.string(w, value);
            },
            f32, f64 => base.fmt.shortest(w, value),
            else => base.fmt.int(w, value),
        }) catch return error.OutOfMemory;
    }
    w.writeByte('}') catch return error.OutOfMemory;
    return out.written();
}

/// replay bytes. slot 0: the header as json
export fn coo_replay_header(ptr: u32, len: u32) u32 {
    var diag: base.Diagnostic = .{};
    const head = replay.header(abi.arena(), abi.input(ptr, len), &diag) catch |err| return abi.fail(err, &diag);
    abi.out(0, json(&head, &diag) catch |err| return abi.fail(err, &diag));
    return 0;
}

/// replay bytes, `signed` not 0 when they end with an upload's 96 bytes. slot 0: the header as json,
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

// the header's json object as headers.gather's source. json has no NaN: null is one for a float
const Object = struct {
    map: base.json.Map,

    pub fn get(self: Object, comptime name: [:0]const u8) headers.Given {
        const T = @FieldType(replay.Header, name);
        return switch (self.map.get(name)) {
            .int => |v| .{ .int = v },
            .float => |v| .{ .float = v },
            .string => |v| .{ .text = v },
            .nil => if (T == f32 or T == f64) .{ .float = std.math.nan(f64) } else .{ .other = "nil" },
            .bool => .{ .other = "boolean" },
            .list, .map => .{ .other = "table" },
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

/// the header as json, Frame[] and Touch[] packed as coo_replay_decode leaves them. slot 0: the replay bytes
export fn coo_replay_encode(header_ptr: u32, header_len: u32, frames_ptr: u32, frames_len: u32, touches_ptr: u32, touches_len: u32) u32 {
    const arena = abi.arena();
    var diag: base.Diagnostic = .{};
    const tree = base.json.parse(arena, abi.input(header_ptr, header_len)) catch return abi.refuse(replay.MALFORMED);
    if (tree != .map) return abi.refuse(replay.MALFORMED);
    const head = headers.gather(arena, Object{ .map = tree.map }, &diag) catch |err| return abi.fail(err, &diag);
    const frames = structs(replay.Frame, frames_ptr, frames_len) orelse return abi.refuse(replay.MALFORMED);
    const touches = structs(replay.Touch, touches_ptr, touches_len) orelse return abi.refuse(replay.MALFORMED);
    // a byte js wrote is not a bool
    for (frames) |*frame| frame.still = false;
    var out: std.ArrayList(u8) = .empty;
    replay.encode(arena, &.{ .header = head, .frames = frames, .touches = touches, .clocks = null, .events = &.{} }, &out, &diag) catch |err|
        return abi.fail(err, &diag);
    abi.out(0, out.items);
    return 0;
}
