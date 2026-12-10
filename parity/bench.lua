-- times the old lua and c on the inputs of bench/bench.zig, from coo/: zig-out/bin/plua parity/bench.lua [row…]
-- prints `row, milliseconds (best of 5), bytes, by` for parity/bench.ts, which writes bench/baseline.json.
-- bytes is the most collectgarbage("count") grew to over the row, read after each input

dofile("parity/stubs.lua")
local json = phigrospp.json
local rpe, pec, bake, edit, model, session = require("rpe"), require("pec"), require("bake"), require("edit"),
  require("model"), require("session")
require("replayfile")
local replayfile = phigrospp.replayfile

-- ROUNDS in the environment takes fewer for the rows that run for minutes
local ROUNDS = tonumber(os.getenv("ROUNDS")) or 5
local CHARTS, PLAYS, PEZ = "../chart-codec/encoded", "../saves", "parity/cache/pez"
local PROJECT = "../fan-charts/altale/project.json"

-- runs work(i) for each of n inputs, ROUNDS times
local function measure(row, by, n, work)
  local best, bytes = math.huge, 0
  for _ = 1, ROUNDS do
    collectgarbage()
    collectgarbage()
    local held = collectgarbage("count")
    local peak, start = held, os.clock()
    for i = 1, n do
      work(i)
      peak = math.max(peak, collectgarbage("count"))
    end
    best, bytes = math.min(best, (os.clock() - start) * 1000), math.max(bytes, (peak - held) * 1024)
  end
  print(("%s, %.3f, %d, %s"):format(row, best, bytes, by))
  io.stdout:flush()
end

-- the paths of the files under root ending in suffix, sorted by their bytes
local function files(root, suffix, out)
  out = out or {}
  for _, name in ipairs(host.list(root)) do
    local path = root .. "/" .. name
    if path:sub(-#suffix) == suffix then out[#out + 1] = path
    elseif pcall(host.list, path) then files(path, suffix, out) end
  end
  table.sort(out)
  return out
end

local function contents(paths)
  local all = {}
  for i, path in ipairs(paths) do all[i] = host.read(path) end
  return all
end

-- library.lua's official, its conversion run to its end at once
local function official(source, got)
  source = source:gsub("^\239\187\191", "")
  local chart, extras, pkg = source, nil, got.info and got
  got.pec = got.pec or source:sub(1, 1) ~= "{"
  if got.pec then
    chart, extras = rpe.convert(pec.parse(source), pkg)
  elseif source:find('"META"', 1, true) then
    chart, extras = rpe.convert(json.decode(source), pkg)
  end
  if got.offset ~= 0 then
    chart = chart:gsub('"offset"%s*:%s*([%d.eE+-]+)', function(n) return ('"offset":%.9g'):format(n + got.offset) end, 1)
  end
  return chart, extras
end

-- a package of parity/cache/pez as phira.lua's unpack gives it
local function package(id)
  local dir, names = PEZ .. "/" .. id, {}
  for name in host.read(dir .. "/names.txt"):gmatch("[^\n]+") do names[name] = true end
  local info = json.decode(host.read(dir .. "/info.json"))
  return { chart = host.read(dir .. "/chart"), info = info, offset = tonumber(info.offset) or 0,
    extra = host.read(dir .. "/extra.json"), file = function(name) return host.read(dir .. "/files/" .. name) end,
    has = function(name) return names[name] or false end }
end

local ROWS = {
  ["phc.decode"] = function(row)
    local charts = contents(files(CHARTS, ".phc"))
    measure(row, "c", #charts, function(i) old.phc(charts[i]) end)
  end,
  ["phc.encode"] = function(row)
    local texts = {}
    for i, data in ipairs(contents(files(CHARTS, ".phc"))) do texts[i] = { old.phc(data) } end
    measure(row, "c", #texts, function(i) old.tophc(texts[i][1], texts[i][2]) end)
  end,
  ["replay.decode"] = function(row)
    local plays = contents(files(PLAYS, ".pigeon"))
    measure(row, "lua", #plays, function(i) replayfile.decode(plays[i]) end)
  end,
  ["replay.encode"] = function(row)
    local plays = {}
    for i, data in ipairs(contents(files(PLAYS, ".pigeon"))) do plays[i] = { replayfile.decode(data) } end
    measure(row, "lua", #plays, function(i) replayfile.encode(plays[i][1], plays[i][2], plays[i][3]) end)
  end,
  ["fan.convert"] = function(row)
    local ids = {}
    for id in host.read(PEZ .. "/largest.txt"):gmatch("[^\n]+") do ids[#ids + 1] = id end
    -- a package is read again each time: the 200 charts together would not fit. one the converter refuses is timed too
    measure(row, "lua", #ids, function(i)
      local got = package(ids[i])
      pcall(function() return old.tophc(official(got.chart, got)) end)
    end)
  end,
  ["editor.bake"] = function(row)
    local doc = json.decode(host.read(PROJECT))
    measure(row, "lua", 100, function()
      -- every bake is a whole one
      bake.forget()
      bake.bake(doc)
    end)
  end,
  ["editor.apply"] = function(row)
    local doc = json.decode(host.read(PROJECT))
    local s, selection = session(doc, function() end, function() end), {}
    for i, note in ipairs(doc.lines[1].notes) do selection[i] = note.id end
    -- a drag of the first line's notes: each preview is made of the document as it was before the drag
    measure(row, "lua", 10000, function(i)
      i = i - 1
      s.preview(function(d) return edit.move(d, selection, (i % 64 + 1) * 105, (i % 5 - 2) * 0.01) end)
    end)
    s.cancel()
  end,
}

local ORDER = { "phc.decode", "phc.encode", "replay.decode", "replay.encode", "fan.convert", "editor.bake", "editor.apply" }
for _, row in ipairs(arg[1] and arg or ORDER) do ROWS[row](row) end
