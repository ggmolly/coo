//! rpe.lua's clock: beats, the BPM list and seconds. also how its tables are read here: a field, an item, a
//! number lua's arithmetic takes
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const json = base.json;
const Value = json.Value;

pub const Error = base.Error;
pub const Diagnostic = base.Diagnostic;

/// what a call converts with: its arena, and where a refusal says why
pub const Ctx = struct {
    arena: Allocator,
    diag: *Diagnostic,

    /// what lua raises by itself on the chart (arithmetic on nil, indexing a number)
    pub fn malformed(cx: Ctx) Error {
        return cx.diag.refuse("malformed");
    }

    /// a value lua's arithmetic takes: a number, or a string tonumber reads
    pub fn num(cx: Ctx, v: Value) Error!f64 {
        return json.arith(v) orelse cx.malformed();
    }
};

/// t.key, nil for anything but an object
pub fn get(t: Value, key: []const u8) Value {
    return if (t == .map) t.map.get(key) else .nil;
}

/// t[i], i from 1
pub fn idx(t: Value, i: usize) Value {
    return if (t == .list and i >= 1 and i <= t.list.len) t.list[i - 1] else .nil;
}

/// what lua can index: a table, or a string (whose fields the chart names are nil)
fn indexable(t: Value) bool {
    return t == .map or t == .list or t == .string;
}

/// t.key as lua reads it: "malformed" where it raises
pub fn field(cx: Ctx, t: Value, key: []const u8) Error!Value {
    return if (indexable(t)) get(t, key) else cx.malformed();
}

/// t[i] as lua reads it: "malformed" where it raises
pub fn index(cx: Ctx, t: Value, i: usize) Error!Value {
    return if (indexable(t)) idx(t, i) else cx.malformed();
}

/// ipairs(v): "malformed" where lua_geti raises
pub fn ipairs(cx: Ctx, v: Value) Error![]const Value {
    return if (indexable(v)) json.items(v) else cx.malformed();
}

/// n * k + more items, checked: usize is 32 bits on wasm32
pub fn count(n: usize, k: usize, more: usize) Error!usize {
    const product = std.math.mul(usize, n, k) catch return error.OutOfMemory;
    return std.math.add(usize, product, more) catch error.OutOfMemory;
}

/// neither nil nor false
pub fn truthy(v: Value) bool {
    return switch (v) {
        .nil => false,
        .bool => |b| b,
        else => true,
    };
}

/// v == x as lua compares: only a number equals a number
pub fn is(v: Value, x: f64) bool {
    return if (json.number(v)) |n| n == x else false;
}

/// v or a default: nil and false give `or_`
pub fn either(v: Value, or_: Value) Value {
    return if (truthy(v)) v else or_;
}

/// a number of lua, whose integers wrap
pub const Number = base.num.Number;

pub fn float(n: Number) f64 {
    return switch (n) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
    };
}

// math.floor's result: an integer when it fits
fn fit(f: f64) Number {
    return if (f >= -0x1p63 and f < 0x1p63) .{ .int = @intFromFloat(f) } else .{ .float = f };
}

pub fn floor(x: f64) Number {
    return fit(@floor(x));
}

pub fn ceil(x: f64) Number {
    return fit(@ceil(x));
}

pub fn add(a: Number, b: Number) Number {
    if (a == .int and b == .int) return .{ .int = a.int +% b.int };
    return .{ .float = float(a) + float(b) };
}

pub fn sub(a: Number, b: Number) Number {
    if (a == .int and b == .int) return .{ .int = a.int -% b.int };
    return .{ .float = float(a) - float(b) };
}

pub fn mul(a: Number, b: Number) Number {
    if (a == .int and b == .int) return .{ .int = a.int *% b.int };
    return .{ .float = float(a) * float(b) };
}

/// to the nearest integer, a half to the even one as Python does
pub fn round(x: f64) Number {
    const f = floor(x);
    const d = x - float(f);
    const odd = if (f == .int) @mod(f.int, 2) == 1 else base.num.fmod(f.float, 2) == 1;
    return if (d > 0.5 or d == 0.5 and odd) add(f, .{ .int = 1 }) else f;
}

/// a beat [bar, num, den] as one number
pub fn beat(t: Value, diag: *Diagnostic) Error!f64 {
    const cx: Ctx = .{ .arena = undefined, .diag = diag };
    return try cx.num(idx(t, 1)) + try cx.num(idx(t, 2)) / try cx.num(idx(t, 3));
}

/// Phira plays an easing it doesn't know (0, negative, past 29) as linear
pub fn easing(cx: Ctx, n: Value) Error!f64 {
    if (!truthy(n)) return 1;
    const x = json.number(n) orelse return cx.malformed();
    return if (x >= 1 and x <= 29) x else 1;
}

/// a manifest's value as Phira reads it, whether the manifest gave a string (a line of info.yml) or not (json)
pub fn number(v: Value) ?f64 {
    if (!truthy(v)) return null;
    return json.arith(v);
}

pub fn yes(v: Value) bool {
    return switch (v) {
        .bool => |b| b,
        .string => |s| std.ascii.eqlIgnoreCase(s, "true"),
        else => false,
    };
}

/// META.RPEVersion as Phira reads it: a whole number, or a string of one, within an int32, else 160
pub fn version(v: Value) f64 {
    var x: ?f64 = json.number(v);
    if (v == .string) {
        const s = v.string;
        const digits = s[@intFromBool(s.len > 0 and (s[0] == '-' or s[0] == '+'))..];
        const whole = digits.len > 0 and for (digits) |c| {
            if (!std.ascii.isDigit(c)) break false;
        } else true;
        x = if (whole) json.arith(v) else null;
    }
    const n = x orelse return 160;
    const two31: f64 = 2147483648;
    return if (base.num.fmod(n, 1) == 0 and n >= -two31 and n < two31) n else 160;
}

/// bpm: the mark's bpm as written (rpe.lua keeps it so: it fails only where it's used), num its value as lua's
/// arithmetic takes it, null when it takes none
pub const Mark = struct {
    beat: f64,
    sec: f64,
    bpm: Value,
    num: ?f64,

    /// mark.bpm in arithmetic: "malformed" as lua's arithmetic on nil or "abc" raises
    pub fn tempo(m: Mark, diag: *Diagnostic) Error!f64 {
        return m.num orelse diag.refuse("malformed");
    }
};

/// the bpm list's marks, and beats to seconds through them
pub const Clock = struct {
    marks: []const Mark,
    /// whether the marks' beats only grow, so the last one at or before a beat is found by halving
    sorted: bool,

    pub fn of(marks: []const Mark) Clock {
        for (1..marks.len) |i| if (!(marks[i - 1].beat <= marks[i].beat)) return .{ .marks = marks, .sorted = false };
        return .{ .marks = marks, .sorted = true };
    }

    /// clock(t): "malformed" for a beat lua can't do arithmetic on, then as at()
    pub fn sec(self: Clock, t: Value, diag: *Diagnostic) Error!f64 {
        return self.at(try beat(t, diag), diag);
    }

    /// the same from a beat already summed: "malformed" for no marks or a mark of no numeric bpm
    pub fn at(self: Clock, b: f64, diag: *Diagnostic) Error!f64 {
        if (self.marks.len == 0) return diag.refuse("malformed");
        var mark = self.marks[0];
        if (self.sorted) {
            var lo: usize = 0;
            var hi = self.marks.len;
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                if (self.marks[mid].beat <= b) lo = mid + 1 else hi = mid;
            }
            if (lo > 0) mark = self.marks[lo - 1];
        } else for (self.marks) |m| {
            if (m.beat <= b) mark = m;
        }
        return mark.sec + (b - mark.beat) * 60 / try mark.tempo(diag);
    }
};

/// the bpm list's marks: ipairs(bpms), each { startTime, bpm }. a bpm is only read as a number by the next mark
pub fn newClock(arena: Allocator, bpms: Value, diag: *Diagnostic) Error!Clock {
    const list = json.items(bpms);
    const marks = try arena.alloc(Mark, list.len);
    for (list, marks, 0..) |b, *m, i| {
        const at = try beat(get(b, "startTime"), diag);
        const sec = if (i > 0) marks[i - 1].sec + (at - marks[i - 1].beat) * 60 / try marks[i - 1].tempo(diag) else 0.0;
        const bpm = get(b, "bpm");
        m.* = .{ .beat = at, .sec = sec, .bpm = bpm, .num = json.arith(bpm) };
    }
    return .of(marks);
}
