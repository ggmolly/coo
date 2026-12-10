//! the wasm exports of replay

/// replay bytes. slot 0: the header as json
export fn coo_replay_header(ptr: u32, len: u32) u32 {
    _ = .{ ptr, len };
    @panic("unported");
}

/// replay bytes, `signed` not 0 when they end with an upload's 96 bytes. slot 0: the header as json,
/// slot 1: Frame[], slot 2: Touch[], slot 3: Clocks[] (packed, little-endian, replay's extern structs)
export fn coo_replay_decode(ptr: u32, len: u32, signed: u32) u32 {
    _ = .{ ptr, len, signed };
    @panic("unported");
}

/// the header as json, Frame[] and Touch[] packed as coo_replay_decode leaves them. slot 0: the replay bytes
export fn coo_replay_encode(header_ptr: u32, header_len: u32, frames_ptr: u32, frames_len: u32, touches_ptr: u32, touches_len: u32) u32 {
    _ = .{ header_ptr, header_len, frames_ptr, frames_len, touches_ptr, touches_len };
    @panic("unported");
}
