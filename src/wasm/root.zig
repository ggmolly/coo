//! coo.wasm: every package behind the ABI of abi.zig, wrapped by ts/
pub const abi = @import("abi.zig");

// referenced so their exports are kept
comptime {
    _ = abi;
    _ = @import("phc.zig");
    _ = @import("replay.zig");
    _ = @import("rules.zig");
    _ = @import("judge.zig");
    _ = @import("fan.zig");
    _ = @import("chart.zig");
    _ = @import("difficulty.zig");
    _ = @import("ease.zig");
    _ = @import("editor.zig");
}
