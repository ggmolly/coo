//! the pure parts of the editor's link between the game and a browser window.
//! sockets, signing, the song's transfer and the order of the handlers stay in each host
const std = @import("std");
const Allocator = std.mem.Allocator;
const json = @import("base").json;
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const apply = @import("apply.zig");
const Op = apply.Op;

/// seconds between two ticks of the link
pub const TICK = 0.25;
/// seconds a playing follower may be off before it seeks
pub const JUMP = 0.25;
/// seconds the sound's owner may be off what it said before it corrects
pub const DRIFT = 0.02;
/// the least seconds between two playback states said
pub const SAY_EVERY = 0.1;
/// the bytes of json of the ops one message carries, an op longer than that goes alone
pub const TEXT = 12000;

/// id is "" for none, ahead counts the transactions the server didn't ack yet
pub const Have = struct { id: []const u8, name: []const u8, edited: f64, count: u32, n: u32, dirty: bool, ahead: u32 };

/// live, open by a side, ask (the project when the two ids differ, else the version) or snap from a side
pub const Outcome = struct {
    what: What,
    side: Side,

    pub const What = enum { live, open, ask, snap };
    pub const Side = enum { game, window, none };
};

// cold: changes made unpaired or before a reload, whose transactions are gone
fn cold(have: Have) bool {
    return have.dirty and have.ahead == 0;
}

/// what happens to the project once both ends said `have`, the same on both.
/// mine is the game's and theirs the window's, as link.lua's outcome(game, window)
pub fn outcome(mine: Have, theirs: Have) Outcome {
    const game, const window = .{ mine, theirs };
    if (game.id.len == 0 and window.id.len == 0) return .{ .what = .live, .side = .none };
    if (game.id.len == 0 or window.id.len == 0) return .{ .what = .open, .side = if (game.id.len != 0) .window else .game };
    if (!std.mem.eql(u8, game.id, window.id)) return .{ .what = .ask, .side = .none };
    if (game.n == window.n) {
        if (!cold(game) and !cold(window)) return .{ .what = .live, .side = .none };
        if (cold(game) and !window.dirty) return .{ .what = .snap, .side = .game };
        if (cold(window) and !game.dirty) return .{ .what = .snap, .side = .window };
    } else {
        var high: Outcome.Side, var low = .{ .game, window };
        if (window.n > game.n) high, low = .{ .window, game };
        if (!cold(low)) return .{ .what = .snap, .side = high };
    }
    return .{ .what = .ask, .side = .none };
}

/// the whole project as ops that build it from an empty one
pub fn snapshot(arena: Allocator, doc: *const Doc) Allocator.Error![]Op {
    var count: usize = 2 + doc.bpm.items.len + doc.lines.items.len + @intFromBool(doc.blocks != null);
    for (doc.lines.items) |line| {
        count += line.notes.items.len;
        for (line.tracks) |track| count += track.items.len;
    }
    var ops: std.ArrayList(Op) = try .initCapacity(arena, count);
    // the root's keys in project.ts's order, as Object.entries gives them
    const meta = &doc.meta;
    const audio: json.Value = if (meta.audio) |a| .{ .map = .{
        .keys = &.{ "hash", "size", "type" },
        .values = try arena.dupe(json.Value, &.{ .{ .string = a.hash }, .{ .float = a.size }, .{ .string = a.type } }),
    } } else .nil;
    const values = try arena.dupe(json.Value, &.{
        .{ .string = meta.title },       .{ .string = meta.composer }, .{ .string = meta.charter },
        .{ .string = meta.illustrator }, .{ .string = meta.level },    .{ .float = meta.difficulty },
        .{ .float = meta.bar },          audio,                        if (meta.cover) |cover| .{ .string = cover } else .nil,
    });
    const keys = &.{ "title", "composer", "charter", "illustrator", "level", "difficulty", "bar", "audio", "cover" };
    ops.appendAssumeCapacity(.{ .set = .{ .id = .root, .k = .meta, .v = .{ .map = .{ .keys = keys, .values = values } } } });
    ops.appendAssumeCapacity(.{ .set = .{ .id = .root, .k = .offset, .v = .{ .float = doc.offset } } });
    if (doc.blocks) |text| {
        // the document only holds blocks it wrote itself
        const blocks = json.parse(arena, text) catch |err| switch (err) {
            error.Json => unreachable,
            error.OutOfMemory => return error.OutOfMemory,
        };
        ops.appendAssumeCapacity(.{ .set = .{ .id = .root, .k = .blocks, .v = blocks } });
    }
    for (doc.bpm.items) |b| ops.appendAssumeCapacity(.{ .put = .{ .list = .bpm, .in = null, .v = .{ .bpm = b } } });
    for (doc.lines.items) |*line| {
        ops.appendAssumeCapacity(.{ .put = .{ .list = .lines, .in = null, .v = .{ .line = doc_zig.head(line) } } });
        for (doc_zig.CHILDREN) |list| {
            if (list == .notes) {
                for (line.notes.items) |o| ops.appendAssumeCapacity(.{ .put = .{ .list = list, .in = line.id, .v = .{ .note = o } } });
            } else for (line.tracks[@backingInt(doc_zig.trackOf(list))].items) |o| {
                ops.appendAssumeCapacity(.{ .put = .{ .list = list, .in = line.id, .v = .{ .ev = o } } });
            }
        }
    }
    return ops.items;
}

/// ops in parts of at most limit bytes of json (each op's and a comma), each valid alone.
/// the document gives the text of the ops' ids
pub fn cut(arena: Allocator, doc: *const Doc, ops: []const Op, limit: usize) Allocator.Error![]const []const Op {
    var parts: std.ArrayList([]const Op) = .empty;
    var first: usize = 0;
    var size: u64 = 0;
    for (ops, 0..) |op, i| {
        var counter: std.Io.Writer.Discarding = .init(&.{});
        apply.writeOp(doc, op, &counter.writer) catch unreachable;
        const length = counter.fullCount() + 1;
        if (size + length > limit and i > first) {
            try parts.append(arena, ops[first..i]);
            first, size = .{ i, 0 };
        }
        size += length;
    }
    try parts.append(arena, ops[first..]);
    return parts.items;
}

/// an end's own transactions the server didn't ack yet, in the order they were sent
pub const Pending = struct {
    gpa: Allocator,
    /// the number of the last part pushed
    sent: u32 = 0,
    parts: std.ArrayList(Part) = .empty,
    /// the copies of the pending ops, freed once none is pending
    copies: std.heap.ArenaAllocator,

    pub const Part = struct { i: u32, ops: []const Op };

    pub fn init(gpa: Allocator) Pending {
        return .{ .gpa = gpa, .copies = .init(gpa) };
    }

    pub fn deinit(self: *Pending) void {
        self.parts.deinit(self.gpa);
        self.copies.deinit();
        self.* = undefined;
    }

    /// keeps a copy of the ops, returns the part's number
    pub fn push(self: *Pending, ops: []const Op) Allocator.Error!u32 {
        try self.parts.ensureUnusedCapacity(self.gpa, 1);
        const arena = self.copies.allocator();
        const kept = try arena.dupe(Op, ops);
        for (kept) |*op| if (op.* == .set) {
            op.set.v = try copy(arena, op.set.v);
        };
        self.sent += 1;
        self.parts.appendAssumeCapacity(.{ .i = self.sent, .ops = kept });
        return self.sent;
    }

    /// drops the first part when it is i. false when i is neither it nor the last snapshot: nothing to mark
    pub fn ack(self: *Pending, i: u32, last_snap: u32) bool {
        if (self.parts.items.len > 0 and self.parts.items[0].i == i) {
            _ = self.parts.orderedRemove(0);
            if (self.parts.items.len == 0) _ = self.copies.reset(.retain_capacity);
            return true;
        }
        return i == last_snap;
    }

    /// every pending op in order
    pub fn own(self: *const Pending, arena: Allocator) Allocator.Error![]Op {
        var count: usize = 0;
        for (self.parts.items) |p| count += p.ops.len;
        var ops: std.ArrayList(Op) = try .initCapacity(arena, count);
        for (self.parts.items) |p| ops.appendSliceAssumeCapacity(p.ops);
        return ops.items;
    }

    pub fn clear(self: *Pending) void {
        self.parts.clearRetainingCapacity();
        _ = self.copies.reset(.retain_capacity);
    }

    fn copy(arena: Allocator, v: json.Value) Allocator.Error!json.Value {
        return switch (v) {
            .nil, .bool, .int, .float => v,
            .string => |s| .{ .string = try arena.dupe(u8, s) },
            .list => |items| list: {
                const out = try arena.alloc(json.Value, items.len);
                for (items, out) |item, *o| o.* = try copy(arena, item);
                break :list .{ .list = out };
            },
            .map => |m| map: {
                const keys = try arena.alloc([]const u8, m.keys.len);
                for (m.keys, keys) |key, *k| k.* = try arena.dupe(u8, key);
                const values = try arena.alloc(json.Value, m.values.len);
                for (m.values, values) |item, *o| o.* = try copy(arena, item);
                break :map .{ .map = .{ .keys = keys, .values = values } };
            },
        };
    }
};

/// the song is at `at` seconds when the game's clock says `time` ms
pub const Transport = struct { v: u32, playing: bool, at: f64, time: f64, rate: f64 };

/// where the song should be
pub fn target(tr: Transport, now_ms: f64) f64 {
    return if (tr.playing) tr.at + (now_ms - tr.time) / 1000 * tr.rate else tr.at;
}

/// whether the clock is further from the target than JUMP while playing, 0.001 paused
pub fn off(tr: Transport, clock: f64, now_ms: f64) bool {
    return @abs(clock - target(tr, now_ms)) > @as(f64, if (tr.playing) JUMP else 0.001);
}

const HAVES = [6]Have{
    .{ .id = "", .name = "", .edited = 0, .count = 0, .n = 0, .dirty = false, .ahead = 0 },
    .{ .id = "a", .name = "A", .edited = 1, .count = 3, .n = 4, .dirty = false, .ahead = 0 },
    .{ .id = "a", .name = "A", .edited = 2, .count = 3, .n = 4, .dirty = true, .ahead = 0 },
    .{ .id = "a", .name = "A", .edited = 3, .count = 3, .n = 4, .dirty = true, .ahead = 2 },
    .{ .id = "a", .name = "A", .edited = 4, .count = 3, .n = 7, .dirty = true, .ahead = 0 },
    .{ .id = "b", .name = "B", .edited = 5, .count = 1, .n = 2, .dirty = false, .ahead = 0 },
};

// link.lua's outcome(HAVES[g], HAVES[w]) at g * 6 + w, from parity/editor-link.lua --table
const OUTCOMES = [36]Outcome{
    .{ .what = .live, .side = .none },
    .{ .what = .open, .side = .game },
    .{ .what = .open, .side = .game },
    .{ .what = .open, .side = .game },
    .{ .what = .open, .side = .game },
    .{ .what = .open, .side = .game },
    .{ .what = .open, .side = .window },
    .{ .what = .live, .side = .none },
    .{ .what = .snap, .side = .window },
    .{ .what = .live, .side = .none },
    .{ .what = .snap, .side = .window },
    .{ .what = .ask, .side = .none },
    .{ .what = .open, .side = .window },
    .{ .what = .snap, .side = .game },
    .{ .what = .ask, .side = .none },
    .{ .what = .ask, .side = .none },
    .{ .what = .ask, .side = .none },
    .{ .what = .ask, .side = .none },
    .{ .what = .open, .side = .window },
    .{ .what = .live, .side = .none },
    .{ .what = .ask, .side = .none },
    .{ .what = .live, .side = .none },
    .{ .what = .snap, .side = .window },
    .{ .what = .ask, .side = .none },
    .{ .what = .open, .side = .window },
    .{ .what = .snap, .side = .game },
    .{ .what = .ask, .side = .none },
    .{ .what = .snap, .side = .game },
    .{ .what = .ask, .side = .none },
    .{ .what = .ask, .side = .none },
    .{ .what = .open, .side = .window },
    .{ .what = .ask, .side = .none },
    .{ .what = .ask, .side = .none },
    .{ .what = .ask, .side = .none },
    .{ .what = .ask, .side = .none },
    .{ .what = .live, .side = .none },
};

test "outcome is link.lua's for 6 x 6 haves, a snapshot applied to an empty project gives the project" {
    for (HAVES, 0..) |game, g| for (HAVES, 0..) |window, w| {
        try std.testing.expectEqual(OUTCOMES[g * 6 + w], outcome(game, window));
    };
    const gpa = std.testing.allocator;
    const write = @import("json.zig").write;
    var diag: @import("base").Diagnostic = .{};
    var doc = try @import("json.zig").parse(gpa, @import("fixtures").altale, &diag);
    defer doc.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    // ops cross to another document as their json, which interns their ids there
    var text: std.Io.Writer.Allocating = .init(arena.allocator());
    try apply.writeOps(&doc, try snapshot(arena.allocator(), &doc), &text.writer);
    var copy: Doc = try .init(gpa, doc.id);
    defer copy.deinit();
    var inv: std.ArrayList(Op) = .empty;
    defer inv.deinit(gpa);
    var dirty: apply.Dirty = .empty;
    defer dirty.deinit(gpa);
    try apply.apply(&copy, try apply.readOps(arena.allocator(), &copy, text.written(), &diag), &inv, &dirty, null);
    var want: std.Io.Writer.Allocating = .init(arena.allocator());
    var got: std.Io.Writer.Allocating = .init(arena.allocator());
    try write(&doc, &want.writer);
    try write(&copy, &got.writer);
    try std.testing.expectEqualStrings(want.written(), got.written());
}
