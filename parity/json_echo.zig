//! `coo.json_echo(text)` for parity/json.lua: base.json's tree written as lua source (A3 fills it, plua opens it)
const c = @import("lua").api.c;

/// adds json_echo to the table on top of the stack
pub fn open(L: ?*c.lua_State) void {
    _ = L;
}
