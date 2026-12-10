//! the goldens of ease's tests, each embedded by name: pub const tap = @embedFile("tap.phc");

/// bake.lua's ease(n, i / 1000) for n in 1 to 29 and i in 0 to 1000, little-endian f64 (parity/ease.lua)
pub const golden = @embedFile("golden.bin");
