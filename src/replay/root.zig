//! the replay file ("PIGEON", versions 5 to 8) and the recorder a play feeds
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");

pub const headers = @import("header.zig");
pub const frames = @import("frames.zig");

pub const Error = base.Error;
pub const Diagnostic = base.Diagnostic;

pub const Header = struct {
    version: u8,
    id: []const u8,
    difficulty: []const u8,
    width: u16,
    height: u16,
    date: i64,
    score: i32,
    accuracy: f32,
    maxcombo: u16,
    perfect: u16,
    good: u16,
    bad: u16,
    miss: u16,
    early: u16,
    late: u16,
    duration: f32,
    game: u32,
    phigrospp: []const u8,
    device: []const u8,
    os: []const u8,
    refresh: f64,
    fps: i16,
    offset: f32,
    files: []const u8,
    dpi: f32,
    mirror: u8,
    challenge: u8,
    mods: u32 = 0,
    seed: u32 = 0,
    site: []const u8 = "",
    chart: []const u8 = "",
    hash: []const u8 = "",
    skin: []const u8 = "",
};

/// pixels, phase is Unity's TouchPhase
pub const Touch = extern struct { x: f64, y: f64, id: i32, phase: u8 };
pub const Clocks = extern struct { mono: i64, dsp: i64, udt: f32, scale: f32, real: f32, music: f32, focus: bool };
/// touches[first..][0..count]
pub const Frame = extern struct { t: f32, dt: f32, first: u32, count: u16, still: bool };
/// kind: 1 pause, 2 resume
pub const Event = extern struct { mono: i64, frame: u32, kind: u8 };
pub const PAUSE: u8 = 1;
pub const RESUME: u8 = 2;
pub const Replay = struct { header: Header, frames: []Frame, touches: []Touch, clocks: ?[]Clocks, events: []Event };

/// key and signature after an upload
pub const SIGNED = 96;
pub const BEGAN = 0;
/// per file
pub const MAX_FRAMES = 1 << 22;
/// per frame
pub const MAX_TOUCHES = 64;
/// per file, over all its frames
pub const MAX_TOUCHES_TOTAL = 1 << 24;

/// what a file that reads wrong is refused with, where lua would raise by itself
pub const MALFORMED = "malformed";

/// ended (3) or canceled (4)
pub fn lifted(phase: u8) bool {
    return phase == 3 or phase == 4;
}

/// "PIGEON" and a version of 5..8
pub fn current(data: []const u8) bool {
    return headers.version(data) != null;
}

pub fn header(arena: Allocator, data: []const u8, diag: *Diagnostic) Error!Header {
    return (try headers.read(arena, data, diag))[0];
}

/// data without the 96 bytes of an upload. always fills clocks
pub fn decode(arena: Allocator, data: []const u8, diag: *Diagnostic) Error!Replay {
    const head, const start = try headers.read(arena, data, diag);
    const body = try frames.read(arena, data[start..], diag);
    mark(body.frames, body.events);
    return .{ .header = head, .frames = body.frames, .touches = body.touches, .clocks = body.clocks, .events = body.events };
}

// after a resume the song stands still through the game's 3, 2, 1, where it judges nothing: those frames are still
fn mark(all: []Frame, events: []const Event) void {
    for (events) |e| {
        if (e.kind != RESUME) continue;
        for (all[e.frame..]) |*frame| {
            if (frame.t != all[e.frame].t) break;
            frame.still = true;
        }
    }
}

/// keeps only what plays and judges the replay: no device, system, refresh and frame rates, mod files, skin or clocks
pub fn strip(replay: *Replay, diag: *Diagnostic) Error!void {
    const h = &replay.header;
    h.device, h.os, h.files, h.skin, h.refresh, h.fps = .{ "", "", "", "", 0, 0 };
    replay.clocks = null;
    // each event at the time its frame gets without clocks, the mono clock summing the delta times from 0
    var mono: i64 = 0;
    var k: usize = 0;
    for (replay.events) |*e| {
        while (k < e.frame) : (k += 1) mono +%= try frames.us(replay.frames[k].dt, diag);
        e.mono = mono;
    }
}

/// appends the replay, written as the highest of versions 6, 7, 8 whose added field is set, else 5. without
/// clocks, a zero residual for every clock value and focus = 1. `out` is left as it was when refused
pub fn encode(gpa: Allocator, replay: *const Replay, out: *std.ArrayList(u8), diag: *Diagnostic) Error!void {
    return encodeAs(gpa, replay, headers.oldest(&replay.header), out, diag);
}

/// `encode` written as `version`, the one `headers.gather` picked for a header it gave
pub fn encodeAs(gpa: Allocator, replay: *const Replay, version: u8, out: *std.ArrayList(u8), diag: *Diagnostic) Error!void {
    return write(gpa, &replay.header, version, &.{
        .frames = replay.frames,
        .touches = replay.touches,
        .clocks = replay.clocks,
        .events = replay.events,
    }, out, diag);
}

fn write(gpa: Allocator, head: *const Header, version: u8, source: *const frames.Source, out: *std.ArrayList(u8), diag: *Diagnostic) Error!void {
    const start = out.items.len;
    errdefer out.shrinkRetainingCapacity(start);
    try headers.write(gpa, head, version, out, diag);
    try frames.write(gpa, source, out, diag);
}

/// what a play feeds frame by frame, then encodes whole or in chunks for a stream
pub const Recorder = struct {
    gpa: Allocator,
    frames: std.ArrayList(Frame) = .empty,
    touches: std.ArrayList(Touch) = .empty,
    clocks: std.ArrayList(Clocks) = .empty,
    events: std.ArrayList(Event) = .empty,

    pub fn init(gpa: Allocator) Recorder {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Recorder) void {
        self.frames.deinit(self.gpa);
        self.touches.deinit(self.gpa);
        self.clocks.deinit(self.gpa);
        self.events.deinit(self.gpa);
    }

    /// a frame with its touches (the frame's `first`, `count` and `still` are not read). a position off the
    /// 1/1024 grid is refused with replayfile.lua's message
    pub fn push(self: *Recorder, frame: Frame, clocks: Clocks, touches: []const Touch, diag: *Diagnostic) Error!void {
        if (touches.len > MAX_TOUCHES or self.frames.items.len >= MAX_FRAMES or touches.len > MAX_TOUCHES_TOTAL - self.touches.items.len)
            return diag.refuse(MALFORMED);
        for (touches) |touch| {
            _ = try frames.units(touch.x, diag);
            _ = try frames.units(touch.y, diag);
        }
        try self.frames.ensureUnusedCapacity(self.gpa, 1);
        try self.clocks.ensureUnusedCapacity(self.gpa, 1);
        const first: u32 = @intCast(self.touches.items.len);
        try self.touches.appendSlice(self.gpa, touches);
        self.frames.appendAssumeCapacity(.{ .t = frame.t, .dt = frame.dt, .first = first, .count = @intCast(touches.len), .still = false });
        self.clocks.appendAssumeCapacity(clocks);
    }

    /// a pause (1) or resume (2) after the last pushed frame
    pub fn event(self: *Recorder, kind: u8, mono: i64) Allocator.Error!void {
        try self.events.append(self.gpa, .{ .mono = mono, .frame = @intCast(self.frames.items.len), .kind = kind });
    }

    /// appends the whole replay to `out`, which grows with the recorder's allocator. `head` is one
    /// `headers.gather` gave, written as its `version`
    pub fn encode(self: *const Recorder, head: *const Header, out: *std.ArrayList(u8), diag: *Diagnostic) Error!void {
        return write(self.gpa, head, head.version, &.{
            .frames = self.frames.items,
            .touches = self.touches.items,
            .clocks = self.clocks.items,
            .events = self.events.items,
        }, out, diag);
    }

    /// the frames after the first `from` with their events moved, a whole file coded from fresh models, `head`
    /// written as `encode` writes it. false when there is none
    pub fn chunk(self: *const Recorder, head: *const Header, from: u32, out: *std.ArrayList(u8), diag: *Diagnostic) Error!bool {
        const total = self.frames.items.len;
        if (total <= from) return false;
        // events come in the order of their frames: those of the chunk follow each other
        const events = self.events.items;
        var first: usize = 0;
        while (first < events.len and events[first].frame < from) first += 1;
        var last = first;
        while (last < events.len and events[last].frame < total) last += 1;
        try write(self.gpa, head, head.version, &.{
            .frames = self.frames.items[from..],
            .touches = self.touches.items,
            .clocks = self.clocks.items[from..],
            .events = events[first..last],
            .from = from,
        }, out, diag);
        return true;
    }
};

test {
    _ = headers;
    _ = frames;
}

const testing = std.testing;
const fixtures = @import("fixtures");

fn expectSameHeader(want: *const Header, got: *const Header) !void {
    inline for (headers.NAMES) |name| {
        const a = @field(want, name);
        const b = @field(got, name);
        switch (@TypeOf(a)) {
            []const u8 => try testing.expectEqualStrings(a, b),
            f32 => try testing.expectEqual(@as(u32, @bitCast(a)), @as(u32, @bitCast(b))),
            f64 => try testing.expectEqual(@as(u64, @bitCast(a)), @as(u64, @bitCast(b))),
            else => try testing.expectEqual(a, b),
        }
    }
}

// every value by its bits. padding bytes are not values, so structs are not compared as bytes
fn expectSame(want: *const Replay, got: *const Replay) !void {
    try expectSameHeader(&want.header, &got.header);
    try testing.expectEqual(want.frames.len, got.frames.len);
    for (want.frames, got.frames) |a, b| {
        try testing.expectEqual(@as(u32, @bitCast(a.t)), @as(u32, @bitCast(b.t)));
        try testing.expectEqual(@as(u32, @bitCast(a.dt)), @as(u32, @bitCast(b.dt)));
        try testing.expectEqual(a.still, b.still);
        try testing.expectEqual(a.count, b.count);
        for (want.touches[a.first..][0..a.count], got.touches[b.first..][0..b.count]) |ta, tb| {
            try testing.expectEqual(@as(u64, @bitCast(ta.x)), @as(u64, @bitCast(tb.x)));
            try testing.expectEqual(@as(u64, @bitCast(ta.y)), @as(u64, @bitCast(tb.y)));
            try testing.expectEqual(ta.id, tb.id);
            try testing.expectEqual(ta.phase, tb.phase);
        }
    }
    if (want.clocks) |clocks| for (clocks, got.clocks.?) |a, b| {
        inline for (.{ "udt", "scale", "real", "music" }) |name| {
            try testing.expectEqual(@as(u32, @bitCast(@field(a, name))), @as(u32, @bitCast(@field(b, name))));
        }
        try testing.expectEqual(a.mono, b.mono);
        try testing.expectEqual(a.dsp, b.dsp);
        try testing.expectEqual(a.focus, b.focus);
    };
    try testing.expectEqual(want.events.len, got.events.len);
    for (want.events, got.events) |a, b| {
        try testing.expectEqual(a.mono, b.mono);
        try testing.expectEqual(a.frame, b.frame);
        try testing.expectEqual(a.kind, b.kind);
    }
}

// the header as a file keeps it: written as its oldest version, the fields of later ones are lost
fn kept(head: *const Header) Header {
    var h = head.*;
    h.version = headers.oldest(head);
    inline for (headers.NAMES, 0..) |name, i| {
        if (i >= headers.count(h.version)) @field(h, name) = if (@TypeOf(@field(h, name)) == []const u8) "" else 0;
    }
    return h;
}

// decode(encode(r)) == r, and encoding that again gives the same bytes
fn expectRoundTrip(arena: Allocator, r: *const Replay) !void {
    var diag: Diagnostic = .{};
    var out: std.ArrayList(u8) = .empty;
    try encode(arena, r, &out, &diag);
    const again = try decode(arena, out.items, &diag);
    var want = r.*;
    want.header = kept(&r.header);
    try expectSame(&want, &again);
    var twice: std.ArrayList(u8) = .empty;
    try encode(arena, &again, &twice, &diag);
    // without clocks the first encoding has them as predicted, which is what the second is given
    try testing.expectEqualSlices(u8, out.items, twice.items);
}

// the goldens are the old lua's decode: every float as its bits, positions in 1/1024 pixels.
// frame: t, dt, udt, scale, real, music, mono, dsp, focus, still, then id, phase, x, y of each touch
test "each fixture decodes to its golden and encodes back to its own bytes" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    inline for (.{ "v5", "v6", "v7", "v8" }, 5..) |name, version| {
        const data = @field(fixtures, name);
        const golden = (try base.parse(arena, @field(fixtures, name ++ "_golden")));
        var diag: Diagnostic = .{};
        const r = try decode(arena, data, &diag);
        try testing.expect(current(data));
        try testing.expectEqual(version, r.header.version);
        try expectSameHeader(&r.header, &try header(arena, data, &diag));

        const head = base.get(golden, "header");
        inline for (headers.NAMES) |field| {
            const value = @field(r.header, field);
            switch (@TypeOf(value)) {
                []const u8 => try testing.expectEqualStrings(base.get(head, field).string, value),
                f32 => try testing.expectEqual(base.get(head, field).integer, @as(u32, @bitCast(value))),
                f64 => try testing.expectEqual(base.get(head, field).integer, @as(i64, @bitCast(value))),
                else => try testing.expectEqual(base.get(head, field).integer, value),
            }
        }
        const rows = base.get(golden, "frames").array.items;
        try testing.expectEqual(rows.len, r.frames.len);
        for (rows, r.frames, r.clocks.?) |row, frame, clocks| {
            const touches = r.touches[frame.first..][0..frame.count];
            var got: [10 + 4 * MAX_TOUCHES]i64 = undefined;
            got[0..10].* = .{
                @as(u32, @bitCast(frame.t)),      @as(u32, @bitCast(frame.dt)),    @as(u32, @bitCast(clocks.udt)),
                @as(u32, @bitCast(clocks.scale)), @as(u32, @bitCast(clocks.real)), @as(u32, @bitCast(clocks.music)),
                clocks.mono,                      clocks.dsp,                      @intFromBool(clocks.focus),
                @intFromBool(frame.still),
            };
            for (touches, 0..) |touch, i| {
                got[10 + 4 * i ..][0..4].* = .{ touch.id, touch.phase, try frames.units(touch.x, &diag), try frames.units(touch.y, &diag) };
            }
            try testing.expectEqual(10 + 4 * touches.len, row.array.items.len);
            for (row.array.items, got[0..row.array.items.len]) |want, value| try testing.expectEqual(want.integer, value);
        }
        const happened = base.get(golden, "events").array.items;
        try testing.expectEqual(happened.len, r.events.len);
        for (happened, r.events) |want, event| {
            try testing.expectEqual(want.array.items[0].integer, event.kind);
            try testing.expectEqual(want.array.items[1].integer, event.frame);
            try testing.expectEqual(want.array.items[2].integer, event.mono);
        }

        var out: std.ArrayList(u8) = .empty;
        try encode(arena, &r, &out, &diag);
        try testing.expectEqualSlices(u8, data, out.items);
    }
}

// decode and header return or refuse, within the limits, and what decodes survives a round trip
fn checkBytes(data: []const u8) !void {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var diag: Diagnostic = .{};
    _ = header(arena, data, &diag) catch |err| if (err != error.Refused) return err;
    const r = decode(arena, data, &diag) catch |err| return if (err != error.Refused) err;
    try testing.expect(r.frames.len <= MAX_FRAMES);
    for (r.frames) |frame| try testing.expect(frame.count <= MAX_TOUCHES);
    try testing.expect(r.touches.len <= MAX_TOUCHES_TOTAL);
    try expectRoundTrip(arena, &r);
}

// a version 5 header of empty texts and zeros
const BARE: []const u8 = "PIGEON\x05" ++ @as([69]u8, @splat(0));

fn fuzzBytes(_: void, smith: *testing.Smith) !void {
    var buffer: [4096]u8 = undefined;
    // most inputs get a header, so that the frames after it are reached
    const head: []const u8 = if (smith.value(u8) < 200) BARE else "";
    @memcpy(buffer[0..head.len], head);
    try checkBytes(buffer[0 .. head.len + smith.slice(buffer[head.len..])]);
}

test "bytes that are not a replay are refused, and what decodes decodes the same once encoded" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var random: std.Random.DefaultPrng = .init(0x70696765);
    for ([_][]const u8{ "", "PIGEO", "PIGEON", "PIGEON\x04", "PIGEON\x09", "PIGEON\x05", "PIGEON\x08\x02id", BARE, BARE ++ "\x00\x00\x00\x00\x00", BARE ++ "\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff" }) |data| try checkBytes(data);
    inline for (.{ fixtures.v5, fixtures.v6, fixtures.v7, fixtures.v8 }) |data| {
        // cut short, in the header then in the frames
        for ([_]usize{ 7, 40, 200, 300, 5000, data.len - 1 }) |len| try checkBytes(data[0..len]);
        // a few bytes changed anywhere, which the coder reads as other frames
        for (0..12) |_| {
            const broken = try arena.dupe(u8, data[0..@min(data.len, 8000)]);
            for (0..3) |_| broken[random.random().uintLessThan(usize, broken.len)] = random.random().int(u8);
            try checkBytes(broken);
        }
    }
    try testing.fuzz({}, fuzzBytes, .{});
}

// a replay of what `source` gives (a Smith, or `Dice` for the table): 0 to 300 frames of 0 to 5 touches on the
// 1/1024 grid, any clocks or none, any header texts up to 64 bytes
fn build(arena: Allocator, source: anytype) !Replay {
    var head: Header = undefined;
    inline for (headers.NAMES) |name| {
        @field(head, name) = switch (@TypeOf(@field(head, name))) {
            []const u8 => text: {
                const buffer = try arena.alloc(u8, 64);
                source.bytes(buffer);
                break :text buffer[0..source.valueRangeAtMost(u8, 0, 64)];
            },
            f32 => @bitCast(source.value(u32)),
            f64 => @bitCast(source.value(u64)),
            else => |T| source.value(T),
        };
    }
    // a signaling NaN is a quiet one once lua read it, and a delta time lua's floor keeps a float is refused
    const float = struct {
        fn float(bits: u32) f32 {
            return @bitCast(if (bits & 0x7FFFFFFF > 0x7F800000) bits | 0x00400000 else bits);
        }
    }.float;
    const count = source.valueRangeAtMost(u16, 0, 300);
    const made = try arena.alloc(Frame, count);
    const clocks = try arena.alloc(Clocks, count);
    var touches: std.ArrayList(Touch) = .empty;
    var events: std.ArrayList(Event) = .empty;
    // a touch is on one of the panels' grids, or anywhere on the 1/1024 one
    const grid: i64 = ([_]i64{ 1, 4, 16, 64, 1024 })[source.valueRangeAtMost(u8, 0, 4)];
    for (made, clocks, 0..) |*frame, *clock, k| {
        const udt = float(source.value(u32));
        frame.* = .{
            .t = float(source.value(u32)),
            .dt = float(source.value(u32)),
            .first = @intCast(touches.items.len),
            .count = source.valueRangeAtMost(u8, 0, 5),
            .still = false,
        };
        clock.* = .{
            .mono = source.value(i64),
            .dsp = source.value(i64),
            .udt = if (@abs(udt) < 1e9) udt else 0,
            .scale = float(source.value(u32)),
            .real = float(source.value(u32)),
            .music = float(source.value(u32)),
            .focus = source.value(bool),
        };
        for (0..frame.count) |_| try touches.append(arena, .{
            .x = @as(f64, @floatFromInt(source.value(i24) * grid)) / 1024,
            .y = @as(f64, @floatFromInt(source.value(i24) * grid)) / 1024,
            .id = if (source.value(bool)) source.valueRangeAtMost(i32, 0, 4) else source.value(i32),
            .phase = if (source.value(bool)) source.valueRangeAtMost(u8, 0, 4) else source.value(u8),
        });
        if (source.valueRangeAtMost(u8, 0, 40) == 0) {
            try events.append(arena, .{ .mono = source.value(i64), .frame = @intCast(k), .kind = source.valueRangeAtMost(u8, PAUSE, RESUME) });
        }
    }
    // delta times are those the clocks are predicted from: without clocks they are refused like them
    const bare = source.value(u8) < 32;
    if (bare) for (made) |*frame| {
        if (!(@abs(frame.dt) < 1e9)) frame.dt = 0;
    };
    mark(made, events.items);
    return .{ .header = head, .frames = made, .touches = touches.items, .clocks = if (bare) null else clocks, .events = events.items };
}

// std.Random with the methods of a Smith that `build` calls
const Dice = struct {
    random: std.Random,

    fn value(self: Dice, comptime T: type) T {
        return if (T == bool) self.random.boolean() else self.random.int(T);
    }

    fn valueRangeAtMost(self: Dice, comptime T: type, least: T, most: T) T {
        return self.random.intRangeAtMost(T, least, most);
    }

    fn bytes(self: Dice, out: []u8) void {
        self.random.bytes(out);
    }
};

fn fuzzValues(_: void, smith: *testing.Smith) !void {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    try expectRoundTrip(state.allocator(), &try build(state.allocator(), smith));
}

test "a replay of any values decodes to itself, and encodes to the same bytes again" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    for (0..200) |seed| {
        var random: std.Random.DefaultPrng = .init(seed);
        try expectRoundTrip(state.allocator(), &try build(state.allocator(), Dice{ .random = random.random() }));
        _ = state.reset(.retain_capacity);
    }
    try testing.fuzz({}, fuzzValues, .{});
}
