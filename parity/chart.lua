-- chart against extras.lua, from coo/: zig-out/bin/plua parity/chart.lua [--sample|--all] [--golden]
-- the extras of 200 fan charts (20 with --sample) converted by the old rpe.lua, and one made here that has every
-- key: each list of events, text steps and control curve asked at its marks, their neighbours an f64 away, the
-- middles and 1000 even times, forwards then shuffled, then whole frames of a Stage and a Shading. both sides are
-- asked in the same order, as lua's answer where events overlap depends on the event it found last. bits compared.
-- --golden writes fixtures/chart/golden.json from lua's answers

dofile("parity/stubs.lua")
local rpe, pec, json = require("rpe"), require("pec"), phigrospp.json

local CACHE, OUT = "parity/cache/pez/", "parity/out/chart/"
local all, golden = arg[1] == "--all", arg[1] == "--golden" or arg[2] == "--golden"
local WANT = all and 200 or 20
local NAN = string.pack("<I8", 0x7FF8000000000000) -- what zig gives where a track has no value

-- extras.lua's functions, each cut from its `local function` line to its `end`
local source = {}
for line in io.lines("../mod/phigrospp/lua/extras.lua") do source[#source + 1] = line end
local function cut(name)
  for i, line in ipairs(source) do
    if line:find("local function " .. name .. "(", 1, true) == 1 then
      local j = i
      while source[j] ~= "end" do j = j + 1 end
      return table.concat(source, "\n", i, j)
    end
  end
  error("extras.lua has no " .. name)
end
local NAMES = { "find", "during", "value", "number", "colour", "said", "uniform", "shade", "curve" }
local parts, back = { "local loaded, phigrospp = ..." }, {}
for _, name in ipairs(NAMES) do parts[#parts + 1], back[#back + 1] = cut(name), name .. " = " .. name end
parts[#parts + 1] = "return { " .. table.concat(back, ", ") .. " }"
local loaded = {} -- shade reads its effects here
local ref = assert(load(table.concat(parts, "\n"), "=extras.lua"))(loaded, { band = function() return 1 end })

local function bits(n) return n and string.pack("<d", n) or NAN end
local function hex(n) return n and ("%a"):format(n) or "nil" end

-- the f64 next to x
local function step(x, up)
  if x == 0 then return up and 4.9e-324 or -4.9e-324 end
  local b = string.unpack("<i8", string.pack("<d", x))
  return string.unpack("<d", string.pack("<i8", b + ((x > 0) == up and 1 or -1)))
end

local seed = 1
local function random(n)
  seed = (seed * 1103515245 + 12345) & 0x7fffffff
  return (seed >> 8) % n + 1
end
local function shuffled(list)
  local out = table.move(list, 1, #list, 1, {})
  for i = #out, 2, -1 do
    local j = random(i)
    out[i], out[j] = out[j], out[i]
  end
  return out
end

-- the times a list is asked at, sorted: its marks, their neighbours and `even` times over them and a little past
local function samples(marks, even)
  local out, lo, hi = {}, math.huge, -math.huge
  for _, m in ipairs(marks) do
    m = m + 0.0
    if m == m and math.abs(m) < math.huge then
      out[#out + 1], out[#out + 2], out[#out + 3] = m, step(m, true), step(m, false)
      lo, hi = math.min(lo, m), math.max(hi, m)
    end
  end
  if lo > hi then lo, hi = 0, 0 end
  local pad = (hi - lo) / 100 + 1
  for i = 0, even - 1 do out[#out + 1] = lo - pad + (hi - lo + 2 * pad) * i / (even - 1) end
  table.sort(out)
  return out
end

-- an events list's times and middles
local function marked(events)
  local marks = {}
  for _, e in ipairs(events) do
    marks[#marks + 1], marks[#marks + 2], marks[#marks + 3] = e.startTime, e.endTime, (e.startTime + e.endTime) / 2
  end
  return marks
end

-- what the hooks take: 4 numbers a segment, 10 an event of vectors
local function flat(events)
  local out = {}
  for _, e in ipairs(events) do
    local n = #out
    out[n + 1], out[n + 2], out[n + 3], out[n + 4] = e.startTime, e.endTime, e.start or 0, e["end"] or 0
  end
  return out
end
local function vectors(events)
  local out = {}
  for _, e in ipairs(events) do
    local n = #out
    out[n + 1], out[n + 2] = e.startTime, e.endTime
    for k = 1, 4 do out[n + 2 + k], out[n + 6 + k] = e.start[k] or 0, e["end"][k] or 0 end
  end
  return out
end
local function pairsOf(points)
  local out = {}
  for _, p in ipairs(points) do out[#out + 1], out[#out + 2] = p[1], p[2] end
  return out
end
local function timesOf(steps)
  local out = {}
  for i, s in ipairs(steps) do out[i] = s.time end
  return out
end

-- asks both sides at every time, forwards then shuffled: ask(t) gives what differs, or nothing
local function both(times, ask)
  for pass = 1, 2 do
    for _, t in ipairs(pass == 1 and times or shuffled(times)) do
      local found = ask(t)
      if found then return ("%s at %s (%s): %s"):format(pass == 1 and "forwards" or "shuffled", hex(t), t, found) end
    end
  end
end

-- a list of events: the event found, whether t is inside it and, unless `spans` (a hide), its value
local function track(events, spans)
  events.i = nil
  local probe = coo.chart_track(flat(events))
  return both(samples(marked(events), 1000), function(t)
    local e = ref.find(events, t)
    local index, inside = coo.chart_find(probe, t), coo.chart_during(probe, t)
    if index ~= events.i then return ("find: lua %d, zig %s"):format(events.i, index) end
    if inside ~= (e.startTime <= t and t < e.endTime) then return "during: zig " .. tostring(inside) end
    if spans then return end
    local want, got = ref.value(events, t), coo.chart_value(probe, t)
    if bits(want) ~= bits(got) then return ("value: lua %s, zig %s"):format(hex(want), hex(got)) end
  end)
end

-- a colour: each of its three as a track of its own against colour()
local function tint(events)
  events.i = nil
  local probes = {}
  for k = 1, 3 do
    local list = {}
    for i, e in ipairs(events) do list[i] = { startTime = e.startTime, endTime = e.endTime, start = e.start[k], ["end"] = e["end"][k] } end
    probes[k] = coo.chart_track(flat(list))
  end
  return both(samples(marked(events), 1000), function(t)
    local want = { ref.colour(events, t) }
    for k = 1, 3 do
      local got = coo.chart_value(probes[k], t)
      if bits(want[k]) ~= bits(got) then return ("colour %d: lua %s, zig %s"):format(k, hex(want[k]), hex(got)) end
    end
  end)
end

local function said(steps)
  steps.i = nil
  local times = timesOf(steps)
  local probe = coo.chart_track(times)
  return both(samples(times, 1000), function(t)
    ref.said(steps, t)
    local got = coo.chart_steps(probe, t)
    if got ~= steps.i then return ("lua %d, zig %d"):format(steps.i, got) end
  end)
end

local function curved(points)
  local marks = {}
  for i, p in ipairs(points) do
    marks[#marks + 1] = p[1]
    if points[i + 1] then marks[#marks + 1] = (p[1] + points[i + 1][1]) / 2 end
  end
  local probe = coo.chart_track(pairsOf(points))
  return both(samples(marks, 1000), function(d)
    local want, got = ref.curve(points, d), coo.chart_curve(probe, d)
    if bits(want) ~= bits(got) then return ("lua %s, zig %s"):format(hex(want), hex(got)) end
  end)
end

local TRACKS = { "alpha", "scaleX", "scaleY", "brush", "gif", "incline" }
local CURVES = { "speed", "size", "alpha", "x" }
local FIELDS = { "alpha", "scaleX", "scaleY", "r", "g", "b", "brush", "gif", "text", "tilt", "hidden" }
local function some(events) return events and events[1] and events end

-- a frame as paint, show and film of extras.lua work its values out, a list without an event being as none
local function frame(x, now)
  local out = {}
  local function put(v) out[#out + 1] = v and string.pack("<d", v) or NAN end
  for _, line in ipairs(x.lines) do
    local t = now * line.bpm / 1.875
    for k = 1, 3 do put(some(line[TRACKS[k]]) and ref.value(line[TRACKS[k]], t)) end
    local r, g, b
    if some(line.color) then r, g, b = ref.colour(line.color, t) end
    put(r) put(g) put(b)
    put(some(line.brush) and ref.value(line.brush, t))
    put(some(line.gif) and ref.value(line.gif, t))
    if line.text then ref.said(line.text, t) end
    put(line.text and line.text.i)
    put(some(line.incline) and math.sin(math.rad(ref.value(line.incline, t))))
    local span = some(line.hide) and ref.find(line.hide, t)
    put(span and span.startTime <= t and t < span.endTime and 1 or 0)
  end
  local t = now * x.lines[1].bpm / 1.875
  for _, v in ipairs(x.videos or {}) do
    for _, key in ipairs({ "alpha", "dim" }) do
      local of = v[key]
      if type(of) == "table" then put(some(of) and ref.number(of, 1, t)) else put(of) end
    end
  end
  return table.concat(out)
end

-- where two strings of numbers first differ
local function differ(want, got, size, form, name)
  if #want ~= #got then return ("lua has %d values, zig %d"):format(#want // size, #got // size) end
  for at = 1, #want, size do
    if want:sub(at, at + size - 1) ~= got:sub(at, at + size - 1) then
      return ("%s: lua %a, zig %a"):format(name(at // size), string.unpack(form, want, at), string.unpack(form, got, at))
    end
  end
end

local function staged(x)
  local lines, videos, last = {}, {}, 0
  for i, line in ipairs(x.lines) do
    local spec = { bpm = line.bpm, color = line.color and vectors(line.color), text = line.text and timesOf(line.text),
      hide = line.hide and flat(line.hide) }
    for _, key in ipairs(TRACKS) do spec[key] = line[key] and flat(line[key]) end
    if line.control then
      spec.control = {}
      for _, key in ipairs(CURVES) do spec.control[key] = line.control[key] and pairsOf(line.control[key]) end
    end
    lines[i] = spec
    for _, key in ipairs({ "alpha", "scaleX", "scaleY", "color", "hide" }) do
      for _, e in ipairs(line[key] or {}) do
        if e.endTime < 1e7 then last = math.max(last, e.endTime) end
      end
    end
  end
  for i, v in ipairs(x.videos or {}) do
    videos[i] = { alpha = type(v.alpha) == "table" and flat(v.alpha) or v.alpha, dim = type(v.dim) == "table" and flat(v.dim) or v.dim }
  end
  local stage = coo.chart_stage(lines, videos)
  local found = both(samples({ 0, last * 1.875 / x.lines[1].bpm }, 1000), function(now)
    return differ(frame(x, now), coo.chart_frame(stage, now), 8, "<d", function(n)
      local line = n // #FIELDS
      return x.lines[line + 1] and ("line %d's %s"):format(line + 1, FIELDS[n % #FIELDS + 1]) or "a video's"
    end)
  end)
  if found then return found end
  for i, line in ipairs(x.lines) do
    local curves = line.control
    if curves then
      found = both(samples({ -1, 8 }, 200), function(at)
        local got = { coo.chart_control(stage, i, at) }
        for k, key in ipairs(CURVES) do
          local want = ref.curve(curves[key], at)
          if bits(want) ~= bits(got[k]) then return ("line %d's %s: lua %s, zig %s"):format(i, key, hex(want), hex(got[k])) end
        end
      end)
      if found then return found end
    end
  end
end

-- the effects as extras.lua's shading keeps them (their vars only), then shade at every time
local function shaded(x)
  local list, specs, marks, taken = {}, {}, {}, nil
  for _, e in ipairs(x.effects) do
    local names, uniforms, spec = {}, {}, {}
    for name in pairs(e.vars or {}) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
      local u = ref.uniform(name, e.vars[name])
      if u[2] >= 1 and u[2] <= 4 then
        uniforms[#uniforms + 1] = u
        if not u.events then
          spec[#spec + 1] = { floats = u[2], value = u.value }
        elseif u[2] == 1 then
          u.events.i, spec[#spec + 1] = nil, { floats = 1, events = flat(u.events) }
        else
          u.events.i, spec[#spec + 1] = nil, { floats = u[2], vectors = vectors(u.events) }
        end
      end
    end
    list[#list + 1] = { start = e.start, ["end"] = e["end"], uniforms = uniforms }
    specs[#specs + 1] = { span = { e.start, e["end"] }, uniforms = spec }
    marks[#marks + 1], marks[#marks + 2] = e.start, e["end"]
  end
  loaded.shading = { list = list, values = {}, handle = { frame = function(_, _, values, n) taken = string.pack(("<f"):rep(n), table.unpack(values, 1, n)) end } }
  local shading = coo.chart_shading(specs)
  return both(samples(marks, 1000), function(t)
    ref.shade(0, t)
    return differ(taken, coo.chart_uniforms(shading, t), 4, "<f", function(n) return "value " .. n + 1 end)
  end)
end

-- three tracks for the golden: the events around the first overlap, zero-length event and gap of the run
local kept = {}
local function keep(events)
  for i = 1, #events - 1 do
    local e, next = events[i], events[i + 1]
    local kind = next.startTime < e.endTime and "overlap" or e.startTime == e.endTime and i > 1 and "instant"
      or next.startTime > e.endTime and "gap"
    if kind and not kept[kind] and e.startTime > -1e5 then
      local list = {}
      for k = math.max(1, i - 2), math.min(#events, i + 3) do
        local from = events[k]
        list[#list + 1] = { startTime = from.startTime + 0.0, endTime = from.endTime + 0.0, start = from.start + 0.0, ["end"] = from["end"] + 0.0 }
      end
      if list[1].startTime > -1e5 then kept[kind] = list end
    end
  end
end

local function writeGolden()
  local tracks = {}
  for _, kind in ipairs({ "overlap", "instant", "gap" }) do
    local events = kept[kind] or error("the run has no track with a " .. kind)
    -- 40 of its times: the marks and their neighbours first, even ones for the rest
    local marks = samples(marked(events), 0)
    local times, seen = {}, {}
    for i = 1, #marks do
      local t = marks[i]
      if not seen[t] and #times < 30 then times[#times + 1], seen[t] = t, true end
    end
    for _, t in ipairs(samples(marked(events), 41 - #times)) do
      if not seen[t] and #times < 40 then times[#times + 1], seen[t] = t, true end
    end
    table.sort(times)
    assert(#times == 40)
    local function answers(order)
      local out = {}
      for i, t in ipairs(order) do
        local e = ref.find(events, t)
        out[i] = ("[%.17g,%d,%d,%.17g]"):format(t, events.i, e.startTime <= t and t < e.endTime and 1 or 0, ref.value(events, t))
      end
      return table.concat(out, ",\n")
    end
    local segments = {}
    for i, e in ipairs(events) do segments[i] = ("[%.17g,%.17g,%.17g,%.17g]"):format(e.startTime, e.endTime, e.start, e["end"]) end
    tracks[#tracks + 1] = ('{"kind":"%s","segments":[\n%s],\n"samples":[\n%s],\n"shuffled":[\n%s]}'):format(kind,
      table.concat(segments, ",\n"), answers(times), answers(shuffled(times)))
  end
  host.write("fixtures/chart/golden.json", '{"tracks":[\n' .. table.concat(tracks, ",\n") .. "]}\n")
end

local CLASSES = { "tracks", "steps", "curves", "stage", "shading" }
local counts = {}
for _, class in ipairs(CLASSES) do counts[class] = { 0, 0, 0 } end
local function count(class, name, ok, found)
  if not ok then found = "raised: " .. tostring(found) end
  local c = counts[class]
  if found == "skipped" then
    c[3] = c[3] + 1
  elseif found then
    c[2] = c[2] + 1
    host.write(OUT .. name .. ".txt", found .. "\n")
  else
    c[1] = c[1] + 1
  end
end

-- what a check finds, skipped for a list with nothing in it
local function run(has, fn, ...)
  if not has then return "skipped" end
  return fn(...)
end

local function check(id, x)
  for i, line in ipairs(x.lines) do
    local name = ("%s.line%d."):format(id, i)
    for _, key in ipairs(TRACKS) do
      local events = line[key]
      if events then
        if events[1] then keep(events) end
        count("tracks", name .. key, pcall(run, events[1], track, events))
      end
    end
    if line.hide then count("tracks", name .. "hide", pcall(run, line.hide[1], track, line.hide, true)) end
    if line.color then count("tracks", name .. "color", pcall(run, line.color[1], tint, line.color)) end
    if line.text then count("steps", name .. "text", pcall(said, line.text)) end
    for _, key in ipairs(CURVES) do
      local points = line.control and line.control[key]
      if points then count("curves", name .. "control." .. key, pcall(curved, points)) end
    end
  end
  for i, v in ipairs(x.videos or {}) do
    for _, key in ipairs({ "alpha", "dim" }) do
      if type(v[key]) == "table" then
        count("tracks", ("%s.video%d.%s"):format(id, i, key), pcall(run, v[key][1], track, v[key]))
      end
    end
  end
  count("stage", id .. ".stage", pcall(staged, x))
  count("shading", id .. ".shading", pcall(run, x.effects and x.effects[1], shaded, x))
end

-- rpe.lua's extras of a chart and the bpm its chart says, nil when it gives none
local function converted(source, pkg)
  local co = coroutine.create(function() return rpe.convert(pkg.pec and pec.parse(source) or json.decode(source), pkg) end)
  local chart, extras
  repeat
    local ok
    ok, chart, extras = coroutine.resume(co)
    if not ok then return end
  until coroutine.status(co) == "dead"
  if not extras then return end
  return extras, chart:match('"bpm":([%d.eE+-]+)')
end

-- the extras read, each line given the chart's bpm as phigrospp.extras does, nil when they have no track
local function tracked(extras, bpm)
  local x, has = json.decode(extras), false
  for _, line in ipairs(x.lines) do
    line.bpm = tonumber(bpm)
    for _, key in ipairs({ "alpha", "scaleX", "scaleY", "color", "brush", "gif", "incline", "hide", "text", "control" }) do
      has = has or line[key] ~= nil
    end
  end
  return has and x or nil
end

-- rpe.lua's conversion is the input here and the slowest part: its extras are kept as a sha256, later runs take
-- coo's extras of the package when they are the same bytes
local refs = dofile("parity/ref.lua")()

-- a chart's extras as library.lua's official() has them made, nil when it has none with a track
local function extrasOf(id)
  local dir = CACHE .. id .. "/"
  local raw = host.read(dir .. "chart")
  if not raw then return end
  local source = raw:gsub("^\239\187\191", "")
  local names = {}
  for name in (host.read(dir .. "names.txt") or ""):gmatch("[^\n]+") do names[name] = true end
  local info = host.read(dir .. "info.json")
  local pkg = { info = info and json.decode(info) or {}, extra = host.read(dir .. "extra.json"),
    file = function(name) return host.read(dir .. "files/" .. name) end,
    has = function(name) return names[name] or false end }
  pkg.pec = source:sub(1, 1) ~= "{"
  if not pkg.pec and not source:find('"META"', 1, true) then return end
  local key = refs:key(id, { dir .. "chart", dir .. "info.json", dir .. "extra.json", dir .. "names.txt" })
  local stored = refs:get(key)
  if stored and refs:same(key, "none") then return end
  if stored then
    local ok, file = pcall(coo.fan.convert, raw, pkg)
    local extras = ok and select(2, coo.phc(file))
    local bpm = stored:match(" (.*)$")
    if extras and refs:same(key, coo.sha256(extras) .. " " .. bpm) then return tracked(extras, bpm) end
  end
  local extras, bpm = converted(source, pkg)
  local x = extras and tracked(extras, bpm)
  refs:put(key, x and coo.sha256(extras) .. " " .. bpm or "none")
  return x
end

-- extras with every key, their events overlapping, lasting no time and leaving gaps
local function made()
  local function n() return (random(2001) - 1001) / 64 end
  local function events(count, value)
    local list, t = {}, -3.0
    for i = 1, count do
      local kind = random(6)
      local s = t + (kind == 1 and -random(8) / 4 or kind == 2 and random(8) / 4 or 0)
      local e = s + (kind == 3 and 0 or random(16) / 8)
      list[i], t = { startTime = s, endTime = e, start = value(), ["end"] = value() }, e
    end
    return list
  end
  local function vector(k)
    return function()
      local v = {}
      for i = 1, k do v[i] = n() end
      return v
    end
  end
  local function points(count)
    local list, d = {}, -2.0
    for i = 1, count do
      list[i], d = { d, n() }, d + (random(4) - 1) / 4
    end
    return list
  end
  local steps, t = {}, 1.0
  for i = 1, 40 do steps[i], t = { time = t, text = "" .. i }, t + (random(4) - 1) / 2 end
  local lines = {
    { alpha = events(300, n), scaleX = events(40, n), scaleY = events(1, n), color = events(120, vector(3)),
      brush = events(60, n), gif = events(60, n), incline = events(200, n), hide = events(80, n), text = steps,
      control = { speed = points(30), size = points(1), alpha = points(2), x = points(9) } },
    { alpha = {}, text = {}, control = { x = points(5) } },
    {},
    { scaleX = events(500, n), hide = events(3, n) },
  }
  for i, line in ipairs(lines) do line.bpm = 120 + i end
  return { lines = lines,
    videos = { { alpha = events(50, n), dim = 0.25 }, {}, { alpha = 0.5, dim = events(9, n) }, { alpha = {} } },
    effects = {
      { start = 0, ["end"] = 40, vars = { power = 0.5, at = { 0.25, 0.75 }, tint = events(30, vector(4)), size = events(30, n) } },
      { start = 20, ["end"] = 20 },
      { start = 30, ["end"] = 90, vars = { colour = { 1, 0.5, 0.25, 1 }, shift = events(70, vector(2)), by = events(2, vector(4)) } },
    } }
end

local ids = {}
for id in host.read(CACHE .. "index.txt"):gmatch("[^\n]+") do ids[#ids + 1] = id end
table.sort(ids)
-- every (#ids // WANT)th package, or the first after it whose chart has extras with tracks
local stride, charts, passed = #ids // WANT, 0, 0
for i = 0, WANT - 1 do
  for k = i * stride + 1, (i + 1) * stride do
    local x = extrasOf(ids[k])
    if x then
      charts = charts + 1
      check(ids[k], x)
      break
    end
    passed = passed + 1
  end
end

-- last, so the golden's tracks are a chart's when one has them
check("made", made())

local failed = false
print(("charts: %d with extras, %d passed over without"):format(charts, passed))
for _, class in ipairs(CLASSES) do
  local c = counts[class]
  print(("%s: %d same, %d different, %d skipped"):format(class, c[1], c[2], c[3]))
  failed = failed or c[2] > 0
end
refs:report()
if golden then writeGolden() end
os.exit((failed or charts < WANT) and 1 or 0)
