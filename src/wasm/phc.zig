//! the wasm exports of phc
const std = @import("std");
const phc = @import("phc");
const abi = @import("abi.zig");

/// leaves a decoded chart as coo_phc_decode gives it: slot 0 its json text, slot 1 its extras text
pub fn give(chart: *const phc.Chart) u32 {
    var text: std.Io.Writer.Allocating = .init(abi.arena());
    phc.writeJson(chart, &text.writer) catch return abi.refuse("out of memory");
    abi.out(0, text.written());
    abi.out(1, chart.extras orelse "");
    return 0;
}

/// .phc bytes. slot 0: the chart json text, slot 1: the extras text (length 0 for none)
export fn coo_phc_decode(ptr: u32, len: u32) u32 {
    var diag: phc.Diagnostic = .{};
    const chart = phc.decode(abi.arena(), abi.input(ptr, len), &diag) catch |err| return abi.fail(err, &diag);
    return give(&chart);
}

/// chart json text and extras text (length 0 for none). slot 0: the .phc bytes
export fn coo_phc_encode(json_ptr: u32, json_len: u32, extras_ptr: u32, extras_len: u32) u32 {
    const arena = abi.arena();
    var diag: phc.Diagnostic = .{};
    var chart = phc.parseJson(arena, abi.input(json_ptr, json_len), &diag) catch |err| return abi.fail(err, &diag);
    if (extras_len != 0) chart.extras = abi.input(extras_ptr, extras_len);
    var out: std.ArrayList(u8) = .empty;
    phc.encode(arena, &chart, &out) catch |err| return abi.fail(err, &diag);
    abi.out(0, out.items);
    return 0;
}
