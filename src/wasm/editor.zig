//! the editor for ts/editor.ts: documents and sessions are handles, ops, issues and clips cross as json text,
//! and the wrapper rebuilds its mirror of a document by replaying the change log after each call
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");
const Value = std.json.Value;
const phc = @import("phc");
const editor = @import("editor");
const edit = editor.edit;
const link = editor.link;
const abi = @import("abi.zig");
const phcs = @import("phc.zig");
const Doc = editor.Doc;
const Id = editor.Id;
const Op = editor.Op;
const Error = base.Error;

/// fills len bytes at ptr with random ones, for the prefix of a session's ids
extern "env" fn coo_random(ptr: u32, len: u32) void;

const gpa = abi.gpa;

// the ids every gesture makes, as project.ts's module: 4 random digits then a counter
var maker: ?editor.Ids = null;

fn ids() *editor.Ids {
    if (maker == null) {
        var prefix: [4]u8 = undefined;
        coo_random(@intFromPtr(&prefix), prefix.len);
        for (&prefix) |*c| c.* = "0123456789abcdefghijklmnopqrstuvwxyz"[c.* % 36];
        maker = .{ .prefix = prefix };
    }
    return &maker.?;
}

/// a document js holds and a session, each with the bake cache of its lines
const Open = struct { doc: Doc, cache: editor.Cache };
const Edit = struct { session: editor.Session, cache: editor.Cache };

// the document and cache pointers of the handle just made, left in slot 0
var parts: [2]u32 = undefined;

fn handOut(handle: u32, doc: *Doc, cache: *editor.Cache) u32 {
    parts = .{ @intFromPtr(doc), @intFromPtr(cache) };
    abi.out(0, std.mem.asBytes(&parts));
    return handle;
}

// what an export making a handle returns when refused: no handle, the message in slot 0
fn none(err: Error, diag: *const base.Diagnostic) u32 {
    _ = abi.fail(err, diag);
    return 0;
}

// the gestures and the bake refuse without a message where the references raise
fn refusal() base.Diagnostic {
    return .{ .message = "malformed" };
}

fn hold(doc: Doc) u32 {
    var owned = doc;
    const handle = abi.make(Open, .{ .doc = doc, .cache = .init(gpa) }) catch {
        owned.deinit();
        return none(error.OutOfMemory, &.{});
    };
    const open = abi.at(Open, handle);
    return handOut(handle, &open.doc, &open.cache);
}

// the text f writes as its last argument, in the call arena
fn print(comptime f: anytype, args: anytype) Allocator.Error![]const u8 {
    var text: Writer.Allocating = .init(abi.arena());
    @call(.auto, f, args ++ .{&text.writer}) catch return error.OutOfMemory;
    return text.written();
}

// a document of its own with what doc holds
fn copied(doc: *const Doc) Error!Doc {
    var diag = refusal();
    return editor.parse(gpa, try print(editor.write, .{doc}), &diag);
}

/// project.json -> a document handle, slot 0 its document and cache pointers. 0 and the message when refused
export fn coo_editor_open(ptr: u32, len: u32) u32 {
    var diag: base.Diagnostic = .{};
    return hold(editor.parse(gpa, abi.input(ptr, len), &diag) catch |err| return none(err, &diag));
}

/// a document handle holding a copy of the document at doc, as coo_editor_open
export fn coo_editor_copy(doc: u32) u32 {
    return hold(copied(abi.at(Doc, doc)) catch |err| return none(err, &refusal()));
}

export fn coo_editor_open_free(handle: u32) void {
    const open = abi.at(Open, handle);
    open.cache.deinit();
    open.doc.deinit();
    abi.free(Open, handle);
}

/// slot 0: the document's project.json
export fn coo_editor_mirror(doc: u32) u32 {
    abi.out(0, print(editor.write, .{abi.at(Doc, doc)}) catch return abi.refuse("out of memory"));
    return 0;
}

// the change log the wrapper replays: ["i", list, line, index, id, put], ["r", list, line, index], ["s", list, line,
// index, put], ["m", meta], ["o", offset], ["b", blocks]. put is the object's value at the end, null once removed
fn writeChanges(doc: *const Doc, changes: []const editor.Change, w: *Writer) Writer.Error!void {
    try w.writeByte('[');
    for (changes, 0..) |change, i| {
        if (i > 0) try w.writeByte(',');
        switch (change) {
            .insert => |p| {
                try place(w, "i", p.at);
                try w.writeByte(',');
                try std.json.Stringify.encodeJsonString(doc.text(p.id), .{}, w);
                try w.writeByte(',');
                try final(w, doc, p.id);
            },
            .remove => |p| try place(w, "r", p.at),
            .set => |s| {
                try place(w, "s", s.at);
                try w.writeByte(',');
                try final(w, doc, s.id);
            },
            .meta => try writeMeta(w, &doc.meta),
            .root => |k| switch (k) {
                .offset => {
                    try w.writeAll("[\"o\",");
                    try base.writeNumber(w, doc.offset);
                },
                .blocks => try w.print("[\"b\",{s}", .{doc.blocks orelse "null"}),
                else => try writeMeta(w, &doc.meta),
            },
            // a session's load, which the wrapper never calls
            .reset => try w.writeAll("[\"reset\""),
        }
        try w.writeByte(']');
    }
    try w.writeByte(']');
}

fn place(w: *Writer, comptime kind: []const u8, at: editor.Where) Writer.Error!void {
    try w.print("[\"" ++ kind ++ "\",\"{s}\",{d},{d}", .{ @tagName(at.list), at.line, at.index });
}

fn final(w: *Writer, doc: *const Doc, id: Id) Writer.Error!void {
    const at = doc.where(id) orelse return w.writeAll("null");
    const lines = doc.lines.items;
    try editor.writeOp(doc, .{ .put = switch (at.list) {
        .bpm => .{ .list = .bpm, .in = null, .v = .{ .bpm = doc.bpm.items[at.index] } },
        .lines => .{ .list = .lines, .in = null, .v = .{ .line = editor.head(&lines[at.index]) } },
        .notes => .{ .list = .notes, .in = lines[at.line].id, .v = .{ .note = lines[at.line].notes.items[at.index] } },
        .x, .y, .rotate, .alpha, .speed => |list| .{ .list = list, .in = lines[at.line].id, .v = .{
            .ev = lines[at.line].tracks[@backingInt(editor.trackOf(list))].items[at.index],
        } },
    } }, w);
}

// project.ts's Meta, its optional keys left out when absent
fn writeMeta(w: *Writer, meta: *const editor.Meta) Writer.Error!void {
    try w.writeAll("[\"m\",{");
    inline for (.{ "title", "composer", "charter", "illustrator" }) |key| {
        if (@field(meta, key)) |held| {
            try w.writeAll("\"" ++ key ++ "\":");
            try std.json.Stringify.encodeJsonString(held, .{}, w);
            try w.writeByte(',');
        }
    }
    try w.writeAll("\"level\":");
    try std.json.Stringify.encodeJsonString(meta.level, .{}, w);
    try w.writeAll(",\"difficulty\":");
    try base.writeNumber(w, meta.difficulty);
    try w.writeAll(",\"bar\":");
    try base.writeNumber(w, meta.bar);
    if (meta.audio) |audio| {
        try w.writeAll(",\"audio\":{\"hash\":");
        try std.json.Stringify.encodeJsonString(audio.hash, .{}, w);
        try w.writeAll(",\"size\":");
        try base.writeNumber(w, audio.size);
        try w.writeAll(",\"type\":");
        try std.json.Stringify.encodeJsonString(audio.type, .{}, w);
        try w.writeByte('}');
    }
    if (meta.cover) |cover| {
        try w.writeAll(",\"cover\":");
        try std.json.Stringify.encodeJsonString(cover, .{}, w);
    }
    try w.writeByte('}');
}

fn quote(text: []const u8, w: *Writer) Writer.Error!void {
    return std.json.Stringify.encodeJsonString(text, .{}, w);
}

/// ops json applied to the document in place. slot 0: the inverse ops, slot 1: the change log. returns 1 refused
/// (unchanged), 2 out of memory once changed
export fn coo_editor_apply(doc_ptr: u32, cache: u32, ptr: u32, len: u32) u32 {
    const doc = abi.at(Doc, doc_ptr);
    const arena = abi.arena();
    var diag = refusal();
    const ops = editor.readOps(arena, doc, abi.input(ptr, len), &diag) catch |err| return abi.fail(err, &diag);
    var inv: std.ArrayList(Op) = .empty;
    defer inv.deinit(gpa);
    var dirty: editor.Dirty = .empty;
    defer dirty.deinit(gpa);
    var log: std.ArrayList(editor.Change) = .empty;
    defer log.deinit(gpa);
    editor.apply(doc, arena, ops, &inv, &dirty, &log) catch |err| return abi.fail(err, &diag);
    editor.forget(abi.at(editor.Cache, cache), dirty.keys());
    abi.out(0, print(editor.writeOps, .{ doc, inv.items }) catch return abi.refuse("out of memory") + 1);
    abi.out(1, print(writeChanges, .{ doc, log.items }) catch return abi.refuse("out of memory") + 1);
    return 0;
}

/// a session over a copy of the document at doc, slot 0 its document and cache pointers
export fn coo_editor_session_new(doc: u32) u32 {
    var own = copied(abi.at(Doc, doc)) catch |err| return none(err, &refusal());
    const handle = abi.make(Edit, .{ .session = .init(gpa, own), .cache = .init(gpa) }) catch {
        own.deinit();
        return none(error.OutOfMemory, &.{});
    };
    const e = abi.at(Edit, handle);
    return handOut(handle, &e.session.doc, &e.cache);
}

export fn coo_editor_session_free(handle: u32) void {
    const e = abi.at(Edit, handle);
    e.cache.deinit();
    e.session.deinit();
    abi.free(Edit, handle);
}

const Call = enum(u32) { preview, cancel, commit, commit_ops, undo, redo, remote, select };

/// a session's call with its ops json, or the json string of the line for select. returns bits: 1 refused (slot 0),
/// 2 can undo, 4 can redo, 8 a step was heard (slot 2), 16 a line is edited (slot 3), 32 changed though refused
export fn coo_editor_session_call(handle: u32, what: u32, ptr: u32, len: u32) u32 {
    const e = abi.at(Edit, handle);
    const s = &e.session;
    const arena = abi.arena();
    const call = std.enums.fromInt(Call, what) orelse return abi.refuse("malformed");
    const input = abi.input(ptr, len);
    var diag = refusal();
    // read before the session runs: a refused text leaves the last call's report unread
    const ops: []const Op = switch (call) {
        .preview, .commit_ops, .remote => editor.readOps(arena, &s.doc, input, &diag) catch |err| return abi.fail(err, &diag),
        else => &.{},
    };
    const line: ?Id = if (call != .select or input.len == 0) null else switch (base.parse(arena, input) catch return abi.refuse("malformed")) {
        .string => |text| s.doc.intern(text) catch return abi.refuse("out of memory"),
        else => return abi.refuse("malformed"),
    };
    const failed = if (run(s, call, ops, line)) false else |err| fail: {
        _ = abi.fail(err, &diag);
        break :fail true;
    };
    const changes = s.changes();
    editor.forget(&e.cache, if (changes.len == 1 and changes[0] == .reset) null else s.dirty());
    if (failed and changes.len == 0) return 1;
    // the wrapper reads the whole document again on 32, its change log being of no use
    const bits = report(s) catch return abi.refuse("out of memory") | 32;
    return if (failed) bits | 1 | 32 else bits;
}

fn report(s: *editor.Session) Allocator.Error!u32 {
    var bits: u32 = 0;
    abi.out(1, try print(writeChanges, .{ &s.doc, s.changes() }));
    if (s.canUndo()) bits |= 2;
    if (s.canRedo()) bits |= 4;
    if (s.heard()) |told| {
        abi.out(2, try print(editor.writeOps, .{ &s.doc, told }));
        bits |= 8;
    }
    if (s.line) |line| {
        abi.out(3, try print(quote, .{s.doc.text(line)}));
        bits |= 16;
    }
    return bits;
}

fn run(s: *editor.Session, call: Call, ops: []const Op, line: ?Id) Error!void {
    switch (call) {
        .preview => try s.preview(ops),
        .cancel => try s.cancel(),
        .commit => try s.commit(null),
        .commit_ops => try s.commit(ops),
        .undo => try s.undo(),
        .redo => try s.redo(),
        .remote => try s.remote(ops),
        .select => try s.select(&.{}, line),
    }
}

/// the project the document bakes to: the packed chart as coo_phc_decode leaves it, or its .phc bytes in slot 0
export fn coo_editor_bake(doc: u32, cache: u32, encode: u32) u32 {
    const arena = abi.arena();
    var diag = refusal();
    const chart = editor.bake(arena, abi.at(Doc, doc), abi.at(editor.Cache, cache)) catch |err| return abi.fail(err, &diag);
    if (encode == 0) return phcs.give(&chart);
    var out: std.ArrayList(u8) = .empty;
    phc.encode(arena, &chart, &out) catch |err| return abi.fail(err, &diag);
    abi.out(0, out.items);
    return 0;
}

/// a .phc or an official chart's json, and a project.json of no lines giving the meta -> a document handle as
/// coo_editor_open, slot 1 its project.json
export fn coo_editor_import(ptr: u32, len: u32, meta_ptr: u32, meta_len: u32) u32 {
    const arena = abi.arena();
    var diag: base.Diagnostic = .{};
    const source = abi.input(ptr, len);
    // a .phc starts with its mode, 1 to 6
    const text = std.mem.trimStart(u8, source, " \t\r\n");
    const chart = (if (text.len > 0 and text[0] == '{')
        phc.parseJson(arena, text, &diag)
    else
        phc.decode(arena, source, &diag)) catch |err| return none(err, &diag);
    var shell = editor.parse(gpa, abi.input(meta_ptr, meta_len), &diag) catch |err| return none(err, &diag);
    defer shell.deinit();
    const doc = editor.import(gpa, &chart, &shell.meta, ids(), &diag) catch |err| return none(err, &diag);
    const handle = hold(doc);
    if (handle == 0) return 0;
    abi.out(1, print(editor.write, .{&abi.at(Open, handle).doc}) catch {
        coo_editor_open_free(handle);
        return none(error.OutOfMemory, &.{});
    });
    return handle;
}

const Malformed = error{Malformed};

/// ops json -> slot 0: how many ops each part of link.cut holds, as u32
export fn coo_editor_cut(ptr: u32, len: u32) u32 {
    const arena = abi.arena();
    var diag = refusal();
    var doc = Doc.init(gpa, "") catch return abi.refuse("out of memory");
    defer doc.deinit();
    const ops = editor.readOps(arena, &doc, abi.input(ptr, len), &diag) catch |err| return abi.fail(err, &diag);
    const cut = editor.cut(arena, &doc, ops, link.TEXT) catch return abi.refuse("out of memory");
    const counts = arena.alloc(u32, cut.len) catch return abi.refuse("out of memory");
    for (cut, counts) |part, *count| count.* = @intCast(part.len);
    abi.out(0, std.mem.sliceAsBytes(counts));
    return 0;
}

// the arguments of coo_editor_call, a json list
const Args = struct {
    doc: ?*Doc,
    list: []const Value,

    fn at(self: Args, i: usize) Value {
        return if (i < self.list.len) self.list[i] else .null;
    }

    fn num(self: Args, i: usize) Malformed!f64 {
        return base.number(self.at(i)) orelse error.Malformed;
    }

    fn optNum(self: Args, i: usize) Malformed!?f64 {
        return if (self.at(i) == .null) null else try self.num(i);
    }

    fn int(self: Args, comptime T: type, i: usize) Malformed!T {
        const x = try self.num(i);
        if (!(@floor(x) == x and x >= 0 and x <= std.math.maxInt(T))) return error.Malformed;
        return @trunc(x);
    }

    fn text(self: Args, i: usize) Malformed![]const u8 {
        const v = self.at(i);
        return if (v == .string) v.string else error.Malformed;
    }

    fn named(self: Args, comptime E: type, i: usize) Malformed!E {
        return std.meta.stringToEnum(E, try self.text(i)) orelse error.Malformed;
    }

    fn id(self: Args, i: usize) (Malformed || Allocator.Error)!Id {
        return self.doc.?.intern(try self.text(i));
    }

    fn optId(self: Args, i: usize) (Malformed || Allocator.Error)!?Id {
        return if (self.at(i) == .null) null else try self.id(i);
    }

    fn sel(self: Args, i: usize) (Malformed || Allocator.Error)![]Id {
        const v = self.at(i);
        if (v != .array) return error.Malformed;
        const out = try abi.arena().alloc(Id, v.array.items.len);
        for (v.array.items, out) |item, *o| o.* = try self.doc.?.intern(if (item == .string) item.string else return error.Malformed);
        return out;
    }

    fn have(self: Args, i: usize) Malformed!link.Have {
        const v = self.at(i);
        if (v != .object) return error.Malformed;
        const of: Args = .{ .doc = null, .list = &.{ base.get(v, "id"), base.get(v, "name"), base.get(v, "edited"), base.get(v, "count"), base.get(v, "n"), base.get(v, "ahead") } };
        const dirty = base.get(v, "dirty");
        if (dirty != .bool) return error.Malformed;
        return .{
            .id = try of.text(0),
            .name = try of.text(1),
            .edited = try of.num(2),
            .count = try of.int(u32, 3),
            .n = try of.int(u32, 4),
            .dirty = dirty.bool,
            .ahead = try of.int(u32, 5),
        };
    }
};

const Name = enum {
    placeNote,
    setHold,
    move,
    flipSide,
    mirror,
    setX,
    setSpeed,
    setType,
    makeEvent,
    moveEdge,
    setEvents,
    setValueAt,
    remove,
    copy,
    paste,
    clone,
    selectAll,
    addLine,
    reorder,
    bpmFits,
    addBpm,
    moveBpm,
    setBpm,
    removeBpm,
    setOffset,
    baseBpm,
    snapshot,
    verify,
    newId,
    readClip,
    outcome,
};

fn writeIds(w: *Writer, doc: *const Doc, list: []const Id) Writer.Error!void {
    try w.writeByte('[');
    for (list, 0..) |id, i| {
        if (i > 0) try w.writeByte(',');
        try std.json.Stringify.encodeJsonString(doc.text(id), .{}, w);
    }
    try w.writeByte(']');
}

fn writeIssues(w: *Writer, doc: *const Doc, issues: []const editor.Issue) Writer.Error!void {
    try w.writeByte('[');
    for (issues, 0..) |issue, i| {
        if (i > 0) try w.writeByte(',');
        try w.print("{{\"kind\":\"{s}\"", .{@tagName(issue.kind)});
        if (issue.line) |line| {
            try w.writeAll(",\"line\":");
            try std.json.Stringify.encodeJsonString(doc.text(line), .{}, w);
        }
        try w.writeAll(",\"ids\":");
        try writeIds(w, doc, issue.ids);
        if (issue.tick) |tick| {
            try w.writeAll(",\"tick\":");
            try base.writeNumber(w, tick);
        }
        try w.writeByte('}');
    }
    try w.writeByte(']');
}

/// a gesture or a reading of the document at doc (0 for those of none) by name, its arguments a json list.
/// slot 0: its result as json (ops for a gesture), slot 1: the ids a gesture made, a clip's ids
export fn coo_editor_call(doc: u32, name_ptr: u32, name_len: u32, ptr: u32, len: u32) u32 {
    const arena = abi.arena();
    var diag = refusal();
    const name = std.meta.stringToEnum(Name, abi.input(name_ptr, name_len)) orelse return abi.refuse("malformed");
    const tree = base.parse(arena, abi.input(ptr, len)) catch return abi.refuse("malformed");
    if (tree != .array) return abi.refuse("malformed");
    var first: Writer.Allocating = .init(arena);
    var second: Writer.Allocating = .init(arena);
    dispatch(.{ .doc = if (doc == 0) null else abi.at(Doc, doc), .list = tree.array.items }, name, &first.writer, &second.writer, &diag) catch |err| return switch (err) {
        error.Malformed => abi.refuse("malformed"),
        error.Refused => abi.fail(error.Refused, &diag),
        error.OutOfMemory, error.WriteFailed => abi.refuse("out of memory"),
    };
    abi.out(0, first.written());
    abi.out(1, second.written());
    return 0;
}

fn dispatch(a: Args, name: Name, w: *Writer, extra: *Writer, diag: *base.Diagnostic) (Malformed || Error || Writer.Error)!void {
    // those of no document
    switch (name) {
        .newId => {
            var buf: [16]u8 = undefined;
            return std.json.Stringify.encodeJsonString(ids().next(&buf), .{}, w);
        },
        .readClip => {
            const clip = try edit.readClip(abi.arena(), try a.text(0)) orelse return w.writeAll("null");
            return edit.writeClip(&clip, w);
        },
        .outcome => {
            const o = editor.outcome(try a.have(0), try a.have(1));
            return switch (o.what) {
                .live => w.writeAll("{\"do\":\"live\"}"),
                .open => w.print("{{\"do\":\"open\",\"by\":\"{s}\"}}", .{@tagName(o.side)}),
                .snap => w.print("{{\"do\":\"snap\",\"from\":\"{s}\"}}", .{@tagName(o.side)}),
                .ask => w.print("{{\"do\":\"ask\",\"what\":\"{s}\"}}", .{
                    if (std.mem.eql(u8, (try a.have(0)).id, (try a.have(1)).id)) "version" else "project",
                }),
            };
        },
        else => {},
    }
    const doc = a.doc orelse return error.Malformed;
    const arena = abi.arena();
    var out: std.ArrayList(Op) = .empty;
    defer out.deinit(gpa);
    var made: std.ArrayList(Id) = .empty;
    defer made.deinit(gpa);
    const made_ids = ids();
    switch (name) {
        .newId, .readClip, .outcome => unreachable,
        .placeNote => {
            const at = a.at(1);
            if (at != .object) return error.Malformed;
            const of: Args = .{ .doc = doc, .list = &.{ base.get(at, "type"), base.get(at, "beat"), base.get(at, "x"), base.get(at, "above"), base.get(at, "hold"), base.get(at, "id") } };
            if (of.at(3) != .bool) return error.Malformed;
            try edit.placeNote(doc, made_ids, try a.id(0), .{
                .type = try of.int(u8, 0),
                .beat = try of.num(1),
                .x = try of.num(2),
                .above = of.at(3).bool,
                .hold = try of.optNum(4) orelse 0,
                .id = try of.optId(5),
            }, &out);
        },
        .setHold => try edit.setHold(doc, made_ids, try a.id(0), try a.num(1), &out),
        .move => try edit.move(doc, made_ids, try a.sel(0), try a.num(1), try a.optNum(2) orelse 0, try a.optId(3), &out),
        .flipSide => try edit.flipSide(doc, made_ids, try a.sel(0), &out),
        .mirror => try edit.mirror(doc, made_ids, try a.sel(0), &out),
        .setX => try edit.setX(doc, made_ids, try a.sel(0), try a.num(1), &out),
        .setSpeed => try edit.setSpeed(doc, made_ids, try a.sel(0), try a.num(1), &out),
        .setType => try edit.setType(doc, made_ids, try a.sel(0), try a.int(u8, 1), &out),
        .makeEvent => try edit.makeEvent(doc, made_ids, try a.id(0), try a.named(editor.Track, 1), try a.num(2), try a.num(3), try a.optId(4), &out),
        .moveEdge => try edit.moveEdge(doc, made_ids, try a.id(0), try a.named(edit.Edge, 1), try a.num(2), &out),
        .setEvents => {
            const k = try a.named(editor.Key, 1);
            if (k != .from and k != .to and k != .ease) return error.Malformed;
            try edit.setEvents(doc, made_ids, try a.sel(0), k, try a.num(2), &out);
        },
        .setValueAt => {
            const v = a.at(2);
            if (v != .array or v.array.items.len != 5) return error.Malformed;
            const of: Args = .{ .doc = doc, .list = v.array.items };
            var values: [5]?f64 = undefined;
            for (&values, 0..) |*value, i| value.* = try of.optNum(i);
            try edit.setValueAt(doc, made_ids, try a.id(0), try a.num(1), values, &out);
        },
        .remove => try edit.remove(doc, made_ids, try a.sel(0), &out),
        .copy => {
            const clip = try edit.copy(arena, doc, try a.sel(0));
            try edit.writeClip(&clip, w);
            try extra.writeByte('[');
            for (clip.items, 0..) |item, i| {
                if (i > 0) try extra.writeByte(',');
                try std.json.Stringify.encodeJsonString(doc.text(switch (item.v) {
                    inline .note, .ev => |o| o.id,
                    .line, .bpm => unreachable,
                }), .{}, extra);
            }
            return extra.writeByte(']');
        },
        .paste => {
            const clip = try edit.readClip(arena, try a.text(0)) orelse return error.Malformed;
            try edit.paste(doc, made_ids, &clip, try a.num(1), try a.id(2), &made, &out);
        },
        .clone => try edit.clone(doc, made_ids, try a.sel(0), try a.num(1), &made, &out),
        .selectAll => return writeIds(w, doc, try edit.selectAll(arena, doc, try a.id(0))),
        .addLine => {
            const id = try edit.addLine(doc, made_ids, &out);
            try std.json.Stringify.encodeJsonString(doc.text(id), .{}, extra);
        },
        .reorder => {
            // as rest[index] in js: an index no list holds (negative, fractional) names no neighbour
            const x = try a.num(1);
            const index: u32 = if (@floor(x) == x and x >= 0 and x < std.math.maxInt(u32)) @intFromFloat(x) else std.math.maxInt(u32);
            try edit.reorder(doc, made_ids, try a.id(0), index, &out);
        },
        .bpmFits => return w.writeAll(if (edit.bpmFits(doc, try a.num(0), try a.optId(1))) "true" else "false"),
        .addBpm => try edit.addBpm(doc, made_ids, try a.num(0), try a.num(1), try a.named(edit.Keep, 2), try a.optId(3), &out),
        .moveBpm => try edit.moveBpm(doc, made_ids, try a.id(0), try a.num(1), try a.named(edit.Keep, 2), &out),
        .setBpm => try edit.setBpm(doc, made_ids, try a.id(0), try a.num(1), try a.named(edit.Keep, 2), &out),
        .removeBpm => try edit.removeBpm(doc, made_ids, try a.id(0), try a.named(edit.Keep, 1), &out),
        .setOffset => try edit.setOffset(doc, made_ids, try a.num(0), &out),
        .baseBpm => {
            if (doc.bpm.items.len == 0) return error.Malformed;
            return base.writeNumber(w, editor.baseBpm(try editor.tempo(arena, doc.bpm.items), doc));
        },
        .snapshot => return editor.writeOps(doc, try editor.snapshot(arena, doc), w),
        .verify => return writeIssues(w, doc, try editor.verify(arena, doc, try a.optNum(0), diag)),
    }
    try editor.writeOps(doc, out.items, w);
    if (name == .paste or name == .clone) try writeIds(extra, doc, made.items);
}

// the bytes of the f64 at i of an input, which the call arena may not align
fn float(data: []const u8, i: usize) f64 {
    return @bitCast(std.mem.readInt(u64, data[i * 8 ..][0..8], .little));
}

/// a list of a mirror kept for the readings that take one: a line holding only events (in all five tracks) or
/// only notes (each note's id is its index), or tempo marks
const Kept = union(enum) { line: editor.Line, marks: []editor.Mark };

/// kind 0: n events as start, end, from, to, ease; 1: n notes as beat, hold, x; 2: n marks as tick, sec, bpm.
/// f64 each -> a handle, 0 when memory ran out
export fn coo_editor_keep(kind: u32, ptr: u32, n: u32) u32 {
    const data = abi.input(ptr, n * 8 * @as(u32, if (kind == 0) 5 else 3));
    const kept: Kept = switch (kind) {
        0 => events: {
            const evs = gpa.alloc(editor.Ev, n) catch return 0;
            for (evs, 0..) |*e, i| e.* = .{ .id = .root, .start = float(data, i * 5), .end = float(data, i * 5 + 1), .from = float(data, i * 5 + 2), .to = float(data, i * 5 + 3), .ease = float(data, i * 5 + 4) };
            break :events .{ .line = .{ .id = .root, .z = 0, .notes = .empty, .tracks = @splat(.fromOwnedSlice(evs)) } };
        },
        1 => notes: {
            const notes = gpa.alloc(editor.Note, n) catch return 0;
            for (notes, 0..) |*o, i| o.* = .{ .id = @fromBackingInt(@intCast(i)), .type = 1, .beat = float(data, i * 3), .hold = float(data, i * 3 + 1), .x = float(data, i * 3 + 2), .above = true, .speed = 1 };
            break :notes .{ .line = .{ .id = .root, .z = 0, .notes = .fromOwnedSlice(notes), .tracks = @splat(.empty) } };
        },
        else => marks: {
            const marks = gpa.alloc(editor.Mark, n) catch return 0;
            for (marks, 0..) |*m, i| m.* = .{ .tick = float(data, i * 3), .sec = float(data, i * 3 + 1), .bpm = float(data, i * 3 + 2) };
            break :marks .{ .marks = marks };
        },
    };
    return abi.make(Kept, kept) catch {
        switch (kept) {
            .line => |line| {
                gpa.free(line.notes.items);
                gpa.free(line.tracks[0].items);
            },
            .marks => |marks| gpa.free(marks),
        }
        return 0;
    };
}

export fn coo_editor_keep_free(handle: u32) void {
    switch (abi.at(Kept, handle).*) {
        // the five tracks share one list
        .line => |line| {
            gpa.free(line.notes.items);
            gpa.free(line.tracks[0].items);
        },
        .marks => |marks| gpa.free(marks),
    }
    abi.free(Kept, handle);
}

fn trackOf(track: u32) ?editor.Track {
    return std.enums.fromInt(editor.Track, track);
}

/// edit's valueAt on a line of events, NaN for no track
export fn coo_editor_value(line: u32, track: u32, tick: f64) f64 {
    return edit.valueAt(&abi.at(Kept, line).line, trackOf(track) orelse return std.math.nan(f64), tick);
}

export fn coo_editor_editable(line: u32, track: u32, tick: f64) u32 {
    return @intFromBool(edit.editableAt(&abi.at(Kept, line).line, trackOf(track) orelse return 0, tick));
}

/// on a line of notes, slot 0: the indices of the notes touching the box, as u32
export fn coo_editor_notes_in(line: u32, t0: f64, t1: f64, x0: f64, x1: f64) u32 {
    const found = edit.notesIn(abi.arena(), &abi.at(Kept, line).line, t0, t1, x0, x1) catch return abi.refuse("out of memory");
    abi.out(0, std.mem.sliceAsBytes(found));
    return 0;
}

export fn coo_editor_sec(marks: u32, tick: f64) f64 {
    return editor.secOf(abi.at(Kept, marks).marks, tick);
}

export fn coo_editor_tick(marks: u32, sec: f64) f64 {
    return editor.tickOf(abi.at(Kept, marks).marks, sec);
}

export fn coo_editor_clock(marks: u32, base_bpm: f64, tick: f64) f64 {
    return editor.officialClock(abi.at(Kept, marks).marks, base_bpm, tick);
}

/// n bpm points as beat, bpm f64 each -> slot 0: their marks as tick, sec, bpm f64 each
export fn coo_editor_tempo(ptr: u32, n: u32) u32 {
    const arena = abi.arena();
    const data = abi.input(ptr, n * 16);
    const bpm = arena.alloc(editor.Bpm, n) catch return abi.refuse("out of memory");
    for (bpm, 0..) |*b, i| b.* = .{ .id = .root, .beat = float(data, i * 2), .bpm = float(data, i * 2 + 1) };
    const marks = editor.tempo(arena, bpm) catch return abi.refuse("out of memory");
    const out = arena.alloc(f64, n * 3) catch return abi.refuse("out of memory");
    for (marks, 0..) |m, i| out[i * 3 ..][0..3].* = .{ m.tick, m.sec, m.bpm };
    abi.out(0, std.mem.sliceAsBytes(out));
    return 0;
}

/// n taps' times in ms -> the bpm they give, NaN for fewer than 4
export fn coo_editor_tap(ptr: u32, n: u32) f64 {
    const data = abi.input(ptr, n * 8);
    const taps = abi.arena().alloc(f64, n) catch return std.math.nan(f64);
    for (taps, 0..) |*tap, i| tap.* = float(data, i);
    return edit.tapBpm(taps) orelse std.math.nan(f64);
}

export fn coo_editor_round(x: f64) f64 {
    return editor.round(x);
}

export fn coo_editor_snap(tick: f64, divisor: f64) f64 {
    return editor.snap(tick, divisor);
}

export fn coo_editor_grid(tick: f64) f64 {
    return editor.gridOf(tick);
}

export fn coo_editor_target(playing: u32, at: f64, time: f64, rate: f64, now: f64) f64 {
    return editor.target(.{ .v = 0, .playing = playing != 0, .at = at, .time = time, .rate = rate }, now);
}

export fn coo_editor_off(playing: u32, at: f64, time: f64, rate: f64, clock: f64, now: f64) u32 {
    return @intFromBool(editor.off(.{ .v = 0, .playing = playing != 0, .at = at, .time = time, .rate = rate }, clock, now));
}
