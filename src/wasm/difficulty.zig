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

/// .phc bytes and a replay's mods, seed and mirror -> slot 0 difficulty.factor as an f64
export fn coo_difficulty_factor(ptr: u32, len: u32, mods: u32, seed: u32, mirror: u32) u32 {
    const arena = abi.arena();
    var diag: phc.Diagnostic = .{};
    var chart = phc.decode(arena, abi.input(ptr, len), &diag) catch |err| return abi.fail(err, &diag);
    const value = arena.create(f64) catch return abi.refuse("out of memory");
    value.* = difficulty.factor(arena, &chart, mods, seed, mirror == 1) catch return abi.refuse("out of memory");
    abi.out(0, std.mem.asBytes(value));
    return 0;
}
