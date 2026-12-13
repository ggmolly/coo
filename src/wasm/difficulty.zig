//! difficulty for the site
const std = @import("std");
const phc = @import("phc");
const difficulty = @import("difficulty");
const abi = @import("abi.zig");

/// .phc bytes -> slot 0 its difficulty as an f64. 1 and slot 0 the message when refused
export fn coo_difficulty(ptr: u32, len: u32) u32 {
    const arena = abi.arena();
    var diag: phc.Diagnostic = .{};
    const chart = phc.decode(arena, abi.input(ptr, len), &diag) catch |err| return abi.fail(err, &diag);
    const value = arena.create(f64) catch return abi.refuse("out of memory");
    value.* = difficulty.of(arena, &chart) catch return abi.refuse("out of memory");
    abi.out(0, std.mem.asBytes(value));
    return 0;
}
