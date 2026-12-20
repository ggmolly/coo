-- phigrospp.json: encode writes the bytes of the lua encoder it replaced but refuses nan and infinities, decode reads
-- them back (lists keeping their mark, null as nil, integers as integers), a cut text raises the lua decoder's
-- messages, and editor.doc takes an id
local json, E = phigrospp.json, phigrospp.editor
local LIST = getmetatable(json.list())

local function raises(message, f, ...)
  local ok, err = pcall(f, ...)
  assert(not ok and tostring(err):find(message, 1, true), tostring(err))
end

-- the lua encoder of the game's net.lua
local function encode(value)
  local kind = type(value)
  if kind == "string" then
    return '"' .. value:gsub('[%c"\\]', function(c) return ("\\u%04x"):format(c:byte()) end) .. '"'
  elseif kind == "number" then
    local text = tostring(value)
    return tonumber(text) == value and text or ("%.17g"):format(value)
  elseif kind ~= "table" then
    return tostring(value)
  end
  local parts = {}
  if value[1] ~= nil or getmetatable(value) == LIST then
    for i, item in ipairs(value) do parts[i] = encode(item) end
    return "[" .. table.concat(parts, ",") .. "]"
  end
  for key, item in pairs(value) do parts[#parts + 1] = encode(key) .. ":" .. encode(item) end
  return "{" .. table.concat(parts, ",") .. "}"
end

local values = { "", 'a "quote", a \\ and a /', "\0\1\31\127 é 🎵", 0, -7, math.maxinteger, math.mininteger, 0.1,
  1 / 3, -0.0, 3.0, 1e15, 1e100, 123456789012.5, 2 ^ 53, 5e-324, true, false,
  {}, json.list(), { 1, "2", { 3, json.list() } }, { a = 1, b = { c = json.list({}), d = "x" } }, { 1, nil, 3 },
  { [2] = "two", [true] = false, [1.5] = 0 }, setmetatable({ 5 }, LIST) }
local floats = #values + 1
math.randomseed(7)
for _ = 1, 500 do values[#values + 1] = (math.random() - 0.5) * 10 ^ math.random(-30, 30) end

for _ = 1, 20 do
  for i = 1, #values do assert(json.encode(values[i]) == encode(values[i]), encode(values[i])) end
  for i = floats, #values do assert(json.decode(json.encode(values[i])) == values[i]) end
  assert(json.encode(nil) == "nil" and json.encode() == "nil")

  local t = json.decode(' {"a" : [1, null, 3.0, -0, 1e2, 9223372036854775808, true, "x"], "b": null, "c": {},'
    .. ' "d": [], "e": "\\u00e9\\ud83c\\udfb5\\ud800\\n\\/\\q"} junk')
  local a = t.a
  assert(getmetatable(a) == LIST and getmetatable(t) == nil and getmetatable(t.c) == nil and getmetatable(t.d) == LIST)
  assert(a[1] == 1 and math.type(a[1]) == "integer" and a[2] == nil and math.type(a[3]) == "float" and a[7] == true)
  assert(math.type(a[4]) == "integer" and math.type(a[5]) == "float" and a[6] == 2 ^ 63 and a[8] == "x")
  assert(t.b == nil and next(t.c) == nil and t.e == "é🎵\xed\xa0\x80\n/q" and json.decode("null") == nil)
  assert(json.encode(t.d) == "[]" and json.encode(a) == encode(a) and json.encode(t) == encode(t))
  local mine = {}
  assert(json.list(mine) == mine and getmetatable(mine) == LIST)

  local deep = ("["):rep(512) .. ("]"):rep(512)
  assert(json.encode(json.decode(deep)) == deep)
  raises("json: nested too deep", json.decode, "[" .. deep .. "]")
  local loop = {}
  loop[1] = loop
  raises("json: nested too deep", json.encode, loop)
  for _, x in ipairs({ math.huge, -math.huge, 0 / 0 }) do
    raises("json: nan and infinities aren't json", json.encode, { score = x })
  end

  for _, cut in ipairs({ "", "  ", "[", "[1,", '{"a":', '{"a":1,', "-" }) do
    raises("json: the answer ends early", json.decode, cut)
  end
  for _, cut in ipairs({ '"abc', '["x', '{"a":"x\\"', '{"ab' }) do raises("json: a string never ends", json.decode, cut) end
  for _, cut in ipairs({ "[1", "[1,2", '{"a":1', "[1 2]", '{"a"' }) do raises("json: a list never ends", json.decode, cut) end
  raises("json: not json at byte 1", json.decode, "[x]")
  raises("json: not json at byte 3", json.decode, '"\\u12"')
end

-- the id the game's projects take from their folder, as the json round trip it replaced
local file = assert(io.open("fixtures/editor/altale.json", "rb"))
local text = file:read("a")
file:close()
local tree = json.decode(text)
tree.id = "mine"
local doc = E.doc(text, "mine")
assert(doc.id == "mine" and E.json(doc) == E.json(E.doc(json.encode(tree))) and E.doc(text).id == "ctpw0000")
