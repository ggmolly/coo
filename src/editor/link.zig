//! the pure parts of the editor's link between the game and a browser window.
//! sockets, signing, the song's transfer and the order of the handlers stay in each host
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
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
/// what an end's ops and messages are: two ends of another version can't pair
pub const VERSION = 2;

/// id is "" for none, n is the server's last stamp seen (from its clock in ms, over a u32), ahead counts the
/// transactions it didn't ack yet, v is the end's VERSION
pub const Have = struct { id: []const u8, name: []const u8, edited: f64, count: u32, n: f64, dirty: bool, ahead: u32, v: u32 = VERSION };

/// live, open by a side, ask (the project when the two ids differ, else the version), snap from a side, or update
/// the side of an older version
pub const Outcome = struct {
    what: What,
    side: Side,

    pub const What = enum { live, open, ask, snap, update };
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
    if (game.v != window.v) return .{ .what = .update, .side = if (game.v < window.v) .game else .window };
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

fn held(text: ?[]const u8) base.Value {
    return if (text) |s| .{ .string = s } else .null;
}

/// the whole project as ops that build it from an empty one
pub fn snapshot(arena: Allocator, doc: *const Doc) Allocator.Error![]Op {
    var ops: std.ArrayList(Op) = .empty;
    // the root's keys in project.ts's order, as Object.entries gives them
    const meta = &doc.meta;
    const audio: base.Value = if (meta.audio) |a|
        try base.object(arena, &.{ "hash", "size", "type" }, &.{ .{ .string = a.hash }, .{ .float = a.size }, .{ .string = a.type } })
    else
        .null;
    const values = [_]base.Value{
        held(meta.title),       held(meta.composer),       held(meta.charter),
        held(meta.illustrator), .{ .string = meta.level }, .{ .float = meta.difficulty },
        .{ .float = meta.bar }, audio,                     held(meta.cover),
    };
    const keys = &.{ "title", "composer", "charter", "illustrator", "level", "difficulty", "bar", "audio", "cover" };
    try ops.append(arena, .{ .set = .{ .id = .root, .k = .meta, .v = try base.object(arena, keys, &values) } });
    try ops.append(arena, .{ .set = .{ .id = .root, .k = .offset, .v = .{ .float = doc.offset } } });
    if (doc.blocks) |text| {
        // the document only holds blocks it wrote itself
        const blocks = base.parse(arena, text) catch |err| switch (err) {
            error.Json => unreachable,
            error.OutOfMemory => return error.OutOfMemory,
        };
        try ops.append(arena, .{ .set = .{ .id = .root, .k = .blocks, .v = blocks } });
    }
    const blank: doc_zig.Stage = .{};
    inline for (@typeInfo(doc_zig.Stage).@"struct".field_names) |name| {
        const x = @field(doc.stage, name);
        if (!doc_zig.eql(x, @field(blank, name))) try ops.append(arena, .{ .set = .{ .id = .root, .k = @field(apply.Key, name), .v = try doc_zig.valueOf(arena, doc, .bpm, name, x) } });
    }
    inline for (doc_zig.ROOTS) |list| for (@field(doc, @tagName(list)).items) |*o| {
        const kind = comptime doc_zig.kindOf(list);
        try ops.append(arena, .{ .put = .{ .list = list, .in = null, .v = @unionInit(doc_zig.Item, @tagName(kind), if (kind == .line) doc_zig.head(o) else o.*) } });
        if (kind == .line) inline for (doc_zig.CHILDREN) |c| {
            const of = if (c == .notes) o.notes.items else o.tracks[@backingInt(doc_zig.trackOf(c))].items;
            for (of) |x| try ops.append(arena, .{ .put = .{ .list = c, .in = o.id, .v = @unionInit(doc_zig.Item, if (c == .notes) "note" else "ev", x) } });
        };
    };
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

/// an end's own transactions the server didn't ack yet, in the order they were sent. each part is kept as its
/// ops' json, so readOps interns their ids in whichever document applies them
pub const Pending = struct {
    gpa: Allocator,
    /// the number of the last part pushed
    sent: u32 = 0,
    parts: std.ArrayList(Part) = .empty,

    /// text is owned, a json list of ops
    pub const Part = struct { i: u32, text: []const u8 };

    pub fn init(gpa: Allocator) Pending {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Pending) void {
        self.clear();
        self.parts.deinit(self.gpa);
        self.* = undefined;
    }

    /// keeps the ops' json, the document giving their ids' text, returns the part's number
    pub fn push(self: *Pending, doc: *const Doc, ops: []const Op) Allocator.Error!u32 {
        try self.parts.ensureUnusedCapacity(self.gpa, 1);
        var out: std.Io.Writer.Allocating = .init(self.gpa);
        errdefer out.deinit();
        apply.writeOps(doc, ops, &out.writer) catch return error.OutOfMemory;
        const text = try out.toOwnedSlice();
        self.sent += 1;
        self.parts.appendAssumeCapacity(.{ .i = self.sent, .text = text });
        return self.sent;
    }

    /// drops the first part when it is i. false when i is neither it nor the last snapshot: nothing to mark
    pub fn ack(self: *Pending, i: u32, last_snap: u32) bool {
        if (self.parts.items.len > 0 and self.parts.items[0].i == i) {
            self.gpa.free(self.parts.orderedRemove(0).text);
            return true;
        }
        return i == last_snap;
    }

    /// every pending op in order, as one json list
    pub fn own(self: *const Pending, arena: Allocator) Allocator.Error![]const u8 {
        var size: usize = 2;
        for (self.parts.items) |p| size += p.text.len - 1;
        var out: std.ArrayList(u8) = try .initCapacity(arena, size);
        out.appendAssumeCapacity('[');
        for (self.parts.items) |p| {
            // a part's text without its brackets
            const inner = p.text[1 .. p.text.len - 1];
            if (inner.len == 0) continue;
            if (out.items.len > 1) out.appendAssumeCapacity(',');
            out.appendSliceAssumeCapacity(inner);
        }
        out.appendAssumeCapacity(']');
        return out.items;
    }

    pub fn clear(self: *Pending) void {
        for (self.parts.items) |p| self.gpa.free(p.text);
        self.parts.clearRetainingCapacity();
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

// the old link.lua's outcome(HAVES[g], HAVES[w]) at g * 6 + w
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
    var old = HAVES[1];
    old.v = 1;
    try std.testing.expectEqual(Outcome{ .what = .update, .side = .game }, outcome(old, HAVES[1]));
    const gpa = std.testing.allocator;
    const write = doc_zig.write;
    var diag: base.Diagnostic = .{};
    var doc = try doc_zig.parse(gpa, @import("fixtures").altale, &diag);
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
    try apply.apply(&copy, arena.allocator(), try apply.readOps(arena.allocator(), &copy, text.written(), &diag), &inv, &dirty, null);
    var want: std.Io.Writer.Allocating = .init(arena.allocator());
    var got: std.Io.Writer.Allocating = .init(arena.allocator());
    try write(&doc, &want.writer);
    try write(&copy, &got.writer);
    try std.testing.expectEqualStrings(want.written(), got.written());
}
