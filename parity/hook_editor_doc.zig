//! the hooks of unit E1's parity script, added to `coo` in plua: `editor_doc(text)` the document as the table
//! model.lua holds, `editor_write(text)` it written back, and the time functions with model.lua's arguments
const std = @import("std");
const base = @import("base");
const editor = @import("editor");
const api = @import("lua").api;
const c = api.c;

fn setNumber(L: ?*c.lua_State, key: [*:0]const u8, x: f64) void {
    c.lua_pushnumber(L, x);
    c.lua_setfield(L, -2, key);
}

fn setText(L: ?*c.lua_State, key: [*:0]const u8, text: []const u8) void {
    api.pushBytes(L, text);
    c.lua_setfield(L, -2, key);
}

// a tree of base.json as the lua value net.lua reads it as
fn push(L: ?*c.lua_State, value: base.json.Value) void {
    c.luaL_checkstack(L, 4, null);
    switch (value) {
        .nil => c.lua_pushnil(L),
        .bool => |b| c.lua_pushboolean(L, @intFromBool(b)),
        .int => |i| c.lua_pushinteger(L, i),
        .float => |f| c.lua_pushnumber(L, f),
        .string => |text| api.pushBytes(L, text),
        .list => |list| {
            c.lua_createtable(L, @intCast(list.len), 0);
            for (list, 1..) |item, i| {
                push(L, item);
                c.lua_rawseti(L, -2, @intCast(i));
            }
        },
        .map => |map| {
            c.lua_createtable(L, 0, @intCast(map.keys.len));
            for (map.keys, map.values) |key, item| {
                api.pushBytes(L, key);
                push(L, item);
                c.lua_rawset(L, -3);
            }
        },
    }
}

// the scope owns the document: nothing is left when a push raises
fn parsed(L: ?*c.lua_State, scope: *api.Scope, text: []const u8) ?editor.Doc {
    var diag: base.Diagnostic = .{};
    return editor.parse(scope.allocator(), text, &diag) catch |err| {
        _ = api.fail(L, err, &diag);
        return null;
    };
}

fn doc(L: ?*c.lua_State) callconv(.c) c_int {
    const text = api.bytes(L, 1);
    const scope = api.scope(L);
    const d = parsed(L, scope, text) orelse return 0;
    c.lua_createtable(L, 0, 7);
    c.lua_pushinteger(L, 1);
    c.lua_setfield(L, -2, "v");
    setText(L, "id", d.id);

    c.lua_createtable(L, 0, 9);
    setText(L, "title", d.meta.title);
    setText(L, "composer", d.meta.composer);
    setText(L, "charter", d.meta.charter);
    setText(L, "illustrator", d.meta.illustrator);
    setText(L, "level", d.meta.level);
    setNumber(L, "difficulty", d.meta.difficulty);
    setNumber(L, "bar", d.meta.bar);
    if (d.meta.audio) |audio| {
        c.lua_createtable(L, 0, 3);
        setText(L, "hash", audio.hash);
        setNumber(L, "size", audio.size);
        setText(L, "type", audio.type);
        c.lua_setfield(L, -2, "audio");
    }
    if (d.meta.cover) |cover| setText(L, "cover", cover);
    c.lua_setfield(L, -2, "meta");
    setNumber(L, "offset", d.offset);

    c.lua_createtable(L, @intCast(d.bpm.items.len), 0);
    for (d.bpm.items, 1..) |b, i| {
        c.lua_createtable(L, 0, 3);
        setText(L, "id", d.text(b.id));
        setNumber(L, "beat", b.beat);
        setNumber(L, "bpm", b.bpm);
        c.lua_rawseti(L, -2, @intCast(i));
    }
    c.lua_setfield(L, -2, "bpm");

    c.lua_createtable(L, @intCast(d.lines.items.len), 0);
    for (d.lines.items, 1..) |*line, i| {
        c.lua_createtable(L, 0, 8);
        setText(L, "id", d.text(line.id));
        setNumber(L, "z", line.z);
        c.lua_createtable(L, @intCast(line.notes.items.len), 0);
        for (line.notes.items, 1..) |n, j| {
            c.lua_createtable(L, 0, 7);
            setText(L, "id", d.text(n.id));
            setNumber(L, "type", @floatFromInt(n.type));
            setNumber(L, "beat", n.beat);
            setNumber(L, "hold", n.hold);
            setNumber(L, "x", n.x);
            c.lua_pushboolean(L, @intFromBool(n.above));
            c.lua_setfield(L, -2, "above");
            setNumber(L, "speed", n.speed);
            c.lua_rawseti(L, -2, @intCast(j));
        }
        c.lua_setfield(L, -2, "notes");
        inline for (editor.TRACKS) |track| {
            const events = line.tracks[@backingInt(track)].items;
            c.lua_createtable(L, @intCast(events.len), 0);
            for (events, 1..) |e, j| {
                c.lua_createtable(L, 0, 6);
                setText(L, "id", d.text(e.id));
                setNumber(L, "start", e.start);
                setNumber(L, "end", e.end);
                setNumber(L, "from", e.from);
                setNumber(L, "to", e.to);
                setNumber(L, "ease", e.ease);
                c.lua_rawseti(L, -2, @intCast(j));
            }
            c.lua_setfield(L, -2, @tagName(track));
        }
        c.lua_rawseti(L, -2, @intCast(i));
    }
    c.lua_setfield(L, -2, "lines");

    if (d.blocks) |blocks| {
        const tree = base.json.parse(scope.allocator(), blocks) catch return api.raise(L, "blocks do not read back");
        push(L, tree);
        c.lua_setfield(L, -2, "blocks");
    }
    return 1;
}

fn write(L: ?*c.lua_State) callconv(.c) c_int {
    const text = api.bytes(L, 1);
    const scope = api.scope(L);
    const d = parsed(L, scope, text) orelse return 0;
    var out: std.Io.Writer.Allocating = .init(scope.allocator());
    editor.write(&d, &out.writer) catch return api.raise(L, "not enough memory");
    api.pushBytes(L, out.written());
    return 1;
}

// the number at `key` of the table on top
fn get(L: ?*c.lua_State, key: [*:0]const u8) f64 {
    _ = c.lua_getfield(L, -1, key);
    const x = c.luaL_checknumber(L, -1);
    c.lua_settop(L, -2);
    return x;
}

fn tempo(L: ?*c.lua_State) callconv(.c) c_int {
    c.luaL_checktype(L, 1, c.LUA_TTABLE);
    const scope = api.scope(L);
    const count: usize = @intCast(c.lua_rawlen(L, 1));
    const bpm = scope.allocator().alloc(editor.Bpm, count) catch return api.raise(L, "not enough memory");
    for (bpm, 1..) |*b, i| {
        _ = c.lua_rawgeti(L, 1, @intCast(i));
        b.* = .{ .id = .root, .beat = get(L, "beat"), .bpm = get(L, "bpm") };
        c.lua_settop(L, -2);
    }
    const marks = editor.tempo(scope.allocator(), bpm) catch return api.raise(L, "not enough memory");
    c.lua_createtable(L, @intCast(marks.len), 0);
    for (marks, 1..) |m, i| {
        c.lua_createtable(L, 0, 3);
        setNumber(L, "tick", m.tick);
        setNumber(L, "sec", m.sec);
        setNumber(L, "bpm", m.bpm);
        c.lua_rawseti(L, -2, @intCast(i));
    }
    return 1;
}

// the marks of argument 1, as tempo gave them
fn marksOf(L: ?*c.lua_State, scope: *api.Scope) []editor.Mark {
    const count: usize = @intCast(c.lua_rawlen(L, 1));
    const marks = scope.allocator().alloc(editor.Mark, count) catch {
        _ = api.raise(L, "not enough memory");
        unreachable;
    };
    for (marks, 1..) |*m, i| {
        _ = c.lua_rawgeti(L, 1, @intCast(i));
        m.* = .{ .tick = get(L, "tick"), .sec = get(L, "sec"), .bpm = get(L, "bpm") };
        c.lua_settop(L, -2);
    }
    return marks;
}

fn timed(comptime function: fn ([]const editor.Mark, f64) f64) api.Function {
    return struct {
        fn call(L: ?*c.lua_State) callconv(.c) c_int {
            c.luaL_checktype(L, 1, c.LUA_TTABLE);
            const x = c.luaL_checknumber(L, 2);
            const marks = marksOf(L, api.scope(L));
            if (marks.len == 0) return api.raise(L, "no marks");
            c.lua_pushnumber(L, function(marks, x));
            return 1;
        }
    }.call;
}

fn snap(L: ?*c.lua_State) callconv(.c) c_int {
    c.lua_pushnumber(L, editor.snap(c.luaL_checknumber(L, 1), c.luaL_checknumber(L, 2)));
    return 1;
}

fn gridOf(L: ?*c.lua_State) callconv(.c) c_int {
    c.lua_pushnumber(L, editor.gridOf(c.luaL_checknumber(L, 1)));
    return 1;
}

pub fn open(L: ?*c.lua_State) void {
    api.set(L, "editor_doc", doc);
    api.set(L, "editor_write", write);
    api.set(L, "editor_tempo", tempo);
    api.set(L, "editor_secOf", timed(editor.secOf));
    api.set(L, "editor_tickOf", timed(editor.tickOf));
    api.set(L, "editor_snap", snap);
    api.set(L, "editor_gridOf", gridOf);
}
