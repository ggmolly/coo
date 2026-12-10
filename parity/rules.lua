-- rules against modifiers.lua, from coo/: zig-out/bin/plua parity/rules.lua [--sample|--all] (the same run: it takes
-- seconds). ratio and total of 5 scores for the 512 subsets of the 9 bits, random and lanes for 1000 seeds, and list.
-- writes the lua rows of fixtures/rules/golden.json, keeping the rows of parity/rules.ts

dofile("parity/stubs.lua")
dofile("../mod/phigrospp/lua/modifiers.lua")
local old, new = phigrospp.modifiers, coo.rules

local OUT, GOLDEN = "parity/out/rules/", "fixtures/rules/golden.json"
local M = 0xFFFFFFFF
local SCORES = { 0, 1, 999999, 1000000, 654321 }

-- modifiers.lua keeps ratio local: total holds it
local ratio
for i = 1, math.huge do
  local name, value = debug.getupvalue(old.total, i)
  if name == "ratio" then ratio = value break end
end

local counts, failed, rows = {}, false, {}

local function check(class, name, found)
  counts[class] = counts[class] or { 0, 0 }
  local count = counts[class]
  if not found then count[1] = count[1] + 1 return end
  count[2], failed = count[2] + 1, true
  host.write(OUT .. class .. "." .. name .. ".txt", found .. "\n")
end

local function list(t) return "[" .. table.concat(t, ",") .. "]" end

-- list: every field of every modifier
for i, m in ipairs(old.list) do
  local z = new.list[i]
  local found
  for _, key in ipairs({ "bit", "id", "name", "percent" }) do
    if m[key] ~= z[key] then found = ("%s: lua %s, zig %s"):format(key, m[key], z[key]) end
  end
  check("list", m.id, found)
end
assert(#new.list == #old.list)

for subset = 0, 511 do
  local mods = 0
  for k = 0, 8 do
    if subset & (1 << k) ~= 0 then mods = mods | old.list[k + 1].bit end
  end
  local num, den = ratio(mods)
  local znum, zden = new.ratio(mods)
  check("ratio", subset, (math.type(znum) ~= "integer" or num ~= znum or den ~= zden)
    and ("mods %d: lua %d/%d, zig %s/%s"):format(mods, num, den, znum, zden))
  local totals, found = {}, nil
  for _, score in ipairs(SCORES) do
    local want, got = old.total(score, mods), new.total(score, mods)
    if math.type(got) ~= math.type(want) or got ~= want then
      found = ("mods %d score %d: lua %s, zig %s"):format(mods, score, want, got)
    end
    totals[#totals + 1] = want
  end
  check("total", subset, found)
  if subset % 51 == 0 and #rows < 10 then
    rows[#rows + 1] = ('{"mods":%d,"ratio":[%d,%d],"total":%s}'):format(mods, num, den, list(totals))
  end
end

for i = 0, 999 do
  local seed = i < 2 and i * M or (i * 2654435761) & M
  local a, b, numbers, found = old.random(seed), new.random(seed), {}, nil
  for n = 1, 20 do
    local want, got = a(), b()
    if math.type(got) ~= "integer" or got ~= want then found = ("seed %d call %d: lua %s, zig %s"):format(seed, n, want, got) end
    if n <= 5 then numbers[n] = want end
  end
  check("random", seed, found)
  local want, got = old.lanes(seed), new.lanes(seed)
  check("lanes", seed, (#got ~= 5 or table.concat(want, " ") ~= table.concat(got, " "))
    and ("seed %d: lua %s, zig %s"):format(seed, table.concat(want, " "), table.concat(got, " ")))
  if i < 5 then
    rows[#rows + 1] = ('{"seed":%d,"random":%s,"lanes":%s}'):format(seed, list(numbers), list(want))
  end
end

for _, class in ipairs({ "list", "ratio", "total", "random", "lanes" }) do
  print(("%s: %d same, %d different, 0 skipped"):format(class, counts[class][1], counts[class][2]))
end

local before = host.read(GOLDEN)
local ts = before and before:match('\n("ts":.*)$') or '"ts":[\n]}\n'
host.write(GOLDEN, '{"lua":[\n' .. table.concat(rows, ",\n") .. "\n],\n" .. ts)
os.exit(failed and 1 or 0)
