//! what plua adds to `coo` beside the lua module: test hooks for the parity scripts of packages whose own
//! binding comes in a later wave. each file's `open` adds its functions to the table on top of the stack
const c = @import("lua").api.c;

pub fn open(L: ?*c.lua_State) void {
    inline for (.{
        @import("json_echo.zig"),
        @import("hook_chart.zig"),
        @import("hook_editor_doc.zig"),
        @import("hook_editor_ops.zig"),
        @import("hook_editor_edit.zig"),
        @import("hook_editor_bake.zig"),
        @import("hook_editor_link.zig"),
    }) |hook| hook.open(L);
}
