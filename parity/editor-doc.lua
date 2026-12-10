-- the editor's document and time against model.lua, from coo/: zig-out/bin/plua parity/editor-doc.lua [--sample|--all]
-- altale's project read by net.lua and by coo (the mirrors the same, and coo's own writing of it read back the same),
-- then tempo, secOf, tickOf, snap and gridOf by bits on seeded inputs over 5 bpm lists (10,000, 200,000 with --all).
-- --goldens prints the table of src/editor/json.zig's test

dofile("parity/stubs.lua")
local model = require("model")

local OUT = "parity/out/editor-doc/"
local PROJECT = "../fan-charts/altale/project.json"
local count = arg[1] == "--all" and 200000 or 10000
math.randomseed(20261210)

-- a float's bits, an integer as the float it is. every NaN is the same one
local function bits(n)
  if n ~= n then return "nan" end
  return ("%016x"):format(string.unpack("<I8", string.pack("<d", n * 1.0)))
end

-- nil when a and b are the same tree, else where they first differ. numbers by value: the document holds floats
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

local failed = false
local function report(class, same, different, notes)
  print(("%s: %d same, %d different, 0 skipped"):format(class, same, different))
  if different > 0 then
    failed = true
    host.write(OUT .. class .. ".txt", table.concat(notes, "\n") .. "\n")
  end
end

-- the document ----------------------------------------------------------------------------------------------------

local text = assert(host.read(PROJECT))
local mirror = phigrospp.json.decode(text)
for _, class in ipairs({
  { "doc", function() return coo.editor.doc(text) end },
  { "write", function() return phigrospp.json.decode(coo.editor.json(coo.editor.doc(text))) end },
}) do
  local ok, tree = pcall(class[2])
  local found = not ok and "zig raises " .. tostring(tree) or differ(mirror, tree, "")
  report(class[1], found and 0 or 1, found and 1 or 0, { found })
end

-- time ------------------------------------------------------------------------------------------------------------

local TPB = model.TPB

local function drawn(n, bpmOf)
  local list, beat = {}, math.random(0, 4) * TPB
  for i = 1, n do
    list[i] = { beat = beat, bpm = bpmOf() }
    beat = beat + math.random(1, 64) * 315
  end
  return list
end

local LISTS = {
  { { beat = 0, bpm = 120 } },
  mirror.bpm,
  { { beat = 5040, bpm = 0.001 }, { beat = 10080, bpm = 1e6 }, { beat = 10080.5, bpm = 33.333 } },
  drawn(12, function() return math.random(30, 400) end),
  drawn(50, function() return 30 + math.random() * 370 end),
}

local SPECIAL = { 0, -0.0, 1 / 0, -1 / 0, 0 / 0, 1e300, -1e300, 2 ^ 53, 0.5, -0.5 }
local DIVISORS = { 1, 2, 3, 4, 6, 8, 12, 16, 5, 7, 24, 32, 0.5, 0, -4 }

-- ticks as the editor has them (whole, lua integers), then floats, then what no editor gives
local function tick()
  local kind = math.random(20)
  if kind <= 9 then return math.random(-TPB, 400 * TPB) end
  if kind <= 12 then return math.random(-4, 1600) * (TPB // DIVISORS[math.random(8)]) end
  if kind <= 15 then return math.random(-TPB, 400 * TPB) * 1.0 end
  if kind <= 18 then return (math.random() - 0.01) * 400 * TPB end
  if kind == 19 then return (math.random() - 0.5) * 1e15 end
  return SPECIAL[math.random(#SPECIAL)]
end

local function sec()
  local kind = math.random(20)
  if kind <= 17 then return (math.random() - 0.01) * 300 end
  if kind <= 19 then return math.random(-2, 300) end
  return SPECIAL[math.random(#SPECIAL)]
end

local sets = {}
do
  local same, different, notes = 0, 0, {}
  for i, list in ipairs(LISTS) do
    local old, new = model.tempo(list), coo.editor.tempo(list)
    sets[i] = { old = old, new = new }
    local found = #old ~= #new and "lengths" or differ(old, new, "")
    if found then
      different = different + 1
      notes[#notes + 1] = ("list %d%s"):format(i, found)
    else
      same = same + 1
    end
  end
  report("tempo", same, different, notes)
end

local function compare(class, each)
  local same, different, notes = 0, 0, {}
  for _ = 1, count do
    local old, new, what = each()
    if bits(old) == bits(new) then
      same = same + 1
    else
      different = different + 1
      if #notes < 100 then notes[#notes + 1] = ("%s: lua %a, zig %a"):format(what, old, new) end
    end
  end
  report(class, same, different, notes)
end

if arg[1] == "--goldens" then
  local marks = sets[2].old
  for _ = 1, 20 do
    local t = math.random(2) == 1 and math.random(-TPB, 420 * TPB) or (math.random() - 0.01) * 420 * TPB
    local s = model.secOf(marks, t)
    print(("    .{ 0x%s, 0x%s, 0x%s },"):format(bits(t), bits(s), bits(model.tickOf(marks, s))))
  end
  os.exit(0)
end

compare("secOf", function()
  local i, t = math.random(#LISTS), tick()
  return model.secOf(sets[i].old, t), coo.editor.secOf(sets[i].new, t), ("list %d tick %a"):format(i, t)
end)
compare("tickOf", function()
  local i, s = math.random(#LISTS), sec()
  return model.tickOf(sets[i].old, s), coo.editor.tickOf(sets[i].new, s), ("list %d sec %a"):format(i, s)
end)
compare("snap", function()
  local t, d = tick(), DIVISORS[math.random(#DIVISORS)]
  return model.snap(t, d), coo.editor.snap(t, d), ("tick %a divisor %a"):format(t, d)
end)
compare("gridOf", function()
  local t = tick()
  return model.gridOf(t), coo.editor.gridOf(t), ("tick %a"):format(t)
end)

os.exit(failed and 1 or 0)
