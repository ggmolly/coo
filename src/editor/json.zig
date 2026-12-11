//! project.json read into a document and written back
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const base = @import("base");
const json = base.json;
const fmt = base.fmt;
const doc_zig = @import("doc.zig");
const Doc = doc_zig.Doc;
const Id = doc_zig.Id;

const Error = base.Error;

// what the lua would raise on, or hold as a value no later step can use
const Malformed = error{Malformed};

fn number(v: json.Value) Malformed!f64 {
    return json.number(v) orelse error.Malformed;
}

fn string(v: json.Value) Malformed![]const u8 {
    return if (v == .string) v.string else error.Malformed;
}

fn map(v: json.Value) Malformed!json.Map {
    return if (v == .map) v.map else error.Malformed;
}

fn list(v: json.Value) Malformed![]const json.Value {
    return if (v == .list) v.list else error.Malformed;
}

// the id of an object the document does not hold yet
fn fresh(doc: *Doc, v: json.Map) (Malformed || Allocator.Error)!Id {
    const id = try doc.intern(try string(v.get("id")));
    if (id == .meta or id == .root or doc.where(id) != null) return error.Malformed;
    return id;
}

fn fill(doc: *Doc, arena: Allocator, root: json.Value) (Malformed || Allocator.Error || Writer.Error)!void {
    const project = try map(root);
    const meta = try map(project.get("meta"));
    // the old editors read a project without one of these, and wrote it back without
    inline for (.{ "title", "composer", "charter", "illustrator", "cover" }) |key| {
        const v = meta.get(key);
        try doc.hold(&@field(doc.meta, key), if (v == .nil) null else try string(v));
    }
    const level = try string(meta.get("level"));
    doc.meta.level = for (doc_zig.LEVELS) |known| {
        if (std.mem.eql(u8, known, level)) break known;
    } else return error.Malformed;
    doc.meta.difficulty = try number(meta.get("difficulty"));
    doc.meta.bar = try number(meta.get("bar"));
    if (meta.get("audio") != .nil) {
        const audio = try map(meta.get("audio"));
        const size = try number(audio.get("size"));
        const kind = try string(audio.get("type"));
        const hash = try doc.gpa.dupe(u8, try string(audio.get("hash")));
        errdefer doc.gpa.free(hash);
        doc.meta.audio = .{ .hash = hash, .size = size, .type = try doc.gpa.dupe(u8, kind) };
    }
    doc.offset = try number(project.get("offset"));

    for (try list(project.get("bpm"))) |item| {
        const b = try map(item);
        _ = try doc.addBpm(.{ .id = try fresh(doc, b), .beat = try number(b.get("beat")), .bpm = try number(b.get("bpm")) });
    }
    for (try list(project.get("lines"))) |item| {
        const l = try map(item);
        const at = try doc.addLine(.{ .id = try fresh(doc, l), .z = try number(l.get("z")) });
        for (try list(l.get("notes"))) |child| {
            const n = try map(child);
            const kind = try number(n.get("type"));
            if (!(kind == 1 or kind == 2 or kind == 3 or kind == 4)) return error.Malformed;
            const above = n.get("above");
            if (above != .bool) return error.Malformed;
            _ = try doc.addNote(at, .{
                .id = try fresh(doc, n),
                .type = @trunc(kind),
                .beat = try number(n.get("beat")),
                .hold = try number(n.get("hold")),
                .x = try number(n.get("x")),
                .above = above.bool,
                .speed = try number(n.get("speed")),
            });
        }
        inline for (doc_zig.TRACKS) |track| {
            for (try list(l.get(@tagName(track)))) |child| {
                const e = try map(child);
                _ = try doc.addEv(at, track, .{
                    .id = try fresh(doc, e),
                    .start = try number(e.get("start")),
                    .end = try number(e.get("end")),
                    .from = try number(e.get("from")),
                    .to = try number(e.get("to")),
                    .ease = try number(e.get("ease")),
                });
            }
        }
    }

    const blocks = project.get("blocks");
    if (blocks != .nil) {
        _ = try list(blocks);
        var out: Writer.Allocating = .init(arena);
        try value(&out.writer, blocks);
        doc.blocks = try doc.gpa.dupe(u8, out.written());
    }
}

/// a tree of base.json as json text, a number of no json as null
pub fn value(w: *Writer, v: json.Value) Writer.Error!void {
    switch (v) {
        .nil => try w.writeAll("null"),
        .bool => |b| try w.writeAll(if (b) "true" else "false"),
        .int => |i| try fmt.int(w, i),
        .float => |f| try fmt.shortest(w, f),
        .string => |text| try json.string(w, text),
        .list => |items| {
            try w.writeByte('[');
            for (items, 0..) |item, i| {
                if (i > 0) try w.writeByte(',');
                try value(w, item);
            }
            try w.writeByte(']');
        },
        .map => |m| {
            try w.writeByte('{');
            for (m.keys, m.values, 0..) |key, item, i| {
                if (i > 0) try w.writeByte(',');
                try json.string(w, key);
                try w.writeByte(':');
                try value(w, item);
            }
            try w.writeByte('}');
        },
    }
}

/// goes through base.json and refuses a value of the wrong type, a missing one, and an id held twice.
/// a list out of order is sorted
pub fn parse(gpa: Allocator, text: []const u8, diag: *base.Diagnostic) Error!Doc {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const root = json.parse(arena.allocator(), text) catch |err| switch (err) {
        error.Json => return diag.refuse("malformed"),
        error.OutOfMemory => return error.OutOfMemory,
    };
    if (root != .map or root.map.get("id") != .string) return diag.refuse("malformed");
    var doc: Doc = try Doc.init(gpa, root.map.get("id").string);
    errdefer doc.deinit();
    fill(&doc, arena.allocator(), root) catch |err| switch (err) {
        error.Malformed => return diag.refuse("malformed"),
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
    };
    return doc;
}

fn field(w: *Writer, comptime key: []const u8, x: f64) Writer.Error!void {
    try w.writeAll(key);
    try fmt.shortest(w, x);
}

fn quoted(w: *Writer, comptime key: []const u8, s: []const u8) Writer.Error!void {
    try w.writeAll(key);
    try json.string(w, s);
}

/// keys in project.ts's declaration order, numbers with fmt.shortest, -0 as 0
pub fn write(doc: *const Doc, w: *Writer) Writer.Error!void {
    const meta = &doc.meta;
    try quoted(w, "{\"v\":1,\"id\":", doc.id);
    try w.writeAll(",\"meta\":{");
    inline for (.{ "title", "composer", "charter", "illustrator" }) |key| {
        if (@field(meta, key)) |held| {
            try quoted(w, "\"" ++ key ++ "\":", held);
            try w.writeByte(',');
        }
    }
    try quoted(w, "\"level\":", meta.level);
    try field(w, ",\"difficulty\":", meta.difficulty);
    try field(w, ",\"bar\":", meta.bar);
    if (meta.audio) |audio| {
        try quoted(w, ",\"audio\":{\"hash\":", audio.hash);
        try field(w, ",\"size\":", audio.size);
        try quoted(w, ",\"type\":", audio.type);
        try w.writeByte('}');
    }
    if (meta.cover) |cover| try quoted(w, ",\"cover\":", cover);
    try field(w, "},\"offset\":", doc.offset);
    try w.writeAll(",\"bpm\":[");
    for (doc.bpm.items, 0..) |b, i| {
        if (i > 0) try w.writeByte(',');
        try quoted(w, "{\"id\":", doc.text(b.id));
        try field(w, ",\"beat\":", b.beat);
        try field(w, ",\"bpm\":", b.bpm);
        try w.writeByte('}');
    }
    try w.writeAll("],\"lines\":[");
    for (doc.lines.items, 0..) |*line, i| {
        if (i > 0) try w.writeByte(',');
        try quoted(w, "{\"id\":", doc.text(line.id));
        try field(w, ",\"z\":", line.z);
        try w.writeAll(",\"notes\":[");
        for (line.notes.items, 0..) |n, j| {
            if (j > 0) try w.writeByte(',');
            try quoted(w, "{\"id\":", doc.text(n.id));
            try field(w, ",\"type\":", @floatFromInt(n.type));
            try field(w, ",\"beat\":", n.beat);
            try field(w, ",\"hold\":", n.hold);
            try field(w, ",\"x\":", n.x);
            try w.writeAll(if (n.above) ",\"above\":true" else ",\"above\":false");
            try field(w, ",\"speed\":", n.speed);
            try w.writeByte('}');
        }
        try w.writeByte(']');
        inline for (doc_zig.TRACKS) |track| {
            try w.writeAll(",\"" ++ @tagName(track) ++ "\":[");
            for (line.tracks[@backingInt(track)].items, 0..) |e, j| {
                if (j > 0) try w.writeByte(',');
                try quoted(w, "{\"id\":", doc.text(e.id));
                try field(w, ",\"start\":", e.start);
                try field(w, ",\"end\":", e.end);
                try field(w, ",\"from\":", e.from);
                try field(w, ",\"to\":", e.to);
                try field(w, ",\"ease\":", e.ease);
                try w.writeByte('}');
            }
            try w.writeByte(']');
        }
        try w.writeByte('}');
    }
    try w.writeByte(']');
    if (doc.blocks) |blocks| {
        try w.writeAll(",\"blocks\":");
        try w.writeAll(blocks);
    }
    try w.writeByte('}');
}

fn same(a: *const Doc, b: *const Doc) !void {
    const t = std.testing;
    try t.expectEqualStrings(a.id, b.id);
    try t.expectEqualDeep(a.meta, b.meta);
    try t.expectEqual(a.offset, b.offset);
    try t.expectEqual(a.blocks == null, b.blocks == null);
    if (a.blocks) |blocks| try t.expectEqualStrings(blocks, b.blocks.?);
    try t.expectEqual(a.bpm.items.len, b.bpm.items.len);
    for (a.bpm.items, b.bpm.items) |x, y| {
        try t.expectEqualStrings(a.text(x.id), b.text(y.id));
        try t.expectEqual(x.beat, y.beat);
        try t.expectEqual(x.bpm, y.bpm);
    }
    try t.expectEqual(a.lines.items.len, b.lines.items.len);
    for (a.lines.items, b.lines.items) |*x, *y| {
        try t.expectEqualStrings(a.text(x.id), b.text(y.id));
        try t.expectEqual(x.z, y.z);
        try t.expectEqual(x.notes.items.len, y.notes.items.len);
        for (x.notes.items, y.notes.items) |n, m| {
            try t.expectEqualStrings(a.text(n.id), b.text(m.id));
            var other = m;
            other.id = n.id;
            try t.expectEqual(n, other);
        }
        for (x.tracks, y.tracks) |ta, tb| {
            try t.expectEqual(ta.items.len, tb.items.len);
            for (ta.items, tb.items) |e, f| {
                try t.expectEqualStrings(a.text(e.id), b.text(f.id));
                var other = f;
                other.id = e.id;
                try t.expectEqual(e, other);
            }
        }
    }
}

// every id is found where it is
fn placed(doc: *const Doc) !void {
    const Where = doc_zig.Where;
    for (doc.bpm.items, 0..) |b, i| try std.testing.expectEqual(Where{ .line = 0, .list = .bpm, .index = @intCast(i) }, doc.where(b.id).?);
    for (doc.lines.items, 0..) |*line, l| {
        try std.testing.expectEqual(Where{ .line = 0, .list = .lines, .index = @intCast(l) }, doc.where(line.id).?);
        for (line.notes.items, 0..) |n, i| try std.testing.expectEqual(Where{ .line = @intCast(l), .list = .notes, .index = @intCast(i) }, doc.where(n.id).?);
        for (line.tracks, doc_zig.TRACKS) |track, name| for (track.items, 0..) |e, i| {
            try std.testing.expectEqual(Where{ .line = @intCast(l), .list = doc_zig.listOf(name), .index = @intCast(i) }, doc.where(e.id).?);
        };
    }
}

// tick, secOf(tick), tickOf of that: model.lua's over altale's bpm
const TIMES = [20][3]u64{
    .{ 0x413b57c200000000, 0x404da0ec396e418f, 0x413b57c200000000 },
    .{ 0x413a07b700000000, 0x404c34c98c98c98d, 0x413a07b700000000 },
    .{ 0x4148e3e58de604d4, 0x405af892e2e75e5c, 0x4148e3e580000000 },
    .{ 0x4130217325d59476, 0x40417aa9be434509, 0x4130217300000000 },
    .{ 0x414164cbcba392e6, 0x4052d90a57ec088f, 0x414164cc00000000 },
    .{ 0x413f419200000000, 0x4050ef3e0935e8b4, 0x413f419200000000 },
    .{ 0x412f8334fb53615d, 0x404112cddfab24c5, 0x412f833400000000 },
    .{ 0xc0dbc64b6ae4cd7a, 0xbfee18b33f012401, 0xc0dbc64000000000 },
    .{ 0x4148575500000000, 0x405a60421976ecc4, 0x4148575500000000 },
    .{ 0x4139b78027ec8e1f, 0x404bddde0920d6af, 0x4139b78000000000 },
    .{ 0x414dbe3d427eeae2, 0x40602b6428d5eac2, 0x414dbe3d80000000 },
    .{ 0x414a906d82c563c3, 0x405cc8eddc88f4a3, 0x414a906d80000000 },
    .{ 0x4141996080000000, 0x40531204559aaf00, 0x4141996080000000 },
    .{ 0x4143b89780000000, 0x40555ea4b4f5fa0a, 0x4143b89780000000 },
    .{ 0x414cd32219185931, 0x405f42cabf74fc6f, 0x414cd32200000000 },
    .{ 0x412f83f95fbe5c7e, 0x404113384760e828, 0x412f83fa00000000 },
    .{ 0x412313ad7dd5e8ae, 0x4034abf15cbd87ea, 0x412313ae00000000 },
    .{ 0x4143738957f10221, 0x405513d0b1a58752, 0x4143738980000000 },
    .{ 0x41273600936dcec6, 0x403926bdb63d03d2, 0x4127360000000000 },
    .{ 0x414393c22ca4d876, 0x405536bb1c0f00c6, 0x414393c200000000 },
};

test "a written project reads back the same, its lists follow what comes and goes, time is model.lua's" {
    const gpa = std.testing.allocator;
    var diag: base.Diagnostic = .{};
    var first = try parse(gpa, @import("fixtures").altale, &diag);
    defer first.deinit();
    try std.testing.expect(first.lines.items.len > 1 and first.lines.items[0].notes.items.len > 1);
    try placed(&first);

    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    try write(&first, &out.writer);
    var second = try parse(gpa, out.written(), &diag);
    defer second.deinit();
    try same(&first, &second);

    const time = @import("time.zig");
    const marks = try time.tempo(gpa, first.bpm.items);
    defer gpa.free(marks);
    for (TIMES) |bits| {
        const sec = time.secOf(marks, @bitCast(bits[0]));
        try std.testing.expectEqual(bits[1], @as(u64, @bitCast(sec)));
        try std.testing.expectEqual(bits[2], @as(u64, @bitCast(time.tickOf(marks, sec))));
    }

    // the first line goes last with what it holds, a note moves to the end, a bpm point and a line go
    const lines: u32 = @intCast(second.lines.items.len);
    try std.testing.expectEqual(lines - 1, second.moveLine(0, 1e9));
    var note = second.lines.items[lines - 1].notes.items[0];
    const notes: u32 = @intCast(second.lines.items[lines - 1].notes.items.len);
    second.remove(second.where(note.id).?);
    try std.testing.expectEqual(null, second.where(note.id));
    note.beat = 1e9;
    try std.testing.expectEqual(notes - 1, try second.addNote(lines - 1, note));
    second.remove(second.where(second.bpm.items[0].id).?);
    const gone = second.lines.items[0].notes.items[0].id;
    second.remove(.{ .line = 0, .list = .lines, .index = 0 });
    try std.testing.expectEqual(null, second.where(gone));
    try std.testing.expectEqual(lines - 1, second.lines.items.len);
    try placed(&second);
}
