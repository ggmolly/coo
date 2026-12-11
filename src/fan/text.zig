//! rpe.lua's text, GIF and control lists of a line
const std = @import("std");
const base = @import("base");
const Value = std.json.Value;
const clock = @import("clock.zig");
const curves = @import("curves.zig");
const bake = @import("bake.zig");
const write = @import("write.zig");

const Ctx = clock.Ctx;
const Error = clock.Error;
const Clock = clock.Clock;
const Out = write.Out;
const Key = curves.Key;
const Channel = curves.Channel;
const LINEAR = curves.LINEAR;
const get = base.get;
const max = base.num.max;
const min = base.num.min;

fn iscont(s: []const u8, i: usize) bool {
    return i < s.len and s[i] & 0xC0 == 0x80;
}

// utf8.len of lua: the characters of s, null when it isn't strict UTF-8
fn utf8len(s: []const u8) ?f64 {
    const limits = [_]u32{ ~@as(u32, 0), 0x80, 0x800, 0x10000, 0x200000, 0x4000000 };
    var i: usize = 0;
    var n: f64 = 0;
    while (i < s.len) : (n += 1) {
        var c: u32 = s[i];
        var res: u32 = 0;
        if (c >= 0x80) {
            var count: usize = 0;
            while (c & 0x40 != 0) : (c <<= 1) {
                count += 1;
                const cc: u32 = if (i + count < s.len) s[i + count] else 0;
                if (cc & 0xC0 != 0x80) return null;
                res = (res << 6) | (cc & 0x3F);
            }
            if (count > 5) return null;
            res |= (c & 0x7F) << @intCast(count * 5);
            if (res > 0x7FFFFFFF or res < limits[count]) return null;
            i += count;
        } else res = c;
        if (res > 0x10FFFF or (0xD800 <= res and res <= 0xDFFF)) return null;
        i += 1;
    }
    return n;
}

/// the first n characters of s (utf8.offset of lua)
fn chars(cx: Ctx, s: []const u8, n: f64) Error![]const u8 {
    if (iscont(s, 0)) return cx.diag.refuse("initial position is a continuation byte");
    var left = n;
    var posi: usize = 0;
    while (left > 0 and posi < s.len) {
        posi += 1;
        while (iscont(s, posi)) posi += 1;
        left -= 1;
    }
    return if (left == 0) s[0..posi] else s;
}

fn text(cx: Ctx, v: Value) Error![]const u8 {
    return if (v == .string) v.string else cx.malformed();
}

/// what typed() writes into, reused by every step of a text
pub const Typing = struct {
    x: std.ArrayList(u8) = .empty,
    y: std.ArrayList(u8) = .empty,
    number: Out,

    // s:gsub("%%P%%", ""), s itself when it has none
    fn noMarks(cx: Ctx, buf: *std.ArrayList(u8), s: []const u8) Error![]const u8 {
        if (std.mem.indexOf(u8, s, "%P%") == null) return s;
        buf.clearRetainingCapacity();
        try buf.resize(cx.arena, s.len);
        const n = std.mem.replace(u8, s, "%P%", "", buf.items);
        return buf.items[0 .. s.len - n * 3];
    }
};

/// x as %.{digits}f writes it. std rounds x's shortest digits, C x itself: they differ when those end one digit
/// past the cut with a 5, x then being that midpoint (rounded to even), above or below
fn fixed(w: *std.Io.Writer, x: f64, comptime digits: u8) std.Io.Writer.Error!void {
    var buf: [400]u8 = undefined;
    const short = std.fmt.bufPrint(&buf, "{d}", .{x}) catch unreachable;
    const dot = std.mem.findScalar(u8, short, '.') orelse short.len;
    if (short.len == dot + digits + 2 and short[short.len - 1] == '5') {
        const mid = std.fmt.parseFloat(f128, short) catch unreachable;
        const exact: f128 = x;
        const kept = short[0 .. if (digits == 0) dot else short.len - 1];
        if (@abs(exact) < @abs(mid) or (exact == mid and (kept[kept.len - 1] - '0') % 2 == 0)) return w.writeAll(kept);
    }
    return w.print("{d:." ++ std.fmt.comptimePrint("{d}", .{digits}) ++ "}", .{x});
}

/// the text between x and y at p (0 to 1) as Phira writes it: numbers marked %P% count, a text grows from or
/// shrinks to its start, anything else stays x. what it gives lives until the next call
pub fn typed(cx: Ctx, w: *Typing, x0: []const u8, y0: []const u8, p0: f64) Error![]const u8 {
    var x, var y, var p = .{ x0, y0, p0 };
    const nx, const ny = .{ try Typing.noMarks(cx, &w.x, x), try Typing.noMarks(cx, &w.y, y) };
    if (nx.len != x.len and ny.len != y.len) {
        if (p >= 1) return ny;
        if (p <= 0) return nx;
        // lua's integers: b - a wraps
        const a = base.num.tonumber(nx) orelse clock.Number{ .int = 0 };
        const b = base.num.tonumber(ny) orelse clock.Number{ .int = 0 };
        const whole = (a == .int or base.num.fmod(a.float, 1) == 0) and (b == .int or base.num.fmod(b.float, 1) == 0);
        w.number.cut(0);
        const v = clock.float(a) + p * clock.float(clock.sub(b, a));
        (if (whole) fixed(&w.number.a.writer, v, 0) else fixed(&w.number.a.writer, v, 3)) catch return error.OutOfMemory;
        return w.number.since(0);
    }
    p = min(1, max(0, p));
    if (y.len == 0) x, y, p = .{ y, nx, 1 - p };
    const lx, const ly = .{ utf8len(x), utf8len(y) };
    if (x.len == 0) return chars(cx, y, @floor(p * (ly orelse return cx.malformed()) + 0.5));
    if (std.mem.startsWith(u8, y, x)) {
        const la, const lb = .{ lx orelse return cx.malformed(), ly orelse return cx.malformed() };
        return chars(cx, y, la + @floor((lb - la) * p));
    }
    if (std.mem.startsWith(u8, x, y)) {
        const la, const lb = .{ lx orelse return cx.malformed(), ly orelse return cx.malformed() };
        return chars(cx, x, lb + @floor((la - lb) * (1 - p) + 0.5));
    }
    return nx;
}

fn same(a: Value, b: Value) bool {
    if (a == .string and b == .string) return std.mem.eql(u8, a.string, b.string);
    const x, const y = .{ base.number(a), base.number(b) };
    if (x != null and y != null) return x.? == y.?;
    return @backingInt(a) == @backingInt(b) and (a == .null or a == .bool and a.bool == b.bool);
}

/// text events as the steps of what the line says, keyed as the others ("" before the first), one a tick at most
/// while an event runs (fewer past SPLITS a key). the last key's text is shown as written
pub fn says(cx: Ctx, o: *Out, events: []const Value, clk: Clock, tick: f64, all: *const curves.Curves) Error!void {
    var ev = try curves.channel(Value, cx, events, clk, 1, all, .{ .string = "" }, null);
    const keys = ev.keys;
    const from = o.len();
    var last: std.ArrayList(u8) = .empty;
    var typing: Typing = .{ .number = .init(cx.arena) };
    const times = try cx.arena.alloc(f64, keys.len);
    for (keys, times) |k, *t| t.* = k.t;
    // numbers only: a total order but for NaN
    std.sort.pdq(f64, times, {}, struct {
        fn lt(_: void, a: f64, b: f64) bool {
            return a < b;
        }
    }.lt);
    var budget = curves.SPLITS * @as(f64, @floatFromInt(times.len));
    for (times, 0..) |a, j| {
        const i = curves.cursor(&ev, a, false);
        const gap = (if (j + 1 < times.len) times[j + 1] else a) - a;
        const moves = i + 1 < keys.len and keys[i].y != null and !same(keys[i].v, keys[i + 1].v);
        const n: f64 = if (moves) @ceil(gap / tick) else 1;
        const m = min(n, max(1, budget));
        budget = budget - m;
        var k: f64 = 0;
        while (k <= m - 1) : (k += 1) {
            const t = a + k * (if (m < n) gap / m else tick);
            // say(t)
            const at = curves.cursor(&ev, t, false);
            const key = keys[at];
            const said = if (at + 1 < keys.len) said: {
                const next = keys[at + 1];
                const p = if (key.y != null and next.t != key.t) key.y.?.eval((t - key.t) / (next.t - key.t)) else 0;
                break :said try typed(cx, &typing, try text(cx, key.v), try text(cx, next.v), p);
            } else try text(cx, key.v);
            if (!std.mem.eql(u8, said, last.items)) {
                try o.comma(from);
                try o.s("{\"time\":");
                try o.num(t / tick);
                try o.s(",\"text\":");
                try o.quote(said);
                try o.s("}");
                last.clearRetainingCapacity();
                try last.appendSlice(cx.arena, said);
            }
        }
    }
}

/// a GIF's length in ms, the sum of its frames' delays (hundredths of a second), read without its pixels
pub fn length(gif: []const u8) i64 {
    const G = struct {
        gif: []const u8,

        fn byte(g: @This(), i: u64) u64 {
            return if (i >= 1 and i <= g.gif.len) g.gif[@intCast(i - 1)] else 0;
        }

        fn colors(packed_: u64) u64 {
            return if (packed_ >= 128) @as(u64, 3) << @intCast(packed_ % 8 + 1) else 0;
        }

        fn blocks(g: @This(), from: u64) u64 {
            var i = from;
            while (g.byte(i) != 0) i += g.byte(i) + 1;
            return i + 1;
        }
    };
    const g: G = .{ .gif = gif };
    var i: u64 = 14 + G.colors(g.byte(11));
    var delay: u64 = 0;
    var sum: u64 = 0;
    while (true) {
        const b = g.byte(i);
        if (b == 0x21) {
            if (g.byte(i + 1) == 0xF9) delay = (g.byte(i + 4) + g.byte(i + 5) * 256) * 10;
            i = g.blocks(i + 2);
        } else if (b == 0x2C) {
            sum, delay = .{ sum + delay, 0 };
            i = g.blocks(i + 11 + G.colors(g.byte(i + 9)));
        } else {
            return @intCast(sum);
        }
    }
}

/// how many times a GIF `long` ms long has played as keys (parse_gif_events): an event sets where it is, it plays
/// on from 0 and from each event's end, counting on where Phira wraps to 0 (the same frame), held after 2000 s
pub fn played(cx: Ctx, events: []const Value, clk: Clock, all: *const curves.Curves, long: i64) Error!Channel {
    const N = clock.Number;
    var ev: std.ArrayList(Key) = try .initCapacity(cx.arena, try clock.count(events.len, 4, 3));
    ev.appendAssumeCapacity(.{ .t = 0, .v = 0, .y = LINEAR });
    var rep: N = .{ .int = 0 };
    const length_: f64 = @floatFromInt(long);
    // lua's numbers: where its integer count would overflow or its float count can't step, lua wraps or never
    // ends, and the chart is refused
    const Loops = struct {
        fn total(c: Ctx, at: N, n: N, len: i64) Error!N {
            if (at != .int or n != .int) return .{ .float = clock.float(at) + clock.float(n) * @as(f64, @floatFromInt(len)) };
            const product = std.math.mul(i64, n.int, len) catch return c.malformed();
            return .{ .int = std.math.add(i64, at.int, product) catch return c.malformed() };
        }

        fn step(c: Ctx, n: N, d: i64) Error!N {
            if (n == .int) return .{ .int = std.math.add(i64, n.int, d) catch return c.malformed() };
            const next = n.float + @as(f64, @floatFromInt(d));
            return if (next == n.float) c.malformed() else .{ .float = next };
        }

        // the loops ending before t from at on: a key where the first ends, at past them, and how many. the
        // count is guessed then set to what testing one loop at a time gives
        fn loops(c: Ctx, keys: *std.ArrayList(Key), at: *N, len: i64, t: f64) Error!N {
            var n = clock.ceil((t * 1000 - clock.float(at.*)) / @as(f64, @floatFromInt(len)));
            if (!(clock.float(n) > 0)) n = .{ .int = 0 };
            while (clock.float(n) > 0 and t <= clock.float(try total(c, at.*, try step(c, n, -1), len)) / 1000) n = try step(c, n, -1);
            while (t > clock.float(try total(c, at.*, n, len)) / 1000) n = try step(c, n, 1);
            if (clock.float(n) > 0) try keys.append(c.arena, .{ .t = clock.float(at.*) / 1000, .v = 1, .y = LINEAR });
            at.* = try total(c, at.*, n, len);
            return n;
        }
    };
    for (events) |e| {
        const s, const f = .{ try clk.sec(get(e, "startTime"), cx.diag), try clk.sec(get(e, "endTime"), cx.diag) };
        const n = try Loops.loops(cx, &ev, &rep, long, s);
        try ev.append(cx.arena, .{ .t = s, .v = 1 - (clock.float(rep) - s * 1000) / length_ + clock.float(n) });
        try ev.append(cx.arena, .{ .t = s, .v = try cx.num(get(e, "start")), .y = (try curves.tween(cx, e, all)).y });
        const end = try cx.num(get(e, "end"));
        try ev.append(cx.arena, .{ .t = f, .v = end, .y = LINEAR });
        // Phira's next loop in whole ms, 0 when before it (an unsigned cast)
        const x = f * 1000 + length_ * (1 - end);
        rep = if (x > 0) clock.floor(x + 0.5) else .{ .int = 0 };
    }
    const n = try Loops.loops(cx, &ev, &rep, long, 2000);
    if (clock.float(n) > 1) try ev.append(cx.arena, .{ .t = clock.float(clock.sub(rep, .{ .int = long })) / 1000, .v = clock.float(n) });
    curves.tops(ev.items);
    return .{ .keys = ev.items };
}

/// a control list (posControl...) as points [distance, value] in floor units, false at Phira's default: each point
/// eases to the next by the next one's easing (parse_ctrl_events), the first run back 2 floor units before it
pub fn control(cx: Ctx, o: *Out, list: Value, comptime key: []const u8, tol: f64, relative: bool) Error!bool {
    if (!clock.truthy(list)) return false;
    const first = try clock.index(cx, list, 1);
    if (!clock.truthy(first)) return false;
    const items = base.items(list);
    if (items.len == 2 and clock.is(try clock.field(cx, first, "easing"), 1) and @abs(try cx.num(get(first, key)) - 1) < 1e-4) return false;
    const keys = try cx.arena.alloc(Key, items.len);
    for (items, keys, 0..) |e, *k, i| {
        const y = if (i + 1 < items.len) curves.curve(try clock.easing(cx, try clock.field(cx, items[i + 1], "easing"))) else null;
        k.* = .{ .t = try cx.num(try clock.field(cx, e, "x")) / 540, .v = try cx.num(get(e, key)), .y = y };
    }
    curves.tops(keys);
    var ev: Channel = .{ .keys = keys };
    const times = try cx.arena.alloc(f64, keys.len + 1);
    times[0] = keys[0].t - 2;
    for (keys, times[1..]) |k, *t| t.* = k.t;
    const segs = try bake.bake(cx, bake.one(&ev, true), 1, times, .{ tol, 0, 0, 0 }, relative);
    try o.s("[");
    const from = o.len();
    for (segs.list, 0..) |g, i| {
        if (i == 0 or g.va[0] != segs.list[i - 1].vb[0]) {
            try o.comma(from);
            try o.s("[");
            try o.num(g.a);
            try o.s(",");
            try o.num(g.va[0]);
            try o.s("]");
        }
        if (g.b > g.a) {
            try o.comma(from);
            try o.s("[");
            try o.num(g.b);
            try o.s(",");
            try o.num(g.vb[0]);
            try o.s("]");
        }
    }
    try o.s("]");
    return true;
}
