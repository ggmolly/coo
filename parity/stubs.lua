-- makes the old lua of ../mod loadable in plua, from coo/: dofile("parity/stubs.lua") then require("rpe"),
-- require("replayfile")… run by itself (plua parity/stubs.lua) it loads every module the parity scripts read

local MOD = "../mod/"

-- the json of net.lua, without the requests around it
local lines, n = {}, 0
for line in io.lines(MOD .. "phigrospp/lua/net.lua") do
  n = n + 1
  if n >= 9 and n <= 79 then lines[#lines + 1] = line end
end
phigrospp = {}
assert(load(table.concat(lines, "\n"), "=net.lua"))()

package.path = MOD .. "mods/?.lua;" .. MOD .. "mods/fancharts/?.lua;" .. MOD .. "mods/editor/?.lua;" .. MOD .. "phigrospp/lua/?.lua"

-- what the game gives and no parity script may reach: named when called
local function missing(name)
  return function() error(name .. " is not in plua", 2) end
end
local function absent(name)
  return setmetatable({}, { __index = function(_, key) return missing(name .. "." .. key) end })
end

phigrospp.phc, phigrospp.tophc = old.phc, old.tophc
phigrospp.crypto, phigrospp.identity, phigrospp.ui = absent("phigrospp.crypto"), absent("phigrospp.identity"), absent("phigrospp.ui")
phigrospp.hex, phigrospp.sprite = missing("phigrospp.hex"), missing("phigrospp.sprite")
identity = phigrospp.identity

-- the core's modifiers.lua registers these while it loads, so they take it and do nothing
function on() end
function hook() end
CS = setmetatable({}, { __index = function(_, class) return class end })

if arg[0]:find("stubs%.lua$") then
  for _, name in ipairs({ "rpe", "pec", "model", "session", "edit", "bake", "replayfile" }) do require(name) end
  -- mods/modifiers.lua comes first on the path: the core one is loaded by its file
  dofile(MOD .. "phigrospp/lua/modifiers.lua")
  assert(phigrospp.replayfile and phigrospp.modifiers)
  print("ok")
end
