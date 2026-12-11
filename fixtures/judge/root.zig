//! plain: a device play, blocks: an upload (signature cut) on block areas, mods and challenge: plain with RD and mirror
//! or challenge mode. the json is the old judge's result as f64 bits in hex, by `bun parity/judge.ts --fixtures`
//! the replays name a test device, written again by the old lua with their screens kept (`plua parity/replay.lua --scrub`)
pub const plain_phc = @embedFile("plain.phc");
pub const plain_pigeon = @embedFile("plain.pigeon");
pub const blocks_phc = @embedFile("blocks.phc");
pub const blocks_pigeon = @embedFile("blocks.pigeon");
pub const plain = @embedFile("plain.json");
pub const mods = @embedFile("mods.json");
pub const challenge = @embedFile("challenge.json");
pub const blocks = @embedFile("blocks.json");
