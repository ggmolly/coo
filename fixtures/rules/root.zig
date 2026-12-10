//! the goldens of rules's tests, each embedded by name: pub const tap = @embedFile("tap.phc");
//! golden.json: rows of parity/rules.lua (ratio, total, random, lanes) and parity/rules.ts (the rest)
pub const golden = @embedFile("golden.json");
pub const tap = @embedFile("tap.phc");
