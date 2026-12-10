//! the goldens of phc's tests, each embedded by name: pub const tap = @embedFile("tap.phc");
//! the smallest file of each kind on disk, with the text the old phc.c gives for it
pub const tap = @embedFile("tap.phc");
pub const tap_json = @embedFile("tap.json");
pub const patched = @embedFile("patched.phc");
pub const patched_json = @embedFile("patched.json");
pub const blocks = @embedFile("blocks.phc");
pub const blocks_json = @embedFile("blocks.json");
pub const extras = @embedFile("extras.phc");
pub const extras_json = @embedFile("extras.json");
pub const extras_extras_json = @embedFile("extras.extras.json");
