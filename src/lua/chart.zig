//! phigrospp.chart: the stage of a chart's extras for the game's lua
const c = @import("c");

/// adds to the table on top of the stack:
/// phigrospp.chart.stage(loaded) -> a stage userdata, reading once
///   loaded.lines[i].{bpm, alpha, scaleX, scaleY, color, brush, gif, incline, hide, text, control}
///   and loaded.videos[j].{alpha, dim}
/// stage:frame(now, out): fills the table out with lua_rawseti, no allocation: line i at
///   (i - 1) * F.stride, videos after the lines, 2 values each
/// stage:control(i, at) -> speed, size, alpha, x of line i's control curves at distance at (1 for a
///   curve it lacks)
/// stage:shading(list): registers extras.lua's kept effects
///   (start, end, uniforms = { { name, floats, events or value } })
/// stage:uniforms(now) -> lightuserdata of floats, count: what shade builds in values today
/// phigrospp.chart.fields: { alpha = 1, scaleX = 2, scaleY = 3, r = 4, g = 5, b = 6, brush = 7, gif = 8,
///   text = 9, tilt = 10, hidden = 11, stride = 11 }
pub fn open(L: *c.lua_State) void {
    _ = L;
}
