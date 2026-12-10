//! the lua binding of phc
const c = @import("c");

/// adds to the table on top of the stack:
/// phc(data): .phc bytes -> chart json text, and extras json text for a mode 6 file. raises phc.c's three messages
/// tophc(json, extras): chart json text, optional extras text -> .phc bytes
pub fn open(L: *c.lua_State) void {
    _ = L;
}
