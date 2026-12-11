-- replay against replayfile.lua, from coo/: zig-out/bin/plua parity/replay.lua [--sample|--all|--fixtures]
-- the uploads of ../replay-analysis/replays (their 96 signed bytes cut), the seeded ones of ../web/data/replays and
-- the device plays under ../saves, plus one version 8 file the old encoder makes of a device play:
--   decode  coo.replayfile.decode gives the tables of the old decode (floats by bits, strings by bytes)
--   encode  the decoded frames pushed into a recorder encode to the file's bytes (a file the old encoder does not
--           give back either is skipped and listed). a seeded file, which the site wrote, decodes the same again
--   chunk   rec:chunk(header, n) at 3 places and past the end is what the old phigrospp.replay.chunk logic builds
-- --fixtures writes fixtures/replay/v{5,6,7,8}.pigeon and their goldens as the old decode reads them, the files
-- written again by the old encoder without the device they were played on. --scrub does that to the files already
-- in fixtures/replay and fixtures/judge

dofile("parity/stubs.lua")
require("replayfile")
local file, new = phigrospp.replayfile, coo.replayfile

local OUT, FIXTURES = "parity/out/replay/", "fixtures/replay/"
local SIGNED = 96
local mode = arg[1] or "--sample"

local function bits(n) return string.pack("n", n) end

-- nil when a and b are the same tree, else where they first differ
local function differ(a, b, path)
  if type(a) ~= type(b) then return path .. ": " .. type(a) .. " against " .. type(b) end
  if type(a) == "number" then
    if math.type(a) ~= math.type(b) or bits(a) ~= bits(b) then
      return ("%s: %s %s against %s %s"):format(path, math.type(a), ("%a"):format(a), math.type(b), ("%a"):format(b))
    end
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

-- where two strings first differ
local function bytes(a, b)
  if a == b then return nil end
  if type(a) ~= "string" or type(b) ~= "string" then return ("lua %s, zig %s"):format(tostring(a):sub(1, 80), tostring(b):sub(1, 80)) end
  for i = 1, math.min(#a, #b) do
    if a:byte(i) ~= b:byte(i) then return ("byte %d of %d against %d"):format(i, #a, #b) end
  end
  return ("%d bytes against %d"):format(#a, #b)
end

-- a recorder fed what a play of these frames and events feeds it
local function record(list, events)
  local rec, e = new.recorder(), 1
  local function happen()
    while events[e] and events[e].frame == rec:count() do
      rec:event(events[e].kind == "pause" and 1 or 2, events[e].mono)
      e = e + 1
    end
  end
  for _, f in ipairs(list) do
    happen()
    rec:push(f.t, f.dt, f.touches, f.udt, f.scale, f.real, f.music, f.mono, f.dsp, f.focus)
  end
  happen()
  return rec
end

-- phigrospp.replay.chunk of ../mod/phigrospp/lua/replay.lua, the header given
local function oldChunk(h, recorded, events, from)
  if #recorded <= from then return nil end
  local moved = {}
  for _, e in ipairs(events) do
    if e.frame >= from and e.frame < #recorded then moved[#moved + 1] = { kind = e.kind, frame = e.frame - from, mono = e.mono } end
  end
  return file.encode(h, table.move(recorded, from + 1, #recorded, 1, {}), moved)
end

local counts, order, failed, told = {}, {}, false, nil
local function count(class, result, name, what)
  if not counts[class] then
    counts[class] = { same = 0, different = 0, skipped = 0 }
    order[#order + 1] = class
  end
  counts[class][result] = counts[class][result] + 1
  if result ~= "same" then host.write(("%s%s.%s.txt"):format(OUT, name, (class:gsub("^.* ", ""))), what .. "\n") end
  failed = failed or result == "different"
  if told then told[#told + 1] = result end
end

-- the three checks on one file's bytes. `game` when the game's encoder wrote it
local function check(class, name, data, game)
  local ok, h, list, events = pcall(file.decode, data)
  local zok, zh, zlist, zevents = pcall(new.decode, data)
  local found
  if ok ~= zok then
    found = ("lua %s, zig %s"):format(ok and "reads it" or "raises " .. tostring(h), zok and "reads it" or "raises " .. tostring(zh))
  elseif ok then
    found = differ(h, zh, "header") or differ(list, zlist, "frames") or differ(events, zevents, "events") or
      differ(h, new.header(data), "header alone") or
      (new.current(data) ~= file.current(data) and "current") or nil
  end
  count(class .. " decode", found and "different" or "same", name, found)
  if found or not ok then return end

  local rec = record(list, events)
  local again = rec:encode(h)
  if game then
    found = bytes(data, again)
    if found and file.encode(h, list, events) ~= data then
      count(class .. " encode", "skipped", name, "the old encoder does not give the file back: " .. found)
    else
      count(class .. " encode", found and "different" or "same", name, found)
    end
  else
    local h2, list2, events2 = new.decode(again)
    h.version = h2.version -- written as the oldest version that says it all
    found = differ(h, h2, "header") or differ(list, list2, "frames") or differ(events, events2, "events")
    count(class .. " encode", found and "different" or "same", name, found)
  end

  found = nil
  for _, from in ipairs({ #list // 2, #list * 9 // 10, #list - 1, #list }) do
    found = found or bytes(oldChunk(h, list, events, from), rec:chunk(h, from))
    if found then found = ("from %d: %s"):format(from, found) break end
  end
  count(class .. " chunk", found and "different" or "same", name, found)
end

local function before(a, b)
  if type(a) ~= type(b) then return type(a) < type(b) end
  return a < b
end

-- a tree as bytes, numbers by kind and bits and keys sorted: two trees differ() finds nothing between are the same
local function canon(v, out)
  local kind = type(v)
  if kind == "number" then
    out[#out + 1] = math.type(v) == "integer" and string.pack("<Bj", 1, v) or string.pack("<Bd", 2, v)
  elseif kind == "string" then
    out[#out + 1] = string.pack("<Bs4", 3, v)
  elseif kind == "boolean" then
    out[#out + 1] = v and "\4" or "\5"
  elseif kind == "table" then
    local n, keys, mixed = #v, {}, false
    out[#out + 1] = string.pack("<Bj", 6, n)
    for i = 1, n do canon(v[i], out) end
    for k in pairs(v) do
      if math.type(k) ~= "integer" or k < 1 or k > n then
        keys[#keys + 1] = k
        mixed = mixed or type(k) ~= "string"
      end
    end
    table.sort(keys, mixed and before or nil)
    for _, k in ipairs(keys) do
      canon(k, out)
      canon(v[k], out)
    end
    out[#out + 1] = "\7"
  else
    out[#out + 1] = "\0"
  end
end

-- what coo makes of a file in check(), as a sha256, and its encoding when it reads it
local function made(data, game)
  local ok, h, list, events = pcall(new.decode, data)
  if not ok then return coo.sha256("raises") end
  local out = {}
  canon({ h, list, events, new.header(data) }, out)
  canon(new.current(data), out)
  local rec = record(list, events)
  local again = rec:encode(h)
  out[#out + 1] = string.pack("<s4", again)
  if not game then h.version = new.decode(again).version end
  for _, from in ipairs({ #list // 2, #list * 9 // 10, #list - 1, #list }) do
    local chunk = rec:chunk(h, from)
    out[#out + 1] = string.pack("<Bs4", chunk and 1 or 0, chunk or "")
  end
  return coo.sha256(table.concat(out)), again
end

-- check() run only when coo makes of the file what it did not make the last time all its checks found nothing
local refs = dofile("parity/ref.lua")()
local function cached(class, name, data, game)
  local key = refs:key(class .. " " .. coo.sha256(data))
  local digest, again = made(data, game)
  local kept = refs:get(key)
  if kept and kept:sub(-64) == digest and refs:same(key, kept) then
    local i = 0
    for result in kept:gmatch("(%a+) ") do
      i = i + 1
      local kind = ({ "decode", "encode", "chunk" })[i]
      count(class .. " " .. kind, result, name, result == "skipped" and "the old encoder does not give the file back: " .. bytes(data, again))
    end
    return
  end
  told = {}
  check(class, name, data, game)
  local results = table.concat(told, " ")
  told = nil
  if not results:find("different", 1, true) then refs:put(key, results .. " " .. digest) end
end

-- every .pigeon under dir, sorted
local function walk(dir, into)
  for _, name in ipairs(host.list(dir)) do
    local path = dir .. "/" .. name
    if name:find("%.pigeon$") then
      into[#into + 1] = path
    elseif pcall(host.list, path) then
      walk(path, into)
    end
  end
  return into
end

-- every 20th file, 20 at least
local function sample(paths)
  if mode == "--all" then return paths end
  local step, picked = math.max(1, math.min(20, #paths // 20)), {}
  for i = 1, #paths, step do picked[#picked + 1] = paths[i] end
  return picked
end

local plays = walk("../saves", {})

-- the smallest device play of each version, and the first of them with a skin: the version 8 file
local smallest = {}
for _, path in ipairs(plays) do
  local data = host.read(path)
  local version = data:byte(7)
  if not smallest[version] or #data < #smallest[version] then smallest[version] = data end
end
local function dressed()
  local h, list, events = file.decode(smallest[7])
  h.skin = "test"
  return file.encode(h, list, events)
end

if mode == "--fixtures" or mode == "--scrub" then
  local function text(s)
    return '"' .. s:gsub('[%c"\\]', function(ch) return ("\\u%04x"):format(ch:byte()) end) .. '"'
  end
  local function f32(x) return (string.unpack("<I4", string.pack("<f", x))) end
  -- the golden of a file: every float as its bits and every position in 1/1024 pixels, so all numbers are integers.
  -- frame: t, dt, udt, scale, real, music, mono, dsp, focus, still, then id, phase, x, y of each touch
  local function golden(data)
    local h, list, events = file.decode(data)
    local out = {}
    for key, value in pairs(h) do
      if math.type(value) == "float" then
        value = key == "refresh" and string.unpack("<i8", string.pack("<d", value)) or f32(value)
      end
      out[#out + 1] = ("%s:%s"):format(text(key), type(value) == "string" and text(value) or ("%d"):format(value))
    end
    table.sort(out)
    local frames = {}
    for k, f in ipairs(list) do
      local row = { f32(f.t), f32(f.dt), f32(f.udt), f32(f.scale), f32(f.real), f32(f.music), f.mono, f.dsp,
        f.focus and 1 or 0, f.still and 1 or 0 }
      for _, touch in ipairs(f.touches) do
        table.move({ touch.id, touch.phase, math.tointeger(touch.x * 1024), math.tointeger(touch.y * 1024) }, 1, 4, #row + 1, row)
      end
      frames[k] = "[" .. table.concat(row, ",") .. "]"
    end
    local happened = {}
    for k, e in ipairs(events) do happened[k] = ("[%d,%d,%d]"):format(e.kind == "pause" and 1 or 2, e.frame, e.mono) end
    return ('{"header":{%s},\n"frames":[\n%s],\n"events":[%s]}\n'):format(table.concat(out, ","), table.concat(frames, ",\n"),
      table.concat(happened, ","))
  end
  -- a file as the old encoder writes it, naming no device or mod. a judged one keeps its screen: the judgement depends on it
  local function scrub(data, judged)
    local h, list, events = file.decode(data)
    h.device, h.os, h.files = "test", "test", ""
    if not judged then h.width, h.height, h.dpi = 1920, 1080, 320.0 end
    local out = file.encode(h, list, events)
    assert(out:byte(7) == h.version and record(list, events):encode(h) == out, "the encoders differ")
    return out
  end
  if mode == "--scrub" then
    for version = 5, 8 do smallest[version] = host.read(("%sv%d.pigeon"):format(FIXTURES, version)) end
    for _, name in ipairs({ "plain", "blocks" }) do
      local path = ("fixtures/judge/%s.pigeon"):format(name)
      host.write(path, scrub(host.read(path), true))
    end
  else
    smallest[8] = dressed()
  end
  for version = 5, 8 do
    local data = scrub(smallest[version])
    host.write(("%sv%d.pigeon"):format(FIXTURES, version), data)
    host.write(("%sv%d.json"):format(FIXTURES, version), golden(data))
  end
  os.exit(0)
end

local function names(dir)
  local paths = {}
  for _, name in ipairs(host.list(dir)) do
    if name:find("%.pigeon$") then paths[#paths + 1] = dir .. "/" .. name end
  end
  return paths
end

local function run(class, paths, cut, game)
  for _, path in ipairs(sample(paths)) do
    local data = host.read(path)
    cached(class, (path:gsub("^%.%./", ""):gsub("/", "_")), cut and data:sub(1, -SIGNED - 1) or data, game)
  end
end

run("uploads", names("../replay-analysis/replays"), true, true)
run("seeded", names("../web/data/replays"), false, false)
run("plays", plays, false, true)
cached("version 8", "v8", dressed(), true)

-- headers whose fields replayfile.lua takes as they are given: rec:encode writes what file.encode writes
for k, given in ipairs({ { mods = "0", seed = 1234 } }) do
  local h, list, events = file.decode(smallest[5])
  for key, value in pairs(given) do h[key] = value end
  local found = bytes(file.encode(h, list, events), record(list, events):encode(h))
  count("header cases", found and "different" or "same", "case" .. k, found)
end

for _, class in ipairs(order) do
  local c = counts[class]
  print(("%s: %d same, %d different, %d skipped"):format(class, c.same, c.different, c.skipped))
end
refs:report()
os.exit(failed and 1 or 0)
