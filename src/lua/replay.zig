//! the lua binding of replay: the replayfile table and its recorder
const c = @import("c");

/// adds the table `replayfile` to the table on top of the stack:
/// replayfile.current(data) -> boolean
/// replayfile.header(data) -> a table with the Header field names
/// replayfile.decode(data) -> header table, frames list, events list, as replayfile.lua's decode
///   (frame: t, dt, touches = { { id, phase, x, y } }, udt, scale, mono, real, dsp, music, focus, still.
///   event: kind, frame, mono)
/// replayfile.recorder() -> a recorder userdata
/// rec:push(t, dt, touches, udt, scale, real, music, mono, dsp, focus): appends a frame, `touches` the list
///   readTouches() builds. a position off the 1/1024 grid raises replayfile.lua's assert message
/// rec:event(kind, mono): a pause (1) or resume (2) after the last pushed frame
/// rec:count() -> frames pushed
/// rec:time() -> the last frame's t
/// rec:encode(header) -> the whole replay's bytes
/// rec:chunk(header, from) -> the bytes of the frames after the first `from` with their events moved, nil when none
pub fn open(L: *c.lua_State) void {
    _ = L;
}
