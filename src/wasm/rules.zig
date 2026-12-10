//! rules for the site: MODS, Mod, ModId, activeMods and clamp stay plain TS

/// modChart of a .phc -> slot 0 the chart as coo_phc_decode gives it. 1 and slot 0 the message when refused
export fn coo_rules_chart(ptr: u32, len: u32, mods: u32, seed: u32, mirror: u32) u32 {
    _ = .{ ptr, len, mods, seed, mirror };
    @panic("unported");
}

/// validMods -> 1 or 0
export fn coo_rules_valid(mods: f64, challenge: f64) u32 {
    _ = .{ mods, challenge };
    @panic("unported");
}

/// multiplierOf
export fn coo_rules_multiplier(mods: u32) f64 {
    _ = mods;
    @panic("unported");
}

/// totalOf: an integer score in, an integer out
export fn coo_rules_total(score: f64, mods: u32) f64 {
    _ = .{ score, mods };
    @panic("unported");
}

/// windowsOf, one at a time: i is 0 perfect, 1 good, 2 bad
export fn coo_rules_window(mods: u32, i: u32) f64 {
    _ = .{ mods, i };
    @panic("unported");
}

/// rateOf
export fn coo_rules_rate(mods: u32) f64 {
    _ = mods;
    @panic("unported");
}

/// noteAlpha
export fn coo_rules_alpha(mods: u32, d: f64, combo: u32) f64 {
    _ = .{ mods, d, combo };
    @panic("unported");
}

/// random: state points at a kept u32 holding the seed, advanced by each call -> the next integer
export fn coo_rules_random(state: u32) u32 {
    _ = state;
    @panic("unported");
}
