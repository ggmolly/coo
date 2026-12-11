//! v5, v6 and v7 are the smallest device play of each version, v8 is v7 with a skin, each written by the old lua
//! with a test device and screen. their goldens are the old lua's decode (`plua parity/replay.lua --fixtures`)
pub const v5 = @embedFile("v5.pigeon");
pub const v6 = @embedFile("v6.pigeon");
pub const v7 = @embedFile("v7.pigeon");
pub const v8 = @embedFile("v8.pigeon");
pub const v5_golden = @embedFile("v5.json");
pub const v6_golden = @embedFile("v6.json");
pub const v7_golden = @embedFile("v7.json");
pub const v8_golden = @embedFile("v8.json");
