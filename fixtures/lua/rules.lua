-- phigrospp.rules: valid input, a wrong argument type and a number with no integer, over and over
local rules = phigrospp.rules

local function raises(message, f, ...)
  local ok, err = pcall(f, ...)
  assert(not ok and tostring(err):find(message, 1, true), tostring(err))
end

for _ = 1, 200 do
  assert(#rules.list == 9 and rules.list[2].id == "HR" and rules.list[9].bit == 2097152 and rules.list[9].kind == 2)
  local num, den = rules.ratio(16 | 8)
  assert(num == 11236 and den == 10000 and math.type(num) == "integer")
  assert(rules.total(1000000, 2) == 500000 and rules.total(1, 256) == 0)
  local next = rules.random(0)
  assert(next() == 1144304738 and next() == 1416247)
  assert(table.concat(rules.lanes(0), " ") == "2 0 1 4 3")

  raises("number expected", rules.ratio, {})
  raises("number expected", rules.total, 1)
  raises("number expected", rules.random, "x")
  raises("number expected", rules.lanes)
  raises("number has no integer representation", rules.total, 0.5, 0)
  raises("number has no integer representation", rules.lanes, 1.5)
end
