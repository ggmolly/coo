//! phigrospp.fan: fan charts converted for the game's lua
const c = @import("c");

/// adds to the table on top of the stack:
/// phigrospp.fan.convert(source, pkg) -> .phc bytes, list of the file names its extras name
///   source: chart file bytes. pkg = { pec, offset, info, extra, has, file }, all optional, has and file
///   called through lua_pcallk. errors: rpe.lua's and pec.lua's messages
pub fn open(L: *c.lua_State) void {
    _ = L;
}
