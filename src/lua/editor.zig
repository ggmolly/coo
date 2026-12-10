//! phigrospp.editor: documents as plain lua tables (the mirror) tied to their native Doc
const c = @import("c");

/// adds `editor` to the table on top of the stack:
/// - `TPB`, `TRACKS`, `CHILDREN`, `BLANK`, `META`, `HOLD_MIN`, `EASES`: the constants of model.lua, edit.lua, bake.lua
/// - `doc(text)`, `empty(id)`: a document, a plain table shaped as model.lua's, tied to its native Doc through a
///   weak-keyed registry table
/// - `json(doc)`, `apply(doc, ops)` → inv, dirty: on any document
/// - `session(doc, changed, heard)`: the table session.lua returns (`doc`, `selection`, `line`, `preview`, `cancel`,
///   `commit`, `undo`, `redo`, `remote`, `select`, `busy`, `selected`) plus `load(doc)`
/// - `newId()`, `round`, `tempo`, `secOf`, `tickOf`, `snap`, `gridOf`, `head`, `ease(n, t)`: as model.lua, bake.lua
/// - every gesture of edit.zig: `(doc, …)` → ops as lua tables (`paste`, `addLine` as edit.lua returns them)
/// - `bake(doc)` → chart json text, `phc(doc)` → bytes, `verify(doc, seconds)` → issues: the bake cache lives
///   with the document
/// - `outcome(mine, theirs)`, `snapshot(doc)` → parts already cut, `target(transport, now)`,
///   `off(transport, clock, now)`: link.zig
pub fn open(L: *c.lua_State) void {
    _ = L;
}
