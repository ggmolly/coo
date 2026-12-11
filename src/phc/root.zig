//! the .phc chart file and the chart every package shares
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");

pub const model = @import("model.zig");
pub const container = @import("container.zig");
pub const json = @import("json.zig");

/// type: 1 tap, 2 drag, 3 hold, 4 flick
pub const Note = extern struct { time: i64, pos: f32, hold: f32, speed: f32, fp: f32, type: u8 };

/// a judge event: a, b = start, end and a2, b2 = start2, end2 (shape 1 when the file has them).
/// a speed event: a = value, b = floorPosition (shape 1 when the file has it)
pub const Event = extern struct { start: f32, end: f32, a: f32, b: f32, a2: f32, b2: f32, shape: u8 };

pub const Line = struct {
    bpm: f32,
    counted: bool,
    /// numOfNotes, numOfNotesAbove, numOfNotesBelow when counted
    counts: [3]i64,
    speed: []Event,
    above: []Note,
    below: []Note,
    move: []Event,
    rotate: []Event,
    alpha: []Event,
};

pub const Chart = struct {
    version: i64,
    /// 0 plain, 1 with numOfNotes, 2 with an empty blockAreaList
    shape: u2,
    notes: i64,
    offset: f32,
    lines: []Line,
    /// mode 5's tail as stored: `,"blockAreaList":[…]}`
    blocks: ?[]const u8,
    /// mode 6's json text
    extras: ?[]const u8,
};

pub const Error = base.Error;
pub const Diagnostic = base.Diagnostic;
pub const MAX_COUNT = 1 << 24;
/// the most a mode 5 or 6 file's deflated text may say it holds, about 24 times the largest real one
pub const MAX_TAIL = 1 << 28;

/// every slice of the chart lives in the arena. refuses with phc.c's messages: `broken .phc file` and
/// `unsupported .phc mode %d`
pub fn decode(arena: Allocator, data: []const u8, diag: *Diagnostic) Error!Chart {
    return container.decode(arena, data, diag);
}

/// appends the file to `out`: mode 6 when the chart has extras, else 5 when it has block areas, else 1.
/// a note's type must be 1 to 4 and the lists hold MAX_COUNT items in all at most, or no decoder takes the file
pub fn encode(gpa: Allocator, chart: *const Chart, out: *std.ArrayList(u8)) Allocator.Error!void {
    return container.encode(gpa, chart, out);
}

/// phc.c read_chart's rules, refusing with `bad chart json at byte %d`. `text` may be freed once it returns
pub fn parseJson(arena: Allocator, text: []const u8, diag: *Diagnostic) Error!Chart {
    return json.parse(arena, text, diag);
}

/// phc.c put_chart's text
pub fn writeJson(chart: *const Chart, w: *Writer) Writer.Error!void {
    return json.write(chart, w);
}

pub fn clone(arena: Allocator, chart: *const Chart) Allocator.Error!Chart {
    var copy = chart.*;
    copy.lines = try arena.dupe(Line, chart.lines);
    for (copy.lines) |*line| {
        inline for (LISTS) |list| @field(line, list) = try arena.dupe(@TypeOf(@field(line, list)[0]), @field(line, list));
    }
    if (chart.blocks) |blocks| copy.blocks = try arena.dupe(u8, blocks);
    if (chart.extras) |extras| copy.extras = try arena.dupe(u8, extras);
    return copy;
}

const LISTS = .{ "speed", "above", "below", "move", "rotate", "alpha" };

// floats by their bits: a NaN is itself and -0 is not 0
fn same(a: anytype, b: @TypeOf(a)) bool {
    inline for (comptime std.meta.fieldNames(@TypeOf(a))) |name| {
        const x = @field(a, name);
        const y = @field(b, name);
        if (if (@TypeOf(x) == f32) base.num.bits(x) != base.num.bits(y) else x != y) return false;
    }
    return true;
}

fn sameText(a: ?[]const u8, b: ?[]const u8) bool {
    return if (a) |text| b != null and std.mem.eql(u8, text, b.?) else b == null;
}

/// whether two charts hold the same values, bit for bit
pub fn eql(a: *const Chart, b: *const Chart) bool {
    if (a.version != b.version or a.shape != b.shape or a.notes != b.notes) return false;
    if (base.num.bits(a.offset) != base.num.bits(b.offset) or a.lines.len != b.lines.len) return false;
    if (!sameText(a.blocks, b.blocks) or !sameText(a.extras, b.extras)) return false;
    for (a.lines, b.lines) |*x, *y| {
        if (base.num.bits(x.bpm) != base.num.bits(y.bpm) or x.counted != y.counted) return false;
        if (!std.mem.eql(i64, &x.counts, &y.counts)) return false;
        inline for (LISTS) |list| {
            const xs = @field(x, list);
            const ys = @field(y, list);
            if (xs.len != ys.len) return false;
            for (xs, ys) |p, q| if (!same(p, q)) return false;
        }
    }
    return true;
}

test {
    _ = model;
    _ = container;
    _ = json;
}

const testing = std.testing;
const fixtures = @import("fixtures");

fn jsonOf(arena: Allocator, chart: *const Chart) ![]const u8 {
    var w: Writer.Allocating = .init(arena);
    try writeJson(chart, &w.writer);
    return w.written();
}

test "the fixtures decode to the old text and survive encoding" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var diag: Diagnostic = .{};
    inline for (.{ "tap", "patched", "blocks", "extras" }) |name| {
        const file = @field(fixtures, name);
        const chart = try decode(arena, file, &diag);
        try testing.expectEqualStrings(@field(fixtures, name ++ "_json"), try jsonOf(arena, &chart));
        var out: std.ArrayList(u8) = .empty;
        try encode(arena, &chart, &out);
        const again = try decode(arena, out.items, &diag);
        try testing.expect(eql(&chart, &again));
        const copy = try clone(arena, &chart);
        try testing.expect(eql(&chart, &copy));
        const read = try parseJson(arena, try jsonOf(arena, &chart), &diag);
        try testing.expectEqualStrings(try jsonOf(arena, &chart), try jsonOf(arena, &read));
        if (comptime std.mem.eql(u8, name, "tap")) try testing.expectEqualSlices(u8, file, out.items);
        if (comptime std.mem.eql(u8, name, "extras")) try testing.expectEqualStrings(fixtures.extras_extras_json, chart.extras.?);
    }
    try testing.expectError(error.Refused, decode(arena, "", &diag));
    try testing.expectEqualStrings("unsupported .phc mode -1", diag.message);
    try testing.expectError(error.Refused, decode(arena, "\x05\x01\x01", &diag));
    try testing.expectEqualStrings("broken .phc file", diag.message);
    try testing.expectError(error.Refused, parseJson(arena, "{\"formatVersion\":3,\"offset\":0x1p3}", &diag));
    try testing.expectEqualStrings("bad chart json at byte 33", diag.message);
}

// what a decode may take: past it the allocator fails, as the C's calloc does on a file asking for too much
const CAP = 64 << 20;
var capped: ?[]u8 = null;

fn fuzzBytes(_: void, smith: *testing.Smith) !void {
    var buffer: [4096]u8 = undefined;
    const data = buffer[0..smith.slice(&buffer)];
    if (capped == null) capped = try std.heap.page_allocator.alloc(u8, CAP);
    var fixed: std.heap.FixedBufferAllocator = .init(capped.?);
    var diag: Diagnostic = .{};
    const chart = decode(fixed.allocator(), data, &diag) catch |err| switch (err) {
        error.Refused, error.OutOfMemory => return,
    };
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var out: std.ArrayList(u8) = .empty;
    try encode(state.allocator(), &chart, &out);
    const again = try decode(state.allocator(), out.items, &diag);
    try testing.expect(eql(&chart, &again));
}

// a corpus entry as `smith.slice` reads it: its length first. tap in a mode 5 or 6 file, then `tail`
fn seed(comptime data: []const u8) []const u8 {
    return &(std.mem.toBytes(std.mem.nativeToLittle(u32, data.len)) ++ data[0..data.len].*);
}
fn wrapped(comptime mode: u8, comptime tail: []const u8) []const u8 {
    return seed(&([_]u8{ mode, fixtures.tap.len % 128 + 128, fixtures.tap.len / 128 } ++ fixtures.tap.* ++ tail[0..tail.len].*));
}

test "fuzz: any bytes decode to a chart that survives encoding, or are refused" {
    try testing.fuzz({}, fuzzBytes, .{
        .corpus = &.{
            comptime seed(fixtures.tap),
            comptime seed(fixtures.patched),
            comptime wrapped(5, "\x03\x01\x03\x00\xfc\xffabc"),
            comptime wrapped(6, "\x02\x01\x02\x00\xfd\xff{}"),
            // size 1, then a fixed block's literal and a stored block of 2 that std inflates in one call
            comptime wrapped(5, "\x01\x4a\x04\x04\x02\x00\xfd\xff\x62\x63"),
        },
    });
}

fn fuzzFloat(smith: *testing.Smith) f32 {
    return @bitCast(smith.value(u32));
}

// any integer whose step from another is not the one integer a residual cannot code
fn fuzzInt(smith: *testing.Smith) i64 {
    return smith.value(i64) >> 1;
}

fn fuzzEvents(arena: Allocator, smith: *testing.Smith, speed: bool) ![]Event {
    const list = try arena.alloc(Event, smith.valueRangeAtMost(u8, 0, 40));
    for (list) |*e| {
        e.* = .{ .start = fuzzFloat(smith), .end = fuzzFloat(smith), .a = fuzzFloat(smith), .b = 0, .a2 = 0, .b2 = 0, .shape = smith.value(u1) };
        // the values a shape drops read as 0
        if (!speed or e.shape == 1) e.b = fuzzFloat(smith);
        if (!speed and e.shape == 1) {
            e.a2 = fuzzFloat(smith);
            e.b2 = fuzzFloat(smith);
        }
    }
    return list;
}

fn fuzzNotes(arena: Allocator, smith: *testing.Smith) ![]Note {
    const list = try arena.alloc(Note, smith.valueRangeAtMost(u8, 0, 40));
    for (list) |*q| q.* = .{
        .time = fuzzInt(smith),
        .pos = fuzzFloat(smith),
        .hold = fuzzFloat(smith),
        .speed = fuzzFloat(smith),
        .fp = fuzzFloat(smith),
        .type = smith.valueRangeAtMost(u8, 1, 4),
    };
    return list;
}

fn fuzzText(arena: Allocator, smith: *testing.Smith) !?[]const u8 {
    if (smith.value(bool)) return null;
    const bytes = try arena.alloc(u8, 300);
    return bytes[0..smith.slice(bytes)];
}

fn fuzzValues(_: void, smith: *testing.Smith) !void {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var chart: Chart = .{
        .version = fuzzInt(smith),
        .shape = smith.valueRangeAtMost(u2, 0, 2),
        .notes = 0,
        .offset = fuzzFloat(smith),
        .lines = try arena.alloc(Line, smith.valueRangeAtMost(u8, 0, 4)),
        .blocks = try fuzzText(arena, smith),
        .extras = try fuzzText(arena, smith),
    };
    if (chart.shape == 1) chart.notes = fuzzInt(smith);
    for (chart.lines) |*line| {
        line.* = .{
            .bpm = fuzzFloat(smith),
            .counted = smith.value(bool),
            .counts = .{ 0, 0, 0 },
            .speed = try fuzzEvents(arena, smith, true),
            .above = try fuzzNotes(arena, smith),
            .below = try fuzzNotes(arena, smith),
            .move = try fuzzEvents(arena, smith, false),
            .rotate = try fuzzEvents(arena, smith, false),
            .alpha = try fuzzEvents(arena, smith, false),
        };
        if (line.counted) for (&line.counts) |*n| {
            n.* = fuzzInt(smith);
        };
    }
    var diag: Diagnostic = .{};
    var first: std.ArrayList(u8) = .empty;
    try encode(arena, &chart, &first);
    const decoded = try decode(arena, first.items, &diag);
    try testing.expect(eql(&chart, &decoded));
    var second: std.ArrayList(u8) = .empty;
    try encode(arena, &decoded, &second);
    try testing.expectEqualSlices(u8, first.items, second.items);
}

test "fuzz: any chart survives encoding, and its file encodes to itself" {
    try testing.fuzz({}, fuzzValues, .{});
}
