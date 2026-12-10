//! chart tracks for the site, as handles. inputs are f64 arrays the handle copies

/// track: 4 numbers per segment (s, e, a, b) -> a track handle
export fn coo_chart_track(ptr: u32, count: u32) u32 {
    _ = .{ ptr, count };
    @panic("unported");
}

/// valueAt: NaN past the last segment
export fn coo_chart_value(track: u32, t: f64) f64 {
    _ = .{ track, t };
    @panic("unported");
}

/// valuesAt: count track handles (u32) at tracks -> count f64 at out, NaN past a track's last segment
export fn coo_chart_values(tracks: u32, count: u32, t: f64, out: u32) void {
    _ = .{ tracks, count, t, out };
    @panic("unported");
}

/// inside (during) -> 1 or 0
export fn coo_chart_inside(track: u32, t: f64) u32 {
    _ = .{ track, t };
    @panic("unported");
}

/// points: 2 numbers per point (distance, value) -> a curve handle
export fn coo_chart_points(ptr: u32, count: u32) u32 {
    _ = .{ ptr, count };
    @panic("unported");
}

/// curveAt
export fn coo_chart_curve(curve: u32, d: f64) f64 {
    _ = .{ curve, d };
    @panic("unported");
}

/// speedTrack: 4 numbers per event (s, e, v, fp) -> a speed handle
export fn coo_chart_speed(ptr: u32, count: u32) u32 {
    _ = .{ ptr, count };
    @panic("unported");
}

/// floorAt
export fn coo_chart_floor(speed: u32, t: f64) f64 {
    _ = .{ speed, t };
    @panic("unported");
}

/// speedAt
export fn coo_chart_speed_at(speed: u32, t: f64) f64 {
    _ = .{ speed, t };
    @panic("unported");
}

/// tween: an official line's move (6 numbers per event: s, e, a, b, a2, b2), rotate and alpha
/// (4 numbers per segment) -> a line handle
export fn coo_chart_tween(move: u32, moves: u32, rotate: u32, rotates: u32, alpha: u32, alphas: u32) u32 {
    _ = .{ move, moves, rotate, rotates, alpha, alphas };
    @panic("unported");
}

/// pose: writes x, y, rotate, alpha as 4 f64 at out
export fn coo_chart_pose(line: u32, t: f64, out: u32) void {
    _ = .{ line, t, out };
    @panic("unported");
}

/// freeChart: count handles (u32) of any of the kinds above
export fn coo_chart_free(handles: u32, count: u32) void {
    _ = .{ handles, count };
    @panic("unported");
}
