-- the replay binding under the leak test of src/lua/root.zig: every function with valid input, with a wrong
-- argument and with corrupt bytes, all of which must raise and free what they took
local file = phigrospp.replayfile

local HEADER = { id = "song.0", difficulty = "IN", width = 2560, height = 1600, date = 1796519287, score = 1000000,
  accuracy = 100, maxcombo = 1, perfect = 1, good = 0, bad = 0, miss = 0, early = 0, late = 0, duration = 0.25,
  game = 162, phigrospp = "1.4.0", device = "tablet", os = "Android 15", refresh = 120, fps = 120, offset = 0,
  files = "", dpi = 320, mirror = 0, challenge = 0, mods = 3, seed = 7, site = "phira", chart = "84102",
  hash = "abc", skin = "test" }

local function with(key, value)
  local h = {}
  for k, v in pairs(HEADER) do h[k] = v end
  h[key] = value
  return h
end

local function raises(message, f, ...)
  local ok, found = pcall(f, ...)
  assert(not ok, "no error raised")
  assert(not message or found == message, found)
end

local GRID = "replay: a touch position isn't on the 1/1024 pixel grid"
local UNREADABLE = "replay: not a Phigros++ replay of a version this one reads"

for _ = 1, 200 do
  local rec = file.recorder()
  for k = 1, 30 do
    if k == 10 then
      rec:event(1, k * 8000)
      rec:event(2, k * 8000 + 500)
    end
    rec:push(k / 120, 1 / 120, { { id = 0, phase = k == 1 and 0 or 1, x = 100 + k / 4, y = 200.5 } }, 1 / 120, 1,
      10 + k / 120, k / 120, k * 8333, k * 8000, true)
  end
  assert(rec:count() == 30 and rec:time() == 0.25)
  local data = rec:encode(HEADER)
  assert(file.current(data) and not file.current("PIGEON\4"))
  assert(file.header(data).id == "song.0")
  local h, frames, events = file.decode(data)
  assert(h.version == 8 and h.skin == "test" and #frames == 30 and frames[30].touches[1].x == 107.5)
  assert(#events == 2 and events[2].kind == "resume" and events[2].frame == 9 and frames[10].still and not frames[11].still)
  local _, rest, moved = file.decode(rec:chunk(HEADER, 5))
  assert(#rest == 25 and moved[1].frame == 4 and rec:chunk(HEADER, 30) == nil)
  assert(file.header(rec:encode(with("skin", ""))).version == 7)

  raises(nil, file.current, {})
  raises(nil, file.header, nil)
  raises(nil, file.decode, true)
  raises(nil, file.recorder().push, {}, 0, 0, {}, 0, 1, 0, 0, 0, 0, true)
  raises(nil, rec.push, rec, "t", 0, {}, 0, 1, 0, 0, 0, 0, true)
  raises(nil, rec.push, rec, 0, 0, { { id = "a", phase = 0, x = 0, y = 0 } }, 0, 1, 0, 0, 0, 0, true)
  raises(GRID, rec.push, rec, 0, 0, { { id = 0, phase = 0, x = 0.3, y = 0 } }, 0, 1, 0, 0, 0, 0, true)
  raises(nil, rec.event, rec, "pause", 0)
  raises(nil, rec.count, 1)
  raises(nil, rec.time, nil)
  raises(nil, rec.encode, rec, 5)
  raises(nil, rec.chunk, rec, HEADER, "x")
  raises("bad argument #5 to 'pack' (unsigned overflow)", rec.encode, rec, with("width", 70000))
  raises("bad argument #3 to 'pack' (string length does not fit in given size)", rec.encode, rec, with("id", ("x"):rep(300)))
  raises("bad argument #18 to 'pack' (number expected, got nil)", rec.chunk, rec, with("game", nil), 0)
  raises("thrown while read", rec.encode, rec, setmetatable({}, { __index = function() error("thrown while read", 0) end }))
  assert(rec:count() == 30)

  raises(UNREADABLE, file.header, "PIGEON\9")
  raises(UNREADABLE, file.decode, "not a replay")
  raises("malformed", file.header, data:sub(1, 20))
  raises("malformed", file.decode, data:sub(1, 100))
  raises("malformed", file.decode, file.recorder():encode(HEADER):sub(1, -7) .. ("U"):rep(64))
end
