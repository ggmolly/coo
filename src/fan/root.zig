//! fan charts (RPE json, PEC text) converted to the official chart with their extras
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const ease = @import("ease");
const phc = @import("phc");

pub const clock = @import("clock.zig");
pub const curves = @import("curves.zig");
pub const speed = @import("speed.zig");
pub const bake = @import("bake.zig");
pub const notes = @import("notes.zig");
pub const text = @import("text.zig");
pub const extra = @import("extra.zig");
pub const pec = @import("pec.zig");
pub const write = @import("write.zig");

pub const Error = base.Error;
pub const Diagnostic = base.Diagnostic;

/// the .pez a chart came in. pec: a PEC chart, which a site may say without a package
pub const Package = struct {
    pec: bool = false,
    /// seconds added to the offset the chart's text carries (what library.lua's official does with its site's
    /// offset). null or 0 leaves the chart's own
    offset: ?f64 = null,
    /// the manifest's table
    info: base.Value = .null,
    /// extra.json's text
    extra: ?[]const u8 = null,
    files: ?*const Files = null,
    /// the editor's: lines baked one by one, at its bpm and up to its end whatever the chart says
    fixed: ?*Fixed = null,
};

/// every line is kept (one with nothing to show too), a chart without a real note taken, and each line's extras
/// told apart in `lines`, "{}" for none, in the arena
pub const Fixed = struct { bpm: f64, end: f64, lines: std.ArrayList([]const u8) = .empty };

/// the package's other files: whether it has one, and one's bytes in the arena, null for none
pub const Files = struct {
    ctx: *anyopaque,
    /// null as rpe.lua's absent pkg.has: every file is there
    has: ?*const fn (ctx: *anyopaque, name: []const u8) bool = null,
    /// null as rpe.lua's absent pkg.file: no file is read, a GIF's length is left out
    read: ?*const fn (ctx: *anyopaque, name: []const u8, arena: Allocator) ?[]const u8 = null,
};

/// the chart (RPE json) as an official chart with its extras: rpe.lua's convert, whole
pub fn convert(arena: Allocator, chart: base.Value, pkg: *const Package, diag: *Diagnostic) Error!phc.Chart {
    return bake.convert(arena, chart, pkg, diag);
}

/// library.lua's official: the BOM taken off, then PEC text or Re:PhiEdit json (with "META") converted, or an
/// official chart passed through phc.parseJson with pkg.offset added to its own
pub fn official(arena: Allocator, source: []const u8, pkg: *const Package, diag: *Diagnostic) Error!phc.Chart {
    const body = if (std.mem.startsWith(u8, source, "\xef\xbb\xbf")) source[3..] else source;
    var got = pkg.*;
    got.pec = got.pec or !std.mem.startsWith(u8, body, "{");
    if (got.offset != null and got.offset.? == 0) got.offset = null;
    // rpe.lua is given no package without a manifest
    const none = got.info == .null or got.info == .bool and !got.info.bool;
    const given: Package = if (none) .{ .pec = got.pec, .offset = got.offset } else got;
    if (got.pec) return convert(arena, try pec.parse(arena, body, diag), &given, diag);
    if (std.mem.find(u8, body, "\"META\"") != null) {
        const chart = base.parse(arena, body) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Json => diag.refuse("malformed"),
        };
        return convert(arena, chart, &given, diag);
    }
    const offset = got.offset orelse return phc.parseJson(arena, body, diag);
    return phc.parseJson(arena, try added(arena, body, offset, diag), diag);
}

fn space(ch: u8) bool {
    return ch == ' ' or (ch >= '\t' and ch <= '\r');
}

// the text with `offset` added to the number after its first "offset" key (lua's
// gsub('"offset"%s*:%s*([%d.eE+-]+)', …, 1))
fn added(arena: Allocator, chart: []const u8, offset: f64, diag: *Diagnostic) Error![]const u8 {
    const key = "\"offset\"";
    var from: usize = 0;
    while (std.mem.findPos(u8, chart, from, key)) |at| {
        from = at + 1;
        var i = at + key.len;
        while (i < chart.len and space(chart[i])) i += 1;
        if (i == chart.len or chart[i] != ':') continue;
        i += 1;
        while (i < chart.len and space(chart[i])) i += 1;
        const start = i;
        while (i < chart.len and (std.ascii.isDigit(chart[i]) or std.mem.findScalar(u8, ".eE+-", chart[i]) != null)) i += 1;
        if (i == start) continue;
        const n: f64 = switch (base.num.tonumber(chart[start..i]) orelse return diag.refuse("malformed")) {
            .int => |v| @floatFromInt(v),
            .float => |v| v,
        };
        var out: std.Io.Writer.Allocating = .init(arena);
        const w = &out.writer;
        w.writeAll(chart[0..at]) catch return error.OutOfMemory;
        w.writeAll("\"offset\":") catch return error.OutOfMemory;
        base.writeNumber(w, write.g9(n + offset)) catch return error.OutOfMemory;
        w.writeAll(chart[i..]) catch return error.OutOfMemory;
        return out.written();
    }
    return chart;
}

/// the files the chart's extras name (library.lua's named): each line's texture and hit sounds that aren't
/// built in, then each effect's and video's file
pub fn names(arena: Allocator, chart: *const phc.Chart) Error![]const []const u8 {
    const extras_text = chart.extras orelse return &.{};
    const extras = base.parse(arena, extras_text) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Json => error.Refused,
    };
    var out: std.ArrayList([]const u8) = .empty;
    for (base.items(base.get(extras, "lines"))) |line| {
        try named(arena, &out, base.get(line, "texture"));
        for (base.items(base.get(line, "looks"))) |look| {
            const sound = base.get(look, "sound");
            if (sound == .string and isBuiltin(sound.string)) continue;
            try named(arena, &out, sound);
        }
    }
    for ([_][]const u8{ "effects", "videos" }) |list| {
        for (base.items(base.get(extras, list))) |item| try named(arena, &out, base.get(item, "file"));
    }
    return out.items;
}

fn isBuiltin(sound: []const u8) bool {
    for ([_][]const u8{ "tap", "drag", "flick" }) |name| if (std.mem.eql(u8, sound, name)) return true;
    return false;
}

fn named(arena: Allocator, out: *std.ArrayList([]const u8), v: base.Value) Allocator.Error!void {
    if (v == .string) try out.append(arena, v.string);
}

test {
    _ = clock;
    _ = curves;
    _ = speed;
    _ = bake;
    _ = notes;
    _ = text;
    _ = extra;
    _ = pec;
    _ = write;
}

const testing = std.testing;
const fixtures = @import("fixtures");

// a chart and its extras as json, floats within the old path's %.9g rounding
fn expectNear(want: base.Value, got: base.Value) !void {
    if (base.number(want)) |x| {
        const y = base.number(got) orelse return error.TestUnexpectedResult;
        if (!(@abs(x - y) <= 1e-6 * @max(1, @abs(x)))) return error.TestUnexpectedResult;
        return;
    }
    try testing.expectEqual(std.meta.activeTag(want), std.meta.activeTag(got));
    switch (want) {
        .array => |list| {
            try testing.expectEqual(list.items.len, got.array.items.len);
            for (list.items, got.array.items) |x, y| try expectNear(x, y);
        },
        .object => |map| {
            try testing.expectEqual(map.entries.len, got.object.entries.len);
            for (map.entries, got.object.entries) |x, y| {
                try testing.expectEqualStrings(x.key, y.key);
                try expectNear(x.value, y.value);
            }
        },
        .string => |s| try testing.expectEqualStrings(s, got.string),
        .bool => |b| try testing.expectEqual(b, got.bool),
        else => {},
    }
}

fn treeOf(a: Allocator, file: []const u8) !base.Value {
    var diag: Diagnostic = .{};
    const chart = try phc.decode(a, file, &diag);
    var out: std.Io.Writer.Allocating = .init(a);
    try out.writer.writeAll("[");
    try phc.writeJson(&chart, &out.writer);
    try out.writer.print(",{s}]", .{chart.extras orelse "null"});
    return base.parse(a, out.written());
}

// a site may give anything as a chart: an empty file, its error page
test "a chart without a bpm is refused" {
    for ([_][]const u8{ "", "<html></html>", "{\"META\":{\"RPEVersion\":140},\"BPMList\":[],\"judgeLineList\":[]}" }) |chart| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var diag: Diagnostic = .{};
        try testing.expectError(error.Refused, official(arena.allocator(), chart, &.{ .info = .null, .offset = 0 }, &diag));
    }
}

// as the old rpe.lua and pec.lua were given a .pez: its manifest and offset, no other file
test "fixtures convert to the old path's charts" {
    const cases = [_][3][]const u8{
        .{ fixtures.rpe, fixtures.rpe_info, fixtures.rpe_golden },
        .{ fixtures.rpe_extras, fixtures.rpe_extras_info, fixtures.rpe_extras_golden },
        .{ fixtures.pec, fixtures.pec_info, fixtures.pec_golden },
    };
    for (cases) |case| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var diag: Diagnostic = .{};
        const info = try base.parse(a, case[1]);
        const pkg: Package = .{ .info = info, .offset = base.arith(base.get(info, "offset")) orelse 0 };
        const chart = try official(a, case[0], &pkg, &diag);
        var file: std.ArrayList(u8) = .empty;
        try phc.encode(a, &chart, &file);
        try expectNear(try treeOf(a, case[2]), try treeOf(a, file.items));
    }
}
