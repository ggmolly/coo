-- writes fixtures/ease/golden.bin, from coo/: zig-out/bin/plua parity/ease.lua
-- bake.ease(n, i / 1000) of the 29 curves for i in 0 to 1000, as little-endian f64: what src/ease.zig's test reads

dofile("parity/stubs.lua")
local bake = require("bake")

local values = {}
for n = 1, #bake.EASES do
  for i = 0, 1000 do values[#values + 1] = string.pack("<d", bake.ease(n, i / 1000)) end
end
host.write("fixtures/ease/golden.bin", table.concat(values))
print(("golden: %d values"):format(#values))
