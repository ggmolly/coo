//! an open project and its history: a gesture previews its ops, each preview replacing the last, then commits
const std = @import("std");
const Allocator = std.mem.Allocator;
const Arena = std.heap.ArenaAllocator;
const base = @import("base");
const json = base.json;
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;
const apply_zig = @import("apply.zig");
const Op = apply_zig.Op;
const Change = apply_zig.Change;

const Error = base.Error;

/// ops of the history with their values, all in one arena
const Step = struct {
    ops: []const Op,
    arena: Arena,
};

/// session.lua. the document's allocator is gpa. every op given is copied: the history holds ops, never copies
/// of the document. what a call reports (changes, dirty, heard, tells) is read before the next call
pub const Session = struct {
    gpa: Allocator,
    doc: Doc,
    /// a set of ids, of the notes and events of the line being edited
    selection: std.AutoArrayHashMapUnmanaged(Id, void) = .empty,
    /// the line being edited
    line: ?Id,
    active: bool = false,
    /// the running gesture's ops, and what takes them back, each with its values
    held: []const Op = &.{},
    held_values: Arena,
    back: std.ArrayList(Op) = .empty,
    back_values: Arena,
    /// the inverse ops no one keeps
    spare: std.ArrayList(Op) = .empty,
    spare_values: Arena,
    undone: std.ArrayList(Step) = .empty,
    redone: std.ArrayList(Step) = .empty,
    log: std.ArrayList(Change) = .empty,
    touched: apply_zig.Dirty = .empty,
    told: ?[]const Op = null,
    /// a step taken from a pile, kept while it is told
    spent: ?Step = null,
    called: bool = false,
    loaded: bool = false,
    sorted: std.ArrayList(Id) = .empty,

    /// owns the document from here, its first line the one edited
    pub fn init(gpa: Allocator, doc: Doc) Session {
        return .{
            .gpa = gpa,
            .doc = doc,
            .line = first(&doc),
            .held_values = .init(gpa),
            .back_values = .init(gpa),
            .spare_values = .init(gpa),
        };
    }

    fn first(doc: *const Doc) ?Id {
        return if (doc.lines.items.len > 0) doc.lines.items[0].id else null;
    }

    fn forget(self: *Session) void {
        for (self.undone.items) |*s| s.arena.deinit();
        for (self.redone.items) |*s| s.arena.deinit();
        self.undone.clearRetainingCapacity();
        self.redone.clearRetainingCapacity();
    }

    pub fn deinit(self: *Session) void {
        const gpa = self.gpa;
        self.forget();
        if (self.spent) |*s| s.arena.deinit();
        self.undone.deinit(gpa);
        self.redone.deinit(gpa);
        self.selection.deinit(gpa);
        self.held_values.deinit();
        self.back.deinit(gpa);
        self.back_values.deinit();
        self.spare.deinit(gpa);
        self.spare_values.deinit();
        self.log.deinit(gpa);
        self.touched.deinit(gpa);
        self.sorted.deinit(gpa);
        self.doc.deinit();
        self.* = undefined;
    }

    // every call reports only what it did
    fn begin(self: *Session) void {
        self.log.clearRetainingCapacity();
        self.touched.clearRetainingCapacity();
        self.called = false;
        self.loaded = false;
        self.told = null;
        if (self.spent) |*s| s.arena.deinit();
        self.spent = null;
    }

    fn place(self: *const Session) ?u32 {
        const w = self.doc.where(self.line orelse return null) orelse return null;
        return if (w.list == .lines) w.index else null;
    }

    // the line edited, gone with the ops (undone, or deleted in the browser), passes to the one at its place or the last
    fn run(self: *Session, ops: []const Op, values: Allocator, inv: *std.ArrayList(Op)) Error!void {
        const at = self.place() orelse 0;
        try apply_zig.apply(&self.doc, values, ops, inv, &self.touched, &self.log);
        if (self.place() == null) {
            const lines = self.doc.lines.items;
            self.line = if (lines.len == 0) null else lines[@min(at, lines.len - 1)].id;
        }
    }

    // applies ops whose inverse no one keeps
    fn drop(self: *Session, ops: []const Op) Error!void {
        defer {
            self.spare.clearRetainingCapacity();
            _ = self.spare_values.reset(.retain_capacity);
        }
        try self.run(ops, self.spare_values.allocator(), &self.spare);
    }

    // takes the running gesture's preview back
    fn unwind(self: *Session) Error!void {
        defer {
            self.back.clearRetainingCapacity();
            _ = self.back_values.reset(.retain_capacity);
        }
        try self.drop(self.back.items);
    }

    // previews the held ops again
    fn again(self: *Session) Error!void {
        self.run(self.held, self.back_values.allocator(), &self.back) catch |err| {
            self.held = &.{};
            return err;
        };
    }

    /// the ops over the document as it was before the gesture. a refused preview leaves the gesture running with
    /// nothing previewed
    pub fn preview(self: *Session, ops: []const Op) Error!void {
        self.begin();
        self.called = true;
        if (self.active) try self.unwind();
        self.held = &.{};
        _ = self.held_values.reset(.retain_capacity);
        self.held = try apply_zig.copy(self.held_values.allocator(), ops);
        self.active = true;
        try self.again();
    }

    /// takes the preview back, the gesture still running: what session.lua's preview(fn) does before calling fn
    pub fn rewind(self: *Session) Error!void {
        self.begin();
        if (self.active) try self.unwind();
    }

    fn stop(self: *Session) Error!void {
        if (!self.active) return;
        self.active = false;
        self.called = true;
        try self.unwind();
    }

    pub fn cancel(self: *Session) Error!void {
        self.begin();
        try self.stop();
    }

    /// ends the gesture as one step, of ops when given instead of the last preview
    pub fn commit(self: *Session, ops: ?[]const Op) Error!void {
        if (ops) |given| try self.preview(given) else self.begin();
        if (!self.active) return;
        self.active = false;
        if (self.held.len == 0) return;
        try self.undone.ensureUnusedCapacity(self.gpa, 1);
        // the step's arena is the one of the inverse's values
        var step_arena = self.back_values;
        const back = step_arena.allocator().dupe(Op, self.back.items) catch |err| {
            self.back_values = step_arena;
            return err;
        };
        self.back_values = .init(self.gpa);
        self.back.clearRetainingCapacity();
        self.undone.appendAssumeCapacity(.{ .ops = back, .arena = step_arena });
        for (self.redone.items) |*s| s.arena.deinit();
        self.redone.clearRetainingCapacity();
        self.told = self.held;
    }

    // a step of history: its ops are applied and what takes them back joins the other pile
    fn step(self: *Session, from: *std.ArrayList(Step), to: *std.ArrayList(Step)) Error!void {
        self.begin();
        try self.stop();
        try to.ensureUnusedCapacity(self.gpa, 1);
        const taken = from.pop() orelse return;
        self.called = true;
        var arena: Arena = .init(self.gpa);
        errdefer {
            arena.deinit();
            from.appendAssumeCapacity(taken);
        }
        defer self.spare.clearRetainingCapacity();
        try self.run(taken.ops, arena.allocator(), &self.spare);
        const back = try arena.allocator().dupe(Op, self.spare.items);
        to.appendAssumeCapacity(.{ .ops = back, .arena = arena });
        self.spent = taken;
        self.told = taken.ops;
    }

    pub fn undo(self: *Session) Error!void {
        try self.step(&self.undone, &self.redone);
    }

    pub fn redo(self: *Session) Error!void {
        try self.step(&self.redone, &self.undone);
    }

    pub fn canUndo(self: *const Session) bool {
        return self.undone.items.len > 0;
    }

    pub fn canRedo(self: *const Session) bool {
        return self.redone.items.len > 0;
    }

    /// ops from elsewhere, under a running gesture and outside the history. the edited line passes to its
    /// neighbour when it goes. refused ops change nothing, the gesture's preview runs again over them
    pub fn remote(self: *Session, ops: []const Op) Error!void {
        self.begin();
        self.called = true;
        if (self.active) try self.unwind();
        const done = self.drop(ops);
        if (self.active) try self.again();
        return done;
    }

    /// line stays the one edited when null
    pub fn select(self: *Session, ids: []const Id, line: ?Id) Allocator.Error!void {
        self.begin();
        self.called = true;
        self.selection.clearRetainingCapacity();
        for (ids) |id| try self.selection.put(self.gpa, id, {});
        self.line = line orelse self.line;
    }

    /// the selection sorted by text, valid until the next call
    pub fn selected(self: *Session) Allocator.Error![]const Id {
        self.sorted.clearRetainingCapacity();
        try self.sorted.appendSlice(self.gpa, self.selection.keys());
        // ids are unique: a total order
        std.sort.pdq(Id, self.sorted.items, &self.doc, struct {
            fn less(doc: *const Doc, a: Id, b: Id) bool {
                return std.mem.lessThan(u8, doc.text(a), doc.text(b));
            }
        }.less);
        return self.sorted.items;
    }

    /// another document in place of this one, owned from here and logged as reset: no gesture, no history
    pub fn load(self: *Session, doc: Doc) void {
        self.begin();
        self.forget();
        self.active = false;
        self.held = &.{};
        _ = self.held_values.reset(.retain_capacity);
        self.back.clearRetainingCapacity();
        _ = self.back_values.reset(.retain_capacity);
        self.selection.clearRetainingCapacity();
        self.doc.deinit();
        self.doc = doc;
        self.line = first(&self.doc);
        self.loaded = true;
    }

    /// whether a gesture runs
    pub fn busy(self: *const Session) bool {
        return self.active;
    }

    /// what the last call alone changed, in order, rewind included: a host replays it after every call.
    /// a load gives a single reset
    pub fn changes(self: *const Session) []const Change {
        return if (self.loaded) &[_]Change{.reset} else self.log.items;
    }

    /// the lines the last call alone changed, rewind included, none after a load. session.lua's `changed` is
    /// given the union of a rewind's and the preview's that follows
    pub fn dirty(self: *const Session) []const Id {
        return self.touched.keys();
    }

    /// whether session.lua calls `changed` for the last call (twice for an undo or redo cancelling a gesture:
    /// dirty is the lines of both)
    pub fn tells(self: *const Session) bool {
        return self.called;
    }

    /// the step the last call committed (undo and redo included), what session.lua gives `heard`
    pub fn heard(self: *const Session) ?[]const Op {
        return self.told;
    }
};

// the ids of a document's lists, kept by replaying a change log
const Mirror = struct {
    bpm: std.ArrayList(Id) = .empty,
    lines: std.ArrayList(Line) = .empty,

    const Line = struct { id: Id, lists: [6]std.ArrayList(Id) = @splat(.empty) };

    fn of(arena: Allocator, doc: *const Doc) !Mirror {
        var m: Mirror = .{};
        for (doc.bpm.items) |b| try m.bpm.append(arena, b.id);
        for (doc.lines.items) |*line| {
            var copy: Line = .{ .id = line.id };
            for (line.notes.items) |n| try copy.lists[0].append(arena, n.id);
            for (line.tracks, 1..) |track, i| for (track.items) |e| try copy.lists[i].append(arena, e.id);
            try m.lines.append(arena, copy);
        }
        return m;
    }

    fn list(self: *Mirror, at: doc_zig.Where) *std.ArrayList(Id) {
        if (at.list == .bpm) return &self.bpm;
        return &self.lines.items[at.line].lists[@backingInt(at.list) - @backingInt(doc_zig.List.notes)];
    }

    fn replay(self: *Mirror, arena: Allocator, doc: *const Doc, changes: []const Change) !void {
        const t = std.testing;
        var moved: std.AutoHashMapUnmanaged(Id, Line) = .empty;
        for (changes) |change| switch (change) {
            .remove => |p| if (p.at.list == .lines) {
                const line = self.lines.orderedRemove(p.at.index);
                try t.expectEqual(p.id, line.id);
                try moved.put(arena, p.id, line);
            } else try t.expectEqual(p.id, self.list(p.at).orderedRemove(p.at.index)),
            .insert => |p| if (p.at.list == .lines)
                try self.lines.insert(arena, p.at.index, moved.get(p.id) orelse .{ .id = p.id })
            else
                try self.list(p.at).insert(arena, p.at.index, p.id),
            .set => |p| try t.expectEqual(p.id, if (p.at.list == .lines) self.lines.items[p.at.index].id else self.list(p.at).items[p.at.index]),
            .meta, .root => {},
            .reset => self.* = try of(arena, doc),
        };
        const want = try of(arena, doc);
        try t.expectEqualSlices(Id, want.bpm.items, self.bpm.items);
        try t.expectEqual(want.lines.items.len, self.lines.items.len);
        for (want.lines.items, self.lines.items) |a, b| {
            try t.expectEqual(a.id, b.id);
            for (a.lists, b.lists) |x, y| try t.expectEqualSlices(Id, x.items, y.items);
        }
    }
};

fn written(arena: Allocator, doc: *const Doc) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    try @import("json.zig").write(doc, &out.writer);
    return out.written();
}

test "the steps give the lua's document, undoing them all the first, and the change log follows each" {
    const gpa = std.testing.allocator;
    const fixtures = @import("fixtures");
    const project = @import("json.zig");
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    var diag: base.Diagnostic = .{};
    var s: Session = .init(gpa, try project.parse(gpa, fixtures.altale, &diag));
    defer s.deinit();
    const first = try written(arena, &s.doc);
    var mirror: Mirror = try .of(arena, &s.doc);

    const root = try json.parse(arena, fixtures.steps);
    for (json.items(root.map.get("steps"))) |step| {
        const name = step.map.get("do").string;
        const text = step.map.get("ops");
        const ops = if (text == .string) try apply_zig.readOps(arena, &s.doc, text.string, &diag) else &.{};
        if (std.mem.eql(u8, name, "preview")) {
            try s.preview(ops);
        } else if (std.mem.eql(u8, name, "commit")) {
            try s.commit(null);
        } else if (std.mem.eql(u8, name, "commit ops")) {
            try s.commit(ops);
        } else if (std.mem.eql(u8, name, "cancel")) {
            try s.cancel();
        } else if (std.mem.eql(u8, name, "undo")) {
            try s.undo();
        } else if (std.mem.eql(u8, name, "redo")) {
            try s.redo();
        } else {
            try std.testing.expectEqualStrings("select", name);
            var ids: std.ArrayList(Id) = .empty;
            for (json.items(step.map.get("ids"))) |id| try ids.append(arena, try s.doc.intern(id.string));
            const line = step.map.get("line");
            try s.select(ids.items, if (line == .string) try s.doc.intern(line.string) else null);
        }
        try mirror.replay(arena, &s.doc, s.changes());
    }
    var final = try project.parse(gpa, root.map.get("final").string, &diag);
    defer final.deinit();
    try std.testing.expectEqualStrings(try written(arena, &final), try written(arena, &s.doc));

    try s.cancel();
    try mirror.replay(arena, &s.doc, s.changes());
    while (s.canUndo()) {
        try s.undo();
        try mirror.replay(arena, &s.doc, s.changes());
    }
    try std.testing.expectEqualStrings(first, try written(arena, &s.doc));
}
