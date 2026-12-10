-- phigrospp.phc and phigrospp.tophc: valid input, a wrong argument type and corrupt bytes, over and over
local function read(path)
  local file <close> = assert(io.open(path, "rb"))
  return file:read("a")
end

local tap, extras = read("fixtures/phc/tap.phc"), read("fixtures/phc/extras.phc")
local text = read("fixtures/phc/tap.json")

local function raises(message, f, ...)
  local ok, err = pcall(f, ...)
  assert(not ok and tostring(err):find(message, 1, true), tostring(err))
end

for _ = 1, 200 do
  assert(phigrospp.phc(tap) == text)
  assert(phigrospp.phc(phigrospp.tophc(text)) == text)
  local chart, extra = phigrospp.phc(extras)
  local again, same = phigrospp.phc(phigrospp.tophc(chart, extra))
  assert(again == chart and same == extra)
  assert(select("#", phigrospp.phc(tap)) == 1)

  raises("string expected", phigrospp.phc, {})
  raises("string expected", phigrospp.phc)
  raises("string expected", phigrospp.tophc, nil)
  raises("string expected", phigrospp.tophc, text, {})
  raises("unsupported .phc mode -1", phigrospp.phc, "")
  raises("unsupported .phc mode 0", phigrospp.phc, "\0" .. tap)
  raises("broken .phc file", phigrospp.phc, "\5\1\1")
  raises("broken .phc file", phigrospp.phc, extras:sub(1, #extras - 9))
  raises("broken .phc file", phigrospp.phc, "\1" .. ("\255"):rep(64))
  raises("bad chart json at byte 4", phigrospp.tophc, "{ } x")
  raises("bad chart json at byte " .. #text - 1, phigrospp.tophc, text:sub(1, -2), "{}")
end
