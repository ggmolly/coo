//! judge and block areas for the site

/// a .phc and a replay (signed: with its 96 last bytes) -> slot 0 the result as json (numbers fmt.shortest,
/// NaN as null), slot 1 Hit[] packed, slots 2 and 3 the frames and touches
export fn coo_judge(phc_ptr: u32, phc_len: u32, replay_ptr: u32, replay_len: u32, signed: u32) u32 {
    _ = .{ phc_ptr, phc_len, replay_ptr, replay_len, signed };
    @panic("unported");
}

/// a .phc and a Screen as json -> a judge handle, 0 and slot 0 the message when refused
export fn coo_judge_new(phc_ptr: u32, phc_len: u32, screen_ptr: u32, screen_len: u32) u32 {
    _ = .{ phc_ptr, phc_len, screen_ptr, screen_len };
    @panic("unported");
}

/// a standalone replay chunk -> slots as coo_replay_decode
export fn coo_judge_feed(handle: u32, chunk_ptr: u32, chunk_len: u32) u32 {
    _ = .{ handle, chunk_ptr, chunk_len };
    @panic("unported");
}

/// -> slot 0 the result as json, slot 1 Hit[] packed
export fn coo_judge_result(handle: u32) u32 {
    _ = handle;
    @panic("unported");
}

export fn coo_judge_free(handle: u32) void {
    _ = handle;
    @panic("unported");
}

/// one RawBlockArea as json -> a block handle, 0 and slot 0 the message when refused
export fn coo_block_new(ptr: u32, len: u32) u32 {
    _ = .{ ptr, len };
    @panic("unported");
}

/// blockPose: writes x, y, w, h, rot as 5 f64 at out
export fn coo_block_pose(handle: u32, t: f64, W: f64, H: f64, out: u32) void {
    _ = .{ handle, t, W, H, out };
    @panic("unported");
}

export fn coo_block_free(handle: u32) void {
    _ = handle;
    @panic("unported");
}
