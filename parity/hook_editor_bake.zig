//! the hooks of unit E4's parity script, added to `coo` in plua
const c = @import("lua").api.c;

pub fn open(L: ?*c.lua_State) void {
    _ = L;
}
