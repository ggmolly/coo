//! the hooks of unit E4's parity script, added to `coo` in plua: `editor_bake(text)` the project's .phc
//! baked afresh, and `editor_baker()` a document kept with its cache, whose `bake(text, dirty)` takes the edited
//! project and the ids of the lines it changed (nil for all) and bakes again
const std = @import("std");
const base = @import("base");
const phc = @import("phc");
const editor = @import("editor");
const api = @import("lua").api;
const c = api.c;

const NAME = "coo.baker";

const Baker = struct {
    doc: ?editor.Doc = null,
    cache: editor.Cache,

    pub fn deinit(self: *Baker) void {
        if (self.doc) |*d| d.deinit();
        self.cache.deinit();
    }
};

// bakes into the scope and pushes the chart as .phc bytes (its json text loses which keys an event had), or raises
fn push(L: ?*c.lua_State, scope: *api.Scope, d: *const editor.Doc, cache: *editor.Cache) c_int {
    const chart = editor.bake(scope.allocator(), d, cache) catch |err| return api.fail(L, err, &.{ .message = "refused" });
    var out: std.ArrayList(u8) = .empty;
    phc.encode(scope.allocator(), &chart, &out) catch return api.raise(L, "not enough memory");
    api.pushBytes(L, out.items);
    return 1;
}

fn bake(L: ?*c.lua_State) callconv(.c) c_int {
    const text = api.bytes(L, 1);
    const scope = api.scope(L);
    var diag: base.Diagnostic = .{};
    const d = editor.parse(scope.allocator(), text, &diag) catch |err| return api.fail(L, err, &diag);
    var cache: editor.Cache = .init(scope.allocator());
    return push(L, scope, &d, &cache);
}

fn baker(L: ?*c.lua_State) callconv(.c) c_int {
    _ = api.userdata(L, Baker, NAME, .{ .cache = .init(api.gpa) });
    return 1;
}

fn again(L: ?*c.lua_State) callconv(.c) c_int {
    const self = api.check(L, 1, Baker, NAME);
    const text = api.bytes(L, 2);
    const all = c.lua_type(L, 3) <= c.LUA_TNIL;
    if (!all) c.luaL_checktype(L, 3, c.LUA_TTABLE);
    const scope = api.scope(L);
    const names = scope.allocator().alloc([]const u8, if (all) 0 else @intCast(c.lua_rawlen(L, 3))) catch return api.raise(L, "not enough memory");
    for (names, 1..) |*name, i| {
        _ = c.lua_rawgeti(L, 3, @intCast(i));
        var len: usize = 0;
        // the table keeps the string alive
        const s = c.lua_tolstring(L, -1, &len) orelse return api.raise(L, "dirty ids are strings");
        name.* = s[0..len];
        c.lua_settop(L, -2);
    }
    var diag: base.Diagnostic = .{};
    var fresh = editor.parse(api.gpa, text, &diag) catch |err| return api.fail(L, err, &diag);
    // no lua call until the new document is kept: the cache's ids move from the old document to it by their text
    if (self.doc) |*old| {
        if (all) editor.forget(&self.cache, null);
        for (names) |name| if (old.names.get(name)) |id| editor.forget(&self.cache, &.{id});
        // lines of an id the new document lacks are freed, the others move to its ids
        var gone: std.ArrayList(editor.Id) = .empty;
        var lines = self.cache.lines.keyIterator();
        while (lines.next()) |id| if (fresh.names.get(old.text(id.*)) == null) gone.append(scope.allocator(), id.*) catch @panic("not enough memory");
        editor.forget(&self.cache, gone.items);
        var moved: @TypeOf(self.cache.lines) = .empty;
        var it = self.cache.lines.iterator();
        while (it.next()) |kv| {
            const id = fresh.names.get(old.text(kv.key_ptr.*)).?;
            moved.put(api.gpa, id, kv.value_ptr.*) catch @panic("not enough memory");
        }
        self.cache.lines.deinit(api.gpa);
        self.cache.lines = moved;
        old.deinit();
    }
    self.doc = fresh;
    return push(L, scope, &self.doc.?, &self.cache);
}

pub fn open(L: ?*c.lua_State) void {
    api.class(L, Baker, NAME, &.{.{ .name = "bake", .function = again }});
    api.set(L, "editor_bake", bake);
    api.set(L, "editor_baker", baker);
}
