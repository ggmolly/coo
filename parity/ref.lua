-- the old side's results kept between runs, from coo/: local refs = dofile("parity/ref.lua")(slice, sources)
-- a reference is a sha256 of what a script compares (or a short text), or where it compares by parts the sha256 of
-- a new side's result that compared the same. keyed by a hash of the old sources (`sources` and every module required
-- so far), the case and the size and mtime of its inputs. appended to parity/cache/ref/<script file>[.<slice>].tsv,
-- --fresh starts it over

local fresh = false
for _, a in ipairs(arg) do fresh = fresh or a == "--fresh" end

local Refs = {}
Refs.__index = Refs

local function escape(s) return (s:gsub("[\\\t\n]", { ["\\"] = "\\\\", ["\t"] = "\\t", ["\n"] = "\\n" })) end
local function unescape(s) return (s:gsub("\\(.)", { ["\\"] = "\\", t = "\t", n = "\n" })) end

-- the key of a case whose result comes of these input files, one asked of the cache
function Refs:key(case, paths)
  self.asked = self.asked + 1
  local parts = { self.code, case }
  for _, path in ipairs(paths or {}) do
    local size, mtime = coo.stat(path)
    parts[#parts + 1] = size and size .. ":" .. mtime or "-"
  end
  return table.concat(parts, "\t")
end

function Refs:get(key) return self.kept[key] end

-- whether key's reference is value, counted as one from the cache when it is
function Refs:same(key, value)
  if self.kept[key] ~= value then return false end
  self.hits = self.hits + 1
  return true
end

function Refs:put(key, value)
  if self.kept[key] == value then return end
  self.kept[key] = value
  self.file:write(key, "\t", escape(value), "\n")
end

-- nil when the reference of key is digest, else what compare() finds, digest kept when it finds nothing
function Refs:check(key, digest, compare)
  if self:same(key, digest) then return end
  local found = compare()
  if not found then self:put(key, digest) end
  return found
end

function Refs:report()
  print(("references: %d of %d from the cache"):format(self.hits, self.asked))
end

return function(slice, sources)
  local files, hashes = {}, {}
  -- stubs.lua takes net.lua's json, plua has phc.c built in
  for _, path in ipairs({ "parity/stubs.lua", "../mod/phigrospp/lua/net.lua", "../mod/phigrospp/phc.c", table.unpack(sources or {}) }) do
    files[path] = true
  end
  for name in pairs(package.loaded) do
    local path = package.searchpath(name, package.path)
    if path then files[path] = true end
  end
  for path in pairs(files) do hashes[#hashes + 1] = path .. " " .. coo.sha256(assert(host.read(path), path)) end
  table.sort(hashes)
  local path = "parity/cache/ref/" .. arg[0]:match("[^/]*$") .. (slice and "." .. slice or "") .. ".tsv"
  local self = setmetatable({ code = coo.sha256(table.concat(hashes)):sub(1, 16), kept = {}, hits = 0, asked = 0 }, Refs)
  local was = not fresh and host.read(path) or ""
  for key, value in was:gmatch("([^\n]*)\t([^\t\n]*)\n") do self.kept[key] = unescape(value) end
  host.write(path, was)
  self.file = assert(io.open(path, "a"))
  self.file:setvbuf("line")
  return self
end
