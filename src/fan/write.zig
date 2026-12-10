//! rpe.lua's text: the extras written key by key with C's numbers, and the chart's numbers as tophc reads back
//! the text the lua writes
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const fmt = base.fmt;
const json = base.json;
const Value = json.Value;
const clock = @import("clock.zig");

const Ctx = clock.Ctx;
const Error = clock.Error;

/// json text in the arena, as rpe.lua builds its strings
pub const Out = struct {
    a: std.Io.Writer.Allocating,

    pub fn init(arena: Allocator) Out {
        return .{ .a = .init(arena) };
    }

    pub fn len(o: *Out) usize {
        return o.a.written().len;
    }

    pub fn since(o: *Out, from: usize) []const u8 {
        return o.a.written()[from..];
    }

    /// drops what was written past `n`
    pub fn cut(o: *Out, n: usize) void {
        o.a.shrinkRetainingCapacity(n);
    }

    pub fn s(o: *Out, text: []const u8) Error!void {
        o.a.writer.writeAll(text) catch return error.OutOfMemory;
    }

    /// a "," unless at `from`, where a list starts
    pub fn comma(o: *Out, from: usize) Error!void {
        if (o.len() != from) try o.s(",");
    }

    /// %.9g
    pub fn g9(o: *Out, x: f64) Error!void {
        fmt.g(&o.a.writer, x, 9) catch return error.OutOfMemory;
    }

    /// %d of a number lua already took as an integer
    pub fn int(o: *Out, v: i64) Error!void {
        fmt.int(&o.a.writer, v) catch return error.OutOfMemory;
    }

    /// %.{digits}f
    pub fn fixed(o: *Out, x: f64, digits: u8) Error!void {
        fmt.fixed(&o.a.writer, x, digits) catch return error.OutOfMemory;
    }

    pub fn quote(o: *Out, text: []const u8) Error!void {
        return quoted(o, text);
    }
};

/// numbers as a json list, each divided by d
pub fn numbers(o: *Out, v: []const f64, d: f64) Error!void {
    try o.s("[");
    for (v, 0..) |x, i| {
        if (i > 0) try o.s(",");
        try o.g9(x / d);
    }
    try o.s("]");
}

/// numbers() of a list of the chart, ipairs and lua's arithmetic
pub fn numbersOf(cx: Ctx, o: *Out, v: Value, d: f64) Error!void {
    try o.s("[");
    for (try clock.ipairs(cx, v), 0..) |x, i| {
        if (i > 0) try o.s(",");
        try o.g9(try cx.num(x) / d);
    }
    try o.s("]");
}

/// a json string, every control byte, quote and backslash as \u00XX
fn quoted(o: *Out, text: []const u8) Error!void {
    try o.s("\"");
    var from: usize = 0;
    for (text, 0..) |c, i| {
        if (c >= 0x20 and c != 0x7f and c != '"' and c != '\\') continue;
        try o.s(text[from..i]);
        o.a.writer.print("\\u{x:0>4}", .{c}) catch return error.OutOfMemory;
        from = i + 1;
    }
    try o.s(text[from..]);
    try o.s("\"");
}

/// %d of string.format: the integer a number is, else lua's error naming its argument
pub fn integer(cx: Ctx, n: clock.Number, arg: u8) Error!i64 {
    if (n == .int) return n.int;
    const x = n.float;
    const two63: f64 = 9223372036854775808;
    if (x == @floor(x) and x >= -two63 and x < two63) return @intFromFloat(x);
    return cx.diag.refusef(cx.arena, "bad argument #{d} to 'format' (number has no integer representation)", .{arg});
}

/// the chart's text as rpe.lua writes it, counted but not kept: each number is read back as tophc reads it, and
/// `bad` is where tophc stops at the first one it refuses
pub const Text = struct {
    cx: Ctx,
    pos: u64 = 0,
    bad: ?u64 = null,

    pub fn lit(t: *Text, comptime text: []const u8) void {
        t.pos += text.len;
    }

    fn mark(t: *Text, at: u64) void {
        if (t.bad == null) t.bad = at;
    }

    /// tophc's refusal at a place of the text
    pub fn refuse(cx: Ctx, at: u64) Error {
        return cx.diag.refusef(cx.arena, "bad chart json at byte {d}", .{at});
    }

    /// %.9g, read back as a float
    pub fn float(t: *Text, x: f64) f32 {
        var buf: [32]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        fmt.g(&w, x, 9) catch unreachable;
        const text = w.buffered();
        // "inf" and "nan" stop the reader where they start, "-inf" and "-nan" where they end
        if (!std.math.isFinite(x)) {
            t.mark(if (text[0] == '-') t.pos + text.len else t.pos);
            t.pos += text.len;
            return 0;
        }
        const f: f32 = @floatCast(std.fmt.parseFloat(f64, text) catch unreachable);
        t.pos += text.len;
        if (!std.math.isFinite(f)) t.mark(t.pos);
        return f;
    }

    fn digits(v: i64) u64 {
        var n: u64 = @intFromBool(v < 0) + 1;
        var u = @abs(v);
        while (u >= 10) : (u /= 10) n += 1;
        return n;
    }

    /// %d, read back as an integer: at most 2^53 once a double
    pub fn int(t: *Text, v: i64) i64 {
        t.pos += digits(v);
        const x: f64 = @floatFromInt(v);
        if (@abs(x) > 9007199254740992.0) t.mark(t.pos);
        return @intFromFloat(x);
    }

    /// %d, read back as a float
    pub fn whole(t: *Text, v: i64) f32 {
        t.pos += digits(v);
        return @floatCast(@as(f64, @floatFromInt(v)));
    }
};
