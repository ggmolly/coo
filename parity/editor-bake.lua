-- the editor's bake against bake.lua, from coo/: zig-out/bin/plua parity/editor-bake.lua [--sample|--all|--fixture]
-- altale's project and the official charts' (parity/cache/projects/<id>/project.json) baked by both, each chart
-- as .phc (the old one through old.tophc), byte for byte. then 200 seeded edits of altale (2000 with --all), each
-- baked by both with their caches and afresh
-- --fixture writes fixtures/editor/altale.phc

dofile("parity/stubs.lua")
local bake = require("bake")
local json = phigrospp.json

local OUT = "parity/out/editor-bake/"
local PROJECT = "fixtures/editor/altale.json"
local PROJECTS = "parity/cache/projects"
local all = arg[1] == "--all"
math.randomseed(20261210)

if arg[1] == "--fixture" then
  host.write("fixtures/editor/altale.phc", old.tophc(bake.bake(json.decode(assert(host.read(PROJECT))))))
  print("ok")
  return
end

-- every 20th of a sorted list, 20 at least
local function sample(list)
  table.sort(list)
  if all then return list end
  local want = math.min(#list, math.max(20, (#list + 19) // 20))
  local picked = {}
  for i = 0, want - 1 do picked[#picked + 1] = list[i * #list // want + 1] end
  return picked
end

local function outcome(f, ...)
  local ok, got = pcall(f, ...)
  return ok and got or "raises " .. tostring(got)
end

-- nil when both give the same, else what differs
local function differ(what, a, b)
  if a == b then return end
  local at = 1
  while a:byte(at) == b:byte(at) do at = at + 1 end
  return ("%s: first differing offset %d of %d and %d bytes"):format(what, at - 1, #a, #b)
end

-- the .phc of a project's text, by the old lua then the old phc.c, and by coo
local function lua(text) return outcome(function() return old.tophc(bake.bake(json.decode(text))) end) end
local function zig(text) return outcome(function() return coo.editor.phc(coo.editor.doc(text)) end) end
-- the base bpm of a project as bits, by the old lua and by coo
local function bits(f) return outcome(function() return ("%a"):format(f()) end) end
local function luaBase(text) return bits(function() return bake.baseBpm(json.decode(text)) end) end
local function zigBase(text) return bits(function() return coo.editor.baseBpm(coo.editor.doc(text)) end) end

-- a tree by value: lua writes block areas in its hash order and %.17g, the ts and coo in the project's order and
-- shortest (parity/DISAGREEMENTS.md)
local function equal(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return a == b end
  for k, v in pairs(a) do
    if not equal(v, b[k]) then return false end
  end
  for k in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end

-- nil when the two .phc differ only by how their block areas are written
local function blocks(id, a, b)
  local found = differ(id, a, b)
  if not found or a:sub(1, 7) == "raises " or b:sub(1, 7) == "raises " then return found end
  local x, y = old.phc(a), old.phc(b)
  local cut, cut2 = x:find(',"blockAreaList":', 1, true), y:find(',"blockAreaList":', 1, true)
  if not cut or cut ~= cut2 or x:sub(1, cut) ~= y:sub(1, cut) then return found end
  if not equal(json.decode("{" .. x:sub(cut + 1)), json.decode("{" .. y:sub(cut + 1))) then return found end
end

local failed = false
local function report(class, same, different, skipped, notes)
  print(("%s: %d same, %d different, %d skipped"):format(class, same, different, skipped))
  if different > 0 then
    failed = true
    host.write(OUT .. class .. ".txt", table.concat(notes, "\n") .. "\n")
  end
end

-- the projects ----------------------------------------------------------------------------------------------------

-- the comparisons are the same while coo makes the same files: refs keep what it made that compared the same. the
-- script is among the sources as its edits make the rounds
local refs = dofile("parity/ref.lua")(nil, { "parity/editor-bake.lua" })

local altale = assert(host.read(PROJECT))
local altaleZig = zig(altale)
local found = refs:check(refs:key("altale", { PROJECT }), coo.sha256(altaleZig), function()
  return differ("altale", lua(altale), altaleZig)
end)
report("altale", found and 0 or 1, found and 1 or 0, 0, { found })

local ids = pcall(host.list, PROJECTS) and host.list(PROJECTS) or {}
local same, different, notes = 0, 0, {}
for _, id in ipairs(sample(ids)) do
  local path = PROJECTS .. "/" .. id .. "/project.json"
  local text = assert(host.read(path))
  local file, base = zig(text), zigBase(text)
  local diff = refs:check(refs:key(id, { path }), coo.sha256(file .. "\0" .. base), function()
    return blocks(id, lua(text), file) or differ(id .. " baseBpm", luaBase(text), base)
  end)
  if diff then different, notes[#notes + 1] = different + 1, diff else same = same + 1 end
end
report("official", same, different, 0, notes)

-- the cache -------------------------------------------------------------------------------------------------------

local TRACKS = { "x", "y", "rotate", "alpha", "speed" }
local TPB = 10080
local p = json.decode(altale)
local count = 0

local function before(a, b)
  local x, y = a.beat or a.start, b.beat or b.start
  if x ~= y then return x < y end
  return a.id < b.id
end

local function pick(list) return list[math.random(1, #list)] end
local function fresh()
  count = count + 1
  return ("edit%04d"):format(count)
end

-- a line holding something of kind, else nil
local function lineWith(kind)
  local lines = {}
  for _, line in ipairs(p.lines) do
    if #line[kind] > 0 then lines[#lines + 1] = line end
  end
  return #lines > 0 and pick(lines) or nil
end

-- one random edit of p in place, as the editor makes them: the ids of the lines it changed
local EDITS = {
  function() -- move a note
    local line = lineWith("notes")
    local n = pick(line.notes)
    n.beat = math.max(0, n.beat + math.random(-16, 16) * 315)
    table.sort(line.notes, before)
    return { line.id }
  end,
  function() -- a note's x, speed, side or type
    local line = lineWith("notes")
    local n = pick(line.notes)
    local what = math.random(1, 4)
    if what == 1 then n.x = math.random(-1000, 1000) / 1000
    elseif what == 2 then n.speed = math.random(5, 30) / 10
    elseif what == 3 then n.above = not n.above
    else
      n.type = math.random(1, 4)
      n.hold = n.type == 3 and math.random(1, 32) * 315 or 0
    end
    return { line.id }
  end,
  function() -- add a note
    local line = pick(p.lines)
    local kind = math.random(1, 4)
    line.notes[#line.notes + 1] = { id = fresh(), type = kind, beat = math.random(0, 200) * 1260,
      hold = kind == 3 and math.random(1, 32) * 315 or 0, x = math.random(-1000, 1000) / 1000,
      above = math.random() < 0.7, speed = 1 }
    table.sort(line.notes, before)
    return { line.id }
  end,
  function() -- remove a note
    local line = lineWith("notes")
    table.remove(line.notes, math.random(1, #line.notes))
    return { line.id }
  end,
  function() -- an event's values or easing
    local track = pick(TRACKS)
    local line = lineWith(track)
    if not line then return {} end
    local ev = pick(line[track])
    local what = math.random(1, 3)
    local scale = track == "rotate" and 360 or 1
    if what == 1 then ev.from = math.random(-1000, 1000) / 1000 * scale
    elseif what == 2 then ev.to = math.random(-1000, 1000) / 1000 * scale
    else ev.ease = math.random(1, 29) end
    return { line.id }
  end,
  function() -- move an event
    local track = pick(TRACKS)
    local line = lineWith(track)
    if not line then return {} end
    local ev = pick(line[track])
    local delta = math.random(-8, 8) * 630
    ev.start, ev["end"] = math.max(0, ev.start + delta), math.max(0, ev.start + delta) + (ev["end"] - ev.start)
    table.sort(line[track], before)
    return { line.id }
  end,
  function() -- add an event
    local track = pick(TRACKS)
    local line = pick(p.lines)
    local start = math.random(0, 200) * 1260
    local scale = track == "rotate" and 360 or 1
    line[track][#line[track] + 1] = { id = fresh(), start = start, ["end"] = start + math.random(1, 16) * 630,
      from = math.random(0, 1000) / 1000 * scale, to = math.random(0, 1000) / 1000 * scale, ease = math.random(1, 29) }
    table.sort(line[track], before)
    return { line.id }
  end,
  function() -- add or change a bpm: every line bakes again
    if math.random() < 0.5 then
      p.bpm[#p.bpm + 1] = { id = fresh(), beat = math.random(1, 200) * TPB, bpm = math.random(60, 240) }
      table.sort(p.bpm, before)
    else
      pick(p.bpm).bpm = math.random(600, 2400) / 10
    end
    return {}
  end,
  function() -- the offset
    p.offset = math.random(-500, 500) / 1000
    return {}
  end,
}

-- the ops taking a coo document to p: a put of everything p holds, a del of what it lost. puts that change nothing
-- leave their lines clean, so the binding's own forget decides what bakes again
local function sync(z)
  local ops, kept = {}, {}
  if z.offset ~= p.offset then ops[#ops + 1] = { op = "set", id = "root", k = "offset", v = p.offset } end
  for _, b in ipairs(p.bpm) do
    ops[#ops + 1], kept[b.id] = { op = "put", list = "bpm", v = b }, true
  end
  for _, line in ipairs(p.lines) do
    for _, list in ipairs({ "notes", "x", "y", "rotate", "alpha", "speed" }) do
      for _, o in ipairs(line[list]) do
        ops[#ops + 1], kept[o.id] = { op = "put", list = list, ["in"] = line.id, v = o }, true
      end
    end
  end
  for _, b in ipairs(z.bpm) do
    if not kept[b.id] then ops[#ops + 1] = { op = "del", id = b.id } end
  end
  for _, line in ipairs(z.lines) do
    for _, list in ipairs({ "notes", "x", "y", "rotate", "alpha", "speed" }) do
      for _, o in ipairs(line[list]) do
        if not kept[o.id] then ops[#ops + 1] = { op = "del", id = o.id } end
      end
    end
  end
  coo.editor.apply(z, ops)
end

local z = coo.editor.doc(json.encode(p))
local rounds = all and 2000 or 200
same, different, notes = 0, 0, {}
local text = json.encode(p)
assert(coo.editor.phc(z))
assert(bake.bake(p))
for round = 1, rounds do
  local dirty = EDITS[math.random(1, #EDITS)]()
  local set = {}
  for _, id in ipairs(dirty) do set[id] = true end
  text = json.encode(p)
  bake.forget(set)
  local cachedZig = outcome(function()
    sync(z)
    return coo.editor.phc(z)
  end)
  local freshZig = zig(text)
  local zigBpm = bits(function() return coo.editor.baseBpm(z) end)
  local key = refs:key("round " .. round, { PROJECT })
  local diff = refs:check(key, coo.sha256(table.concat({ freshZig, cachedZig, zigBpm }, "\0")), function()
    local cachedLua = outcome(bake.bake, p)
    local freshLua = outcome(bake.bake, json.decode(text))
    return differ(round .. " lua cached", freshLua, cachedLua)
      or differ(round .. " zig fresh", outcome(old.tophc, freshLua), freshZig)
      or differ(round .. " zig cached", freshZig, cachedZig)
      or differ(round .. " baseBpm", bits(function() return bake.baseBpm(p) end), zigBpm)
  end)
  if diff then different, notes[#notes + 1] = different + 1, diff else same = same + 1 end
end
report("cache", same, different, 0, notes)
refs:report()

os.exit(failed and 1 or 0)
