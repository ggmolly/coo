//! lua from zig: what every binding of src/lua shares. a lua call can longjmp out of the function calling it, so
//! zig never unwinds there: a binding owns memory only through `scope`, or through a userdata with a `__gc`
const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base");

pub const c = @import("c");
pub const State = c.lua_State;
pub const Function = fn (L: ?*State) callconv(.c) c_int;

/// the allocator of every binding, the only module-level state of coo. the leak test swaps it
pub var gpa: Allocator = std.heap.c_allocator;

/// the arena of one binding call, freed whichever way the function leaves
pub const Scope = struct {
    arena: std.heap.ArenaAllocator,

    pub fn allocator(self: *Scope) Allocator {
        return self.arena.allocator();
    }

    // `__close` then `__gc` both come here: the arena is left empty, so the second is a no-op
    fn close(L: ?*State) callconv(.c) c_int {
        const self: *Scope = @ptrCast(@alignCast(c.lua_touserdata(L, 1)));
        self.arena.deinit();
        self.arena = .init(gpa);
        return 0;
    }
};

/// pushes the call's arena and marks it to be closed. call it once every argument is checked: the stack slot it
/// takes stays until the function returns, so results are pushed above it
pub fn scope(L: ?*State) *Scope {
    const self: *Scope = @ptrCast(@alignCast(c.lua_newuserdatauv(L, @sizeOf(Scope), 0)));
    self.* = .{ .arena = .init(gpa) };
    if (c.luaL_newmetatable(L, "coo.scope") != 0) {
        set(L, "__close", Scope.close);
        set(L, "__gc", Scope.close);
    }
    _ = c.lua_setmetatable(L, -2);
    c.lua_toclose(L, -1);
    return self;
}

/// raises `message` as a lua error. it may live in the scope: lua copies it before the scope closes
pub fn raise(L: ?*State, message: []const u8) c_int {
    pushBytes(L, message);
    return c.lua_error(L);
}

/// raises what a core function returned: the diagnostic's message, or lua's own words for no memory
pub fn fail(L: ?*State, err: base.Error, diag: *const base.Diagnostic) c_int {
    return raise(L, switch (err) {
        error.Refused => diag.message,
        error.OutOfMemory => "not enough memory",
    });
}

/// raises again the error a `call` left on the stack
pub fn rethrow(L: ?*State) c_int {
    return c.lua_error(L);
}

/// calls a lua function (pushed with its arguments) so that its error comes back as a zig error, the error value
/// left on top of the stack for `rethrow` once zig unwound
pub fn call(L: ?*State, arguments: c_int, results: c_int) error{Lua}!void {
    if (c.lua_pcallk(L, arguments, results, 0, 0, null) != c.LUA_OK) return error.Lua;
}

/// a string argument, checked
pub fn bytes(L: ?*State, i: c_int) []const u8 {
    var len: usize = 0;
    const text = c.luaL_checklstring(L, i, &len);
    return text[0..len];
}

/// a string argument or null when it is absent or nil
pub fn optBytes(L: ?*State, i: c_int) ?[]const u8 {
    return if (c.lua_type(L, i) <= c.LUA_TNIL) null else bytes(L, i);
}

pub fn pushBytes(L: ?*State, text: []const u8) void {
    _ = c.lua_pushlstring(L, text.ptr, text.len);
}

/// sets a function in the table on top of the stack
pub fn set(L: ?*State, name: [*:0]const u8, function: *const Function) void {
    c.lua_pushcclosure(L, function, 0);
    c.lua_setfield(L, -2, name);
}

/// pushes a new table that `name` of the table on top holds, for a binding to fill then pop
pub fn table(L: ?*State, name: [*:0]const u8) void {
    c.lua_createtable(L, 0, 0);
    c.lua_pushvalue(L, -1);
    c.lua_setfield(L, -3, name);
}

pub const Method = struct { name: [*:0]const u8, function: *const Function };

/// makes the metatable `name` of the long-lived native T: its methods, and a `__gc` running T's deinit.
/// T is a struct with `deinit(*T)`, or an optional of one for natives built after their userdata
pub fn class(L: ?*State, comptime T: type, name: [*:0]const u8, methods: []const Method) void {
    const gc = struct {
        fn gc(state: ?*State) callconv(.c) c_int {
            const self: *T = @ptrCast(@alignCast(c.lua_touserdata(state, 1)));
            switch (@typeInfo(T)) {
                // a finalizer running later may still reach this userdata: it then finds no native
                .optional => if (self.*) |*native| {
                    native.deinit();
                    self.* = null;
                },
                else => self.deinit(),
            }
            return 0;
        }
    }.gc;
    if (c.luaL_newmetatable(L, name) != 0) {
        set(L, "__gc", gc);
        c.lua_createtable(L, 0, @intCast(methods.len));
        for (methods) |method| set(L, method.name, method.function);
        c.lua_setfield(L, -2, "__index");
    }
    c.lua_settop(L, -2);
}

/// pushes a userdata of class `name` holding `value`. nothing `value` owns may exist before this call returns
/// (the allocation can raise): pass an empty value, then fill it through the pointer
pub fn userdata(L: ?*State, comptime T: type, name: [*:0]const u8, value: T) *T {
    const self: *T = @ptrCast(@alignCast(c.lua_newuserdatauv(L, @sizeOf(T), 0)));
    self.* = value;
    _ = c.lua_getfield(L, c.LUA_REGISTRYINDEX, name);
    _ = c.lua_setmetatable(L, -2);
    return self;
}

/// the userdata argument `i` of class `name`, checked
pub fn check(L: ?*State, i: c_int, comptime T: type, name: [*:0]const u8) *T {
    return @ptrCast(@alignCast(c.luaL_checkudata(L, i, name)));
}
