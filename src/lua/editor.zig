//! phigrospp.editor: documents as plain lua tables (the mirror) tied to their native Doc
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");
const json = base.json;
const ease = @import("ease");
const phc = @import("phc");
const editor = @import("editor");
const api = @import("api.zig");
const c = api.c;
const State = api.State;

const edit = editor.edit;
const link = editor.link;
const Doc = editor.Doc;
const Id = editor.Id;
const Op = editor.Op;
const Item = editor.Item;
const List = editor.List;
const Where = editor.Where;
const Session = editor.Session;

const NATIVE = "coo.editor.doc";
// registry keys: the weak-keyed table of each mirror's native, the ids newId and the gestures make, and the
// metatable phigrospp.json.list gives, on every list pushed so that phigrospp.json.encode writes an empty one as []
const DOCS = "coo.editor.docs";
const IDS = "coo.editor.ids";
const LIST = "coo.editor.list";
const REGISTRY = c.LUA_REGISTRYINDEX;
const DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz";
// how deep a value read from lua may nest, as base.json reads it
const DEPTH = 256;

/// a document's native side: its session (with no history until session() opens it) and its bake cache
const Native = struct {
    session: Session,
    cache: editor.Cache,
    /// the function of a preview or commit runs: the session refuses its own calls until it returns
    inside: bool = false,

    pub fn deinit(self: *Native) void {
        self.cache.deinit();
        self.session.deinit();
    }

    fn doc(self: *Native) *Doc {
        return &self.session.doc;
    }
};

const Fail = error{ Malformed, Refused, OutOfMemory, Lua };

fn fail(L: ?*State, err: Fail) c_int {
    return switch (err) {
        error.Lua => api.rethrow(L),
        error.Malformed => api.raise(L, "malformed"),
        error.Refused => api.raise(L, "refused"),
        error.OutOfMemory => api.raise(L, "not enough memory"),
    };
}

fn notDoc(L: ?*State, i: c_int) c_int {
    return c.luaL_argerror(L, i, "not an editor document");
}

// pushing ------------------------------------------------------------------------------------------------------------

// a whole value as a lua integer, as the json documents are read from gives it
fn pushNumber(L: ?*State, x: f64) void {
    if (@trunc(x) == x and @abs(x) < 0x1p63) c.lua_pushinteger(L, @trunc(x)) else c.lua_pushnumber(L, x);
}

fn setNumber(L: ?*State, key: [*:0]const u8, x: f64) void {
    pushNumber(L, x);
    c.lua_setfield(L, -2, key);
}

fn setText(L: ?*State, key: [*:0]const u8, text: []const u8) void {
    api.pushBytes(L, text);
    c.lua_setfield(L, -2, key);
}

fn setBool(L: ?*State, key: [*:0]const u8, b: bool) void {
    c.lua_pushboolean(L, @intFromBool(b));
    c.lua_setfield(L, -2, key);
}

// a new list of n items, marked as phigrospp.json.list marks one
fn newList(L: ?*State, n: usize) void {
    c.luaL_checkstack(L, 5, null);
    c.lua_createtable(L, @intCast(n), 0);
    if (c.lua_getfield(L, REGISTRY, LIST) == c.LUA_TNIL) {
        c.lua_settop(L, -2);
        _ = c.lua_getglobal(L, "phigrospp");
        _ = c.lua_getfield(L, -1, "json");
        _ = c.lua_getfield(L, -1, "list");
        c.lua_callk(L, 0, 1, 0, null);
        _ = c.lua_getmetatable(L, -1);
        c.lua_pushvalue(L, -1);
        c.lua_setfield(L, REGISTRY, LIST);
        c.lua_rotate(L, -4, 1);
        c.lua_settop(L, -4);
    }
    _ = c.lua_setmetatable(L, -2);
}

fn pushValue(L: ?*State, v: json.Value) void {
    c.luaL_checkstack(L, 4, null);
    switch (v) {
        .nil => c.lua_pushnil(L),
        .bool => |b| c.lua_pushboolean(L, @intFromBool(b)),
        .int => |i| c.lua_pushinteger(L, i),
        .float => |f| pushNumber(L, f),
        .string => |text| api.pushBytes(L, text),
        .list => |list| {
            newList(L, list.len);
            for (list, 1..) |item, i| {
                pushValue(L, item);
                c.lua_rawseti(L, -2, @intCast(i));
            }
        },
        .map => |map| {
            c.lua_createtable(L, 0, @intCast(map.keys.len));
            for (map.keys, map.values) |key, item| {
                api.pushBytes(L, key);
                pushValue(L, item);
                c.lua_rawset(L, -3);
            }
        },
    }
}

/// writes every field of an object into the table on top
fn fill(L: ?*State, doc: *const Doc, item: Item) void {
    switch (item) {
        inline else => |o| inline for (@typeInfo(@TypeOf(o)).@"struct".field_names) |name| {
            const v = @field(o, name);
            switch (@TypeOf(v)) {
                Id => setText(L, name, doc.text(v)),
                bool => setBool(L, name, v),
                u8 => setNumber(L, name, @floatFromInt(v)),
                else => setNumber(L, name, v),
            }
        },
    }
}

fn pushObjects(L: ?*State, doc: *const Doc, list: anytype) void {
    newList(L, list.len);
    for (list, 1..) |o, i| {
        c.lua_createtable(L, 0, 7);
        fill(L, doc, switch (@TypeOf(o)) {
            editor.Bpm => .{ .bpm = o },
            editor.Note => .{ .note = o },
            else => .{ .ev = o },
        });
        c.lua_rawseti(L, -2, @intCast(i));
    }
}

fn pushLine(L: ?*State, doc: *const Doc, line: *const editor.Line) void {
    c.luaL_checkstack(L, 4, null);
    c.lua_createtable(L, 0, 8);
    fill(L, doc, .{ .line = editor.head(line) });
    pushObjects(L, doc, line.notes.items);
    c.lua_setfield(L, -2, "notes");
    inline for (editor.TRACKS) |track| {
        pushObjects(L, doc, line.tracks[@backingInt(track)].items);
        c.lua_setfield(L, -2, @tagName(track));
    }
}

/// writes every key of meta into the table on top
fn fillMeta(L: ?*State, meta: *const editor.Meta) void {
    inline for (.{ "title", "composer", "charter", "illustrator", "cover" }) |key| {
        if (@field(meta, key)) |held| api.pushBytes(L, held) else c.lua_pushnil(L);
        c.lua_setfield(L, -2, key);
    }
    setText(L, "level", meta.level);
    setNumber(L, "difficulty", meta.difficulty);
    setNumber(L, "bar", meta.bar);
    if (meta.audio) |audio| {
        c.lua_createtable(L, 0, 3);
        setText(L, "hash", audio.hash);
        setNumber(L, "size", audio.size);
        setText(L, "type", audio.type);
    } else c.lua_pushnil(L);
    c.lua_setfield(L, -2, "audio");
}

fn setBlocks(L: ?*State, arena: Allocator, doc: *const Doc) Fail!void {
    if (doc.blocks) |text| {
        pushValue(L, json.parse(arena, text) catch |err| switch (err) {
            error.Json => return error.Malformed,
            error.OutOfMemory => return error.OutOfMemory,
        });
    } else c.lua_pushnil(L);
    c.lua_setfield(L, -2, "blocks");
}

/// the document as the table model.lua holds
fn pushDoc(L: ?*State, arena: Allocator, doc: *const Doc) Fail!void {
    c.lua_createtable(L, 0, 7);
    c.lua_pushinteger(L, 1);
    c.lua_setfield(L, -2, "v");
    setText(L, "id", doc.id);
    c.lua_createtable(L, 0, 9);
    fillMeta(L, &doc.meta);
    c.lua_setfield(L, -2, "meta");
    setNumber(L, "offset", doc.offset);
    pushObjects(L, doc, doc.bpm.items);
    c.lua_setfield(L, -2, "bpm");
    newList(L, doc.lines.items.len);
    for (doc.lines.items, 1..) |*line, i| {
        pushLine(L, doc, line);
        c.lua_rawseti(L, -2, @intCast(i));
    }
    c.lua_setfield(L, -2, "lines");
    try setBlocks(L, arena, doc);
}

fn pushOp(L: ?*State, doc: *const Doc, op: Op) void {
    c.lua_createtable(L, 0, 4);
    switch (op) {
        .put => |p| {
            setText(L, "op", "put");
            setText(L, "list", @tagName(p.list));
            if (p.in) |in| setText(L, "in", doc.text(in));
            c.lua_createtable(L, 0, 7);
            fill(L, doc, p.v);
            c.lua_setfield(L, -2, "v");
        },
        .del => |id| {
            setText(L, "op", "del");
            setText(L, "id", doc.text(id));
        },
        .set => |s| {
            setText(L, "op", "set");
            setText(L, "id", doc.text(s.id));
            setText(L, "k", @tagName(s.k));
            pushValue(L, s.v);
            c.lua_setfield(L, -2, "v");
        },
    }
}

fn pushOps(L: ?*State, doc: *const Doc, ops: []const Op) void {
    c.luaL_checkstack(L, 8, null);
    newList(L, ops.len);
    for (ops, 1..) |op, i| {
        pushOp(L, doc, op);
        c.lua_rawseti(L, -2, @intCast(i));
    }
}

fn pushIds(L: ?*State, doc: *const Doc, ids: []const Id) void {
    newList(L, ids.len);
    for (ids, 1..) |id, i| {
        api.pushBytes(L, doc.text(id));
        c.lua_rawseti(L, -2, @intCast(i));
    }
}

/// the lines of a change as model.apply gives them: a set of ids
fn pushDirty(L: ?*State, doc: *const Doc, lists: []const []const Id) void {
    c.lua_createtable(L, 0, 0);
    for (lists) |ids| for (ids) |id| {
        api.pushBytes(L, doc.text(id));
        c.lua_pushboolean(L, 1);
        c.lua_rawset(L, -3);
    };
}

// reading ------------------------------------------------------------------------------------------------------------

fn number(L: ?*State, t: c_int, key: [*:0]const u8) Fail!f64 {
    const kind = c.lua_getfield(L, t, key);
    const x = c.lua_tonumberx(L, -1, null);
    c.lua_settop(L, -2);
    return if (kind == c.LUA_TNUMBER) x else error.Malformed;
}

// a string the table keeps alive
fn string(L: ?*State, t: c_int, key: [*:0]const u8) Fail![]const u8 {
    if (c.lua_getfield(L, t, key) != c.LUA_TSTRING) return error.Malformed;
    var len: usize = 0;
    const p = c.lua_tolstring(L, -1, &len);
    c.lua_settop(L, -2);
    return p[0..len];
}

fn flag(L: ?*State, t: c_int, key: [*:0]const u8) Fail!bool {
    const kind = c.lua_getfield(L, t, key);
    const b = c.lua_toboolean(L, -1) != 0;
    c.lua_settop(L, -2);
    return if (kind == c.LUA_TBOOLEAN) b else error.Malformed;
}

fn whole(L: ?*State, t: c_int, key: [*:0]const u8) Fail!u32 {
    const x = try number(L, t, key);
    if (!(x >= 0 and x <= std.math.maxInt(u32))) return error.Malformed;
    return @trunc(x);
}

fn optNumber(L: ?*State, t: c_int, key: [*:0]const u8) Fail!?f64 {
    const kind = c.lua_getfield(L, t, key);
    c.lua_settop(L, -2);
    return if (kind == c.LUA_TNIL) null else try number(L, t, key);
}

fn truthy(L: ?*State, t: c_int, key: [*:0]const u8) bool {
    _ = c.lua_getfield(L, t, key);
    const b = c.lua_toboolean(L, -1) != 0;
    c.lua_settop(L, -2);
    return b;
}

/// ops and ids from lua, ids interned in the document, values backed by lua strings and the arena
const Reader = struct {
    L: ?*State,
    doc: *Doc,
    arena: Allocator,

    fn id(self: Reader, t: c_int, key: [*:0]const u8) Fail!Id {
        return self.doc.intern(try string(self.L, t, key));
    }

    fn idAt(self: Reader, i: c_int) Fail!Id {
        return self.doc.intern(api.bytes(self.L, i));
    }

    fn optIdAt(self: Reader, i: c_int) Fail!?Id {
        return if (api.optBytes(self.L, i)) |name| try self.doc.intern(name) else null;
    }

    fn ids(self: Reader, i: c_int) Fail![]Id {
        const L = self.L;
        c.luaL_checktype(L, i, c.LUA_TTABLE);
        const list = try self.arena.alloc(Id, c.lua_rawlen(L, i));
        for (list, 1..) |*o, k| {
            const kind = c.lua_rawgeti(L, i, @intCast(k));
            var len: usize = 0;
            const name = c.lua_tolstring(L, -1, &len);
            c.lua_settop(L, -2);
            if (kind != c.LUA_TSTRING) return error.Malformed;
            o.* = try self.doc.intern(name[0..len]);
        }
        return list;
    }

    fn item(self: Reader, list: List, t: c_int) Fail!Item {
        const L = self.L;
        if (c.lua_type(L, t) != c.LUA_TTABLE) return error.Malformed;
        const id_ = try self.id(t, "id");
        return switch (list) {
            .lines => .{ .line = .{ .id = id_, .z = try number(L, t, "z") } },
            .bpm => .{ .bpm = .{ .id = id_, .beat = try number(L, t, "beat"), .bpm = try number(L, t, "bpm") } },
            .notes => note: {
                const kind = try number(L, t, "type");
                if (!(kind == 1 or kind == 2 or kind == 3 or kind == 4)) return error.Malformed;
                break :note .{ .note = .{
                    .id = id_,
                    .type = @trunc(kind),
                    .beat = try number(L, t, "beat"),
                    .hold = try number(L, t, "hold"),
                    .x = try number(L, t, "x"),
                    .above = try flag(L, t, "above"),
                    .speed = try number(L, t, "speed"),
                } };
            },
            .x, .y, .rotate, .alpha, .speed => .{ .ev = .{
                .id = id_,
                .start = try number(L, t, "start"),
                .end = try number(L, t, "end"),
                .from = try number(L, t, "from"),
                .to = try number(L, t, "to"),
                .ease = try number(L, t, "ease"),
            } },
        };
    }

    // any lua value of a set: a table with keys 1..n is a list (an empty one too), else a map of string keys
    fn value(self: Reader, i: c_int, depth: u16) Fail!json.Value {
        const L = self.L;
        switch (c.lua_type(L, i)) {
            c.LUA_TNIL => return .nil,
            c.LUA_TBOOLEAN => return .{ .bool = c.lua_toboolean(L, i) != 0 },
            c.LUA_TNUMBER => return if (c.lua_isinteger(L, i) != 0)
                .{ .int = c.lua_tointegerx(L, i, null) }
            else
                .{ .float = c.lua_tonumberx(L, i, null) },
            c.LUA_TSTRING => {
                var len: usize = 0;
                const p = c.lua_tolstring(L, i, &len);
                return .{ .string = p[0..len] };
            },
            c.LUA_TTABLE => if (depth == DEPTH) return error.Malformed,
            else => return error.Malformed,
        }
        c.luaL_checkstack(L, 4, null);
        const n = c.lua_rawlen(L, i);
        c.lua_pushnil(L);
        if (c.lua_next(L, i) == 0) return .{ .list = &.{} };
        c.lua_settop(L, -3);
        if (n > 0) {
            const list = try self.arena.alloc(json.Value, n);
            for (list, 1..) |*v, k| {
                _ = c.lua_rawgeti(L, i, @intCast(k));
                const got = self.value(c.lua_gettop(L), depth + 1);
                c.lua_settop(L, -2);
                v.* = try got;
            }
            return .{ .list = list };
        }
        var keys: std.ArrayList([]const u8) = .empty;
        var values: std.ArrayList(json.Value) = .empty;
        c.lua_pushnil(L);
        while (c.lua_next(L, i) != 0) {
            if (c.lua_type(L, -2) != c.LUA_TSTRING) return error.Malformed;
            var len: usize = 0;
            const key = c.lua_tolstring(L, -2, &len);
            const got = self.value(c.lua_gettop(L), depth + 1);
            c.lua_settop(L, -2);
            try keys.append(self.arena, key[0..len]);
            try values.append(self.arena, try got);
        }
        return .{ .map = .{ .keys = keys.items, .values = values.items } };
    }

    fn op(self: Reader, t: c_int) Fail!Op {
        const L = self.L;
        if (c.lua_type(L, t) != c.LUA_TTABLE) return error.Malformed;
        const kind = try string(L, t, "op");
        if (std.mem.eql(u8, kind, "del")) return .{ .del = try self.id(t, "id") };
        if (std.mem.eql(u8, kind, "put")) {
            const list = std.meta.stringToEnum(List, try string(L, t, "list")) orelse return error.Malformed;
            const in = try self.optId(t, "in");
            _ = c.lua_getfield(L, t, "v");
            const got = self.item(list, c.lua_gettop(L));
            c.lua_settop(L, -2);
            return .{ .put = .{ .list = list, .in = in, .v = try got } };
        }
        if (!std.mem.eql(u8, kind, "set")) return error.Malformed;
        const id_ = try self.id(t, "id");
        const k = std.meta.stringToEnum(editor.Key, try string(L, t, "k")) orelse return error.Malformed;
        _ = c.lua_getfield(L, t, "v");
        const got = self.value(c.lua_gettop(L), 0);
        // the op table keeps the value's strings alive
        c.lua_settop(L, -2);
        return .{ .set = .{ .id = id_, .k = k, .v = try got } };
    }

    fn optId(self: Reader, t: c_int, key: [*:0]const u8) Fail!?Id {
        const kind = c.lua_getfield(self.L, t, key);
        c.lua_settop(self.L, -2);
        return if (kind == c.LUA_TNIL) null else try self.id(t, key);
    }

    fn ops(self: Reader, i: c_int) Fail![]Op {
        const L = self.L;
        if (c.lua_type(L, i) != c.LUA_TTABLE) return error.Malformed;
        const list = try self.arena.alloc(Op, c.lua_rawlen(L, i));
        for (list, 1..) |*o, k| {
            _ = c.lua_rawgeti(L, i, @intCast(k));
            const got = self.op(c.lua_gettop(L));
            c.lua_settop(L, -2);
            o.* = try got;
        }
        return list;
    }
};

// documents ----------------------------------------------------------------------------------------------------------

// the native slot of the mirror at i, null for a table no document made
fn userdataOf(L: ?*State, i: c_int) ?*?Native {
    c.luaL_checktype(L, i, c.LUA_TTABLE);
    _ = c.lua_getfield(L, REGISTRY, DOCS);
    c.lua_pushvalue(L, i);
    _ = c.lua_rawget(L, -2);
    // the registry keeps it while the mirror lives
    const ud: ?*?Native = @ptrCast(@alignCast(c.lua_touserdata(L, -1)));
    c.lua_settop(L, -3);
    return ud;
}

fn nativeOf(L: ?*State, i: c_int) ?*Native {
    const ud = userdataOf(L, i) orelse return null;
    return if (ud.*) |*n| n else null;
}

// sets registry[DOCS][mirror] = value, both absolute indexes or 0 for nil
fn register(L: ?*State, mirror: c_int, value: c_int) void {
    _ = c.lua_getfield(L, REGISTRY, DOCS);
    c.lua_pushvalue(L, mirror);
    if (value == 0) c.lua_pushnil(L) else c.lua_pushvalue(L, value);
    c.lua_rawset(L, -3);
    c.lua_settop(L, -2);
}

/// the userdata on top takes the document, then its mirror is pushed and registered
fn adopt(L: ?*State, ud: *?Native, doc: Doc, arena: Allocator) c_int {
    ud.* = .{ .session = .init(api.gpa, doc), .cache = .init(api.gpa) };
    const at = c.lua_gettop(L);
    pushDoc(L, arena, ud.*.?.doc()) catch |err| return fail(L, err);
    register(L, at + 1, at);
    return 1;
}

fn fromText(L: ?*State) callconv(.c) c_int {
    const source = api.bytes(L, 1);
    const scope = api.scope(L);
    const ud = api.userdata(L, ?Native, NATIVE, null);
    var diag: base.Diagnostic = .{};
    const doc = editor.parse(api.gpa, source, &diag) catch |err| return api.fail(L, err, &diag);
    return adopt(L, ud, doc, scope.allocator());
}

fn empty(L: ?*State) callconv(.c) c_int {
    const id = api.bytes(L, 1);
    const scope = api.scope(L);
    const ud = api.userdata(L, ?Native, NATIVE, null);
    const doc = Doc.init(api.gpa, id) catch return fail(L, error.OutOfMemory);
    return adopt(L, ud, doc, scope.allocator());
}

fn toJson(L: ?*State) callconv(.c) c_int {
    const n = nativeOf(L, 1) orelse return notDoc(L, 1);
    const scope = api.scope(L);
    var out: std.Io.Writer.Allocating = .init(scope.allocator());
    editor.write(n.doc(), &out.writer) catch return fail(L, error.OutOfMemory);
    api.pushBytes(L, out.written());
    return 1;
}

// the mirror ---------------------------------------------------------------------------------------------------------

fn itemAt(doc: *const Doc, w: Where) Item {
    const lines = doc.lines.items;
    return switch (w.list) {
        .bpm => .{ .bpm = doc.bpm.items[w.index] },
        .lines => .{ .line = editor.head(&lines[w.index]) },
        .notes => .{ .note = lines[w.line].notes.items[w.index] },
        .x, .y, .rotate, .alpha, .speed => |list| .{ .ev = lines[w.line].tracks[@backingInt(editor.trackOf(list))].items[w.index] },
    };
}

// pushes the mirror's list that `at` is in
fn pushList(L: ?*State, mirror: c_int, at: Where) void {
    switch (at.list) {
        .bpm, .lines => _ = c.lua_getfield(L, mirror, @tagName(at.list)),
        .notes, .x, .y, .rotate, .alpha, .speed => {
            _ = c.lua_getfield(L, mirror, "lines");
            _ = c.lua_rawgeti(L, -1, at.line + 1);
            _ = c.lua_getfield(L, -1, @tagName(at.list));
            c.lua_rotate(L, -3, 1);
            c.lua_settop(L, -3);
        },
    }
}

// table.insert(t, pos, the value on top)
fn insertAt(L: ?*State, t: c_int, pos: i64) void {
    var i: i64 = @intCast(c.lua_rawlen(L, t));
    while (i >= pos) : (i -= 1) {
        _ = c.lua_rawgeti(L, t, i);
        c.lua_rawseti(L, t, i + 1);
    }
    c.lua_rawseti(L, t, pos);
}

// pushes table.remove(t, pos)
fn removeAt(L: ?*State, t: c_int, pos: i64) void {
    const n: i64 = @intCast(c.lua_rawlen(L, t));
    _ = c.lua_rawgeti(L, t, pos);
    var i = pos;
    while (i < n) : (i += 1) {
        _ = c.lua_rawgeti(L, t, i + 1);
        c.lua_rawseti(L, t, i);
    }
    c.lua_pushnil(L);
    c.lua_rawseti(L, t, n);
}

// the kind of object a list holds, kept in limbo for a removed table
fn kindOf(list: List) i64 {
    return switch (list) {
        .lines => 0,
        .bpm => 1,
        .notes => 2,
        .x, .y, .rotate, .alpha, .speed => 3,
    };
}

// whether the removed table on top held objects of the kind `list` holds
fn sameKind(L: ?*State, limbo: c_int, list: List) bool {
    c.lua_pushvalue(L, -1);
    _ = c.lua_rawget(L, limbo);
    const kind = c.lua_tointegerx(L, -1, null);
    c.lua_settop(L, -2);
    return kind == kindOf(list);
}

/// replays a change log on the mirror at `mirror`: lists, meta and the root keep their tables, an object its table
/// while its id lives in lists of one kind (a move is a remove then an insert of it). values are read from the
/// document as it ends
fn replay(L: ?*State, arena: Allocator, doc: *const Doc, mirror: c_int, changes: []const editor.Change) Fail!void {
    if (changes.len == 0) return;
    c.luaL_checkstack(L, 8, null);
    // removed tables by id, and their kind by table, for an insert of the same id
    c.lua_createtable(L, 0, 0);
    const limbo = c.lua_gettop(L);
    for (changes) |change| switch (change) {
        .insert => |p| {
            pushList(L, mirror, p.at);
            api.pushBytes(L, doc.text(p.id));
            if (c.lua_rawget(L, limbo) != c.LUA_TTABLE or !sameKind(L, limbo, p.at.list)) {
                c.lua_settop(L, -2);
                c.lua_createtable(L, 0, 7);
                setText(L, "id", doc.text(p.id));
                if (p.at.list == .lines) inline for (editor.CHILDREN) |list| {
                    newList(L, 0);
                    c.lua_setfield(L, -2, @tagName(list));
                };
            }
            insertAt(L, limbo + 1, p.at.index + 1);
            c.lua_settop(L, limbo);
        },
        .remove => |p| {
            pushList(L, mirror, p.at);
            api.pushBytes(L, doc.text(p.id));
            removeAt(L, limbo + 1, p.at.index + 1);
            c.lua_pushvalue(L, -1);
            c.lua_pushinteger(L, kindOf(p.at.list));
            c.lua_rawset(L, limbo);
            c.lua_rawset(L, limbo);
            c.lua_settop(L, limbo);
        },
        .set => {},
        .meta => {
            _ = c.lua_getfield(L, mirror, "meta");
            fillMeta(L, &doc.meta);
            c.lua_settop(L, limbo);
        },
        .root => |k| {
            c.lua_pushvalue(L, mirror);
            if (k == .offset) {
                setNumber(L, "offset", doc.offset);
            } else if (k == .meta) {
                _ = c.lua_getfield(L, -1, "meta");
                fillMeta(L, &doc.meta);
            } else {
                // out of memory parsing the blocks leaves the mirror's blocks as they were
                try setBlocks(L, arena, doc);
            }
            c.lua_settop(L, limbo);
        },
        // only Session.load logs it, after which nothing replays
        .reset => unreachable,
    };
    // every object in place, its values are written from the document as it ends
    for (changes) |change| {
        const id = switch (change) {
            .insert => |p| p.id,
            .set => |p| p.id,
            .remove, .meta, .root, .reset => continue,
        };
        const w = doc.where(id) orelse continue;
        pushList(L, mirror, w);
        _ = c.lua_rawgeti(L, -1, w.index + 1);
        fill(L, doc, itemAt(doc, w));
        c.lua_settop(L, limbo);
    }
    c.lua_settop(L, limbo - 1);
}

/// apply(doc, ops) → inv, dirty: model.apply on any document
fn apply(L: ?*State) callconv(.c) c_int {
    const n = nativeOf(L, 1) orelse return notDoc(L, 1);
    c.luaL_checktype(L, 2, c.LUA_TTABLE);
    c.lua_settop(L, 2);
    const scope = api.scope(L);
    const arena = scope.allocator();
    const doc = n.doc();
    const ops = (Reader{ .L = L, .doc = doc, .arena = arena }).ops(2) catch |err| return fail(L, err);
    var inv: std.ArrayList(Op) = .empty;
    var dirty: editor.Dirty = .empty;
    var log: std.ArrayList(editor.Change) = .empty;
    const done = editor.apply(doc, arena, ops, &inv, &dirty, &log);
    // copied to the scope before anything is pushed. out of memory here leaves the document changed and its mirror
    // as it was
    const kept = .{ arena.dupe(Op, inv.items), arena.dupe(Id, dirty.keys()), arena.dupe(editor.Change, log.items) };
    inv.deinit(doc.gpa);
    dirty.deinit(doc.gpa);
    log.deinit(doc.gpa);
    done catch |err| return fail(L, err);
    const lines = kept[1] catch return fail(L, error.OutOfMemory);
    replay(L, arena, doc, 1, kept[2] catch return fail(L, error.OutOfMemory)) catch |err| return fail(L, err);
    editor.forget(&n.cache, lines);
    pushOps(L, doc, kept[0] catch return fail(L, error.OutOfMemory));
    pushDirty(L, doc, &.{lines});
    return 2;
}

// the session --------------------------------------------------------------------------------------------------------

// upvalues of the session's functions
const UP_NATIVE = 1;
const UP_S = 2;
const UP_CHANGED = 3;
const UP_HEARD = 4;

fn up(i: c_int) c_int {
    return c.lua_upvalueindex(i);
}

fn sessionNative(L: ?*State) ?*Native {
    const ud: *?Native = @ptrCast(@alignCast(c.lua_touserdata(L, up(UP_NATIVE))));
    return if (ud.*) |*n| n else null;
}

fn gone(L: ?*State) c_int {
    return api.raise(L, "not an editor document");
}

fn reentered(L: ?*State) c_int {
    return api.raise(L, "the session is running the function of a preview");
}

fn setLine(L: ?*State, s: *const Session) void {
    if (s.line) |id| api.pushBytes(L, s.doc.text(id)) else c.lua_pushnil(L);
    c.lua_setfield(L, up(UP_S), "line");
}

// the mirror catches up with what the last session call changed
fn follow(L: ?*State, n: *Native, arena: Allocator) Fail!void {
    const s = &n.session;
    _ = c.lua_getfield(L, up(UP_S), "doc");
    const done = replay(L, arena, &s.doc, c.lua_gettop(L), s.changes());
    c.lua_settop(L, -2);
    try done;
    editor.forget(&n.cache, s.dirty());
    setLine(L, s);
}

/// what every session call ends with: the mirror replays it, then changed(dirty) and heard(ops) are called when
/// session.lua calls them. `before` are the dirty lines of the rewind of a preview(fn)
fn finish(L: ?*State, n: *Native, arena: Allocator, done: base.Error!void, before: []const Id) c_int {
    const s = &n.session;
    follow(L, n, arena) catch |err| return fail(L, err);
    done catch |err| return fail(L, err);
    // both are read before changed() may call the session again
    const heard = s.heard();
    const tells = s.tells();
    if (heard) |ops| {
        c.lua_pushvalue(L, up(UP_HEARD));
        pushOps(L, &s.doc, ops);
    }
    if (tells) {
        c.lua_pushvalue(L, up(UP_CHANGED));
        pushDirty(L, &s.doc, &.{ before, s.dirty() });
        api.call(L, 1, 0) catch return api.rethrow(L);
    }
    if (heard != null) api.call(L, 1, 0) catch return api.rethrow(L);
    return 0;
}

// session.lua's preview(fn) and commit(fn): the gesture rewound, fn(doc) gives the ops over the document as it was
// before it. `before` gets the rewind's dirty lines
fn given(L: ?*State, n: *Native, arena: Allocator, before: *[]const Id) Fail![]Op {
    const s = &n.session;
    const rewound = s.rewind();
    try follow(L, n, arena);
    try rewound;
    return called(L, n, arena, before) catch |err| {
        // a running gesture keeps running with nothing previewed. an empty preview allocates nothing
        if (s.busy()) s.preview(&.{}) catch unreachable;
        return err;
    };
}

fn called(L: ?*State, n: *Native, arena: Allocator, before: *[]const Id) Fail![]Op {
    before.* = try arena.dupe(Id, n.session.dirty());
    c.lua_pushvalue(L, 1);
    _ = c.lua_getfield(L, up(UP_S), "doc");
    n.inside = true;
    const done = api.call(L, 1, 1);
    n.inside = false;
    try done;
    return (Reader{ .L = L, .doc = &n.session.doc, .arena = arena }).ops(c.lua_gettop(L));
}

// preview(ops), or preview(fn) where fn(doc) gives them
fn preview(L: ?*State) callconv(.c) c_int {
    const n = sessionNative(L) orelse return gone(L);
    if (n.inside) return reentered(L);
    c.lua_settop(L, 1);
    const scope = api.scope(L);
    const arena = scope.allocator();
    const s = &n.session;
    if (c.lua_type(L, 1) == c.LUA_TFUNCTION) {
        var before: []const Id = &.{};
        const ops = given(L, n, arena, &before) catch |err| return fail(L, err);
        return finish(L, n, arena, s.preview(ops), before);
    }
    const ops = (Reader{ .L = L, .doc = &s.doc, .arena = arena }).ops(1) catch |err| return fail(L, err);
    return finish(L, n, arena, s.preview(ops), &.{});
}

// commit(), commit(ops) or commit(fn), as preview takes them
fn commit(L: ?*State) callconv(.c) c_int {
    const n = sessionNative(L) orelse return gone(L);
    if (n.inside) return reentered(L);
    c.lua_settop(L, 1);
    const scope = api.scope(L);
    const arena = scope.allocator();
    const s = &n.session;
    if (c.lua_type(L, 1) == c.LUA_TFUNCTION) {
        var before: []const Id = &.{};
        const ops = given(L, n, arena, &before) catch |err| return fail(L, err);
        return finish(L, n, arena, s.commit(ops), before);
    }
    const ops = if (c.lua_type(L, 1) <= c.LUA_TNIL) null else (Reader{ .L = L, .doc = &s.doc, .arena = arena }).ops(1) catch |err| return fail(L, err);
    return finish(L, n, arena, s.commit(ops), &.{});
}

fn remote(L: ?*State) callconv(.c) c_int {
    const n = sessionNative(L) orelse return gone(L);
    if (n.inside) return reentered(L);
    c.lua_settop(L, 1);
    const scope = api.scope(L);
    const arena = scope.allocator();
    const s = &n.session;
    const ops = (Reader{ .L = L, .doc = &s.doc, .arena = arena }).ops(1) catch |err| return fail(L, err);
    return finish(L, n, arena, s.remote(ops), &.{});
}

fn plain(comptime method: fn (*Session) base.Error!void) api.Function {
    return struct {
        fn call(L: ?*State) callconv(.c) c_int {
            const n = sessionNative(L) orelse return gone(L);
            if (n.inside) return reentered(L);
            c.lua_settop(L, 0);
            const scope = api.scope(L);
            return finish(L, n, scope.allocator(), method(&n.session), &.{});
        }
    }.call;
}

fn asked(comptime method: fn (*const Session) bool) api.Function {
    return struct {
        fn call(L: ?*State) callconv(.c) c_int {
            const n = sessionNative(L) orelse return gone(L);
            c.lua_pushboolean(L, @intFromBool(method(&n.session)));
            return 1;
        }
    }.call;
}

// select(ids, line): the selection is a set of ids, line stays the one edited when nil
fn select(L: ?*State) callconv(.c) c_int {
    const n = sessionNative(L) orelse return gone(L);
    if (n.inside) return reentered(L);
    c.luaL_checktype(L, 1, c.LUA_TTABLE);
    c.lua_settop(L, 2);
    const scope = api.scope(L);
    const arena = scope.allocator();
    const s = &n.session;
    const reader: Reader = .{ .L = L, .doc = &s.doc, .arena = arena };
    const ids = reader.ids(1) catch |err| return fail(L, err);
    const line = reader.optIdAt(2) catch |err| return fail(L, err);
    const done = s.select(ids, line);
    c.lua_createtable(L, 0, @intCast(ids.len));
    for (ids) |id| {
        api.pushBytes(L, s.doc.text(id));
        c.lua_pushboolean(L, 1);
        c.lua_rawset(L, -3);
    }
    c.lua_setfield(L, up(UP_S), "selection");
    return finish(L, n, arena, done, &.{});
}

// the ids of S.selection, which the game may change itself, sorted
fn selected(L: ?*State) callconv(.c) c_int {
    c.lua_settop(L, 0);
    const scope = api.scope(L);
    _ = c.lua_getfield(L, up(UP_S), "selection");
    c.luaL_checktype(L, 2, c.LUA_TTABLE);
    var ids: std.ArrayList([]const u8) = .empty;
    c.lua_pushnil(L);
    while (c.lua_next(L, 2) != 0) {
        c.lua_settop(L, -2);
        if (c.lua_type(L, -1) != c.LUA_TSTRING) continue;
        var len: usize = 0;
        const id = c.lua_tolstring(L, -1, &len);
        ids.append(scope.allocator(), id[0..len]) catch return fail(L, error.OutOfMemory);
    }
    // ids are unique: a total order
    std.sort.pdq([]const u8, ids.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    newList(L, ids.items.len);
    for (ids.items, 1..) |id, i| {
        api.pushBytes(L, id);
        c.lua_rawseti(L, -2, @intCast(i));
    }
    return 1;
}

// load(doc): another document in place of this one, outside the history, its native moving into the session
fn load(L: ?*State) callconv(.c) c_int {
    const n = sessionNative(L) orelse return gone(L);
    const ud = userdataOf(L, 1) orelse return notDoc(L, 1);
    const other = if (ud.*) |*o| o else return notDoc(L, 1);
    if (other == n) return api.raise(L, "the session holds that document");
    if (n.inside or other.inside) return reentered(L);
    c.lua_settop(L, 1);
    _ = c.lua_getfield(L, up(UP_S), "doc");
    c.lua_createtable(L, 0, 0);
    const lines = other.doc().lines.items;
    if (lines.len > 0) api.pushBytes(L, other.doc().text(lines[0].id)) else c.lua_pushnil(L);
    const blank = Doc.init(api.gpa, "") catch return fail(L, error.OutOfMemory);
    // from here nothing allocates: every key written below is already in its table (S has room for line)
    const doc = other.session.doc;
    other.session.doc = blank;
    other.session.deinit();
    std.mem.swap(editor.Cache, &n.cache, &other.cache);
    other.cache.deinit();
    ud.* = null;
    n.session.load(doc);
    register(L, 2, 0);
    register(L, 1, up(UP_NATIVE));
    c.lua_pushvalue(L, 1);
    c.lua_setfield(L, up(UP_S), "doc");
    c.lua_pushvalue(L, 3);
    c.lua_setfield(L, up(UP_S), "selection");
    c.lua_pushvalue(L, 4);
    c.lua_setfield(L, up(UP_S), "line");
    return 0;
}

const SESSION = [_]api.Method{
    .{ .name = "preview", .function = preview },
    .{ .name = "cancel", .function = plain(Session.cancel) },
    .{ .name = "commit", .function = commit },
    .{ .name = "undo", .function = plain(Session.undo) },
    .{ .name = "redo", .function = plain(Session.redo) },
    .{ .name = "canUndo", .function = asked(Session.canUndo) },
    .{ .name = "canRedo", .function = asked(Session.canRedo) },
    .{ .name = "busy", .function = asked(Session.busy) },
    .{ .name = "remote", .function = remote },
    .{ .name = "select", .function = select },
    .{ .name = "selected", .function = selected },
    .{ .name = "load", .function = load },
};

/// session(doc, changed, heard) → the table session.lua returns, its history new
fn session(L: ?*State) callconv(.c) c_int {
    const n = nativeOf(L, 1) orelse return notDoc(L, 1);
    if (n.inside) return reentered(L);
    c.luaL_checktype(L, 2, c.LUA_TFUNCTION);
    c.luaL_checktype(L, 3, c.LUA_TFUNCTION);
    c.lua_settop(L, 3);
    const blank = Doc.init(api.gpa, "") catch return fail(L, error.OutOfMemory);
    // no lua call until the session is made again over the document
    const doc = n.session.doc;
    n.session.doc = blank;
    n.session.deinit();
    n.session = .init(api.gpa, doc);
    _ = c.lua_getfield(L, REGISTRY, DOCS);
    c.lua_pushvalue(L, 1);
    _ = c.lua_rawget(L, -2);
    // room for doc, selection and line beside the functions
    c.lua_createtable(L, 0, SESSION.len + 3);
    c.lua_pushvalue(L, 1);
    c.lua_setfield(L, -2, "doc");
    c.lua_createtable(L, 0, 0);
    c.lua_setfield(L, -2, "selection");
    if (n.session.line) |id| setText(L, "line", n.session.doc.text(id));
    for (SESSION) |method| {
        c.lua_pushvalue(L, 5);
        c.lua_pushvalue(L, 6);
        c.lua_pushvalue(L, 2);
        c.lua_pushvalue(L, 3);
        c.lua_pushcclosure(L, method.function, 4);
        c.lua_setfield(L, 6, method.name);
    }
    return 1;
}

// time ---------------------------------------------------------------------------------------------------------------

fn round(L: ?*State) callconv(.c) c_int {
    pushNumber(L, editor.round(c.luaL_checknumber(L, 1)));
    return 1;
}

fn tempo(L: ?*State) callconv(.c) c_int {
    c.luaL_checktype(L, 1, c.LUA_TTABLE);
    c.lua_settop(L, 1);
    const scope = api.scope(L);
    const arena = scope.allocator();
    const bpm = arena.alloc(editor.Bpm, c.lua_rawlen(L, 1)) catch return fail(L, error.OutOfMemory);
    for (bpm, 1..) |*b, i| {
        _ = c.lua_rawgeti(L, 1, @intCast(i));
        b.* = .{ .id = .root, .beat = number(L, 3, "beat") catch |err| return fail(L, err), .bpm = number(L, 3, "bpm") catch |err| return fail(L, err) };
        c.lua_settop(L, 2);
    }
    const marks = editor.tempo(arena, bpm) catch return fail(L, error.OutOfMemory);
    newList(L, marks.len);
    for (marks, 1..) |m, i| {
        c.lua_createtable(L, 0, 3);
        setNumber(L, "tick", m.tick);
        setNumber(L, "sec", m.sec);
        setNumber(L, "bpm", m.bpm);
        c.lua_rawseti(L, -2, @intCast(i));
    }
    return 1;
}

// model.lua's markAt over the marks at 1: the last mark at or before v by key, else the first
fn markAt(L: ?*State, key: [*:0]const u8, v: f64) Fail!editor.Mark {
    var lo: u64 = 1;
    var hi: u64 = c.lua_rawlen(L, 1);
    if (hi == 0) return error.Malformed;
    while (lo < hi) {
        const mid = lo + (hi - lo + 1) / 2;
        _ = c.lua_rawgeti(L, 1, @intCast(mid));
        const x = number(L, -1, key);
        c.lua_settop(L, -2);
        if (try x <= v) lo = mid else hi = mid - 1;
    }
    if (c.lua_rawgeti(L, 1, @intCast(lo)) != c.LUA_TTABLE) return error.Malformed;
    return .{ .tick = try number(L, -1, "tick"), .sec = try number(L, -1, "sec"), .bpm = try number(L, -1, "bpm") };
}

// secOf gives a float as the lua, tickOf a rounded number
fn timed(comptime key: [*:0]const u8, comptime function: fn ([]const editor.Mark, f64) f64, comptime float: bool) api.Function {
    return struct {
        fn call(L: ?*State) callconv(.c) c_int {
            c.luaL_checktype(L, 1, c.LUA_TTABLE);
            const x = c.luaL_checknumber(L, 2);
            const m = markAt(L, key, x) catch |err| return fail(L, err);
            const y = function(&.{m}, x);
            if (float) c.lua_pushnumber(L, y) else pushNumber(L, y);
            return 1;
        }
    }.call;
}

fn snap(L: ?*State) callconv(.c) c_int {
    pushNumber(L, editor.snap(c.luaL_checknumber(L, 1), c.luaL_checknumber(L, 2)));
    return 1;
}

fn gridOf(L: ?*State) callconv(.c) c_int {
    pushNumber(L, editor.gridOf(c.luaL_checknumber(L, 1)));
    return 1;
}

// a copy of a line without its notes and events
fn head(L: ?*State) callconv(.c) c_int {
    c.luaL_checktype(L, 1, c.LUA_TTABLE);
    c.lua_settop(L, 1);
    c.lua_createtable(L, 0, 2);
    c.lua_pushnil(L);
    next: while (c.lua_next(L, 1) != 0) {
        if (c.lua_type(L, -2) == c.LUA_TSTRING) {
            var len: usize = 0;
            const key = c.lua_tolstring(L, -2, &len);
            inline for (editor.CHILDREN) |list| if (std.mem.eql(u8, key[0..len], @tagName(list))) {
                c.lua_settop(L, -2);
                continue :next;
            };
        }
        c.lua_pushvalue(L, -2);
        c.lua_rotate(L, -2, 1);
        c.lua_rawset(L, 2);
    }
    return 1;
}

fn easeAt(L: ?*State) callconv(.c) c_int {
    const n = c.luaL_checkinteger(L, 1);
    const t = c.luaL_checknumber(L, 2);
    if (n < 1 or n > ease.NAMES.len) return fail(L, error.Malformed);
    c.lua_pushnumber(L, ease.ease(@intCast(n), t));
    return 1;
}

// the ids of this run, its prefix drawn from math.random as model.lua draws it
fn idsOf(L: ?*State) *editor.Ids {
    if (c.lua_getfield(L, REGISTRY, IDS) == c.LUA_TUSERDATA) {
        const ids: *editor.Ids = @ptrCast(@alignCast(c.lua_touserdata(L, -1)));
        c.lua_settop(L, -2);
        return ids;
    }
    c.lua_settop(L, -2);
    var prefix: [4]u8 = undefined;
    for (&prefix) |*char| {
        _ = c.lua_getglobal(L, "math");
        _ = c.lua_getfield(L, -1, "random");
        c.lua_pushinteger(L, 0);
        c.lua_pushinteger(L, DIGITS.len - 1);
        c.lua_callk(L, 2, 1, 0, null);
        char.* = DIGITS[@intCast(@mod(c.lua_tointegerx(L, -1, null), DIGITS.len))];
        c.lua_settop(L, -3);
    }
    const ids: *editor.Ids = @ptrCast(@alignCast(c.lua_newuserdatauv(L, @sizeOf(editor.Ids), 0)));
    ids.* = .{ .prefix = prefix };
    c.lua_setfield(L, REGISTRY, IDS);
    return ids;
}

fn newId(L: ?*State) callconv(.c) c_int {
    var buf: [16]u8 = undefined;
    api.pushBytes(L, idsOf(L).next(&buf));
    return 1;
}

// gestures -----------------------------------------------------------------------------------------------------------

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
    paste,
    clone,
    addLine,
    removeLine,
    reorder,
    addBpm,
    moveBpm,
    setBpm,
    removeBpm,
    setOffset,
};

fn option(L: ?*State, i: c_int, comptime E: type) Fail!E {
    return std.meta.stringToEnum(E, api.bytes(L, i)) orelse error.Malformed;
}

fn byte(L: ?*State, i: c_int) Fail!u8 {
    return std.math.cast(u8, c.luaL_checkinteger(L, i)) orelse error.Malformed;
}

// the gesture's arguments are read from 2 on, as edit.lua and edit.ts take them after the document
fn run(r: Reader, comptime g: Gesture, ids: *editor.Ids, out: *std.ArrayList(Op), made: *std.ArrayList(Id)) Fail!?Id {
    const L = r.L;
    const doc = r.doc;
    const num = c.luaL_checknumber;
    switch (g) {
        .placeNote => {
            c.luaL_checktype(L, 3, c.LUA_TTABLE);
            const kind = try number(L, 3, "type");
            if (!(kind >= 0 and kind <= 255)) return error.Malformed;
            try edit.placeNote(doc, ids, try r.idAt(2), .{
                .type = @trunc(kind),
                .beat = try number(L, 3, "beat"),
                .x = try number(L, 3, "x"),
                .above = truthy(L, 3, "above"),
                .hold = try optNumber(L, 3, "hold") orelse 0,
                .id = try r.optId(3, "id"),
            }, out);
        },
        .setHold => try edit.setHold(doc, ids, try r.idAt(2), num(L, 3), out),
        .move => try edit.move(doc, ids, try r.ids(2), num(L, 3), c.luaL_optnumber(L, 4, 0), try r.optIdAt(5), out),
        .flipSide => try edit.flipSide(doc, ids, try r.ids(2), out),
        .mirror => try edit.mirror(doc, ids, try r.ids(2), out),
        .setX => try edit.setX(doc, ids, try r.ids(2), num(L, 3), out),
        .setSpeed => try edit.setSpeed(doc, ids, try r.ids(2), num(L, 3), out),
        .setType => try edit.setType(doc, ids, try r.ids(2), try byte(L, 3), out),
        .makeEvent => try edit.makeEvent(doc, ids, try r.idAt(2), try option(L, 3, editor.Track), num(L, 4), num(L, 5), try r.optIdAt(6), out),
        .moveEdge => try edit.moveEdge(doc, ids, try r.idAt(2), try option(L, 3, edit.Edge), num(L, 4), out),
        .setEvents => try edit.setEvents(doc, ids, try r.ids(2), try option(L, 3, editor.Key), num(L, 4), out),
        .setValueAt => {
            c.luaL_checktype(L, 4, c.LUA_TTABLE);
            var values: [5]?f64 = @splat(null);
            inline for (editor.TRACKS, &values) |track, *v| {
                if (c.lua_getfield(L, 4, @tagName(track)) == c.LUA_TNIL) c.lua_settop(L, -2) else {
                    c.lua_settop(L, -2);
                    v.* = try number(L, 4, @tagName(track));
                }
            }
            try edit.setValueAt(doc, ids, try r.idAt(2), num(L, 3), values, out);
        },
        .remove => try edit.remove(doc, ids, try r.ids(2), out),
        // a clip is the text copy() gives, nil or anything else pastes nothing. a nil line leaves each object on its
        // own line, as edit.lua does: a clip of one line then goes to that line
        .paste => {
            const tick = num(L, 3);
            const into = api.optBytes(L, 4);
            const clip = try edit.readClip(r.arena, api.optBytes(L, 2) orelse return null) orelse return null;
            if (clip.items.len == 0) return null;
            const line = try r.doc.intern(into orelse clip.items[0].line);
            try edit.paste(doc, ids, &clip, tick, line, made, out);
        },
        .clone => try edit.clone(doc, ids, try r.ids(2), num(L, 3), made, out),
        .addLine => return try edit.addLine(doc, ids, out),
        .removeLine => try edit.removeLine(doc, ids, try r.idAt(2), out),
        // index counts from 1, as lua lists do
        .reorder => {
            const index = std.math.cast(usize, c.luaL_checkinteger(L, 3)) orelse return error.Malformed;
            if (index == 0) return error.Malformed;
            try edit.reorder(doc, ids, try r.idAt(2), index - 1, out);
        },
        .addBpm => try edit.addBpm(doc, ids, num(L, 2), num(L, 3), try option(L, 4, edit.Keep), try r.optIdAt(5), out),
        .moveBpm => try edit.moveBpm(doc, ids, try r.idAt(2), num(L, 3), try option(L, 4, edit.Keep), out),
        .setBpm => try edit.setBpm(doc, ids, try r.idAt(2), num(L, 3), try option(L, 4, edit.Keep), out),
        .removeBpm => try edit.removeBpm(doc, ids, try r.idAt(2), try option(L, 3, edit.Keep), out),
        .setOffset => try edit.setOffset(doc, ids, num(L, 2), out),
    }
    return null;
}

/// (doc, …) → ops, and the ids made for paste and clone, the line's id for addLine
fn gesture(comptime g: Gesture) api.Function {
    return struct {
        fn call(L: ?*State) callconv(.c) c_int {
            const n = nativeOf(L, 1) orelse return notDoc(L, 1);
            const ids = idsOf(L);
            // absent arguments read as nil, not as the scope above them
            c.lua_settop(L, 6);
            const scope = api.scope(L);
            const arena = scope.allocator();
            const doc = n.doc();
            var out: std.ArrayList(Op) = .empty;
            var made: std.ArrayList(Id) = .empty;
            const done = run(.{ .L = L, .doc = doc, .arena = arena }, g, ids, &out, &made);
            // copied to the scope before anything is pushed
            const ops = arena.dupe(Op, out.items);
            const news = arena.dupe(Id, made.items);
            out.deinit(doc.gpa);
            made.deinit(doc.gpa);
            const line = done catch |err| return fail(L, err);
            pushOps(L, doc, ops catch return fail(L, error.OutOfMemory));
            if (g == .paste or g == .clone) {
                pushIds(L, doc, news catch return fail(L, error.OutOfMemory));
                return 2;
            }
            if (g == .addLine) {
                api.pushBytes(L, doc.text(line.?));
                return 2;
            }
            return 1;
        }
    }.call;
}

// copy(doc, ids) → the clip as text
fn copy(L: ?*State) callconv(.c) c_int {
    const n = nativeOf(L, 1) orelse return notDoc(L, 1);
    c.lua_settop(L, 2);
    const scope = api.scope(L);
    const arena = scope.allocator();
    const r: Reader = .{ .L = L, .doc = n.doc(), .arena = arena };
    const clip = edit.copy(arena, n.doc(), r.ids(2) catch |err| return fail(L, err)) catch return fail(L, error.OutOfMemory);
    var out: std.Io.Writer.Allocating = .init(arena);
    edit.writeClip(&clip, &out.writer) catch return fail(L, error.OutOfMemory);
    api.pushBytes(L, out.written());
    return 1;
}

// readClip(text) → the clip's text as copy() writes it, nil when the text is no clip
fn readClip(L: ?*State) callconv(.c) c_int {
    const source = api.bytes(L, 1);
    const scope = api.scope(L);
    const arena = scope.allocator();
    const clip = (edit.readClip(arena, source) catch return fail(L, error.OutOfMemory)) orelse {
        c.lua_pushnil(L);
        return 1;
    };
    var out: std.Io.Writer.Allocating = .init(arena);
    edit.writeClip(&clip, &out.writer) catch return fail(L, error.OutOfMemory);
    api.pushBytes(L, out.written());
    return 1;
}

fn selectAll(L: ?*State) callconv(.c) c_int {
    const n = nativeOf(L, 1) orelse return notDoc(L, 1);
    c.lua_settop(L, 2);
    const scope = api.scope(L);
    const r: Reader = .{ .L = L, .doc = n.doc(), .arena = scope.allocator() };
    const line = r.idAt(2) catch |err| return fail(L, err);
    pushIds(L, n.doc(), edit.selectAll(r.arena, n.doc(), line) catch |err| return fail(L, err));
    return 1;
}

fn bpmFits(L: ?*State) callconv(.c) c_int {
    const n = nativeOf(L, 1) orelse return notDoc(L, 1);
    const beat = c.luaL_checknumber(L, 2);
    c.lua_settop(L, 3);
    const r: Reader = .{ .L = L, .doc = n.doc(), .arena = undefined };
    c.lua_pushboolean(L, @intFromBool(edit.bpmFits(n.doc(), beat, r.optIdAt(3) catch |err| return fail(L, err))));
    return 1;
}

fn tapBpm(L: ?*State) callconv(.c) c_int {
    c.luaL_checktype(L, 1, c.LUA_TTABLE);
    c.lua_settop(L, 1);
    const scope = api.scope(L);
    const taps = scope.allocator().alloc(f64, c.lua_rawlen(L, 1)) catch return fail(L, error.OutOfMemory);
    for (taps, 1..) |*t, k| {
        if (c.lua_rawgeti(L, 1, @intCast(k)) != c.LUA_TNUMBER) return fail(L, error.Malformed);
        t.* = c.lua_tonumberx(L, -1, null);
        c.lua_settop(L, -2);
    }
    if (edit.tapBpm(taps)) |bpm| c.lua_pushnumber(L, bpm) else c.lua_pushnil(L);
    return 1;
}

// the list of the mirror's line at 1 read back into a line, what notesIn and valueAt read of it. an id is its
// object's index in the list, `names` keeps their text
fn lineAt(L: ?*State, arena: Allocator, comptime list: List, names: *[]const []const u8) Fail!editor.Line {
    c.luaL_checktype(L, 1, c.LUA_TTABLE);
    var line: editor.Line = .{ .id = .root, .z = 0, .notes = .empty, .tracks = @splat(.empty) };
    if (c.lua_getfield(L, 1, @tagName(list)) != c.LUA_TTABLE) return error.Malformed;
    const t = c.lua_gettop(L);
    const count = c.lua_rawlen(L, t);
    const texts = try arena.alloc([]const u8, count);
    const items = try arena.alloc(if (list == .notes) editor.Note else editor.Ev, count);
    for (items, texts, 0..) |*o, *name, k| {
        if (c.lua_rawgeti(L, t, @intCast(k + 1)) != c.LUA_TTABLE) return error.Malformed;
        const at = c.lua_gettop(L);
        name.* = try string(L, at, "id");
        const id: Id = @fromBackingInt(@intCast(k));
        o.* = if (list == .notes) .{
            .id = id,
            .type = 0,
            .beat = try number(L, at, "beat"),
            .hold = try number(L, at, "hold"),
            .x = try number(L, at, "x"),
            .above = false,
            .speed = 0,
        } else .{
            .id = id,
            .start = try number(L, at, "start"),
            .end = try number(L, at, "end"),
            .from = try number(L, at, "from"),
            .to = try number(L, at, "to"),
            .ease = try number(L, at, "ease"),
        };
        c.lua_settop(L, t);
    }
    c.lua_settop(L, t - 1);
    names.* = texts;
    if (list == .notes) line.notes = .fromOwnedSlice(items) else line.tracks[@backingInt(editor.trackOf(list))] = .fromOwnedSlice(items);
    return line;
}

// notesIn(line, t0, t1, x0, x1) → the ids of the notes touching a box, of a line of the mirror
fn notesIn(L: ?*State) callconv(.c) c_int {
    const box = .{ c.luaL_checknumber(L, 2), c.luaL_checknumber(L, 3), c.luaL_checknumber(L, 4), c.luaL_checknumber(L, 5) };
    c.lua_settop(L, 1);
    const scope = api.scope(L);
    const arena = scope.allocator();
    var names: []const []const u8 = &.{};
    const line = lineAt(L, arena, .notes, &names) catch |err| return fail(L, err);
    const ids = edit.notesIn(arena, &line, box[0], box[1], box[2], box[3]) catch return fail(L, error.OutOfMemory);
    newList(L, ids.len);
    for (ids, 1..) |id, i| {
        api.pushBytes(L, names[@backingInt(id)]);
        c.lua_rawseti(L, -2, @intCast(i));
    }
    return 1;
}

// valueAt(line, track, tick) and editableAt(line, track, tick), of a line of the mirror
fn atTick(comptime T: type, comptime function: fn (*const editor.Line, editor.Track, f64) T) api.Function {
    return struct {
        fn call(L: ?*State) callconv(.c) c_int {
            const track = option(L, 2, editor.Track) catch |err| return fail(L, err);
            const tick = c.luaL_checknumber(L, 3);
            c.lua_settop(L, 1);
            const scope = api.scope(L);
            var names: []const []const u8 = &.{};
            const line = switch (track) {
                inline .x, .y, .rotate, .alpha, .speed => |known| lineAt(L, scope.allocator(), comptime editor.listOf(known), &names),
            } catch |err| return fail(L, err);
            const got = function(&line, track, tick);
            if (T == bool) c.lua_pushboolean(L, @intFromBool(got)) else c.lua_pushnumber(L, got);
            return 1;
        }
    }.call;
}

// bake, verify, link ---------------------------------------------------------------------------------------------------

/// baseBpm(doc): the bpm the bake gives every line
fn baseBpm(L: ?*State) callconv(.c) c_int {
    const n = nativeOf(L, 1) orelse return notDoc(L, 1);
    const scope = api.scope(L);
    const doc = n.doc();
    if (doc.bpm.items.len == 0) return fail(L, error.Malformed);
    const marks = editor.tempo(scope.allocator(), doc.bpm.items) catch return fail(L, error.OutOfMemory);
    pushNumber(L, editor.baseBpm(marks, doc));
    return 1;
}

/// bake(doc) → the chart's json text, bake(doc, line) → that line's object in it
fn bake(L: ?*State) callconv(.c) c_int {
    const n = nativeOf(L, 1) orelse return notDoc(L, 1);
    const only = api.optBytes(L, 2);
    c.lua_settop(L, 2);
    const scope = api.scope(L);
    const arena = scope.allocator();
    const doc = n.doc();
    var chart = editor.bake(arena, doc, &n.cache) catch |err| return fail(L, err);
    if (only) |name| {
        const w = doc.where(doc.names.get(name) orelse return fail(L, error.Malformed)) orelse return fail(L, error.Malformed);
        if (w.list != .lines) return fail(L, error.Malformed);
        chart.lines = chart.lines[w.index..][0..1];
        chart.blocks = null;
    }
    var out: std.Io.Writer.Allocating = .init(arena);
    phc.writeJson(&chart, &out.writer) catch return fail(L, error.OutOfMemory);
    const written = out.written();
    // the line's object sits between the line list's brackets, the first of the text
    if (only != null) api.pushBytes(L, written[std.mem.indexOfScalar(u8, written, '[').? + 1 .. written.len - 2]) else api.pushBytes(L, written);
    return 1;
}

fn toPhc(L: ?*State) callconv(.c) c_int {
    const n = nativeOf(L, 1) orelse return notDoc(L, 1);
    const scope = api.scope(L);
    const arena = scope.allocator();
    const chart = editor.bake(arena, n.doc(), &n.cache) catch |err| return fail(L, err);
    var out: std.ArrayList(u8) = .empty;
    phc.encode(arena, &chart, &out) catch return fail(L, error.OutOfMemory);
    api.pushBytes(L, out.items);
    return 1;
}

/// verify(doc, seconds) → { { kind, line, ids, tick } } in verify.ts's order, seconds nil for no song
fn verify(L: ?*State) callconv(.c) c_int {
    const n = nativeOf(L, 1) orelse return notDoc(L, 1);
    const seconds: ?f64 = if (c.lua_type(L, 2) <= c.LUA_TNIL) null else c.luaL_checknumber(L, 2);
    c.lua_settop(L, 2);
    const scope = api.scope(L);
    const doc = n.doc();
    var diag: base.Diagnostic = .{};
    const issues = editor.verify(scope.allocator(), doc, seconds, &diag) catch |err| return api.fail(L, err, &diag);
    newList(L, issues.len);
    for (issues, 1..) |issue, i| {
        c.lua_createtable(L, 0, 4);
        setText(L, "kind", @tagName(issue.kind));
        if (issue.line) |line| setText(L, "line", doc.text(line));
        pushIds(L, doc, issue.ids);
        c.lua_setfield(L, -2, "ids");
        if (issue.tick) |tick| setNumber(L, "tick", tick);
        c.lua_rawseti(L, -2, @intCast(i));
    }
    return 1;
}

fn have(L: ?*State, i: c_int) Fail!editor.Have {
    c.luaL_checktype(L, i, c.LUA_TTABLE);
    return .{
        .id = try string(L, i, "id"),
        .name = try string(L, i, "name"),
        .edited = try number(L, i, "edited"),
        .count = try whole(L, i, "count"),
        .n = try whole(L, i, "n"),
        .dirty = try flag(L, i, "dirty"),
        .ahead = try whole(L, i, "ahead"),
    };
}

/// outcome(game, window) → what, and the side, or for "ask" whether it is about the "project" or the "version"
fn outcome(L: ?*State) callconv(.c) c_int {
    const mine = have(L, 1) catch |err| return fail(L, err);
    const theirs = have(L, 2) catch |err| return fail(L, err);
    const o = link.outcome(mine, theirs);
    api.pushBytes(L, @tagName(o.what));
    if (o.side != .none) {
        api.pushBytes(L, @tagName(o.side));
    } else if (o.what == .ask) {
        api.pushBytes(L, if (std.mem.eql(u8, mine.id, theirs.id)) "version" else "project");
    } else c.lua_pushnil(L);
    return 2;
}

/// snapshot(doc, limit) → the ops building the document from empty(id), in parts of at most limit bytes of json
fn snapshot(L: ?*State) callconv(.c) c_int {
    const n = nativeOf(L, 1) orelse return notDoc(L, 1);
    const limit = std.math.cast(usize, c.luaL_optinteger(L, 2, link.TEXT)) orelse return fail(L, error.Malformed);
    c.lua_settop(L, 2);
    const scope = api.scope(L);
    const arena = scope.allocator();
    const doc = n.doc();
    const ops = link.snapshot(arena, doc) catch return fail(L, error.OutOfMemory);
    const parts = link.cut(arena, doc, ops, limit) catch return fail(L, error.OutOfMemory);
    newList(L, parts.len);
    for (parts, 1..) |part, i| {
        pushOps(L, doc, part);
        c.lua_rawseti(L, -2, @intCast(i));
    }
    return 1;
}

fn transport(L: ?*State, i: c_int) Fail!link.Transport {
    c.luaL_checktype(L, i, c.LUA_TTABLE);
    return .{
        .v = try whole(L, i, "v"),
        .playing = try flag(L, i, "playing"),
        .at = try number(L, i, "at"),
        .time = try number(L, i, "time"),
        .rate = try number(L, i, "rate"),
    };
}

/// target(transport, now) → where the song should be, now in milliseconds
fn target(L: ?*State) callconv(.c) c_int {
    const tr = transport(L, 1) catch |err| return fail(L, err);
    c.lua_pushnumber(L, link.target(tr, c.luaL_checknumber(L, 2)));
    return 1;
}

/// off(transport, clock, now) → whether the song at clock seconds should seek
fn off(L: ?*State) callconv(.c) c_int {
    const tr = transport(L, 1) catch |err| return fail(L, err);
    c.lua_pushboolean(L, @intFromBool(link.off(tr, c.luaL_checknumber(L, 2), c.luaL_checknumber(L, 3))));
    return 1;
}

fn setStrings(L: ?*State, key: [*:0]const u8, names: anytype) void {
    c.lua_createtable(L, @intCast(names.len), 0);
    for (names, 1..) |name, i| {
        api.pushBytes(L, switch (@TypeOf(name)) {
            []const u8 => name,
            else => @tagName(name),
        });
        c.lua_rawseti(L, -2, @intCast(i));
    }
    c.lua_setfield(L, -2, key);
}

/// adds `editor` to the table on top of the stack:
/// - `TPB`, `TRACKS`, `CHILDREN`, `BLANK`, `META`, `HOLD_MIN`, `EASES`: the constants of model.lua, edit.lua, bake.lua
/// - `doc(text)`, `empty(id)`: a document, a plain table shaped as model.lua's, tied to its native Doc through a
///   weak-keyed registry table. change it only through this table's functions
/// - `json(doc)`, `apply(doc, ops)` → inv, dirty: on any document
/// - `session(doc, changed, heard)`: the table session.lua returns (`doc`, `selection`, `line`, `preview`, `cancel`,
///   `commit`, `undo`, `redo`, `canUndo`, `canRedo`, `remote`, `select`, `busy`, `selected`) plus `load(doc)`
/// - `newId()`, `round`, `tempo`, `secOf`, `tickOf`, `snap`, `gridOf`, `head`, `ease(n, t)`: as model.lua, bake.lua
/// - every gesture of edit.zig: `(doc, …)` → ops as lua tables (`paste`, `clone` → ops, ids, `addLine` → ops, id),
///   `copy` → a clip as text, which `paste` takes. `notesIn`, `valueAt`, `editableAt` take a line of the mirror
/// - `baseBpm(doc)`, `bake(doc, line)` → chart json text (of one line when given), `phc(doc)` → bytes,
///   `verify(doc, seconds)` → issues: the bake cache lives with the document
/// - `outcome(mine, theirs)`, `snapshot(doc, limit)` → parts already cut, `target(transport, now)`,
///   `off(transport, clock, now)`: link.zig
///
/// every list it gives carries the metatable of `phigrospp.json.list`, which must exist by the first call
pub fn open(L: *c.lua_State) void {
    api.class(L, ?Native, NATIVE, &.{});
    c.lua_createtable(L, 0, 0);
    c.lua_createtable(L, 0, 1);
    setText(L, "__mode", "k");
    _ = c.lua_setmetatable(L, -2);
    c.lua_setfield(L, REGISTRY, DOCS);

    api.table(L, "editor");
    c.lua_pushinteger(L, editor.TPB);
    c.lua_setfield(L, -2, "TPB");
    c.lua_pushinteger(L, edit.HOLD_MIN);
    c.lua_setfield(L, -2, "HOLD_MIN");
    setStrings(L, "TRACKS", editor.TRACKS);
    setStrings(L, "CHILDREN", editor.CHILDREN);
    setStrings(L, "EASES", ease.NAMES);
    c.lua_createtable(L, 0, 5);
    for (editor.TRACKS, editor.BLANK) |track, blank| setNumber(L, @tagName(track), blank);
    c.lua_setfield(L, -2, "BLANK");
    c.lua_createtable(L, 0, 7);
    fillMeta(L, &editor.META);
    c.lua_setfield(L, -2, "META");

    inline for (.{
        .{ "doc", fromText },                              .{ "empty", empty },         .{ "json", toJson },
        .{ "apply", apply },                               .{ "session", session },     .{ "newId", newId },
        .{ "round", round },                               .{ "tempo", tempo },         .{ "secOf", timed("tick", editor.secOf, true) },
        .{ "tickOf", timed("sec", editor.tickOf, false) }, .{ "snap", snap },           .{ "gridOf", gridOf },
        .{ "head", head },                                 .{ "ease", easeAt },         .{ "copy", copy },
        .{ "readClip", readClip },                         .{ "selectAll", selectAll }, .{ "bpmFits", bpmFits },
        .{ "tapBpm", tapBpm },                             .{ "notesIn", notesIn },     .{ "valueAt", atTick(f64, edit.valueAt) },
        .{ "editableAt", atTick(bool, edit.editableAt) },  .{ "bake", bake },           .{ "phc", toPhc },
        .{ "baseBpm", baseBpm },                           .{ "verify", verify },       .{ "outcome", outcome },
        .{ "snapshot", snapshot },                         .{ "target", target },       .{ "off", off },
    }) |entry| api.set(L, entry[0], entry[1]);
    inline for (@typeInfo(Gesture).@"enum".field_names) |name| api.set(L, name, gesture(@field(Gesture, name)));
    c.lua_settop(L, -2);
}
