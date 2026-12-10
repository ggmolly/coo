//! the hooks of unit E2's parity script, added to `coo` in plua: `editor_session(text)` a session of the project,
//! its methods the session's, each op batch as json text, and `report()` what the last call said (with the
//! rewind's of a preview(fn), kept in the registry by the session's address)
const std = @import("std");
const base = @import("base");
const editor = @import("editor");
const api = @import("lua").api;
const c = api.c;

const Session = ?editor.Session;
const NAME = "coo.editor_session";

fn self(L: ?*c.lua_State) *editor.Session {
    return &(api.check(L, 1, Session, NAME).*.?);
}

// the session of a call that changes it: a rewind's report is forgotten
fn fresh(L: ?*c.lua_State) *editor.Session {
    const s = self(L);
    c.lua_pushnil(L);
    c.lua_rawsetp(L, c.LUA_REGISTRYINDEX, s);
    return s;
}

// the list on top with the items of field i of the table at `saved` (nil for none) put before its own
fn prepend(L: ?*c.lua_State, saved: c_int, i: c_int) void {
    if (c.lua_type(L, saved) != c.LUA_TTABLE) return;
    _ = c.lua_rawgeti(L, saved, i);
    const before: c_int = @intCast(c.lua_rawlen(L, -1));
    const after: c_int = @intCast(c.lua_rawlen(L, -2));
    var j: c_int = 1;
    while (j <= after) : (j += 1) {
        _ = c.lua_rawgeti(L, -2, j);
        c.lua_rawseti(L, -2, before + j);
    }
    c.lua_rotate(L, -2, 1);
    c.lua_settop(L, -2);
}

fn raised(L: ?*c.lua_State, err: base.Error) c_int {
    return api.raise(L, if (err == error.Refused) "refused" else "not enough memory");
}

fn ops(L: ?*c.lua_State, s: *editor.Session, scope: *api.Scope, text: []const u8) ?[]editor.Op {
    var diag: base.Diagnostic = .{};
    return editor.readOps(scope.allocator(), &s.doc, text, &diag) catch |err| {
        _ = api.fail(L, err, &diag);
        return null;
    };
}

fn pushOps(L: ?*c.lua_State, s: *editor.Session, scope: *api.Scope, list: []const editor.Op) void {
    var out: std.Io.Writer.Allocating = .init(scope.allocator());
    editor.writeOps(&s.doc, list, &out.writer) catch {
        _ = api.raise(L, "not enough memory");
        return;
    };
    api.pushBytes(L, out.written());
}

fn pushIds(L: ?*c.lua_State, s: *editor.Session, ids: []const editor.Id) void {
    c.lua_createtable(L, @intCast(ids.len), 0);
    for (ids, 1..) |id, i| {
        api.pushBytes(L, s.doc.text(id));
        c.lua_rawseti(L, -2, @intCast(i));
    }
}

fn field(L: ?*c.lua_State, key: [*:0]const u8, text: []const u8) void {
    api.pushBytes(L, text);
    c.lua_setfield(L, -2, key);
}

fn place(L: ?*c.lua_State, s: *editor.Session, at: editor.Where, id: editor.Id) void {
    field(L, "list", @tagName(at.list));
    c.lua_pushinteger(L, at.line + 1);
    c.lua_setfield(L, -2, "line");
    c.lua_pushinteger(L, at.index + 1);
    c.lua_setfield(L, -2, "index");
    field(L, "id", s.doc.text(id));
}

fn pushChanges(L: ?*c.lua_State, s: *editor.Session, changes: []const editor.Change) void {
    c.lua_createtable(L, @intCast(changes.len), 0);
    for (changes, 1..) |change, i| {
        c.lua_createtable(L, 0, 6);
        field(L, "what", @tagName(change));
        switch (change) {
            .insert, .remove => |p| place(L, s, p.at, p.id),
            .set => |p| {
                place(L, s, p.at, p.id);
                field(L, "k", @tagName(p.k));
            },
            .meta, .root => |k| field(L, "k", @tagName(k)),
            .reset => {},
        }
        c.lua_rawseti(L, -2, @intCast(i));
    }
}

fn session(L: ?*c.lua_State) callconv(.c) c_int {
    const text = api.bytes(L, 1);
    const ud = api.userdata(L, Session, NAME, null);
    var diag: base.Diagnostic = .{};
    const doc = editor.parse(api.gpa, text, &diag) catch |err| return api.fail(L, err, &diag);
    ud.* = .init(api.gpa, doc);
    return 1;
}

fn json(L: ?*c.lua_State) callconv(.c) c_int {
    const s = self(L);
    const scope = api.scope(L);
    var out: std.Io.Writer.Allocating = .init(scope.allocator());
    editor.write(&s.doc, &out.writer) catch return api.raise(L, "not enough memory");
    api.pushBytes(L, out.written());
    return 1;
}

// preview(text or fn): fn(session) gives the ops' text once the preview before is taken back
fn preview(L: ?*c.lua_State) callconv(.c) c_int {
    const s = fresh(L);
    const given = c.lua_type(L, 2) == c.LUA_TFUNCTION;
    const text = if (given) "" else api.bytes(L, 2);
    const scope = api.scope(L);
    var list: []editor.Op = &.{};
    if (given) {
        s.rewind() catch |err| return raised(L, err);
        c.lua_createtable(L, 2, 0);
        pushIds(L, s, s.dirty());
        c.lua_rawseti(L, -2, 1);
        pushChanges(L, s, s.changes());
        c.lua_rawseti(L, -2, 2);
        c.lua_rawsetp(L, c.LUA_REGISTRYINDEX, s);
        c.lua_pushvalue(L, 2);
        c.lua_pushvalue(L, 1);
        api.call(L, 1, 1) catch return api.rethrow(L);
        list = ops(L, s, scope, api.bytes(L, -1)) orelse return 0;
    } else list = ops(L, s, scope, text) orelse return 0;
    s.preview(list) catch |err| return raised(L, err);
    return 0;
}

fn commit(L: ?*c.lua_State) callconv(.c) c_int {
    const s = fresh(L);
    const text = api.optBytes(L, 2);
    const scope = api.scope(L);
    const list = if (text) |t| ops(L, s, scope, t) orelse return 0 else null;
    s.commit(list) catch |err| return raised(L, err);
    return 0;
}

fn remote(L: ?*c.lua_State) callconv(.c) c_int {
    const s = fresh(L);
    const text = api.bytes(L, 2);
    const scope = api.scope(L);
    const list = ops(L, s, scope, text) orelse return 0;
    s.remote(list) catch |err| return raised(L, err);
    return 0;
}

fn plain(comptime method: fn (*editor.Session) base.Error!void) api.Function {
    return struct {
        fn call(L: ?*c.lua_State) callconv(.c) c_int {
            method(fresh(L)) catch |err| return raised(L, err);
            return 0;
        }
    }.call;
}

fn asked(comptime method: fn (*const editor.Session) bool) api.Function {
    return struct {
        fn call(L: ?*c.lua_State) callconv(.c) c_int {
            c.lua_pushboolean(L, @intFromBool(method(self(L))));
            return 1;
        }
    }.call;
}

// select(ids, line)
fn select(L: ?*c.lua_State) callconv(.c) c_int {
    const s = fresh(L);
    c.luaL_checktype(L, 2, c.LUA_TTABLE);
    const line_text = api.optBytes(L, 3);
    const count: usize = @intCast(c.lua_rawlen(L, 2));
    const scope = api.scope(L);
    const ids = scope.allocator().alloc(editor.Id, count) catch return api.raise(L, "not enough memory");
    for (ids, 1..) |*id, i| {
        _ = c.lua_rawgeti(L, 2, @intCast(i));
        id.* = s.doc.intern(api.bytes(L, -1)) catch return api.raise(L, "not enough memory");
        c.lua_settop(L, -2);
    }
    const edited = if (line_text) |t| s.doc.intern(t) catch return api.raise(L, "not enough memory") else null;
    s.select(ids, edited) catch return api.raise(L, "not enough memory");
    return 0;
}

fn selected(L: ?*c.lua_State) callconv(.c) c_int {
    const s = self(L);
    pushIds(L, s, s.selected() catch return api.raise(L, "not enough memory"));
    return 1;
}

fn line(L: ?*c.lua_State) callconv(.c) c_int {
    const s = self(L);
    if (s.line) |id| api.pushBytes(L, s.doc.text(id)) else c.lua_pushnil(L);
    return 1;
}

// tells, dirty ids, heard ops' text or nil, changes
fn report(L: ?*c.lua_State) callconv(.c) c_int {
    const s = self(L);
    const scope = api.scope(L);
    _ = c.lua_rawgetp(L, c.LUA_REGISTRYINDEX, s);
    const saved = c.lua_gettop(L);
    c.lua_pushboolean(L, @intFromBool(s.tells()));
    pushIds(L, s, s.dirty());
    prepend(L, saved, 1);
    if (s.heard()) |heard| pushOps(L, s, scope, heard) else c.lua_pushnil(L);
    pushChanges(L, s, s.changes());
    prepend(L, saved, 2);
    return 4;
}

// apply(text) on the document outside the session: inverse ops' text, dirty ids, changes
fn apply(L: ?*c.lua_State) callconv(.c) c_int {
    const s = fresh(L);
    const text = api.bytes(L, 2);
    const scope = api.scope(L);
    const list = ops(L, s, scope, text) orelse return 0;
    const arena = scope.allocator();
    const gpa = s.doc.gpa;
    var inv: std.ArrayList(editor.Op) = .empty;
    var dirty: editor.Dirty = .empty;
    var log: std.ArrayList(editor.Change) = .empty;
    const done = editor.apply(&s.doc, arena, list, &inv, &dirty, &log);
    // copied to the scope before anything is pushed
    const kept = .{ arena.dupe(editor.Op, inv.items), arena.dupe(editor.Id, dirty.keys()), arena.dupe(editor.Change, log.items) };
    inv.deinit(gpa);
    dirty.deinit(gpa);
    log.deinit(gpa);
    done catch |err| return raised(L, err);
    pushOps(L, s, scope, kept[0] catch return api.raise(L, "not enough memory"));
    pushIds(L, s, kept[1] catch return api.raise(L, "not enough memory"));
    pushChanges(L, s, kept[2] catch return api.raise(L, "not enough memory"));
    return 3;
}

pub fn open(L: ?*c.lua_State) void {
    api.class(L, Session, NAME, &.{
        .{ .name = "json", .function = json },
        .{ .name = "preview", .function = preview },
        .{ .name = "cancel", .function = plain(editor.Session.cancel) },
        .{ .name = "commit", .function = commit },
        .{ .name = "undo", .function = plain(editor.Session.undo) },
        .{ .name = "redo", .function = plain(editor.Session.redo) },
        .{ .name = "remote", .function = remote },
        .{ .name = "select", .function = select },
        .{ .name = "selected", .function = selected },
        .{ .name = "busy", .function = asked(editor.Session.busy) },
        .{ .name = "canUndo", .function = asked(editor.Session.canUndo) },
        .{ .name = "canRedo", .function = asked(editor.Session.canRedo) },
        .{ .name = "line", .function = line },
        .{ .name = "report", .function = report },
        .{ .name = "apply", .function = apply },
    });
    api.set(L, "editor_session", session);
}
