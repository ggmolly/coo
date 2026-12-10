//! the goldens of fan's tests, each embedded by name: pub const tap = @embedFile("tap.phc");
//! the smallest RPE chart, the smallest whose extras have text and colour events, the smallest PEC chart, each
//! with the .phc the old path (library.lua's official, then phc.c's tophc) made of it
pub const rpe = @embedFile("rpe/chart");
pub const rpe_info = @embedFile("rpe/info.json");
pub const rpe_golden = @embedFile("rpe/golden.phc");
pub const rpe_extras = @embedFile("rpe-extras/chart");
pub const rpe_extras_info = @embedFile("rpe-extras/info.json");
pub const rpe_extras_golden = @embedFile("rpe-extras/golden.phc");
pub const pec = @embedFile("pec/chart");
pub const pec_info = @embedFile("pec/info.json");
pub const pec_golden = @embedFile("pec/golden.phc");
