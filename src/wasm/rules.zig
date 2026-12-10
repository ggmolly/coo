//! rules for the site: MODS, Mod, ModId, activeMods and clamp stay plain TS
const rules = @import("rules");
const phc = @import("phc");
const abi = @import("abi.zig");
const give = @import("phc.zig").give;

/// modChart of a .phc -> slot 0 the chart as coo_phc_decode gives it. 1 and slot 0 the message when refused
export fn coo_rules_chart(ptr: u32, len: u32, mods: u32, seed: u32, mirror: u32) u32 {
    var diag: phc.Diagnostic = .{};
    var chart = phc.decode(abi.arena(), abi.input(ptr, len), &diag) catch |err| return abi.fail(err, &diag);
    rules.modChart(&chart, mods, seed, mirror != 0);
    return give(&chart);
}

/// validMods -> 1 or 0
export fn coo_rules_valid(mods: f64, challenge: f64) u32 {
    return @intFromBool(rules.valid(mods, challenge));
}

/// multiplierOf
export fn coo_rules_multiplier(mods: u32) f64 {
    return rules.multiplier(mods);
}

/// totalOf: an integer score in, an integer out
export fn coo_rules_total(score: f64, mods: u32) f64 {
    const integer: i64 = @trunc(score);
    return @floatFromInt(rules.total(integer, mods));
}

/// windowsOf, one at a time: i is 0 perfect, 1 good, 2 bad
export fn coo_rules_window(mods: u32, i: u32) f64 {
    return rules.windows(mods)[i % 3];
}

/// rateOf
export fn coo_rules_rate(mods: u32) f64 {
    return rules.rate(mods);
}

/// noteAlpha
export fn coo_rules_alpha(mods: u32, d: f64, combo: u32) f64 {
    return rules.noteAlpha(mods, d, combo);
}

/// random: state points at a kept u32 holding the seed, advanced by each call -> the next integer
export fn coo_rules_random(state: u32) u32 {
    return abi.at(rules.Random, state).next();
}
