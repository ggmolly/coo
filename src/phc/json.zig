//! the chart as the json the game reads: phc.c's put_chart and its strict read_chart, which base.json is not
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");
const phc = @import("root.zig");

const CHART_KEYS = [_][]const u8{ "formatVersion", "offset", "judgeLineList", "numOfNotes", "blockAreaList" };
const LINE_KEYS = [_][]const u8{
    "bpm",                   "speedEvents",              "notesAbove", "notesBelow",      "judgeLineMoveEvents",
    "judgeLineRotateEvents", "judgeLineDisappearEvents", "numOfNotes", "numOfNotesAbove", "numOfNotesBelow",
};
const SP_KEYS = [_][]const u8{ "startTime", "endTime", "value", "floorPosition" };
const EV_KEYS = [_][]const u8{ "startTime", "endTime", "start", "end", "start2", "end2" };
const NOTE_KEYS = [_][]const u8{ "type", "time", "positionX", "holdTime", "speed", "floorPosition" };

// an event's values in the order of SP_KEYS for speed events, of EV_KEYS for the others
fn fields(e: anytype) [6]@TypeOf(&e.start) {
    return .{ &e.start, &e.end, &e.a, &e.b, &e.a2, &e.b2 };
}

fn putFloat(w: *Writer, comptime key: []const u8, x: f32) Writer.Error!void {
    try w.writeAll("\"" ++ key ++ "\":");
    try base.fmt.g(w, x, 9);
}

fn putInt(w: *Writer, comptime key: []const u8, n: i64) Writer.Error!void {
    try w.writeAll("\"" ++ key ++ "\":");
    try base.fmt.int(w, n);
}

// with all the keys of its kind, the game reads 0 for the floorPosition or start2/end2 an event doesn't have
fn putTimed(w: *Writer, comptime key: []const u8, list: []const phc.Event, comptime keys: []const []const u8) Writer.Error!void {
    try w.writeAll(",\"" ++ key ++ "\":[");
    for (list, 0..) |*e, i| {
        try w.writeAll(if (i == 0) "{" else ",{");
        const values = fields(e);
        inline for (keys, 0..) |name, k| {
            if (k != 0) try w.writeByte(',');
            try putFloat(w, name, values[k].*);
        }
        try w.writeByte('}');
    }
    try w.writeByte(']');
}

fn putNotes(w: *Writer, comptime key: []const u8, list: []const phc.Note) Writer.Error!void {
    try w.writeAll(",\"" ++ key ++ "\":[");
    for (list, 0..) |q, i| {
        try w.writeAll(if (i == 0) "{" else ",{");
        try putInt(w, "type", q.type);
        try w.writeByte(',');
        try putInt(w, "time", q.time);
        try w.writeByte(',');
        try putFloat(w, "positionX", q.pos);
        try w.writeByte(',');
        try putFloat(w, "holdTime", q.hold);
        try w.writeByte(',');
        try putFloat(w, "speed", q.speed);
        try w.writeByte(',');
        try putFloat(w, "floorPosition", q.fp);
        try w.writeByte('}');
    }
    try w.writeByte(']');
}

/// the chart as the game reads it, without the note counts it computes itself. the block areas' text ends it
pub fn write(chart: *const phc.Chart, w: *Writer) Writer.Error!void {
    try w.writeByte('{');
    try putInt(w, "formatVersion", chart.version);
    try w.writeByte(',');
    try putFloat(w, "offset", chart.offset);
    try w.writeAll(",\"judgeLineList\":[");
    for (chart.lines, 0..) |*l, j| {
        try w.writeAll(if (j == 0) "{" else ",{");
        try putFloat(w, "bpm", l.bpm);
        try putTimed(w, LINE_KEYS[1], l.speed, &SP_KEYS);
        try putNotes(w, LINE_KEYS[2], l.above);
        try putNotes(w, LINE_KEYS[3], l.below);
        try putTimed(w, LINE_KEYS[4], l.move, &EV_KEYS);
        try putTimed(w, LINE_KEYS[5], l.rotate, &EV_KEYS);
        try putTimed(w, LINE_KEYS[6], l.alpha, &EV_KEYS);
        try w.writeByte('}');
    }
    try w.writeByte(']');
    try w.writeAll(chart.blocks orelse "}");
}

// after its first error, peek gives 0 and every read stops where it is: `p` is then the byte the message names
const Reader = struct {
    text: []const u8,
    arena: Allocator,
    p: usize = 0,
    bad: bool = false,

    fn peek(r: *Reader) u8 {
        while (r.p < r.text.len) : (r.p += 1) switch (r.text[r.p]) {
            ' ', '\t', '\n', '\r' => {},
            else => break,
        };
        return if (r.bad or r.p == r.text.len) 0 else r.text[r.p];
    }

    fn eat(r: *Reader, c: u8) bool {
        if (r.peek() != c) return false;
        r.p += 1;
        return true;
    }

    fn expect(r: *Reader, c: u8) void {
        if (!r.eat(c)) r.bad = true;
    }

    fn word(r: *Reader, w: []const u8) bool {
        if (!std.mem.startsWith(u8, r.text[r.p..], w)) return false;
        r.p += w.len;
        return true;
    }

    // a string's text without its quotes, its escapes left as they are
    fn string(r: *Reader) []const u8 {
        r.expect('"');
        const s = r.p;
        while (!r.bad and r.p < r.text.len and r.text[r.p] != '"') r.p += if (r.text[r.p] == '\\') 2 else 1;
        // an escape may have stepped past the end
        if (r.p >= r.text.len) {
            r.bad = true;
            r.p = r.text.len;
        }
        if (r.bad) return "";
        r.p += 1;
        return r.text[s .. r.p - 1];
    }

    fn digits(r: *const Reader, from: usize, comptime hex: bool) usize {
        var i = from;
        while (i < r.text.len and (if (hex) std.ascii.isHex(r.text[i]) else std.ascii.isDigit(r.text[i]))) i += 1;
        return i;
    }

    fn at(r: *const Reader, i: usize) u8 {
        return if (i < r.text.len) r.text[i] else 0;
    }

    // digits, a point and digits, then `mark` and an exponent: where it ends, `from` when it has no digit
    fn numeral(r: *const Reader, from: usize, comptime hex: bool, mark: u8) usize {
        var i = r.digits(from, hex);
        var some = i > from;
        if (r.at(i) == '.') {
            const end = r.digits(i + 1, hex);
            some = some or end > i + 1;
            if (some) i = end;
        }
        if (!some) return from;
        if (r.at(i) | 0x20 == mark) {
            const sign = i + 1 + @intFromBool(r.at(i + 1) == '+' or r.at(i + 1) == '-');
            const end = r.digits(sign, false);
            if (end > sign) i = end;
        }
        return i;
    }

    // to the nearest double like JSON.parse, as strtod does but without the hex, inf and nan it also takes
    fn number(r: *Reader) f64 {
        const c = r.peek();
        if (c != '-' and !std.ascii.isDigit(c)) {
            r.bad = true;
            return 0;
        }
        const from = r.p + @intFromBool(c == '-');
        // what strtod reads and the C then refuses: a hex float, an infinity, a nan
        const rest = r.text[from..];
        var other: usize = 0;
        if (r.at(from) == '0' and r.at(from + 1) | 0x20 == 'x') {
            other = r.numeral(from + 2, true, 'p');
        } else if (std.ascii.startsWithIgnoreCase(rest, "infinity")) {
            other = from + 8;
        } else if (std.ascii.startsWithIgnoreCase(rest, "inf")) {
            other = from + 3;
        } else if (std.ascii.startsWithIgnoreCase(rest, "nan")) {
            other = from + 3;
            if (r.at(other) == '(') {
                var i = other + 1;
                while (i < r.text.len and (std.ascii.isAlphanumeric(r.text[i]) or r.text[i] == '_')) i += 1;
                if (r.at(i) == ')') other = i + 1;
            }
        }
        if (other > from + 2) {
            r.bad = true;
            r.p = other;
            return 0;
        }
        const end = r.numeral(from, false, 'e');
        if (end == from) {
            r.bad = true;
            return 0;
        }
        const x = std.fmt.parseFloat(f64, r.text[r.p..end]) catch unreachable;
        r.p = end;
        return x;
    }

    fn float(r: *Reader) f32 {
        const f: f32 = @floatCast(r.number());
        if (!std.math.isFinite(f)) r.bad = true;
        return f;
    }

    fn int(r: *Reader) i64 {
        const x = r.number();
        if (x != @floor(x) or @abs(x) > 9007199254740992.0) r.bad = true;
        return if (r.bad) 0 else @trunc(x);
    }

    // skips a value, gives how many items it has when it's a list or an object
    fn skip(r: *Reader, depth: u32) usize {
        const open = r.peek();
        var n: usize = 0;
        if (open == '"') {
            _ = r.string();
        } else if (open == '[' or open == '{') {
            r.p += 1;
            if (depth > 64) r.bad = true;
            // '[' + 2 is ']' and '{' + 2 is '}'
            if (!r.eat(open + 2)) {
                while (true) {
                    if (open == '{') {
                        _ = r.string();
                        r.expect(':');
                    }
                    _ = r.skip(depth + 1);
                    n += 1;
                    if (!r.eat(',')) break;
                }
                r.expect(open + 2);
            }
        } else if (!r.word("true") and !r.word("false") and !r.word("null")) {
            _ = r.number();
        }
        return n;
    }

    // the index in keys of an object's next member, null after its last. a key it doesn't know or has seen is an error
    fn key(r: *Reader, keys: []const []const u8, seen: *u32) ?usize {
        if (r.eat('}')) return null;
        if (seen.* != 0) r.expect(',');
        const s = r.string();
        r.expect(':');
        if (!r.bad) for (keys, 0..) |name, k| {
            const flag = @as(u32, 1) << @intCast(k);
            if (!std.mem.eql(u8, name, s) or seen.* & flag != 0) continue;
            seen.* |= flag;
            return k;
        };
        r.bad = true;
        return null;
    }

    fn list(r: *Reader, comptime T: type, comptime item: fn (*Reader, *T) Allocator.Error!void) Allocator.Error![]T {
        var all: std.ArrayList(T) = .empty;
        r.expect('[');
        if (!r.eat(']')) {
            while (true) {
                try item(r, try all.addOne(r.arena));
                if (!r.eat(',')) break;
            }
            r.expect(']');
        }
        return all.items;
    }

    // an event of shape 1 when it has all the keys of its kind
    fn timed(r: *Reader, e: *phc.Event, keys: []const []const u8) void {
        e.* = std.mem.zeroes(phc.Event);
        const values = fields(e);
        var seen: u32 = 0;
        const all = (@as(u32, 1) << @intCast(keys.len)) - 1;
        r.expect('{');
        while (r.key(keys, &seen)) |k| values[k].* = r.float();
        e.shape = @intFromBool(seen == all);
        // without its floorPosition, or its start2 and end2
        const least: u32 = if (keys.len == 4) 0x7 else 0xf;
        if (seen != all and seen != least) r.bad = true;
    }

    fn speedEvent(r: *Reader, e: *phc.Event) Allocator.Error!void {
        r.timed(e, &SP_KEYS);
    }

    fn lineEvent(r: *Reader, e: *phc.Event) Allocator.Error!void {
        r.timed(e, &EV_KEYS);
    }

    fn note(r: *Reader, q: *phc.Note) Allocator.Error!void {
        q.* = std.mem.zeroes(phc.Note);
        var kind: i64 = 0;
        var seen: u32 = 0;
        r.expect('{');
        while (r.key(&NOTE_KEYS, &seen)) |k| switch (k) {
            0 => kind = r.int(),
            1 => q.time = r.int(),
            2 => q.pos = r.float(),
            3 => q.hold = r.float(),
            4 => q.speed = r.float(),
            else => q.fp = r.float(),
        };
        if (seen != 0x3f or kind < 1 or kind > 4) r.bad = true else q.type = @intCast(kind);
    }

    fn line(r: *Reader, l: *phc.Line) Allocator.Error!void {
        l.* = .{ .bpm = 0, .counted = false, .counts = .{ 0, 0, 0 }, .speed = &.{}, .above = &.{}, .below = &.{}, .move = &.{}, .rotate = &.{}, .alpha = &.{} };
        var seen: u32 = 0;
        r.expect('{');
        while (r.key(&LINE_KEYS, &seen)) |k| switch (k) {
            0 => l.bpm = r.float(),
            1 => l.speed = try r.list(phc.Event, speedEvent),
            2 => l.above = try r.list(phc.Note, note),
            3 => l.below = try r.list(phc.Note, note),
            4 => l.move = try r.list(phc.Event, lineEvent),
            5 => l.rotate = try r.list(phc.Event, lineEvent),
            6 => l.alpha = try r.list(phc.Event, lineEvent),
            else => l.counts[k - 7] = r.int(),
        };
        l.counted = seen == 0x3ff;
        if (seen != 0x3ff and seen != 0x7f) r.bad = true;
    }
};

/// phc.c's read_chart and what l_tophc refuses after it. the text of a block area list that is not empty is kept
/// as the tail a mode 5 file stores
pub fn parse(arena: Allocator, text: []const u8, diag: *phc.Diagnostic) phc.Error!phc.Chart {
    var r: Reader = .{ .text = text, .arena = arena };
    var chart: phc.Chart = .{ .version = 0, .shape = 0, .notes = 0, .offset = 0, .lines = &.{}, .blocks = null, .extras = null };
    var blocks: []const u8 = "";
    var seen: u32 = 0;
    r.expect('{');
    while (r.key(&CHART_KEYS, &seen)) |k| switch (k) {
        0 => chart.version = r.int(),
        1 => chart.offset = r.float(),
        2 => chart.lines = try r.list(phc.Line, Reader.line),
        3 => chart.notes = r.int(),
        else => if (r.peek() != '[') {
            r.bad = true;
        } else {
            const from = r.p;
            if (r.skip(0) != 0) blocks = text[from..r.p];
        },
    };
    chart.shape = if (seen & 8 != 0) 1 else if (seen & 16 != 0 and blocks.len == 0) 2 else 0;
    _ = r.peek();
    if (seen & 7 != 7 or r.p != text.len) r.bad = true;
    if (!r.bad) {
        // a chart of more lines and list items than a file may hold is refused as the encoder's count does
        var items: usize = chart.lines.len;
        for (chart.lines) |l| items += l.speed.len + l.above.len + l.below.len + l.move.len + l.rotate.len + l.alpha.len;
        if (items > phc.MAX_COUNT) r.bad = true;
    }
    if (r.bad) return diag.refusef(arena, "bad chart json at byte {d}", .{r.p});
    if (blocks.len != 0) chart.blocks = try std.mem.concat(arena, u8, &.{ ",\"blockAreaList\":", blocks, "}" });
    return chart;
}
