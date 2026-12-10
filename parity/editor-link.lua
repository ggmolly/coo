-- the editor link's pure parts against link.lua, from coo/: zig-out/bin/plua parity/editor-link.lua [--sample|--all|--table].
-- outcome over 6 x 6 haves, snapshot and cut of altale's project at three limits, target and off on seeded
-- transports. link.lua's statements are loaded from its own lines, so a change there shows here.
-- --table prints the outcome rows of link.zig's test

dofile("parity/stubs.lua")
local model = require("model")
local json = phigrospp.json

local LINK = "../mod/mods/editor/link.lua"
local OUT = "parity/out/editor-link/"
local PROJECT = "fixtures/editor/altale.json"
local mode = arg[1] or "--sample"
local TRANSPORTS = 1000
math.randomseed(20261210)

local source = {}
for line in io.lines(LINK) do source[#source + 1] = line end

-- lines from to to of link.lua, checked against what they should start with
local function lines(from, to, starts)
  assert(source[from]:find(starts, 1, true), LINK .. ":" .. from .. " moved")
  return table.concat(source, "\n", from, to)
end

-- outcome, cut and snapshot with TEXT replaced by limit
local function reference(limit)
  local body = lines(11, 69, "local json = phigrospp.json"):gsub("local TEXT = 12000", "local TEXT = " .. limit, 1)
  return assert(load("local model = ...\n" .. body .. "\nreturn outcome, cut, snapshot", "=link.lua"))(model)
end

local follow = assert(load(lines(19, 19, "local JUMP, DRIFT") .. [[

return function(transport, nowMs, at)
  local function gameNow() return nowMs end
  local seeked = false
  local clock = { now = function() return at end, seek = function() seeked = true end }
]] .. lines(145, 147, "local target = transport.playing") .. "\n  return target, seeked\nend", "=link.lua"))()

local outcome, cut, snapshot = reference(12000)

-- comparing ----------------------------------------------------------------------------------------------------------

local function bits(n)
  return ("%016x"):format(string.unpack("<I8", string.pack("<d", n * 1.0)))
end

-- nil when a and b are the same tree, else where they first differ. numbers by value
local function differ(a, b, path)
  if type(a) ~= type(b) then return path .. ": " .. type(a) .. " against " .. type(b) end
  if type(a) == "number" then
    if bits(a) ~= bits(b) then return ("%s: %s against %s"):format(path, ("%a"):format(a), ("%a"):format(b)) end
  elseif type(a) ~= "table" then
    if a ~= b then return ("%s: %q against %q"):format(path, tostring(a), tostring(b)) end
  else
    for key, value in pairs(a) do
      local found = differ(value, b[key], path .. "." .. tostring(key))
      if found then return found end
    end
    for key in pairs(b) do
      if a[key] == nil then return path .. "." .. tostring(key) .. ": only in zig" end
    end
  end
end

local counts, order, notes = {}, {}, {}
local function count(class, problem, name)
  if not counts[class] then
    counts[class] = { same = 0, different = 0 }
    order[#order + 1] = class
  end
  local c = counts[class]
  if problem then
    c.different = c.different + 1
    notes[#notes + 1] = ("%s %s: %s"):format(class, name, problem)
  else
    c.same = c.same + 1
  end
end

-- outcome --------------------------------------------------------------------------------------------------------------

local HAVES = {
  { id = "", name = "", edited = 0, count = 0, n = 0, dirty = false, ahead = 0 },
  { id = "a", name = "A", edited = 1, count = 3, n = 4, dirty = false, ahead = 0 },
  { id = "a", name = "A", edited = 2, count = 3, n = 4, dirty = true, ahead = 0 },
  { id = "a", name = "A", edited = 3, count = 3, n = 4, dirty = true, ahead = 2 },
  { id = "a", name = "A", edited = 4, count = 3, n = 7, dirty = true, ahead = 0 },
  { id = "b", name = "B", edited = 5, count = 1, n = 2, dirty = false, ahead = 0 },
}

local rows = {}
for g, game in ipairs(HAVES) do
  for w, window in ipairs(HAVES) do
    local o, side = outcome(game, window)
    local what, by = coo.editor.outcome(game, window)
    -- link.zig's own table: ask's project or version is the ids' to tell
    local want = side
    if o == "ask" then want = nil end
    local problem
    if o ~= what or side ~= by then
      problem = ("lua %s %s, zig %s %s"):format(o, tostring(side), what, tostring(by))
    end
    count("outcome", problem, g .. "x" .. w)
    rows[#rows + 1] = ("    .{ .what = .%s, .side = .%s },"):format(o, want or "none")
  end
end

if mode == "--table" then
  print(table.concat(rows, "\n"))
  return
end

-- snapshot and cut ---------------------------------------------------------------------------------------------------

local text = assert(host.read(PROJECT))
local doc = json.decode(text)
local zdoc = coo.editor.doc(text)
local mine = snapshot(doc)

-- the root's sets by key: lua gives them in pairs order
local function split(ops)
  local root, rest = {}, {}
  for _, op in ipairs(ops) do
    if op.op == "set" and op.id == "root" then root[op.k] = op else rest[#rest + 1] = op end
  end
  return root, rest
end

for _, limit in ipairs({ 12000, 1000, 200 }) do
  local parts = coo.editor.snapshot(zdoc, limit)
  local theirs = {}
  for _, part in ipairs(parts) do
    for _, op in ipairs(part) do theirs[#theirs + 1] = op end
  end
  if limit == 12000 then
    local a, b = split(mine)
    local c, d = split(theirs)
    count("snapshot", differ(a, c, "root") or differ(b, d, "ops"), "altale")
  end
  local _, lcut = reference(limit)
  -- in coo's order: lua's pairs gives the root's sets in any order
  local luaParts = lcut(theirs)
  -- the parts' sizes, joined, and each within the limit but for an op alone
  local joined, problem = {}, nil
  if #luaParts ~= #parts then problem = ("lua %d parts, zig %d"):format(#luaParts, #parts) end
  for k, ops in ipairs(parts) do
    local size = 0
    for _, op in ipairs(ops) do size = size + #json.encode(op) + 1 end
    if not problem and #ops ~= #luaParts[k] then
      problem = ("part %d: lua %d ops, zig %d"):format(k, #luaParts[k], #ops)
    end
    if not problem and size > limit and #ops > 1 then
      problem = ("part %d: %d bytes over %d"):format(k, size, limit)
    end
    for _, op in ipairs(ops) do joined[#joined + 1] = op end
  end
  count("cut", problem or differ(theirs, joined, "joined"), "altale at " .. limit)
end

-- target and off -----------------------------------------------------------------------------------------------------

local RATES = { 0.5, 0.75, 1, 1.25, 1.5, 2 }
for i = 1, TRANSPORTS do
  local tr = {
    v = math.random(0, 100),
    playing = math.random() < 0.7,
    at = math.random() * 300,
    time = math.random() * 1e7,
    rate = i % 2 == 0 and RATES[math.random(#RATES)] or math.random() * 3,
  }
  local now = tr.time + math.random() * 5000
  local lt = follow(tr, now, 0)
  local clock = lt + (math.random() - 0.5) * (math.random() < 0.5 and 1 or 0.004)
  local _, seeked = follow(tr, now, clock)
  local zt, zoff = coo.editor.target(tr, now), coo.editor.off(tr, clock, now)
  local problem
  if bits(lt) ~= bits(zt) then
    problem = ("target lua %a, zig %a"):format(lt, zt)
  elseif seeked ~= zoff then
    problem = ("off lua %s, zig %s"):format(tostring(seeked), tostring(zoff))
  end
  count("transport", problem, tostring(i))
end

local failed = #notes > 0
for _, class in ipairs(order) do
  print(("%s: %d same, %d different, 0 skipped"):format(class, counts[class].same, counts[class].different))
end
if failed then
  host.write(OUT .. "link.txt", table.concat(notes, "\n") .. "\n")
  os.exit(1)
end
