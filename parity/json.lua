-- base.json against net.lua's reader, from coo/: zig-out/bin/plua parity/json.lua [--sample|--all]
-- every json of 300 packages of parity/cache/pez (20 with --sample) read by both: the trees are the same when their
-- keys, the kinds of their numbers (math.type) and their bits are

dofile("parity/stubs.lua")

local CACHE, OUT = "parity/cache/pez/", "parity/out/json/"
local CLASSES = { "chart", "extra.json", "info.json" }
local all = arg[1] == "--all"

local function bits(n) return string.pack("n", n) end

-- nil when a and b are the same tree, else where they first differ
local function differ(a, b, path)
  if type(a) ~= type(b) then return path .. ": " .. type(a) .. " against " .. type(b) end
  if type(a) == "number" then
    if math.type(a) ~= math.type(b) or bits(a) ~= bits(b) then
      return ("%s: %s %s against %s %s"):format(path, math.type(a), ("%a"):format(a), math.type(b), ("%a"):format(b))
    end
  elseif type(a) ~= "table" then
    if a ~= b then return ("%s: %q against %q"):format(path, a, b) end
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

-- net.lua never returns from an object ending in a comma: its read is cut once it ran far longer than the text asks
local function old(text)
  local left = 20 + #text // 50000
  debug.sethook(function()
    left = left - 1
    if left < 0 then error("json: lua never ends", 0) end
  end, "", 10000000)
  local ok, tree = pcall(phigrospp.json.decode, text)
  debug.sethook()
  return ok, tree
end

local function new(text)
  local ok, source = pcall(coo.json_echo, text)
  if not ok then return false, source end
  return true, assert(load(source, "=echo"))()
end

local packages = {}
for id in host.read(CACHE .. "index.txt"):gmatch("[^\n]+") do packages[#packages + 1] = id end
table.sort(packages)
local picked, want = {}, all and 300 or 20
for i = 0, math.min(want, #packages) - 1 do picked[#picked + 1] = packages[i * (#packages // math.min(want, #packages)) + 1] end

local failed = false
for _, class in ipairs(CLASSES) do
  local same, different, skipped = 0, 0, 0
  for _, id in ipairs(picked) do
    local text = host.read(CACHE .. id .. "/" .. class)
    if not text then
      skipped = skipped + 1
    else
      local ok, tree = old(text)
      local zok, ztree = new(text)
      local found
      if ok ~= zok then
        found = ("lua %s, zig %s"):format(ok and "reads it" or "raises " .. tostring(tree), zok and "reads it" or "raises " .. tostring(ztree))
      elseif ok then
        found = differ(tree, ztree, "")
      end
      if not found then
        same = same + 1
      elseif tree == "json: lua never ends" and not zok then
        skipped = skipped + 1
      else
        different = different + 1
        host.write(OUT .. id .. "." .. class .. ".txt", found .. "\n")
      end
    end
  end
  print(("%s: %d same, %d different, %d skipped"):format(class, same, different, skipped))
  failed = failed or different > 0
end
os.exit(failed and 1 or 0)
