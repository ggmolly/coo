//! phigrospp.rules: the modifiers' rules for the game's lua
const c = @import("c");

/// adds to the table on top of the stack:
/// phigrospp.rules.list: a list of { bit, id, name, percent, kind } in modifiers.lua's LIST order
/// phigrospp.rules.ratio(mods) -> num, den (integers)
/// phigrospp.rules.total(score, mods) -> integer
/// phigrospp.rules.random(seed) -> a function returning the next mulberry32 integer
/// phigrospp.rules.lanes(seed) -> a list of 5 lanes, 0 to 4
pub fn open(L: *c.lua_State) void {
    _ = L;
}
