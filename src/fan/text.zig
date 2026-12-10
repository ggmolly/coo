//! rpe.lua's text, GIF and control lists of a line
const std = @import("std");
const base = @import("base");
const json = base.json;
const Value = json.Value;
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
const get = clock.get;
const idx = clock.idx;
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

fn noMarks(cx: Ctx, s: []const u8) Error![]const u8 {
    const out = try cx.arena.alloc(u8, s.len);
    const n = std.mem.replace(u8, s, "%P%", "", out);
    return out[0 .. s.len - n * 3];
}

fn text(cx: Ctx, v: Value) Error![]const u8 {
    return if (v == .string) v.string else cx.malformed();
}

/// the text between x and y at p (0 to 1) as Phira writes it: numbers marked %P% count, a text grows from or
/// shrinks to its start, anything else stays x
pub fn typed(cx: Ctx, x0: []const u8, y0: []const u8, p0: f64) Error![]const u8 {
    var x, var y, var p = .{ x0, y0, p0 };
    const nx, const ny = .{ try noMarks(cx, x), try noMarks(cx, y) };
    if (nx.len != x.len and ny.len != y.len) {
        if (p >= 1) return ny;
        if (p <= 0) return nx;
        const a = json.number(numeral(nx)) orelse 0;
        const b = json.number(numeral(ny)) orelse 0;
        var o: Out = .init(cx.arena);
        try o.fixed(a + p * (b - a), if (base.num.fmod(a, 1) == 0 and base.num.fmod(b, 1) == 0) 0 else 3);
        return o.since(0);
    }
    p = min(1, max(0, p));
    if (y.len == 0) x, y, p = .{ y, nx, 1 - p };
    const lx, const ly = .{ utf8len(x), utf8len(y) };
    if (x.len == 0) return chars(cx, y, @floor(p * (ly orelse return cx.malformed()) + 0.5));
    if (std.mem.startsWith(u8, y, x)) {
        const a, const b = .{ lx orelse return cx.malformed(), ly orelse return cx.malformed() };
        return chars(cx, y, a + @floor((b - a) * p));
    }
    if (std.mem.startsWith(u8, x, y)) {
        const a, const b = .{ lx orelse return cx.malformed(), ly orelse return cx.malformed() };
        return chars(cx, x, b + @floor((a - b) * (1 - p) + 0.5));
    }
    return nx;
}

fn numeral(s: []const u8) Value {
    const n = base.num.tonumber(s) orelse return .nil;
    return switch (n) {
        .int => |i| .{ .int = i },
        .float => |f| .{ .float = f },
    };
}

fn same(a: Value, b: Value) bool {
    if (a == .string and b == .string) return std.mem.eql(u8, a.string, b.string);
    const x, const y = .{ json.number(a), json.number(b) };
    if (x != null and y != null) return x.? == y.?;
    return @intFromEnum(a) == @intFromEnum(b) and (a == .nil or a == .bool and a.bool == b.bool);
}

/// text events as the steps of what the line says, keyed as the others ("" before the first), one a tick at most
/// while an event runs (fewer past SPLITS a key). the last key's text is shown as written
pub fn says(cx: Ctx, o: *Out, events: []const Value, clk: Clock, tick: f64, all: *const curves.Curves) Error!void {
    var ev = try curves.channel(Value, cx, events, clk, 1, all, .{ .string = "" }, null);
    const keys = ev.keys;
    const from = o.len();
    var last: []const u8 = "";
    const times = try cx.arena.alloc(f64, keys.len);
    for (keys, times) |k, *t| t.* = k.t;
    // numbers only: a total order but for NaN
    std.sort.pdq(f64, times, {}, struct {
        fn lt(_: void, a: f64, b: f64) bool {
            return a < b;
        }
    }.lt);
    var budget: f64 = @floatFromInt(curves.SPLITS * times.len);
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
                break :said try typed(cx, try text(cx, key.v), try text(cx, next.v), p);
            } else try text(cx, key.v);
            if (!std.mem.eql(u8, said, last)) {
                try o.comma(from);
                try o.s("{\"time\":");
                try o.g9(t / tick);
                try o.s(",\"text\":");
                try o.quote(said);
                try o.s("}");
                last = said;
            }
        }
    }
}

/// a GIF's length in ms, the sum of its frames' delays (hundredths of a second), read without its pixels
pub fn length(gif: []const u8) f64 {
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
            return @floatFromInt(sum);
        }
    }
}

/// how many times a GIF `long` ms long has played, as keys (parse_gif_events): from 0 it plays on, an event sets
/// where it is and from its end it plays on from there. Phira wraps it to 0 at each loop's end, these count on (the
/// same frame), and it holds after its loops up to 2000 s
pub fn played(cx: Ctx, events: []const Value, clk: Clock, all: *const curves.Curves, long: f64) Error!Channel {
    var ev: std.ArrayList(Key) = try .initCapacity(cx.arena, events.len * 4 + 3);
    ev.appendAssumeCapacity(.{ .t = 0, .v = 0, .y = LINEAR });
    var rep: f64 = 0;
    const Loops = struct {
        // the loops ending before t from rep on: a key where the first ends, rep past them, and how many. the
        // count is guessed then set to what testing one loop at a time gives
        fn loops(c: Ctx, keys: *std.ArrayList(Key), at: *f64, len: f64, t: f64) Error!f64 {
            var n = max(0, @ceil((t * 1000 - at.*) / len));
            while (n > 0 and t <= (at.* + (n - 1) * len) / 1000) n = n - 1;
            while (t > (at.* + n * len) / 1000) n = n + 1;
            if (n > 0) try keys.append(c.arena, .{ .t = at.* / 1000, .v = 1, .y = LINEAR });
            at.* = at.* + n * len;
            return n;
        }
    };
    for (events) |e| {
        const s, const f = .{ try clk.sec(get(e, "startTime"), cx.diag), try clk.sec(get(e, "endTime"), cx.diag) };
        const n = try Loops.loops(cx, &ev, &rep, long, s);
        const end = try cx.num(get(e, "end"));
        try ev.append(cx.arena, .{ .t = s, .v = 1 - (rep - s * 1000) / long + n });
        try ev.append(cx.arena, .{ .t = s, .v = try cx.num(get(e, "start")), .y = (try curves.tween(cx, e, all)).y });
        try ev.append(cx.arena, .{ .t = f, .v = end, .y = LINEAR });
        // Phira's next loop in whole ms, 0 when before it (an unsigned cast)
        const x = f * 1000 + long * (1 - end);
        rep = if (x > 0) @floor(x + 0.5) else 0;
    }
    const n = try Loops.loops(cx, &ev, &rep, long, 2000);
    if (n > 1) try ev.append(cx.arena, .{ .t = (rep - long) / 1000, .v = n });
    curves.tops(ev.items);
    return .{ .keys = ev.items };
}

/// a control list (posControl...) as points [distance, value] in floor units, false at Phira's default: each point
/// eases to the next by the next one's easing (parse_ctrl_events), the first run back 2 floor units before it
pub fn control(cx: Ctx, o: *Out, list: Value, comptime key: []const u8, tol: f64, relative: bool) Error!bool {
    if (!clock.truthy(list) or !clock.truthy(idx(list, 1))) return false;
    const first = idx(list, 1);
    if (list == .list and list.list.len == 2 and clock.is(get(first, "easing"), 1) and @abs(try cx.num(get(first, key)) - 1) < 1e-4) return false;
    const items = json.items(list);
    const keys = try cx.arena.alloc(Key, items.len);
    for (items, keys, 0..) |e, *k, i| {
        const y = if (i + 1 < items.len) curves.curve(try clock.easing(cx, get(items[i + 1], "easing"))) else null;
        k.* = .{ .t = try cx.num(get(e, "x")) / 540, .v = try cx.num(get(e, key)), .y = y };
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
            try o.g9(g.a);
            try o.s(",");
            try o.g9(g.va[0]);
            try o.s("]");
        }
        if (g.b > g.a) {
            try o.comma(from);
            try o.s("[");
            try o.g9(g.b);
            try o.s(",");
            try o.g9(g.vb[0]);
            try o.s("]");
        }
    }
    try o.s("]");
    return true;
}
