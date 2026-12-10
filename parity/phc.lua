-- phc against the old phc.c, from coo/: zig-out/bin/plua parity/phc.lua [--sample|--all]
-- every .phc of chart-codec, web's chapters and fan charts decoded by both (whole, cut and with a byte flipped) and
-- encoded again, every raw json encoded by both, and malformed json refused with the same words

local OUT = "parity/out/phc/"
local all = arg[1] == "--all"

-- the files under dir ending in suffix
local function walk(dir, suffix, found)
  for _, name in ipairs(host.list(dir)) do
    local path = dir .. "/" .. name
    if name:sub(-#suffix) == suffix then
      found[#found + 1] = path
    elseif pcall(host.list, path) then
      walk(path, suffix, found)
    end
  end
  return found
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
  local got = table.pack(pcall(f, ...))
  return got[1], got[2], got[3]
end

-- nil when both sides did the same with the input, else what differs
local function differ(what, old_f, new_f, ...)
  local ok, text, extras = outcome(old_f, ...)
  local zok, ztext, zextras = outcome(new_f, ...)
  if ok ~= zok then
    return ("%s: old %s, zig %s"):format(what, ok and "gives " .. #text .. " bytes" or "raises " .. tostring(text),
      zok and "gives " .. #ztext .. " bytes" or "raises " .. tostring(ztext))
  end
  if text ~= ztext then
    if not ok then return ("%s: old raises %s, zig raises %s"):format(what, tostring(text), tostring(ztext)) end
    local at = 1
    while text:byte(at) == ztext:byte(at) do at = at + 1 end
    return ("%s: first differing offset %d of %d and %d bytes"):format(what, at - 1, #text, #ztext)
  end
  if extras ~= zextras then return what .. ": the extras differ" end
end

local function decoded(x)
  return differ("decode", old.phc, coo.phc, x)
end

local MAX_TAIL = 1 << 28 -- phc.MAX_TAIL

-- whether a mode 5 or 6 file, or the one inside it, says its deflated text is larger than MAX_TAIL (as phc.c reads it)
local function huge(x)
  while x:byte(1) == 5 or x:byte(1) == 6 do
    local at = 2
    local function varint()
      local n, shift = 0, 0
      while at <= #x and shift < 64 do
        local b = x:byte(at)
        at = at + 1
        n = n | (b & 0x7f) << shift
        if b < 0x80 then break end
        shift = shift + 7
      end
      return n
    end
    local length = varint()
    local inner = at
    at = at + length
    if varint() & 0xffffffff > MAX_TAIL then return true end
    x = x:sub(inner, inner + length - 1)
  end
  return false
end

-- differ, but coo refusing a damaged file whose text says it is larger than MAX_TAIL is on purpose
local function damaged(what, x)
  local found = differ(what, old.phc, coo.phc, x)
  if found and huge(x) and found:match(": old gives %d+ bytes, zig raises broken %.phc file$") then return nil end
  return found
end

-- x cut at 20 offsets, then with 20 single bytes flipped: the first bytes are the container's
local function damages(x)
  local list = {}
  for i = 1, 20 do
    local at = i <= 5 and i or i * #x // 21
    list[#list + 1] = { "cut at " .. at, x:sub(1, at) }
  end
  for i = 1, 20 do
    local at = i <= 5 and i or i * #x // 21
    local flipped = x:sub(1, at - 1) .. string.char(x:byte(at) ~ (1 << i % 8)) .. x:sub(at + 1)
    list[#list + 1] = { ("byte %d flipped to %d"):format(at - 1, flipped:byte(at)), flipped }
  end
  return list
end

local function file(x)
  local found = decoded(x)
  if found then return found end
  local text, extras = coo.phc(x)
  local again = coo.tophc(text, extras)
  -- the text drops the note counts and gives every event all its keys, so no side encodes it to the file itself
  if again:byte(1) == 1 then
    if again ~= old.tophc(old.phc(x)) then return "encode: the text encoded again is not the old encoder's file" end
  else
    local text2, extras2 = coo.phc(again)
    if text2 ~= text or extras2 ~= extras then return "encode: the file encoded again decodes to another chart" end
    -- what the old decoder reads of the new encoder's file
    local seen, seen2 = old.phc(again)
    if seen ~= text or seen2 ~= extras then return "encode: the old decoder reads another chart in the file encoded again" end
  end
  for _, d in ipairs(damages(x)) do
    found = damaged(d[1], d[2])
    if found then return found end
  end
end

-- a pcall's outcome as bytes, a mark for the text and extras of the whole file
local function said(ok, text, extras, whole, more)
  if ok and whole and text == whole and extras == more then return "\2" end
  return string.pack("<BBs4s4", ok and 1 or 0, extras and 1 or 0, tostring(text), extras or "")
end

-- what coo gives in file(x), as a sha256
local function madeFile(x)
  local ok, text, extras = pcall(coo.phc, x)
  local out = { said(ok, text, extras) }
  local whole, more = ok and text, ok and extras
  if ok then
    local fine, again = pcall(coo.tophc, text, extras)
    out[#out + 1] = said(fine, again)
    if fine then
      local back, t, e = pcall(coo.phc, again)
      out[#out + 1] = said(back, t, e, whole, more)
    end
  end
  for _, d in ipairs(damages(x)) do
    local fine, t, e = pcall(coo.phc, d[2])
    out[#out + 1] = said(fine, t, e, whole, more)
  end
  return coo.sha256(table.concat(out))
end

local function json(j)
  local found = differ("tophc", function(text) return #old.tophc(text) > 0 end, function(text) return #coo.tophc(text) > 0 end, j)
  if found then return found end
  local was, now = old.tophc(j), coo.tophc(j)
  if was:byte(1) == 1 and was ~= now then return "tophc: the files differ" end
  if now:byte(1) ~= was:byte(1) then return "tophc: mode " .. was:byte(1) .. " against " .. now:byte(1) end
  if old.phc(was) ~= coo.phc(now) then return "tophc: the files decode to different charts" end
  if old.phc(now) ~= coo.phc(now) then return "tophc: the old decoder reads another chart in the new file" end
end

local function madeJson(j)
  local ok, now = pcall(coo.tophc, j)
  return coo.sha256(said(ok, now) .. (ok and said(pcall(coo.phc, now)) or ""))
end

-- the chart each side reads back from its own file, or the words it refuses the text with
local function back(lib)
  return function(text, extras) return lib.phc(lib.tophc(text, extras)) end
end

-- a chart's json broken in ways read_chart names a byte for
local function breaks(j)
  local cases = {
    "", "{", "{}", "[]", "null", j .. "x", j .. " \n", " " .. j, j:sub(1, -2), j:gsub("3", "0x3", 1), j:gsub("3", "-", 1),
    j:gsub("3", "-inf", 1), j:gsub("3", "-nan(ab_1)", 1), j:gsub("3", "-.5", 1), j:gsub("3", "3.", 1), j:gsub("3", "3e", 1),
    j:gsub("3", "3e+", 1), j:gsub("3", "-.", 1), j:gsub("3", "0x", 1), j:gsub("3", "0x.8p1", 1), j:gsub("3", "1e400", 1),
    j:gsub("3", "9007199254740993", 1), j:gsub("3", "3.5", 1), j:gsub("3", "-0", 1), j:gsub("3", "0X1P+3", 1),
    j:gsub('"offset":', '"offset":1e39,"offset":', 1), j:gsub('"offset":', '"offset" :\t', 1),
    j:gsub('"offset"', '"off\\"set"', 1), j:gsub('"offset":[^,]+', '"offset":true', 1),
    j:gsub('"offset":[^,]+', '"offset":3.4028236e38', 1), j:gsub('"offset":[^,]+', '"offset":3.4028235e38', 1),
    j:gsub('"type":%d', '"type":5', 1), j:gsub('"type":%d', '"type":0', 1), j:gsub('"type":%d', '"type":1.0', 1),
    j:gsub('"time":%d+', '"time":1e3', 1), j:gsub('"time":%d+', '"time":0.5', 1),
    j:gsub(',"floorPosition":[^,}]+', "", 1), j:gsub(',"speed":[^,}]+', "", 1), j:gsub("%[", "[,", 1),
    j:gsub("}%]", "},]", 1), j:gsub("{", "{,", 1), j:gsub(',"start2":[^,}]+', "", 1),
    j:gsub(',"end2":[^,}]+', "", 1), j:gsub(',"start2":[^,}]+,"end2":[^,}]+', "", 1),
    j:gsub('"bpm"', '"numOfNotes":1,"bpm"', 1), j:gsub('"bpm"', '"numOfNotes":1,"numOfNotesAbove":2,"numOfNotesBelow":3,"bpm"', 1),
    j:gsub('"formatVersion"', '"numOfNotes":7,"formatVersion"', 1), j:sub(1, -2) .. ',"blockAreaList":[]}',
    j:sub(1, -2) .. ',"blockAreaList":[{"a":[1,true,null,"x\\"",{}]}] }', j:sub(1, -2) .. ',"blockAreaList":{}}',
    j:sub(1, -2) .. ',"blockAreaList":[' .. ("["):rep(70) .. ("]"):rep(70) .. "]}",
    j:sub(1, -2) .. ',"blockAreaList":[true', j:sub(1, -2) .. ',"blockAreaList":[tru]}', j:sub(1, -2) .. ',"other":1}',
    j:sub(1, -2) .. ',"blockAreaList":[1,]}', j:sub(1, -2) .. ',"blockAreaList":["a\\', j:sub(1, -2) .. ',"blockAreaList":[0x1]}',
  }
  for i = 1, 40 do cases[#cases + 1] = j:sub(1, i * #j // 41) end
  return cases
end

local function broken(j)
  local was, now = back(old), back(coo)
  for i, case in ipairs(breaks(j)) do
    local found = differ("case " .. i, was, now, case) or differ("case " .. i .. " with extras", was, now, case, "{}")
    if found then return found .. "\n" .. case:sub(1, 300) end
  end
end

local function madeBroken(j)
  local now, out = back(coo), {}
  for _, case in ipairs(breaks(j)) do
    out[#out + 1] = said(pcall(now, case))
    out[#out + 1] = said(pcall(now, case, "{}"))
  end
  return coo.sha256(table.concat(out))
end

local modes = { [1] = {}, [4] = {}, [5] = {}, [6] = {} }
local files = walk("../chart-codec/encoded", ".phc", {})
walk("../web/data/chapters", ".phc", files)
walk("../web/data/fancharts", ".phc", files)
for _, path in ipairs(files) do
  local list = modes[host.read(path):byte(1)]
  list[#list + 1] = path
end
local raw = sample(walk("../chart-codec/raw", ".json", {}))

-- a check runs only when coo gives of the file what it did not give the last time the check found nothing
local refs = dofile("parity/ref.lua")()
local failed = false
local function run(class, paths, check, made)
  local same, different = 0, 0
  for _, path in ipairs(paths) do
    local x = host.read(path)
    local found = refs:check(refs:key(class .. " " .. path, { path }), made(x), function() return check(x) end)
    if found then
      different = different + 1
      host.write(OUT .. class:gsub(" ", "") .. "." .. path:gsub("^[./]+", ""):gsub("/", "_") .. ".txt", found .. "\n")
    else
      same = same + 1
    end
  end
  print(("%s: %d same, %d different, 0 skipped"):format(class, same, different))
  failed = failed or different > 0
end

for _, mode in ipairs({ 1, 4, 5, 6 }) do run("mode " .. mode, sample(modes[mode]), file, madeFile) end
run("raw json", raw, json, madeJson)
local few = {}
for i = 1, all and 20 or 3 do few[i] = raw[(i - 1) * #raw // 20 + 1] end
run("bad json", few, broken, madeBroken)
refs:report()
os.exit(failed and 1 or 0)
