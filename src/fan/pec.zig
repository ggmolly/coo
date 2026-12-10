//! PEC text read into the tree of an RPE chart, as pec.lua builds it, with the units and rules Phira reads it by.
//! the words are lua values (tonumber(w) or w), so arithmetic and comparisons follow lua's, and where lua would
//! raise on them the chart is refused as "malformed"
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const json = base.json;
const Value = json.Value;
const clock = @import("clock.zig");

pub const Error = base.Error;
pub const Diagnostic = base.Diagnostic;

/// line ids past this are refused: lua would make a table for every id up to it
pub const MAX_LINES = 1 << 16;

const Channel = enum { moveXEvents, moveYEvents, rotateEvents, alphaEvents, speedEvents };
const CHANNELS = [_][]const u8{ "moveXEvents", "moveYEvents", "rotateEvents", "alphaEvents", "speedEvents" };

// what a line command sets: its channel, then value * scale + shift. PEC's canvas is 2048x1400 from its bottom left
const Set = struct { channel: Channel, scale: Value, shift: Value };
const MOVE = [_]Set{
    .{ .channel = .moveXEvents, .scale = .{ .float = @as(f64, 1350) / 2048 }, .shift = .{ .int = -675 } },
    .{ .channel = .moveYEvents, .scale = .{ .float = @as(f64, 900) / 1400 }, .shift = .{ .int = -450 } },
};
const ROTATE = [_]Set{.{ .channel = .rotateEvents, .scale = .{ .int = 1 }, .shift = .{ .int = 0 } }};
const ALPHA = [_]Set{.{ .channel = .alphaEvents, .scale = .{ .int = 1 }, .shift = .{ .int = 0 } }};
const SPEED = [_]Set{.{ .channel = .speedEvents, .scale = .{ .float = @as(f64, 4.5) * 0.83175 / 5.85 }, .shift = .{ .int = 0 } }};

// the command, what it sets and whether it has an end beat (the others set their value at once)
const Command = struct { name: []const u8, sets: []const Set, lasts: bool };
const COMMANDS = [_]Command{
    .{ .name = "cp", .sets = &MOVE, .lasts = false },
    .{ .name = "cd", .sets = &ROTATE, .lasts = false },
    .{ .name = "ca", .sets = &ALPHA, .lasts = false },
    .{ .name = "cv", .sets = &SPEED, .lasts = false },
    .{ .name = "cm", .sets = &MOVE, .lasts = true },
    .{ .name = "cr", .sets = &ROTATE, .lasts = true },
    .{ .name = "cf", .sets = &ALPHA, .lasts = true },
};
const TYPES = [_][]const u8{ "n1", "n2", "n3", "n4" };

const Event = struct { n: i64, from: Value, to: Value, value: Value, ease: Value };
const Note = struct {
    type: i64,
    start: Value,
    end: Value,
    x: Value,
    above: Value,
    fake: Value,
    speed: Value = .{ .int = 1 },
    size: Value = .nil,
    visible: ?f64 = null,
};
const Line = struct {
    notes: std.ArrayList(Note) = .empty,
    channels: [5]std.ArrayList(Event) = @splat(.empty),
};
// a baked event, as events() leaves it
const Baked = struct { from: Value, to: Value, start: Value, end: Value, ease: Value };

fn malformed(diag: *Diagnostic) Error {
    return diag.refuse("malformed");
}

fn space(ch: u8) bool {
    return ch == ' ' or (ch >= '\t' and ch <= '\r');
}

fn isNumber(v: Value) bool {
    return v == .int or v == .float;
}

fn float(v: Value) f64 {
    return switch (v) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
        else => unreachable,
    };
}

// lua's i < f and f < i, exact for every i64 (no NaN reaches them)
fn intBelow(i: i64, f: f64) bool {
    if (f >= 0x1p63) return true;
    if (f < -0x1p63) return false;
    const up: i64 = @ceil(f);
    return i < up;
}

fn floatBelow(f: f64, i: i64) bool {
    if (f >= 0x1p63) return false;
    if (f < -0x1p63) return true;
    const down: i64 = @floor(f);
    return down < i;
}

// lua's a < b of two numbers
fn below(a: Value, b: Value) bool {
    return switch (a) {
        .int => |x| switch (b) {
            .int => |y| x < y,
            else => intBelow(x, b.float),
        },
        else => switch (b) {
            .int => |y| floatBelow(a.float, y),
            else => a.float < b.float,
        },
    };
}

fn same(a: Value, b: Value) bool {
    return !below(a, b) and !below(b, a);
}

const Op = enum { add, sub, mul };

// lua arithmetic of two numbers: integers wrap, anything else is a float
fn arith(op: Op, a: Value, b: Value) Value {
    if (a == .int and b == .int) return .{ .int = switch (op) {
        .add => a.int +% b.int,
        .sub => a.int -% b.int,
        .mul => a.int *% b.int,
    } };
    const x = float(a);
    const y = float(b);
    return .{ .float = switch (op) {
        .add => x + y,
        .sub => x - y,
        .mul => x * y,
    } };
}

fn word(text: []const u8) Value {
    const n = base.num.tonumber(text) orelse return .{ .string = text };
    return switch (n) {
        .int => |i| .{ .int = i },
        .float => |f| .{ .float = f },
    };
}

// l:match("<mark>%s*(%S+)")
fn after(l: []const u8, mark: u8) ?[]const u8 {
    var at: usize = 0;
    while (std.mem.findScalarPos(u8, l, at, mark)) |found| {
        at = found + 1;
        var i = at;
        while (i < l.len and space(l[i])) i += 1;
        const start = i;
        while (i < l.len and !space(l[i])) i += 1;
        if (i > start) return l[start..i];
    }
    return null;
}

fn beat(arena: Allocator, b: Value) Allocator.Error!Value {
    const triple = try arena.alloc(Value, 3);
    triple[0..3].* = .{ b, .{ .int = 0 }, .{ .int = 1 } };
    return .{ .list = triple };
}

// the keys of a table with their values, nil ones left out
fn table(arena: Allocator, keys: []const []const u8, values: []const Value) Allocator.Error!Value {
    const k = try arena.alloc([]const u8, keys.len);
    const v = try arena.alloc(Value, keys.len);
    var n: usize = 0;
    for (keys, values) |key, value| {
        if (value == .nil) continue;
        k[n] = key;
        v[n] = value;
        n += 1;
    }
    return .{ .map = .{ .keys = k[0..n], .values = v[0..n] } };
}

// the index of the line, made with those before it when new. lua indexes a missing line (an error) for an id
// that isn't a whole number from 0
fn line(arena: Allocator, lines: *std.ArrayList(Line), id: Value, diag: *Diagnostic) Error!usize {
    if (!isNumber(id)) return malformed(diag);
    const k = arith(.add, id, .{ .int = 1 });
    const index: i64 = switch (k) {
        .int => |i| i,
        else => if (k.float == @floor(k.float) and k.float >= 1 and k.float <= MAX_LINES) @floor(k.float) else return malformed(diag),
    };
    if (index < 1 or index > MAX_LINES) return malformed(diag);
    const want: usize = @intCast(index);
    if (lines.items.len < want) try lines.appendNTimes(arena, .{}, want - lines.items.len);
    return want - 1;
}

// tonumber(text)
fn tonumber(text: []const u8) Value {
    const v = word(text);
    return if (v == .string) .nil else v;
}

// sorted by end then start as Phira does, an event starting inside the one before it waits for its end.
// `value` is what the channel holds before its first event (its first value when nil)
fn events(arena: Allocator, list: []Event, first: Value, diag: *Diagnostic) Error![]Baked {
    // lua compares these while sorting and taking math.max: two or more must all be numbers
    for (list) |e| if (!isNumber(e.from) or list.len > 1 and !isNumber(e.to)) return malformed(diag);
    // n is unique: a total order
    std.sort.pdq(Event, list, {}, struct {
        fn lessThan(_: void, a: Event, b: Event) bool {
            if (!same(a.to, b.to)) return below(a.to, b.to);
            if (!same(a.from, b.from)) return below(a.from, b.from);
            return a.n < b.n;
        }
    }.lessThan);
    const out = try arena.alloc(Baked, list.len);
    var last: Value = .{ .float = -std.math.inf(f64) };
    var value = first;
    for (list, out) |e, *baked| {
        baked.* = .{
            .from = if (below(e.from, last)) last else e.from,
            .to = e.to,
            .start = if (value == .nil) e.value else value,
            .end = e.value,
            .ease = e.ease,
        };
        last = e.to;
        value = e.value;
    }
    return out;
}

// Phira shows a line's notes only from (-alpha - 100) / 10 beats before theirs while its alpha is -100 to -999:
// the alpha when it would show (a change after that isn't followed). alphas are sorted by end
fn ahead(alphas: []const Baked, at: Value) ?f64 {
    var lo: usize = 0;
    var hi = alphas.len;
    while (lo < hi) {
        const mid = (lo + hi + 1) / 2;
        if (!below(at, alphas[mid - 1].to)) lo = mid else hi = mid - 1;
    }
    if (lo == 0) return null;
    const value = alphas[lo - 1].end;
    if (!below(value, .{ .int = 0 })) return null;
    const w: f64 = switch (value) {
        .int => |v| @floatFromInt(-%v),
        else => @floor(-value.float),
    };
    return if (w >= 100 and w < 1000) (w - 100) / 10 else null;
}

// Phira hides a line's notes at an alpha from -1 to -2, its other negative ones set what isn't drawn
fn hidden(v: Value) Value {
    if (!below(v, .{ .int = 0 })) return v;
    const w: f64 = switch (v) {
        .int => |i| @floatFromInt(-%i),
        else => @floor(-v.float),
    };
    return if (w != 1) .{ .int = 0 } else v;
}

/// errors: pec.lua's messages
pub fn parse(arena: Allocator, text: []const u8, diag: *Diagnostic) Error!Value {
    var lines: std.ArrayList(Line) = .empty;
    var bpms: std.ArrayList(Value) = .empty;
    var note: ?struct { line: usize, i: usize } = null;
    var rows = std.mem.tokenizeAny(u8, text, "\r\n");
    while (rows.next()) |l| {
        // only the first 8 words are ever read
        var t: [9]Value = @splat(.nil);
        var n: usize = 1;
        var i: usize = 0;
        while (i < l.len) {
            while (i < l.len and space(l[i])) i += 1;
            const start = i;
            while (i < l.len and !space(l[i])) i += 1;
            if (i > start and n < t.len) {
                t[n] = word(l[start..i]);
                n += 1;
            }
        }
        const cmd = if (t[1] == .string) t[1].string else "";
        if (std.mem.eql(u8, cmd, "bp")) {
            try bpms.append(arena, try table(arena, &.{ "startTime", "bpm" }, &.{ try beat(arena, t[2]), t[3] }));
        } else if (for (TYPES, 1..) |name, kind| {
            if (std.mem.eql(u8, cmd, name)) break @as(i64, @intCast(kind));
        } else null) |kind| {
            // a hold has its end beat before its x
            const at: usize = if (kind == 2) 5 else 4;
            if (!isNumber(t[at])) return malformed(diag);
            const x = arith(.mul, t[at], .{ .int = 675 });
            const index = try line(arena, &lines, t[2], diag);
            const owner = &lines.items[index];
            try owner.notes.append(arena, .{
                .type = kind,
                .start = t[3],
                .end = t[at - 1],
                .x = .{ .float = float(x) / 1024 },
                .above = t[at + 1],
                .fake = t[at + 2],
            });
            note = .{ .line = index, .i = owner.notes.items.len - 1 };
        } else if (for (COMMANDS) |command| {
            if (std.mem.eql(u8, cmd, command.name)) break command;
        } else null) |command| {
            const owner = &lines.items[try line(arena, &lines, t[2], diag)];
            const at: usize = if (command.lasts) 5 else 4;
            const ease = t[at + command.sets.len];
            for (command.sets, 0..) |set, k| {
                const given = t[at + k];
                if (!isNumber(given)) return malformed(diag);
                const list = &owner.channels[@intFromEnum(set.channel)];
                try list.append(arena, .{
                    .n = @intCast(list.items.len),
                    .from = t[3],
                    .to = t[at - 1],
                    .value = arith(.add, arith(.mul, given, set.scale), set.shift),
                    .ease = ease,
                });
            }
        }
        // the last note's speed and size, on its line or the next one
        if (after(l, '#')) |speed| {
            const last = note orelse return malformed(diag);
            lines.items[last.line].notes.items[last.i].speed = tonumber(speed);
        }
        if (after(l, '&')) |size| {
            const last = note orelse return malformed(diag);
            lines.items[last.line].notes.items[last.i].size = tonumber(size);
        }
    }
    const bpm_list: Value = .{ .list = bpms.items };
    const time = try clock.newClock(arena, bpm_list, diag);

    const out = try arena.alloc(Value, lines.items.len);
    for (lines.items, out) |*l, *tree| {
        const speeds = &l.channels[@intFromEnum(Channel.speedEvents)];
        var first: Value = .{ .float = std.math.inf(f64) };
        for (speeds.items) |s| {
            if (!isNumber(s.from)) return malformed(diag);
            if (below(s.from, first)) first = s.from;
        }
        // Phira holds a line at 0 until its first speed rather than running that one back
        if (below(.{ .int = 0 }, first)) try speeds.append(arena, .{
            .n = -1,
            .from = .{ .int = 0 },
            .to = .{ .int = 0 },
            .value = .{ .int = 0 },
            .ease = .nil,
        });
        var baked: [5][]Baked = undefined;
        for (&l.channels, &baked, 0..) |*list, *b, k| {
            const from: Value = if (k == @intFromEnum(Channel.speedEvents)) .{ .int = 0 } else .nil;
            b.* = try events(arena, list.items, from, diag);
        }
        const alphas = baked[@intFromEnum(Channel.alphaEvents)];
        for (l.notes.items) |*n| {
            if (alphas.len == 0) break;
            // a single alpha's end may be anything: lua compares it with the note's beat
            if (!isNumber(alphas[0].to)) return malformed(diag);
            // lua compares the note's beat with the alphas' ends, then takes from it
            if (!isNumber(n.start)) return malformed(diag);
            const lead = ahead(alphas, n.start) orelse continue;
            const at = float(n.start);
            const shown = ahead(alphas, .{ .float = at - lead }) orelse lead;
            if (time.marks.len == 0) return malformed(diag);
            n.visible = time.at(at + 0.0) - time.at((at - shown) + 0.0);
        }
        for (alphas) |*e| {
            e.start = hidden(e.start);
            e.end = hidden(e.end);
        }

        const notes = try arena.alloc(Value, l.notes.items.len);
        for (l.notes.items, notes) |n, *v| v.* = try table(arena, &.{
            "type", "startTime", "endTime", "positionX", "above", "isFake", "speed", "size", "visibleTime",
        }, &.{
            .{ .int = n.type },         try beat(arena, n.start), try beat(arena, n.end), n.x, n.above, n.fake, n.speed,
            n.size,                     if (n.visible) |s| .{ .float = s } else .nil,
        });
        const layer_values = try arena.alloc(Value, 5);
        for (baked, layer_values) |list, *v| {
            const items = try arena.alloc(Value, list.len);
            for (list, items) |e, *item| item.* = try table(arena, &.{ "startTime", "endTime", "start", "end", "easingType" }, &.{
                try beat(arena, e.from), try beat(arena, e.to), e.start, e.end, e.ease,
            });
            v.* = .{ .list = items };
        }
        const layers = try arena.alloc(Value, 1);
        layers[0] = .{ .map = .{ .keys = &CHANNELS, .values = layer_values } };
        tree.* = try table(arena, &.{ "father", "Texture", "notes", "eventLayers" }, &.{
            .{ .int = -1 }, .{ .string = "line.png" }, .{ .list = notes }, .{ .list = layers },
        });
    }

    // Phira takes 150 ms off a PEC offset
    const start = std.mem.findAny(u8, text, "-0123456789.") orelse return malformed(diag);
    var end = start;
    while (end < text.len and (std.ascii.isDigit(text[end]) or text[end] == '-' or text[end] == '.')) end += 1;
    const offset = word(text[start..end]);
    if (!isNumber(offset)) return malformed(diag);
    const meta = try table(arena, &.{"offset"}, &.{arith(.sub, offset, .{ .int = 150 })});
    return table(arena, &.{ "BPMList", "META", "judgeLineList" }, &.{ bpm_list, meta, .{ .list = out } });
}
