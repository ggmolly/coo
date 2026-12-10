//! the hooks of unit E3's parity script, added to `coo` in plua: `editor_edit(session, count, name, ...)` runs the
//! gesture `name` on the session's document (E2's userdata) with ids counted from `count`, and returns its ops as
//! json text, the count after it, and what else the gesture gives
const std = @import("std");
const base = @import("base");
const editor = @import("editor");
const edit = editor.edit;
const api = @import("lua").api;
const c = api.c;

const Gesture = enum {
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
    notesIn,
    addLine,
    removeLine,
    reorder,
    bpmFits,
    addBpm,
    moveBpm,
    setBpm,
    removeBpm,
    setOffset,
    tapBpm,
    valueAt,
    editableAt,
    readClip,
};

const Extra = union(enum) { none, nil, ids: []const editor.Id, id: editor.Id, text: []const u8, number: f64, boolean: bool };

const Call = struct {
    L: ?*c.lua_State,
    doc: *editor.Doc,
    arena: std.mem.Allocator,

    fn num(self: Call, i: c_int) f64 {
        return c.luaL_checknumber(self.L, i);
    }

    fn int(self: Call, i: c_int) i64 {
        return c.luaL_checkinteger(self.L, i);
    }

    fn id(self: Call, i: c_int) !editor.Id {
        return self.doc.intern(api.bytes(self.L, i));
    }

    fn optId(self: Call, i: c_int) !?editor.Id {
        const text = api.optBytes(self.L, i) orelse return null;
        return try self.doc.intern(text);
    }

    fn sel(self: Call, i: c_int) ![]editor.Id {
        c.luaL_checktype(self.L, i, c.LUA_TTABLE);
        const list = try self.arena.alloc(editor.Id, @intCast(c.lua_rawlen(self.L, i)));
        for (list, 1..) |*o, k| {
            _ = c.lua_rawgeti(self.L, i, @intCast(k));
            o.* = try self.doc.intern(api.bytes(self.L, -1));
            c.lua_settop(self.L, -2);
        }
        return list;
    }

    fn named(self: Call, comptime E: type, i: c_int) !E {
        return std.meta.stringToEnum(E, api.bytes(self.L, i)) orelse error.Refused;
    }

    fn line(self: Call, i: c_int) !*const editor.Line {
        const at = self.doc.where(try self.id(i)) orelse return error.Refused;
        if (at.list != .lines) return error.Refused;
        return &self.doc.lines.items[at.index];
    }
};

fn run(call: Call, gesture: Gesture, ids: *editor.Ids, out: *std.ArrayList(editor.Op), made: *std.ArrayList(editor.Id)) !Extra {
    const doc = call.doc;
    const L = call.L;
    switch (gesture) {
        .placeNote => try edit.placeNote(doc, ids, try call.id(4), .{
            .type = @intCast(call.int(5)),
            .beat = call.num(6),
            .x = call.num(7),
            .above = c.lua_toboolean(L, 8) != 0,
            .hold = if (c.lua_type(L, 9) <= c.LUA_TNIL) 0 else call.num(9),
            .id = try call.optId(10),
        }, out),
        .setHold => try edit.setHold(doc, ids, try call.id(4), call.num(5), out),
        .move => try edit.move(doc, ids, try call.sel(4), call.num(5), call.num(6), try call.optId(7), out),
        .flipSide => try edit.flipSide(doc, ids, try call.sel(4), out),
        .mirror => try edit.mirror(doc, ids, try call.sel(4), out),
        .setX => try edit.setX(doc, ids, try call.sel(4), call.num(5), out),
        .setSpeed => try edit.setSpeed(doc, ids, try call.sel(4), call.num(5), out),
        .setType => try edit.setType(doc, ids, try call.sel(4), @intCast(call.int(5)), out),
        .makeEvent => try edit.makeEvent(doc, ids, try call.id(4), try call.named(editor.Track, 5), call.num(6), call.num(7), try call.optId(8), out),
        .moveEdge => try edit.moveEdge(doc, ids, try call.id(4), try call.named(edit.Edge, 5), call.num(6), out),
        .setEvents => try edit.setEvents(doc, ids, try call.sel(4), try call.named(editor.Key, 5), call.num(6), out),
        .setValueAt => {
            c.luaL_checktype(L, 6, c.LUA_TTABLE);
            var values: [5]?f64 = @splat(null);
            for (editor.TRACKS, &values) |track, *v| {
                if (c.lua_getfield(L, 6, @tagName(track)) != c.LUA_TNIL) v.* = c.lua_tonumberx(L, -1, null);
                c.lua_settop(L, -2);
            }
            try edit.setValueAt(doc, ids, try call.id(4), call.num(5), values, out);
        },
        .remove => try edit.remove(doc, ids, try call.sel(4), out),
        .copy => {
            const clip = try edit.copy(call.arena, doc, try call.sel(4));
            var text: std.Io.Writer.Allocating = .init(call.arena);
            edit.writeClip(&clip, &text.writer) catch return error.OutOfMemory;
            return .{ .text = text.written() };
        },
        // the clip goes through its text, as the site's clipboard: an empty one is none (its origin is null)
        .paste => {
            const clip = try edit.copy(call.arena, doc, try call.sel(4));
            var text: std.Io.Writer.Allocating = .init(call.arena);
            edit.writeClip(&clip, &text.writer) catch return error.OutOfMemory;
            const read = (try edit.readClip(call.arena, text.written())) orelse return .{ .ids = &.{} };
            try edit.paste(doc, ids, &read, call.num(5), try call.id(6), made, out);
            return .{ .ids = made.items };
        },
        .clone => {
            try edit.clone(doc, ids, try call.sel(4), call.num(5), made, out);
            return .{ .ids = made.items };
        },
        .selectAll => return .{ .ids = try edit.selectAll(call.arena, doc, try call.id(4)) },
        .notesIn => return .{ .ids = try edit.notesIn(call.arena, try call.line(4), call.num(5), call.num(6), call.num(7), call.num(8)) },
        .addLine => return .{ .id = try edit.addLine(doc, ids, out) },
        .removeLine => try edit.removeLine(doc, ids, try call.id(4), out),
        .reorder => try edit.reorder(doc, ids, try call.id(4), @intCast(call.int(5)), out),
        .bpmFits => return .{ .boolean = edit.bpmFits(doc, call.num(4), try call.optId(5)) },
        .addBpm => try edit.addBpm(doc, ids, call.num(4), call.num(5), try call.named(edit.Keep, 6), try call.optId(7), out),
        .moveBpm => try edit.moveBpm(doc, ids, try call.id(4), call.num(5), try call.named(edit.Keep, 6), out),
        .setBpm => try edit.setBpm(doc, ids, try call.id(4), call.num(5), try call.named(edit.Keep, 6), out),
        .removeBpm => try edit.removeBpm(doc, ids, try call.id(4), try call.named(edit.Keep, 5), out),
        .setOffset => try edit.setOffset(doc, ids, call.num(4), out),
        .tapBpm => {
            c.luaL_checktype(L, 4, c.LUA_TTABLE);
            const taps = try call.arena.alloc(f64, @intCast(c.lua_rawlen(L, 4)));
            for (taps, 1..) |*t, k| {
                _ = c.lua_rawgeti(L, 4, @intCast(k));
                t.* = c.lua_tonumberx(L, -1, null);
                c.lua_settop(L, -2);
            }
            return if (edit.tapBpm(taps)) |bpm| .{ .number = bpm } else .nil;
        },
        .valueAt => return .{ .number = edit.valueAt(try call.line(4), try call.named(editor.Track, 5), call.num(6)) },
        .editableAt => return .{ .boolean = edit.editableAt(try call.line(4), try call.named(editor.Track, 5), call.num(6)) },
        .readClip => {
            const clip = (try edit.readClip(call.arena, api.bytes(L, 4))) orelse return .nil;
            var text: std.Io.Writer.Allocating = .init(call.arena);
            edit.writeClip(&clip, &text.writer) catch return error.OutOfMemory;
            return .{ .text = text.written() };
        },
    }
    return .none;
}

fn pushIds(L: ?*c.lua_State, doc: *const editor.Doc, list: []const editor.Id) void {
    c.lua_createtable(L, @intCast(list.len), 0);
    for (list, 1..) |id, i| {
        api.pushBytes(L, doc.text(id));
        c.lua_rawseti(L, -2, @intCast(i));
    }
}

fn editorEdit(L: ?*c.lua_State) callconv(.c) c_int {
    const s = &(api.check(L, 1, ?editor.Session, "coo.editor_session").*.?);
    const count = c.luaL_checkinteger(L, 2);
    const gesture = std.meta.stringToEnum(Gesture, api.bytes(L, 3)) orelse return api.raise(L, "no such gesture");
    // absent arguments read as nil, not as the scope above them
    c.lua_settop(L, 10);
    const scope = api.scope(L);
    const arena = scope.allocator();
    const gpa = s.doc.gpa;
    var ids: editor.Ids = .{ .prefix = "edit".*, .count = @intCast(count) };
    var out: std.ArrayList(editor.Op) = .empty;
    var made: std.ArrayList(editor.Id) = .empty;
    const done = run(.{ .L = L, .doc = &s.doc, .arena = arena }, gesture, &ids, &out, &made);
    // copied to the scope before anything is pushed
    const ops = arena.dupe(editor.Op, out.items);
    const extra = if (done) |e| switch (e) {
        .ids => |list| Extra{ .ids = arena.dupe(editor.Id, list) catch &.{} },
        else => e,
    } else |_| .none;
    out.deinit(gpa);
    made.deinit(gpa);
    _ = done catch |err| return api.raise(L, if (err == error.Refused) "refused" else "not enough memory");
    var text: std.Io.Writer.Allocating = .init(arena);
    editor.writeOps(&s.doc, ops catch return api.raise(L, "not enough memory"), &text.writer) catch return api.raise(L, "not enough memory");
    api.pushBytes(L, text.written());
    c.lua_pushinteger(L, ids.count);
    switch (extra) {
        .none, .nil => c.lua_pushnil(L),
        .ids => |list| pushIds(L, &s.doc, list),
        .id => |id| api.pushBytes(L, s.doc.text(id)),
        .text => |t| api.pushBytes(L, t),
        .number => |n| c.lua_pushnumber(L, n),
        .boolean => |b| c.lua_pushboolean(L, @intFromBool(b)),
    }
    return 3;
}

pub fn open(L: ?*c.lua_State) void {
    api.set(L, "editor_edit", editorEdit);
}
