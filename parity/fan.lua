-- fan against library.lua's official (rpe.lua, pec.lua) then the old tophc, from coo/:
-- zig-out/bin/plua parity/fan.lua [--sample|--all] [--from N --count M] [--only official|rpe|pec] [--golden] [--fresh]
-- every package of parity/cache/pez/index.txt converted by both, with its files then (not with --all) without has
-- and file: the same words when refused, else the same chart and extras text through coo.phc and the same file
-- names. a lua runtime error of the old code is skipped. the old side's results are kept by parity/ref.lua

dofile("parity/stubs.lua")
local rpe, pec, json = require("rpe"), require("pec"), phigrospp.json

local CACHE, OUT = "parity/cache/pez/", "parity/out/fan/"
local all, from, count, only, golden = false, 0, math.huge, nil, false
for i, a in ipairs(arg) do
  if a == "--all" then all = true end
  if a == "--from" then from = tonumber(arg[i + 1]) end
  if a == "--count" then count = tonumber(arg[i + 1]) end
  if a == "--only" then only = arg[i + 1] end
  if a == "--golden" then golden = true end
end

-- library.lua's official, its stepped() a plain call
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

-- library.lua's named
local function named(extras)
  local out = {}
  for _, line in ipairs(extras.lines) do
    out[#out + 1] = line.texture
    for _, n in ipairs(line.looks or {}) do
      if n.sound ~= "tap" and n.sound ~= "drag" and n.sound ~= "flick" then out[#out + 1] = n.sound end
    end
  end
  for _, e in ipairs(extras.effects or {}) do out[#out + 1] = e.file end
  for _, v in ipairs(extras.videos or {}) do out[#out + 1] = v.file end
  return out
end

local function optional(path)
  local ok, data = pcall(host.read, path)
  return ok and data or nil
end

-- what phira.lua's unpack gives for a package of the cache, made again for each side as official changes it.
-- bare: its manifest without has and file, as a site's package that gives no files
local function package(dir, bare)
  local info = json.decode(host.read(dir .. "info.json"))
  local got = { offset = tonumber(info.offset) or 0, info = info, extra = optional(dir .. "extra.json") }
  if bare then return got end
  local names = {}
  for name in host.read(dir .. "names.txt"):gmatch("[^\n]+") do names[name] = true end
  got.file = function(name) return optional(dir .. "files/" .. name) end
  got.has = function(name) return names[name] or false end
  return got
end

-- an error of the lua itself (not an error("…", 0) of its own): "file.lua:line: …"
local function runtime(message)
  return message:find("^[^\n]-%.lua:%d+: ") ~= nil or message == "not enough memory"
end

local function first(a, b)
  local at = 1
  while a:byte(at) == b:byte(at) do at = at + 1 end
  return at - 1
end

local function lists(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end

-- the branch official takes for a chart file
local function classOf(source)
  local text = source:gsub("^\239\187\191", "")
  return text:sub(1, 1) ~= "{" and "pec" or text:find('"META"', 1, true) and "rpe" or "official"
end

-- what a side makes of a package: why the old one was skipped, the words it raises, or its chart and extras text
-- through coo.phc and its file names
local function before(source, dir, bare)
  local ok, chart, extras = pcall(official, source, package(dir, bare))
  if not ok and runtime(chart) then return { skipped = chart } end
  local file
  if ok then
    ok, file = pcall(old.tophc, chart, extras)
    -- tophc names where the lua calling it is
    if not ok then chart = file:gsub("^[^\n]-:%d+: ", "") end
  end
  if not ok then return { raised = chart, want = chart:find("^json: ") and "malformed" or chart } end
  local text, more = coo.phc(file)
  return { size = #file, text = text, extras = more, names = extras and named(json.decode(extras)) or {} }
end

local function after(source, dir, bare)
  local ok, file, names = pcall(coo.fan.convert, source, package(dir, bare))
  if not ok then return { raised = file, want = file } end
  local text, more = coo.phc(file)
  return { size = #file, text = text, extras = more, names = names }
end

-- what is compared of an outcome
local function digest(o)
  if o.want then return coo.sha256("raises\0" .. o.want) end
  return coo.sha256(table.concat({ o.text, o.extras and "some" or "none", o.extras or "", table.concat(o.names, "\0") }, "\0"))
end

-- nil when both outcomes are the same, else what differs
local function differ(was, now)
  if was.raised then
    if not now.raised then return "old raises " .. was.raised .. ", zig gives " .. now.size .. " bytes" end
    if now.raised ~= was.want then return "old raises " .. was.raised .. ", zig raises " .. now.raised end
    return
  end
  if now.raised then return "old gives " .. was.size .. " bytes, zig raises " .. now.raised end
  local a, ax, b, bx = was.text, was.extras, now.text, now.extras
  if a ~= b then return ("chart text: first differing offset %d of %d and %d bytes"):format(first(a, b), #a, #b) end
  if ax ~= bx then
    return ("extras text: %s"):format(ax and bx and ("first differing offset %d of %d and %d bytes"):format(first(ax, bx), #ax, #bx)
      or ("old %s, zig %s"):format(ax and "has some" or "has none", bx and "has some" or "has none"))
  end
  if not lists(was.names, now.names) then
    return ("names: old %s, zig %s"):format(table.concat(was.names, " "), table.concat(now.names, " "))
  end
end

local refs

-- nil when both sides agree on the package, else what differs, or "skipped" and why. the old side only runs when
-- the new one is not what the cache holds of it
local function check(source, dir, bare)
  local key = refs:key(dir .. (bare and " bare" or ""), { dir .. "chart", dir .. "info.json", dir .. "extra.json", dir .. "names.txt" })
  local kept = refs:get(key)
  if kept and kept:find("^skipped ") and refs:same(key, kept) then return "skipped", kept:sub(9) end
  local now = after(source, dir, bare)
  if refs:same(key, digest(now)) then return end
  local was = before(source, dir, bare)
  refs:put(key, was.skipped and "skipped " .. was.skipped or digest(was))
  if was.skipped then return "skipped", was.skipped end
  return differ(was, now)
end

-- the class of the package and nil when both sides agree with its files and, unless --all, without them, else what
-- differs
local function compare(id)
  local dir = CACHE .. id .. "/"
  local source = host.read(dir .. "chart")
  local class = classOf(source)
  if only and class ~= only then return class, "filtered" end
  local found, why = check(source, dir, false)
  if found or all then return class, found, why end
  found, why = check(source, dir, true)
  if found and found ~= "skipped" then found = "without has and file: " .. found end
  return class, found, why
end

local ids = {}
for id in host.read(CACHE .. "index.txt"):gmatch("[^\n]+") do ids[#ids + 1] = id end
table.sort(ids)

-- --golden: fixtures/fan/{rpe,rpe-extras,pec}/, the smallest package of each kind the old path converts without
-- has and file (as fan's test gives it), the second one writing text and colour events in its extras
if golden then
  local sized = {}
  for _, id in ipairs(ids) do sized[#sized + 1] = { id = id, size = #host.read(CACHE .. id .. "/chart") } end
  table.sort(sized, function(a, b) return a.size < b.size or a.size == b.size and a.id < b.id end)
  local function any() return true end
  local function painted(chart, extras)
    return chart:find("textEvents", 1, true) and chart:find("colorEvents", 1, true)
      and (not extras or extras:find('"text"', 1, true) and extras:find('"color"', 1, true))
  end
  for _, case in ipairs({ { "rpe", "rpe", any }, { "rpe-extras", "rpe", painted }, { "pec", "pec", any } }) do
    for _, p in ipairs(sized) do
      local dir = CACHE .. p.id .. "/"
      local source = host.read(dir .. "chart")
      if classOf(source) == case[2] and case[3](source) then
        local got = package(dir)
        got.file, got.has = nil, nil
        local ok, chart, extras = pcall(official, source, got)
        local file
        if ok then ok, file = pcall(old.tophc, chart, extras) end
        if ok and (case[3] == any or extras and case[3](source, extras)) then
          local out = "fixtures/fan/" .. case[1] .. "/"
          host.write(out .. "chart", source)
          host.write(out .. "info.json", host.read(dir .. "info.json"))
          local extra = optional(dir .. "extra.json")
          if extra then host.write(out .. "extra.json", extra) end
          host.write(out .. "golden.phc", file)
          print(case[1] .. ": " .. p.id)
          break
        end
      end
    end
  end
  os.exit(0)
end

local picked = ids
if not all then
  local want = math.min(#ids, math.max(20, (#ids + 19) // 20))
  picked = {}
  for i = 0, want - 1 do picked[#picked + 1] = ids[i * #ids // want + 1] end
end
refs = dofile("parity/ref.lua")((from > 0 or count < math.huge) and ("%d+%s"):format(from, count))

local counts, order, skipped, failed = {}, { "official", "rpe", "pec" }, {}, false
for _, class in ipairs(order) do counts[class] = { 0, 0, 0 } end
local last = math.min(#picked, from + count)
for i = from + 1, last do
  local id = picked[i]
  local class, found, why = compare(id)
  local c = counts[class]
  if found == "filtered" then
  elseif found == "skipped" then
    c[3] = c[3] + 1
    skipped[#skipped + 1] = id .. ": " .. why
  elseif found then
    c[2] = c[2] + 1
    failed = true
    host.write(OUT .. id .. ".txt", found .. "\n")
  else
    c[1] = c[1] + 1
  end
  if (i - from) % 10 == 0 then io.stderr:write(("%d/%d %s\n"):format(i - from, last - from, id)) end
end
for _, class in ipairs(order) do
  local c = counts[class]
  print(("%s: %d same, %d different, %d skipped"):format(class, c[1], c[2], c[3]))
end
for _, line in ipairs(skipped) do print("skipped " .. line) end
refs:report()
os.exit(failed and 1 or 0)
