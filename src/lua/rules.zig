//! phigrospp.rules: the modifiers' rules for the game's lua
const rules = @import("rules");
const api = @import("api.zig");
const c = api.c;

// lua's `mask & bit` on an integer of any size: the bits are all under 2^32
fn mask(L: ?*c.lua_State, i: c_int) u32 {
    return @truncate(@as(u64, @bitCast(c.luaL_checkinteger(L, i))));
}

fn ratio(L: ?*c.lua_State) callconv(.c) c_int {
    const r = rules.ratio(mask(L, 1));
    c.lua_pushinteger(L, @intCast(r[0]));
    c.lua_pushinteger(L, @intCast(r[1]));
    return 2;
}

fn total(L: ?*c.lua_State) callconv(.c) c_int {
    const score = c.luaL_checkinteger(L, 1);
    c.lua_pushinteger(L, rules.total(score, mask(L, 2)));
    return 1;
}

fn next(L: ?*c.lua_State) callconv(.c) c_int {
    const state: *rules.Random = @ptrCast(@alignCast(c.lua_touserdata(L, c.lua_upvalueindex(1))));
    c.lua_pushinteger(L, state.next());
    return 1;
}

// the generator lives in a userdata the closure holds: lua frees it with the closure
fn random(L: ?*c.lua_State) callconv(.c) c_int {
    const seed = mask(L, 1);
    const state: *rules.Random = @ptrCast(@alignCast(c.lua_newuserdatauv(L, @sizeOf(rules.Random), 0)));
    state.* = .{ .a = seed };
    c.lua_pushcclosure(L, next, 1);
    return 1;
}

fn lanes(L: ?*c.lua_State) callconv(.c) c_int {
    const list = rules.lanes(mask(L, 1));
    c.lua_createtable(L, list.len, 0);
    for (list, 1..) |lane, i| {
        c.lua_pushinteger(L, lane);
        c.lua_rawseti(L, -2, @intCast(i));
    }
    return 1;
}

/// adds to the table on top of the stack:
/// phigrospp.rules.list: a list of { bit, id, name, percent, kind } in modifiers.lua's LIST order
/// phigrospp.rules.ratio(mods) -> num, den (integers)
/// phigrospp.rules.total(score, mods) -> integer
/// phigrospp.rules.random(seed) -> a function returning the next mulberry32 integer
/// phigrospp.rules.lanes(seed) -> a list of 5 lanes, 0 to 4
pub fn open(L: *c.lua_State) void {
    api.table(L, "rules");
    c.lua_createtable(L, rules.LIST.len, 0);
    for (rules.LIST, 1..) |m, i| {
        c.lua_createtable(L, 0, 5);
        c.lua_pushinteger(L, m.bit);
        c.lua_setfield(L, -2, "bit");
        api.pushBytes(L, m.id);
        c.lua_setfield(L, -2, "id");
        api.pushBytes(L, m.name);
        c.lua_setfield(L, -2, "name");
        c.lua_pushinteger(L, m.percent);
        c.lua_setfield(L, -2, "percent");
        c.lua_pushinteger(L, m.kind);
        c.lua_setfield(L, -2, "kind");
        c.lua_rawseti(L, -2, @intCast(i));
    }
    c.lua_setfield(L, -2, "list");
    api.set(L, "ratio", ratio);
    api.set(L, "total", total);
    api.set(L, "random", random);
    api.set(L, "lanes", lanes);
    c.lua_settop(L, -2);
}
