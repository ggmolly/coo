//! the wasm exports of phc

/// .phc bytes. slot 0: the chart json text, slot 1: the extras text (length 0 for none)
export fn coo_phc_decode(ptr: u32, len: u32) u32 {
    _ = .{ ptr, len };
    @panic("unported");
}

/// chart json text and extras text (length 0 for none). slot 0: the .phc bytes
export fn coo_phc_encode(json_ptr: u32, json_len: u32, extras_ptr: u32, extras_len: u32) u32 {
    _ = .{ json_ptr, json_len, extras_ptr, extras_len };
    @panic("unported");
}
