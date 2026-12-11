//! the .phc chart file and the chart every package shares
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");

pub const model = @import("model.zig");
pub const container = @import("container.zig");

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

const Reader = base.json.Reader;

// json read into T as std.json read it: an object's keys each once and none unknown, an optional one null or left out
fn fromJson(comptime T: type, r: *Reader) base.json.Error!T {
    switch (@typeInfo(T)) {
        .optional => |o| {
            if (r.peek() != 'n') return try fromJson(o.child, r);
            try r.word("null");
            return null;
        },
        .pointer => |p| {
            var list: std.ArrayList(p.child) = .empty;
            var more = try r.open('[');
            while (more) : (more = try r.more('[')) try list.append(r.arena, try fromJson(p.child, r));
            return list.toOwnedSlice(r.arena);
        },
        else => if (@hasDecl(T, "read")) return T.read(r),
    }
    const info = @typeInfo(T).@"struct";
    var got: T = undefined;
    var seen: [info.field_names.len]bool = @splat(false);
    var more = try r.open('{');
    while (more) : (more = try r.more('{')) {
        switch (std.meta.stringToEnum(std.meta.FieldEnum(T), try r.key()) orelse return error.Json) {
            inline else => |f| {
                if (seen[@intFromEnum(f)]) return error.Json;
                seen[@intFromEnum(f)] = true;
                @field(got, @tagName(f)) = try fromJson(@FieldType(T, @tagName(f)), r);
            },
        }
    }
    inline for (info.field_names, info.field_types, info.field_attrs, 0..) |name, F, attrs, i| {
        if (!seen[i]) @field(got, name) = attrs.defaultValue(F) orelse return error.Json;
    }
    return got;
}

// a json number
const Num = struct {
    x: f64,

    pub fn read(r: *Reader) error{Json}!Num {
        return .{ .x = (try r.number()).value };
    }

    fn float(n: Num) error{Json}!f32 {
        const f: f32 = @floatCast(n.x);
        return if (std.math.isFinite(f)) f else error.Json;
    }

    fn int(n: Num) error{Json}!i64 {
        return if (n.x == @floor(n.x) and @abs(n.x) <= 9007199254740992.0) @intFromFloat(n.x) else error.Json;
    }
};

// an event of its kind's keys, shape 1 with the floorPosition of a speed event or the start2 and end2 of the others
fn Timed(comptime speed: bool) type {
    const Keys = if (speed)
        struct { startTime: Num, endTime: Num, value: Num, floorPosition: ?Num = null }
    else
        struct { startTime: Num, endTime: Num, start: Num, end: Num, start2: ?Num = null, end2: ?Num = null };
    return extern struct {
        e: Event,

        pub fn read(r: *Reader) base.json.Error!@This() {
            const k = try fromJson(Keys, r);
            var e = std.mem.zeroes(Event);
            e.start = try k.startTime.float();
            e.end = try k.endTime.float();
            if (speed) {
                e.a = try k.value.float();
                if (k.floorPosition) |fp| e.b = try fp.float();
                e.shape = @intFromBool(k.floorPosition != null);
            } else {
                e.a = try k.start.float();
                e.b = try k.end.float();
                if ((k.start2 == null) != (k.end2 == null)) return error.Json;
                if (k.start2) |a2| e.a2 = try a2.float();
                if (k.end2) |b2| e.b2 = try b2.float();
                e.shape = @intFromBool(k.start2 != null);
            }
            return .{ .e = e };
        }
    };
}

const NoteJson = extern struct {
    q: Note,

    pub fn read(r: *Reader) base.json.Error!NoteJson {
        const Keys = struct { type: Num, time: Num, positionX: Num, holdTime: Num, speed: Num, floorPosition: Num };
        const k = try fromJson(Keys, r);
        const kind = try k.type.int();
        if (kind < 1 or kind > 4) return error.Json;
        return .{ .q = .{ .type = @intCast(kind), .time = try k.time.int(), .pos = try k.positionX.float(), .hold = try k.holdTime.float(), .speed = try k.speed.float(), .fp = try k.floorPosition.float() } };
    }
};

// a list kept as its text, without its brackets' spaces: an empty one as ""
const Blocks = struct {
    text: []const u8,

    pub fn read(r: *Reader) base.json.Error!Blocks {
        if (r.peek() != '[') return error.Json;
        const from = r.at;
        try r.skip(0);
        const empty = std.mem.trim(u8, r.text[from + 1 .. r.at - 1], " \t\n\r").len == 0;
        return .{ .text = if (empty) "" else r.text[from..r.at] };
    }
};

const LineJson = struct {
    bpm: Num,
    speedEvents: []Timed(true),
    notesAbove: []NoteJson,
    notesBelow: []NoteJson,
    judgeLineMoveEvents: []Timed(false),
    judgeLineRotateEvents: []Timed(false),
    judgeLineDisappearEvents: []Timed(false),
    numOfNotes: ?Num = null,
    numOfNotesAbove: ?Num = null,
    numOfNotesBelow: ?Num = null,
};

const ChartJson = struct { formatVersion: Num, offset: Num, judgeLineList: []LineJson, numOfNotes: ?Num = null, blockAreaList: ?Blocks = null };

/// phc.c read_chart's rules, refusing with `bad chart json at byte %d`. `text` may be freed once it returns
pub fn parseJson(arena: Allocator, text: []const u8, diag: *Diagnostic) Error!Chart {
    var r: Reader = .{ .arena = arena, .text = text };
    return chartOf(&r) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        // the byte named is the token refused
        error.Json => {
            _ = r.peek();
            return diag.refusef(arena, "bad chart json at byte {d}", .{r.at});
        },
    };
}

fn chartOf(r: *Reader) base.json.Error!Chart {
    const arena = r.arena;
    const got = try fromJson(ChartJson, r);
    try r.end();
    const lines = try arena.alloc(Line, got.judgeLineList.len);
    // a chart of more lines and list items than a file may hold is refused as the encoder's count does
    var items: usize = lines.len;
    for (got.judgeLineList, lines) |l, *line| {
        const counts = [3]?Num{ l.numOfNotes, l.numOfNotesAbove, l.numOfNotesBelow };
        line.* = .{
            .bpm = try l.bpm.float(),
            .counted = counts[0] != null and counts[1] != null and counts[2] != null,
            .counts = .{ 0, 0, 0 },
            .speed = @ptrCast(l.speedEvents),
            .above = @ptrCast(l.notesAbove),
            .below = @ptrCast(l.notesBelow),
            .move = @ptrCast(l.judgeLineMoveEvents),
            .rotate = @ptrCast(l.judgeLineRotateEvents),
            .alpha = @ptrCast(l.judgeLineDisappearEvents),
        };
        if (line.counted) {
            for (counts, &line.counts) |n, *c| c.* = try n.?.int();
        } else if (counts[0] != null or counts[1] != null or counts[2] != null) return error.Json;
        items += line.speed.len + line.above.len + line.below.len + line.move.len + line.rotate.len + line.alpha.len;
    }
    if (items > MAX_COUNT) return error.Json;
    const blocks = if (got.blockAreaList) |b| b.text else "";
    return .{
        .version = try got.formatVersion.int(),
        .shape = if (got.numOfNotes != null) 1 else if (got.blockAreaList != null and blocks.len == 0) 2 else 0,
        .notes = if (got.numOfNotes) |n| try n.int() else 0,
        .offset = try got.offset.float(),
        .lines = lines,
        .blocks = if (blocks.len != 0) try std.mem.concat(arena, u8, &.{ ",\"blockAreaList\":", blocks, "}" }) else null,
        .extras = null,
    };
}

// an item of the chart's text is written straight into the writer's buffer, which holds ITEM bytes at least
const ITEM = 512;

const POW10 = pow10: {
    var all: [20]u64 = undefined;
    for (&all, 0..) |*p, i| p.* = std.math.pow(u64, 10, i);
    break :pow10 all;
};

// the text of a non-integer float, kept by its bits: a value often comes again (an event starts where the last ended)
const Seen = [256]struct { bits: u32 = std.math.maxInt(u32), len: u8 = 0, text: [24]u8 = undefined };

const Text = struct {
    buf: []u8,
    n: usize = 0,
    seen: *Seen,

    fn begin(w: *Writer, seen: *Seen) Writer.Error!Text {
        return .{ .buf = try w.writableSliceGreedy(ITEM), .seen = seen };
    }

    fn end(t: Text, w: *Writer) void {
        w.advance(t.n);
    }

    fn put(t: *Text, comptime s: []const u8) void {
        t.buf[t.n..][0..s.len].* = s[0..s.len].*;
        t.n += s.len;
    }

    // m with a point before its last `point` digits, both under 10^16: the digits are made all at once with their
    // leading zeros, then stored as blocks whose overhang the next writes cover
    fn digits(t: *Text, m: u64, point: usize) void {
        const guess = (64 - @as(usize, @clz(m | 1))) * 1233 >> 12;
        const len = @max(guess + @intFromBool(m >= POW10[guess]), point + 1);
        const out = t.buf[t.n..];
        const whole = len - point;
        if (len <= 8) {
            // one register: its leading zeros shifted out
            const all = eight(m);
            std.mem.writeInt(u64, out[0..8], all >> @intCast(64 - 8 * len), .little);
            if (point > 0) std.mem.writeInt(u64, out[whole + 1 ..][0..8], all >> @intCast(64 - 8 * point), .little);
        } else {
            var all: [48]u8 = undefined;
            std.mem.writeInt(u64, all[16..24], eight(m / POW10[8]), .little);
            std.mem.writeInt(u64, all[24..32], eight(m % POW10[8]), .little);
            out[0..16].* = all[32 - len ..][0..16].*;
            if (point > 0) out[whole + 1 ..][0..16].* = all[32 - point ..][0..16].*;
        }
        if (point > 0) out[whole] = '.';
        t.n += len + @intFromBool(point > 0);
    }

    // the 8 digits of x < 10^8, first in the lowest byte: halved into 4, 2 then 1 digit lanes
    fn eight(x: u64) u64 {
        var v = x / 10000 | x % 10000 << 32;
        const hundreds = (v * 10486 >> 20) & 0x7f_0000_007f;
        v = hundreds | (v - hundreds * 100) << 16;
        const tens = (v * 103 >> 10) & 0x000f_000f_000f_000f;
        v = tens | (v - tens * 10) << 8;
        return v + 0x3030_3030_3030_3030;
    }

    fn int(t: *Text, v: i64) void {
        if (v < 0) t.put("-");
        if (@abs(v) < POW10[16]) return t.digits(@abs(v), 0);
        t.n += std.fmt.printInt(t.buf[t.n..], @abs(v), 10, .lower, .{});
    }

    // std's `{d}`, the usual values without its formatting
    fn float(t: *Text, x: f32) void {
        const a = @abs(x);
        if (std.math.signbit(x)) t.put("-");
        if (a < 1 << 24 and a == @floor(a)) return t.digits(@intFromFloat(a), 0);
        const bits: u32 = @bitCast(a);
        const seen = &t.seen[bits *% 0x9E3779B1 >> 24];
        if (seen.bits == bits) {
            t.buf[t.n..][0..24].* = seen.text;
            t.n += seen.len;
            return;
        }
        const d = std.fmt.float.binaryToDecimal(u64, bits, 23, 8, false, &std.fmt.float.Backend64_TablesFull);
        // a non-integer, not nan or inf
        if (d.exponent < 0 and d.exponent > -16) {
            const from = t.n;
            t.digits(d.mantissa, @intCast(-d.exponent));
            seen.* = .{ .bits = bits, .len = @intCast(t.n - from), .text = t.buf[from..][0..24].* };
            return;
        }
        t.n += (std.fmt.float.render(t.buf[t.n..], a, .{ .mode = .decimal }) catch unreachable).len;
    }
};

// with all the keys of its kind, the game reads 0 for the floorPosition or start2/end2 an event doesn't have
fn putTimed(w: *Writer, seen: *Seen, comptime key: []const u8, list: []const Event, comptime speed: bool) Writer.Error!void {
    try w.writeAll(",\"" ++ key ++ "\":[");
    for (list, 0..) |e, i| {
        var t: Text = try .begin(w, seen);
        if (i > 0) t.put(",");
        t.put("{\"startTime\":");
        t.float(e.start);
        t.put(",\"endTime\":");
        t.float(e.end);
        if (speed) {
            t.put(",\"value\":");
            t.float(e.a);
            t.put(",\"floorPosition\":");
            t.float(e.b);
        } else {
            t.put(",\"start\":");
            t.float(e.a);
            t.put(",\"end\":");
            t.float(e.b);
            t.put(",\"start2\":");
            t.float(e.a2);
            t.put(",\"end2\":");
            t.float(e.b2);
        }
        t.put("}");
        t.end(w);
    }
    try w.writeByte(']');
}

fn putNotes(w: *Writer, seen: *Seen, comptime key: []const u8, list: []const Note) Writer.Error!void {
    try w.writeAll(",\"" ++ key ++ "\":[");
    for (list, 0..) |q, i| {
        var t: Text = try .begin(w, seen);
        if (i > 0) t.put(",");
        t.put("{\"type\":");
        t.int(q.type);
        t.put(",\"time\":");
        t.int(q.time);
        t.put(",\"positionX\":");
        t.float(q.pos);
        t.put(",\"holdTime\":");
        t.float(q.hold);
        t.put(",\"speed\":");
        t.float(q.speed);
        t.put(",\"floorPosition\":");
        t.float(q.fp);
        t.put("}");
        t.end(w);
    }
    try w.writeByte(']');
}

/// the chart as the game reads it (shortest decimals of its floats), without the note counts it computes itself.
/// the block areas' text ends it
pub fn writeJson(chart: *const Chart, w: *Writer) Writer.Error!void {
    // the text taken at once (a writer grows to 1.5 times what is asked, ~92 bytes an item): growing would copy it
    // and touch new pages
    var items: usize = 0;
    for (chart.lines) |*l| items += 2 + l.speed.len + l.above.len + l.below.len + l.move.len + l.rotate.len + l.alpha.len;
    _ = try w.writableSliceGreedy(64 * items);
    var seen: Seen = @splat(.{});
    var t: Text = try .begin(w, &seen);
    t.put("{\"formatVersion\":");
    t.int(chart.version);
    t.put(",\"offset\":");
    t.float(chart.offset);
    t.put(",\"judgeLineList\":[");
    t.end(w);
    for (chart.lines, 0..) |*l, j| {
        t = try .begin(w, &seen);
        if (j > 0) t.put(",");
        t.put("{\"bpm\":");
        t.float(l.bpm);
        t.end(w);
        try putTimed(w, &seen, "speedEvents", l.speed, true);
        try putNotes(w, &seen, "notesAbove", l.above);
        try putNotes(w, &seen, "notesBelow", l.below);
        try putTimed(w, &seen, "judgeLineMoveEvents", l.move, false);
        try putTimed(w, &seen, "judgeLineRotateEvents", l.rotate, false);
        try putTimed(w, &seen, "judgeLineDisappearEvents", l.alpha, false);
        try w.writeByte('}');
    }
    try w.writeByte(']');
    try w.writeAll(chart.blocks orelse "}");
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
        // the old text, its numbers in %.9g, reads as the chart does
        const old = try parseJson(arena, @field(fixtures, name ++ "_json"), &diag);
        try testing.expectEqualStrings(try jsonOf(arena, &chart), try jsonOf(arena, &old));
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
    try testing.expectEqualStrings("bad chart json at byte 29", diag.message);
    try testing.expectError(error.Refused, parseJson(arena, "{\"formatVersion\":3,\"offset\":\"1\",\"judgeLineList\":[]}", &diag));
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
