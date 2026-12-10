//! the goldens of judge's tests, each embedded by name: pub const tap = @embedFile("tap.phc");
//! plain is a device play, blocks an upload on the smallest chart with block areas (its signature cut). mods and
//! challenge judge plain's files with Random and mirror, or challenge mode. their json is the old judge's result
//! (numbers as the hex of their f64 bits), written by `bun parity/judge.ts --fixtures`
pub const plain_phc = @embedFile("plain.phc");
pub const plain_pigeon = @embedFile("plain.pigeon");
pub const blocks_phc = @embedFile("blocks.phc");
pub const blocks_pigeon = @embedFile("blocks.pigeon");
pub const plain = @embedFile("plain.json");
pub const mods = @embedFile("mods.json");
pub const challenge = @embedFile("challenge.json");
pub const blocks = @embedFile("blocks.json");
