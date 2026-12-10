//! chart tracks for the site, as handles. inputs are f64 arrays the handle copies, read and written unaligned
const std = @import("std");
const chart = @import("chart");
const abi = @import("abi.zig");

// every handle of chart is one of these, so freeChart takes any of them
const Object = union(enum) {
    track: chart.Track,
    curve: []const [2]f64,
    speed: chart.SpeedTrack,
    line: chart.LineTracks,

    fn deinit(self: Object) void {
        switch (self) {
            .track => |track| abi.gpa.free(track.segments),
            .curve => |points| abi.gpa.free(points),
            .speed => |speed| abi.gpa.free(speed.events),
            .line => |line| {
                abi.gpa.free(line.move);
                abi.gpa.free(line.rotate.segments);
                abi.gpa.free(line.alpha.segments);
            },
        }
    }
};

/// count T copied from js' bytes at ptr, null when memory ran out
fn copy(comptime T: type, ptr: u32, count: u32) ?[]T {
    const size = std.math.mul(u32, count, @sizeOf(T)) catch return null;
    const list = abi.gpa.alloc(T, count) catch return null;
    @memcpy(std.mem.sliceAsBytes(list), abi.input(ptr, size));
    return list;
}

/// a handle of object, 0 (and the object freed) when memory ran out
fn make(object: Object) u32 {
    return abi.make(Object, object) catch {
        object.deinit();
        return 0;
    };
}

fn at(handle: u32) *Object {
    return abi.at(Object, handle);
}

fn trackOf(ptr: u32, count: u32) ?chart.Track {
    return .{ .segments = copy(chart.Segment, ptr, count) orelse return null };
}

/// track: 4 numbers per segment (s, e, a, b) -> a track handle, 0 when memory ran out
export fn coo_chart_track(ptr: u32, count: u32) u32 {
    return make(.{ .track = trackOf(ptr, count) orelse return 0 });
}

/// valueAt: NaN for a track without segments
export fn coo_chart_value(track: u32, t: f64) f64 {
    return chart.value(&at(track).track, t) orelse std.math.nan(f64);
}

/// valuesAt: count track handles (u32) at tracks -> count f64 at out, NaN for a track without segments
export fn coo_chart_values(tracks: u32, count: u32, t: f64, out: u32) void {
    const handles: [*]align(1) const u32 = @ptrFromInt(tracks);
    const values: [*]align(1) f64 = @ptrFromInt(out);
    for (0..count) |i| values[i] = coo_chart_value(handles[i], t);
}

/// inside (during) -> 1 or 0
export fn coo_chart_inside(track: u32, t: f64) u32 {
    return @intFromBool(chart.during(&at(track).track, t) != null);
}

/// points: 2 numbers per point (distance, value) -> a curve handle, 0 when memory ran out
export fn coo_chart_points(ptr: u32, count: u32) u32 {
    return make(.{ .curve = copy([2]f64, ptr, count) orelse return 0 });
}

/// curveAt
export fn coo_chart_curve(curve: u32, d: f64) f64 {
    return chart.curve(at(curve).curve, d);
}

/// speedTrack: 4 numbers per event (s, e, v, fp) -> a speed handle, 0 when memory ran out
export fn coo_chart_speed(ptr: u32, count: u32) u32 {
    return make(.{ .speed = .{ .events = copy(chart.Speed, ptr, count) orelse return 0 } });
}

/// floorAt
export fn coo_chart_floor(speed: u32, t: f64) f64 {
    return chart.floorAt(&at(speed).speed, t);
}

/// speedAt
export fn coo_chart_speed_at(speed: u32, t: f64) f64 {
    return chart.speedAt(&at(speed).speed, t);
}

/// tween: an official line's move (6 numbers per event: s, e, a, b, a2, b2), rotate and alpha
/// (4 numbers per segment) -> a line handle, 0 when memory ran out
export fn coo_chart_tween(move: u32, moves: u32, rotate: u32, rotates: u32, alpha: u32, alphas: u32) u32 {
    const handle = make(.{ .line = .{ .move = &.{}, .rotate = .{ .segments = &.{} }, .alpha = .{ .segments = &.{} } } });
    if (handle == 0) return 0;
    const line = &at(handle).line;
    line.move = copy(chart.Move, move, moves) orelse return drop(handle);
    line.rotate = trackOf(rotate, rotates) orelse return drop(handle);
    line.alpha = trackOf(alpha, alphas) orelse return drop(handle);
    return handle;
}

/// pose: writes x, y, rotate, alpha as 4 f64 at out
export fn coo_chart_pose(line: u32, t: f64, out: u32) void {
    const pose = chart.pose(&at(line).line, t);
    const values: *align(1) [4]f64 = @ptrFromInt(out);
    values.* = .{ pose.x, pose.y, pose.rotate, pose.alpha };
}

/// freeChart: count handles (u32) of any of the kinds above
export fn coo_chart_free(handles: u32, count: u32) void {
    const list: [*]align(1) const u32 = @ptrFromInt(handles);
    for (list[0..count]) |handle| _ = drop(handle);
}

fn drop(handle: u32) u32 {
    at(handle).deinit();
    abi.free(Object, handle);
    return 0;
}
