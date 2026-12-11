-- phigrospp.chart: a stage of two lines and two videos, one frame at 0.125 s, its control curves and effects,
-- then every function with a wrong argument type or a malformed table, over and over
local F = phigrospp.chart.fields
local function event(s, e, a, b) return { startTime = s, endTime = e, start = a, ["end"] = b } end

local loaded = {
  lines = {
    { -- 8 ticks in
      bpm = 120,
      alpha = { event(0, 16, 0, 1) },
      scaleX = { event(0, 16, 1, 3) },
      color = { event(0, 16, { 0, 0, 0 }, { 1, 0.5, 0 }) },
      control = { speed = { { 0, 1 }, { 10, 3 } } },
    },
    { -- 4 ticks in
      bpm = 60,
      text = { { time = 0, text = "a" }, { time = 2, text = "b" }, { time = 10, text = "c" } },
      hide = { { startTime = 3, endTime = 5 } },
      incline = { event(0, 8, 0, 180) },
    },
  },
  videos = { { alpha = 0.5 }, { dim = { event(0, 16, 0, 1) } } },
}

local function raises(message, f, ...)
  local ok, err = pcall(f, ...)
  assert(not ok and tostring(err):find(message, 1, true), tostring(err))
end

local nan = 0 / 0
local want = {
  [F.alpha] = 0.5, [F.scaleX] = 2, [F.scaleY] = nan, [F.r] = 0.5, [F.g] = 0.25, [F.b] = 0, [F.brush] = nan,
  [F.gif] = nan, [F.text] = nan, [F.tilt] = nan, [F.hidden] = 0,
  [F.stride + F.alpha] = nan, [F.stride + F.scaleX] = nan, [F.stride + F.r] = nan, [F.stride + F.text] = 2,
  [F.stride + F.tilt] = 1, [F.stride + F.hidden] = 1,
  [2 * F.stride + 1] = 0.5, [2 * F.stride + 2] = nan, [2 * F.stride + 3] = nan, [2 * F.stride + 4] = 0.5,
}

local effects = {
  { start = 0, ["end"] = 100, uniforms = {
    { "a", 1, value = { 0.25 } },
    { "b", 2, events = { event(0, 16, { 0, 0 }, { 1, 2 }) } },
  } },
}

assert(F.stride == 11 and F.hidden == 11 and F.alpha == 1)
for _ = 1, 200 do
  local stage, out = phigrospp.chart.stage(loaded), {}
  stage:frame(0.125, out)
  assert(#out == 2 * F.stride + 4)
  for k, v in pairs(want) do
    assert(v ~= v and out[k] ~= out[k] or out[k] == v, k)
  end
  local speed, size, alpha, x = stage:control(1, 5)
  assert(speed == 2 and size == 1 and alpha == 1 and x == 1)
  raises("no effects", stage.uniforms, stage, 0.125)
  stage:shading(effects)
  assert(select(2, stage:uniforms(0.125)) == 4 and select(2, stage:uniforms(1000)) == 0)
  stage:shading(effects)

  raises("no such line", stage.control, stage, 3, 0)
  raises("a uniform is 1, 2 or 4 floats", stage.shading, stage, { { start = 0, ["end"] = 1, uniforms = { { "c", 3, value = { 1, 2, 3 } } } } })
  raises("malformed", phigrospp.chart.stage, { lines = { {} } })
  raises("malformed", phigrospp.chart.stage, { lines = { { bpm = 1, alpha = { event(0, 1, 0) } } } })
  raises("malformed", phigrospp.chart.stage, { lines = { { bpm = 1, color = { event(0, 1, { 0, 0 }, 1) } } } })
  raises("malformed", stage.shading, stage, { { start = 0, ["end"] = 1, uniforms = { { "c", 2, events = { 1 } } } } })

  raises("table expected", phigrospp.chart.stage, "x")
  raises("number expected", stage.frame, stage, "x", out)
  raises("table expected", stage.frame, stage, 0, 1)
  raises("coo.stage expected", stage.frame, {}, 0, out)
  raises("number expected", stage.control, stage, 1, {})
  raises("table expected", stage.shading, stage, 1)
  raises("number expected", stage.uniforms, stage, "x")
end
