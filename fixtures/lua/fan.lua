-- phigrospp.fan.convert: valid input, a wrong argument type, corrupt bytes and a failing pkg.file, over and over
local function read(path)
  local file <close> = assert(io.open(path, "rb"))
  return file:read("a")
end

local chart = read("fixtures/fan/rpe-extras/chart")
local pec = read("fixtures/fan/pec/chart")
local official = phigrospp.phc(read("fixtures/phc/tap.phc"))

local function raises(message, f, ...)
  local ok, err = pcall(f, ...)
  assert(not ok and tostring(err):find(message, 1, true), tostring(err))
end

local textured = chart:gsub('"Texture"%s*:%s*"line.png"', '"Texture":"a.gif"', 1)
local ext = textured:gsub('"extended"%s*:%s*{', '"extended":{"gifEvents":[],', 1)

-- the zig tests check it against the old path's golden
local want = phigrospp.phc((phigrospp.fan.convert(chart, { info = { offset = "0.0" } })))

for _ = 1, 200 do
  local file, names = phigrospp.fan.convert(chart, { info = { offset = "0.0" } })
  assert(phigrospp.phc(file) == want and #names == 0)
  assert(#phigrospp.fan.convert(pec) > 0)
  assert(#phigrospp.fan.convert(official, { offset = 0.5, has = function() return false end }) > 0)

  raises("string expected", phigrospp.fan.convert, {})
  raises("table expected", phigrospp.fan.convert, chart, 1)
  raises("number expected", phigrospp.fan.convert, chart, { offset = {} })
  raises("string expected", phigrospp.fan.convert, chart, { extra = {} })
  raises("malformed", phigrospp.fan.convert, "{\"META\":")
  raises("bad chart json at byte", phigrospp.fan.convert, "{ } x")
  raises("has failed", phigrospp.fan.convert, textured, { info = {}, has = function() error("has failed") end })
  raises("file failed", phigrospp.fan.convert, ext, { info = {}, file = function() error("file failed") end })
end
