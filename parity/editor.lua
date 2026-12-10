-- the editor's ops and session against model.lua and session.lua, from coo/: zig-out/bin/plua parity/editor.lua
-- [--sample|--all|--fixture]. altale's project goes through seeded steps (previews, cancels, commits, undos, redos,
-- remote batches, selections, ops applied outside the session) on the old lua and on coo: after each one the documents,
-- the inverse ops, the dirty lines, what changed and heard were given, and coo's change log replayed on a mirror agree.
-- --fixture writes fixtures/editor/steps.json: 300 steps of history only, and the document they end on

dofile("parity/stubs.lua")
local model = require("model")
local newSession = require("session")
local json = phigrospp.json

local OUT = "parity/out/editor/"
local PROJECT = "fixtures/editor/altale.json"
local FIXTURE = "fixtures/editor/steps.json"
local mode = arg[1] or "--sample"
local COUNT = mode == "--all" and 30000 or mode == "--fixture" and 300 or 3000
math.randomseed(20261211)

local CHILDREN, TRACKS, TPB = model.CHILDREN, model.TRACKS, model.TPB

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

local function set(list)
  local out = {}
  for _, id in ipairs(list) do out[id] = true end
  return out
end

local function copy(t)
  if type(t) ~= "table" then return t end
  local o = {}
  for k, v in pairs(t) do o[k] = copy(v) end
  return o
end

-- the mirror: coo's change log replayed on plain tables, values filled from the document by id -----------------------

local mirror

local function listAt(c)
  if c.list == "bpm" or c.list == "lines" then return mirror[c.list] end
  return mirror.lines[c.line][c.list]
end

-- nil when the log replays, else what went wrong
local function replay(changes, final)
  local limbo, marked = {}, {}
  for i, c in ipairs(changes) do
    if c.what == "reset" then
      mirror = copy(final)
      return
    elseif c.what == "remove" then
      local o = table.remove(listAt(c), c.index)
      if not o or o.id ~= c.id then return ("change %d removes %s, not %s"):format(i, o and o.id, c.id) end
      limbo[c.id] = o
    elseif c.what == "insert" then
      local o = limbo[c.id] or { id = c.id }
      if c.list == "lines" and not o.notes then
        for _, list in ipairs(CHILDREN) do o[list] = {} end
      end
      table.insert(listAt(c), c.index, o)
      marked[o] = true
    elseif c.what == "set" then
      local o = listAt(c)[c.index]
      if not o or o.id ~= c.id then return ("change %d sets %s, not %s"):format(i, o and o.id, c.id) end
      marked[o] = true
    elseif c.what == "meta" then
      mirror.meta[c.k] = copy(final.meta[c.k])
    else
      mirror[c.k] = copy(final[c.k])
    end
  end
  local byId = {}
  for _, b in ipairs(final.bpm) do byId[b.id] = b end
  for _, line in ipairs(final.lines) do
    byId[line.id] = line
    for _, list in ipairs(CHILDREN) do
      for _, o in ipairs(line[list]) do byId[o.id] = o end
    end
  end
  for o in pairs(marked) do
    local f = byId[o.id] or {}
    for k, v in pairs(o) do
      if type(v) ~= "table" and f[k] == nil then o[k] = nil end
    end
    for k, v in pairs(f) do
      if type(v) ~= "table" then o[k] = v end
    end
  end
end

-- random ops ------------------------------------------------------------------------------------------------------

local text = assert(host.read(PROJECT))
local doc = json.decode(text)
local count = 0

local function fresh()
  count = count + 1
  return ("gen%05d"):format(count)
end

local function pick(list) return list[math.random(#list)] end

-- what the document holds, by kind. a put over an object keeps its kind: a set the history holds for it would
-- break the lua's document, which coo refuses (DISAGREEMENTS.md)
local function objects()
  local held = { bpm = {}, lines = {}, children = {}, notes = {}, events = {} }
  for _, b in ipairs(doc.bpm) do held.bpm[#held.bpm + 1] = b end
  for _, line in ipairs(doc.lines) do
    held.lines[#held.lines + 1] = line
    for _, list in ipairs(CHILDREN) do
      local kind = list == "notes" and held.notes or held.events
      for _, o in ipairs(line[list]) do
        held.children[#held.children + 1] = { list = list, ["in"] = line.id, o = o }
        kind[#kind + 1] = o
      end
    end
  end
  return held
end

-- ticks as the editor makes them, often on another object's
local function tick(held)
  local kind = math.random(10)
  if kind <= 3 and #held.children > 0 then
    local o = pick(held.children).o
    return o.beat or o.start
  end
  if kind <= 8 then return math.random(0, 64 * 32) * 315 end
  return math.random(0, 200 * TPB)
end

local function real() return math.random(-3000, 3000) / 1000 end

-- an id of a kind or a fresh one
local function idOf(objects, chance)
  if #objects > 0 and math.random() < chance then
    local o = pick(objects)
    return (o.o or o).id
  end
  return fresh()
end

local function lineOf(held)
  if #held.lines == 0 or math.random(30) == 1 then return fresh() end
  return pick(held.lines).id
end

local function note(held, id)
  return { id = id, type = math.random(4), beat = tick(held), hold = math.random(3) == 1 and math.random(1, 8) * 315 or 0,
    x = real(), above = math.random(2) == 1, speed = math.random(1, 20) / 10 }
end

local function event(held, id)
  local start = tick(held)
  return { id = id, start = start, ["end"] = start + math.random(0, 16) * 315, from = real(), to = real(),
    ease = math.random(1, 29) }
end

local VALUES = {
  type = function() return math.random(4) end,
  beat = tick, start = tick, ["end"] = tick,
  hold = function() return math.random(0, 8) * 315 end,
  x = real, from = real, to = real, speed = function() return math.random(1, 20) / 10 end,
  above = function() return math.random(2) == 1 end,
  ease = function() return math.random(1, 29) end,
  bpm = function() return math.random(60, 240) end,
  z = function() return math.random(-5, 5) end,
}
local KEYS = {
  bpm = { "beat", "bpm" },
  lines = { "z" },
  notes = { "type", "beat", "hold", "x", "above", "speed" },
  event = { "start", "end", "from", "to", "ease" },
}

local LEVELS = { "EZ", "HD", "IN", "AT", "SP" }
local META = {
  title = function() return "title " .. math.random(100) end,
  composer = function() return "composer" end,
  level = function() return pick(LEVELS) end,
  difficulty = function() return math.random(0, 160) / 10 end,
  bar = function() return math.random(1, 8) end,
  cover = function() return math.random(2) == 1 and "cover" .. math.random(9) or nil end,
  audio = function()
    if math.random(2) == 1 then return nil end
    return { hash = "h" .. math.random(9), size = math.random(1, 1e6), type = "audio/ogg" }
  end,
}
local META_KEYS = {}
for k in pairs(META) do META_KEYS[#META_KEYS + 1] = k end
table.sort(META_KEYS)

-- one op. whole is true where the root's meta and blocks may be set too (outside a gesture, which holds its ops)
local function op(held, whole)
  local kind = math.random(100)
  if kind <= 22 then
    return { op = "put", list = "notes", ["in"] = lineOf(held), v = note(held, idOf(held.notes, 0.6)) }
  elseif kind <= 34 then
    return { op = "put", list = pick(TRACKS), ["in"] = lineOf(held), v = event(held, idOf(held.events, 0.6)) }
  elseif kind <= 38 then
    return { op = "put", list = "bpm", v = { id = idOf(held.bpm, 0.5), beat = tick(held), bpm = VALUES.bpm() } }
  elseif kind <= 42 then
    return { op = "put", list = "lines", v = { id = idOf(held.lines, 0.6), z = VALUES.z() } }
  elseif kind <= 56 then
    local roll = math.random(20)
    local id = roll == 1 and fresh() or roll == 2 and "meta" or roll <= 4 and idOf(held.lines, 1)
      or roll == 5 and idOf(held.bpm, 1) or idOf(held.children, 1)
    return { op = "del", id = id }
  elseif kind <= 90 then
    local roll = math.random(20)
    if roll == 1 then return { op = "set", id = fresh(), k = "x", v = 1 } end
    local list, o
    if roll <= 3 and #held.lines > 0 then
      list, o = "lines", pick(held.lines)
    elseif roll == 4 and #held.bpm > 0 then
      list, o = "bpm", pick(held.bpm)
    elseif #held.children > 0 then
      local child = pick(held.children)
      list, o = child.list == "notes" and "notes" or "event", child.o
    else
      return { op = "set", id = "root", k = "offset", v = real() }
    end
    local k = pick(KEYS[list])
    return { op = "set", id = o.id, k = k, v = VALUES[k](held) }
  elseif kind <= 96 then
    local k = pick(META_KEYS)
    return { op = "set", id = "meta", k = k, v = META[k]() }
  elseif kind <= 98 or not whole then
    return { op = "set", id = "root", k = "offset", v = real() }
  elseif math.random(2) == 1 then
    local meta = {}
    for _, k in ipairs(META_KEYS) do meta[k] = META[k]() end
    meta.charter, meta.illustrator = "c", "i"
    return { op = "set", id = "root", k = "meta", v = meta }
  else
    local blocks = math.random(3) > 1 and json.list({ { kind = math.random(3), at = { 1, 2.5 } } }) or nil
    return { op = "set", id = "root", k = "blocks", v = blocks }
  end
end

local function batch(whole)
  local held, ops = objects(), json.list()
  for i = 1, math.random(1, 6) do ops[i] = op(held, whole) end
  return ops
end

-- what coo refuses and the lua would break on, after ops it takes (none deleting what the broken op names)
local function broken()
  local held = objects()
  local ops = batch(true)
  local roll = math.random(5)
  local wrong, keep = nil, {}
  if roll == 1 and #held.children > 0 then
    local child = pick(held.children)
    keep = { [child.o.id] = true, [child["in"]] = true }
    wrong = { op = "set", id = child.o.id, k = "z", v = 1 }
  elseif roll == 2 and #held.lines > 0 then
    local id = pick(held.lines).id
    keep = { [id] = true, [held.lines[1].id] = true }
    wrong = { op = "put", list = "notes", ["in"] = held.lines[1].id, v = note(held, id) }
  elseif roll == 3 then
    wrong = { op = "set", id = "meta", k = "level", v = "XX" }
  elseif roll == 4 then
    wrong = { op = "put", list = "notes", v = note(held, fresh()) }
  else
    wrong = { op = "set", id = "root", k = "lines", v = 1 }
  end
  local out = json.list()
  for _, o in ipairs(ops) do
    if not (o.op == "del" and keep[o.id]) then out[#out + 1] = o end
  end
  out[#out + 1] = wrong
  return out
end

-- the two sessions --------------------------------------------------------------------------------------------------

local calls, heard, last = {}, {}, {}
local S = newSession(doc, function(dirty) calls[#calls + 1] = dirty end, function(ops) heard[#heard + 1] = ops end)
local Z = coo.editor_session(text)
mirror = json.decode(Z:json())

-- the steps: each draws its arguments, runs on both sides and gives what to compare beside the documents
local STEPS = {
  { 30, "preview", function()
    local ops = batch(false)
    last.ops = json.encode(ops)
    S.preview(ops)
    Z:preview(last.ops)
  end },
  { 8, "commit", function()
    S.commit()
    Z:commit()
  end },
  { 5, "commit ops", function()
    local ops = batch(false)
    last.ops = json.encode(ops)
    S.commit(ops)
    Z:commit(last.ops)
  end },
  { 8, "cancel", function()
    S.cancel()
    Z:cancel()
  end },
  { 12, "undo", function()
    S.undo()
    Z:undo()
  end },
  { 8, "redo", function()
    S.redo()
    Z:redo()
  end },
  { 12, "remote", function()
    local ops = batch(not S.busy())
    S.remote(ops)
    Z:remote(json.encode(ops))
  end },
  { 5, "select", function()
    local held = objects()
    local ids = {}
    for i = 1, math.random(0, 5) do ids[i] = idOf(held.children, 0.9) end
    local line = math.random(3) > 1 and lineOf(held) or nil
    last.ids, last.line = json.list(ids), line
    S.select(ids, line)
    Z:select(ids, line)
  end },
  { 8, "apply", function()
    if S.busy() then return { quiet = true } end
    local ops = batch(true)
    local inv, dirty = model.apply(doc, ops)
    local zinv, zdirty, changes = Z:apply(json.encode(ops))
    return { inv = { inv, json.decode(zinv) }, dirty = { dirty, set(zdirty) }, changes = changes }
  end },
  { 2, "refused", function()
    if S.busy() then return { quiet = true } end
    local before = Z:json()
    if pcall(Z.remote, Z, json.encode(broken())) then return { failed = "zig takes a broken batch" } end
    if Z:json() ~= before then return { failed = "a refused batch changed the document" } end
    return { quiet = true }
  end },
}

-- the gestures of edit.lua against coo's: new ids from one counter on both sides, the ops (and what else a gesture
-- gives) compared, then previewed. copy and notesIn change nothing and stay out of the fixture

local made = 0
function model.newId()
  local n, text = made, ""
  made = made + 1
  repeat
    text = ("0123456789abcdefghijklmnopqrstuvwxyz"):sub(n % 36 + 1, n % 36 + 1) .. text
    n = n // 36
  until n == 0
  return "edit" .. ("0"):rep(4 - #text) .. text
end
local edit = require("edit")

-- ids of notes and events mostly, of lines and of nothing sometimes, twice sometimes
local function selection(held)
  local ids = {}
  for i = 1, math.random(0, 6) do
    local roll = math.random(12)
    ids[i] = roll == 1 and fresh() or roll == 2 and #held.lines > 0 and pick(held.lines).id
      or roll == 3 and ids[1] or idOf(held.children, 1)
  end
  return ids
end

-- each draws its arguments from the document: the lua's call, coo's arguments, and how what else they give compares
local GESTURES = {
  { "placeNote", function(held)
    if #held.lines == 0 then return end
    local line, n = pick(held.lines).id, note(held)
    local hold = math.random(2) == 1 and math.random(-2, 8) * 315 or nil
    local id = math.random(4) == 1 and idOf(held.notes, 0.5) or nil
    return function() return edit.placeNote(doc, line, { type = n.type, beat = n.beat, x = n.x, above = n.above,
      hold = hold, id = id }) end, table.pack(line, n.type, n.beat, n.x, n.above, hold, id)
  end },
  { "setHold", function(held)
    local id, hold = idOf(held.children, 0.9), math.random(-2, 10) * 315
    return function() return edit.setHold(doc, id, hold) end, table.pack(id, hold)
  end },
  { "move", function(held)
    local ids = selection(held)
    local dTick = math.random(2) == 1 and math.random(-64, 64) * 315 or math.random(-20 * TPB, 20 * TPB)
    local dx = math.random(3) == 1 and 0 or real() / 3
    return function() return edit.move(doc, ids, dTick, dx) end, table.pack(ids, dTick, dx)
  end },
  { "flipSide", function(held)
    local ids = selection(held)
    return function() return edit.flipSide(doc, ids) end, table.pack(ids)
  end },
  { "mirror", function(held)
    local ids = selection(held)
    return function() return edit.mirror(doc, ids) end, table.pack(ids)
  end },
  { "setSpeed", function(held)
    local ids, speed = selection(held), VALUES.speed()
    return function() return edit.setSpeed(doc, ids, speed) end, table.pack(ids, speed)
  end },
  { "setType", function(held)
    local ids, kind = selection(held), VALUES.type()
    return function() return edit.setType(doc, ids, kind) end, table.pack(ids, kind)
  end },
  { "remove", function(held)
    local ids = selection(held)
    return function() return edit.remove(doc, ids) end, table.pack(ids)
  end },
  { "paste", function(held)
    local ids, at, line = selection(held), tick(held), lineOf(held)
    return function() return edit.paste(doc, edit.copy(doc, ids), at, line) end, table.pack(ids, at, line)
  end },
  { "addLine", function()
    return function() return edit.addLine(doc) end, table.pack()
  end },
  { "copy", quiet = true, function(held)
    local ids = selection(held)
    local clip = edit.copy(doc, ids)
    local items = {}
    for i, item in ipairs(clip.items) do
      local v = copy(item.v)
      v.id = nil
      items[i] = { list = item.list, line = item.line, v = v }
    end
    return { origin = clip.origin ~= math.huge and clip.origin or nil, items = items }, table.pack(ids), json.decode
  end },
  { "notesIn", quiet = true, function(held)
    if #held.lines == 0 then return end
    local line, t0, x0 = pick(held.lines), tick(held), real()
    local t1, x1 = t0 + math.random(-4, 64) * 315, x0 + math.random() * 2
    return edit.notesIn(line, t0, t1, x0, x1), table.pack(line.id, t0, t1, x0, x1)
  end },
}

-- a gesture previewed on both sides
local function previewed(name, draw)
  local lua, extra, args, start, text, count, zextra
  S.preview(function()
    start = made
    local call
    call, args = draw(objects())
    if call then lua, extra = call() end
    lua = json.list(copy(lua or {}))
    return lua
  end)
  Z:preview(function(z)
    if not args then return "[]" end
    text, count, zextra = coo.editor_edit(z, start, name, table.unpack(args, 1, args.n))
    return text
  end)
  last["do"], last.ops = "preview", json.encode(lua)
  if not args then return end
  local found = count ~= made and ("ids: lua made %d, zig %d"):format(made - start, count - start)
    or differ(lua, json.decode(text), "ops") or differ(extra or false, zextra or false, "gives")
  return found and { failed = found }
end

-- a gesture that changes nothing, on the document as it is
local function looked(name, draw)
  local lua, args, read = draw(objects())
  if not args then return { quiet = true } end
  local _, _, zextra = coo.editor_edit(Z, made, name, table.unpack(args, 1, args.n))
  local found = differ(lua, (read or function(x) return x end)(zextra), "gives")
  return found and { failed = found } or { quiet = true }
end

for _, g in ipairs(GESTURES) do
  local name, draw = g[1], g[2]
  if not (g.quiet and mode == "--fixture") then
    STEPS[#STEPS + 1] = { 3, name, function() return (g.quiet and looked or previewed)(name, draw) end }
  end
end

-- the history only, for the fixture
if mode == "--fixture" then
  for i = #STEPS, 1, -1 do
    local name = STEPS[i][2]
    if name == "remote" or name == "apply" or name == "refused" then table.remove(STEPS, i) end
  end
end

local total = 0
for _, s in ipairs(STEPS) do total = total + s[1] end

local function draw()
  local roll = math.random(total)
  for _, s in ipairs(STEPS) do
    roll = roll - s[1]
    if roll <= 0 then return s end
  end
end

-- running ---------------------------------------------------------------------------------------------------------

local same, different, notes = {}, {}, {}
local fixture = {}

local function check(name, extra)
  local final = json.decode(Z:json())
  local found = differ(doc, final, "doc")
  if extra and extra.failed then found = extra.failed end
  if not found and extra and extra.inv then
    found = differ(extra.inv[1], extra.inv[2], "inv") or differ(extra.dirty[1], extra.dirty[2], "dirty")
  end
  local tells, zdirty, zheard, changes = Z:report()
  if extra and (extra.changes or extra.quiet) then
    changes = extra.changes or {}
  elseif not found then
    local union = {}
    for _, d in ipairs(calls) do
      for id in pairs(d) do union[id] = true end
    end
    if (#calls > 0) ~= tells then
      found = ("changed: lua calls it %d times, zig %s"):format(#calls, tells and "tells" or "does not")
    end
    found = found or differ(union, set(zdirty), "changed")
    if #heard > 1 then found = "heard twice" end
    found = found or differ(heard[1] or false, zheard and json.decode(zheard) or false, "heard")
  end
  if not found then
    found = (S.busy() ~= Z:busy() and "busy") or (S.canUndo() ~= Z:canUndo() and "canUndo")
      or (S.canRedo() ~= Z:canRedo() and "canRedo") or (S.line ~= Z:line() and "line")
      or differ(S.selected(), Z:selected(), "selected")
  end
  found = found or replay(changes, final) or differ(mirror, final, "mirror")
  same[name], different[name] = same[name] or 0, different[name] or 0
  if found then
    different[name] = different[name] + 1
    if #notes < 100 then notes[#notes + 1] = ("step %d (%s): %s"):format(#fixture, name, found) end
    -- the two sides went apart: start them again from coo's document
    return false
  end
  same[name] = same[name] + 1
  return true
end

for _ = 1, COUNT do
  local step = draw()
  calls, heard, last = {}, {}, { ["do"] = step[2] }
  local ok, extra = pcall(step[3])
  if not ok then extra = { failed = "raises " .. tostring(extra) .. (heard[1] and " after lua heard " .. json.encode(heard[1]) or "") } end
  fixture[#fixture + 1] = last
  if not check(step[2], extra) then break end
end

local failed = false
local names = {}
for name in pairs(same) do names[#names + 1] = name end
table.sort(names)
for _, name in ipairs(names) do
  print(("%s: %d same, %d different, 0 skipped"):format(name, same[name], different[name]))
  failed = failed or different[name] > 0
end
if failed then host.write(OUT .. "altale.txt", table.concat(notes, "\n") .. "\n") end
if mode == "--fixture" and not failed then
  host.write(FIXTURE, json.encode({ steps = fixture, final = json.encode(doc) }) .. "\n")
end
os.exit(failed and 1 or 0)
