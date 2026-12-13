-- phigrospp.editor: altale's project through a session of 20 ops, the mirror checked against literals and kept table
-- for table, then every other function, a wrong argument type for each, corrupt bytes and errors raised by changed
-- and heard, over and over
local E = phigrospp.editor
-- the mark of phigrospp.json.list, which every list given carries
local LIST = getmetatable(phigrospp.json.list())

local function raises(message, f, ...)
  local ok, err = pcall(f, ...)
  assert(not ok and tostring(err):find(message, 1, true), tostring(err))
end

local file = assert(io.open("fixtures/editor/altale.json", "rb"))
local text = file:read("a")
file:close()

for _ = 1, 200 do
  local doc = E.doc(text)
  assert(doc.id == "ctpw0000" and doc.meta.title == "Altale" and doc.meta.audio.size == 2662004 and #doc.bpm == 2)
  assert(#doc.lines == 2 and #doc.lines[1].notes == 472 and doc.lines[1].notes[1].id == "ctpw0016")
  assert(math.type(doc.lines[1].notes[1].beat) == "integer" and doc.offset == 0.01201 and doc.blocks == nil)

  local calls, heard = {}, {}
  local S = E.session(doc, function(dirty) calls[#calls + 1] = dirty end, function(ops) heard[#heard + 1] = ops end)
  assert(S.doc == doc and S.line == "ctpw0003" and not S.busy())
  local lines, meta, L1 = doc.lines, doc.meta, doc.lines[1]
  local notes, first = L1.notes, L1.notes[1]
  local function note(id, beat) return { id = id, type = 1, beat = beat, hold = 0, x = 0, above = true, speed = 1 } end

  S.preview({ { op = "put", list = "notes", ["in"] = "ctpw0003", v = note("n1", 0) } })
  assert(#notes == 473 and notes[1].id == "n1" and notes[2] == first and calls[1].ctpw0003 and S.busy())

  S.preview(function(d)
    assert(d == doc and #notes == 472 and notes[1] == first)
    return { { op = "set", id = "ctpw0016", k = "x", v = 0.5 }, { op = "put", list = "notes", ["in"] = "ctpw0003", v = note("n2", 315) } }
  end)
  assert(#notes == 473 and notes[2] == first and first.x == 0.5 and notes[1].id == "n2" and #calls == 2)

  S.commit()
  assert(#heard == 1 and #heard[1] == 2 and heard[1][2].v.id == "n2" and S.canUndo() and not S.busy())
  S.undo()
  assert(#notes == 472 and first.x == 1.85 and notes[1] == first and calls[#calls].ctpw0003 and S.canRedo())
  S.redo()
  assert(#notes == 473 and first.x == 0.5 and #heard == 3)

  S.commit(function() return {
    { op = "del", id = "n2" },
    { op = "set", id = "ctpw0016", k = "beat", v = 0 },
    { op = "set", id = "meta", k = "title", v = "T" },
  } end)
  assert(#notes == 472 and notes[1] == first and first.beat == 0 and meta.title == "T" and doc.meta == meta)

  S.remote({
    { op = "put", list = "lines", v = { id = "L3", z = 5 } },
    { op = "put", list = "x", ["in"] = "L3", v = { id = "e1", start = 0, ["end"] = 315, from = 0, to = 1, ease = 2 } },
    { op = "set", id = "root", k = "offset", v = 0.5 },
    { op = "set", id = "root", k = "blocks", v = {} },
  })
  assert(#lines == 3 and lines[3].id == "L3" and lines[3].x[1].to == 1 and #lines[3].notes == 0)
  assert(doc.offset == 0.5 and type(doc.blocks) == "table" and #doc.blocks == 0 and calls[#calls].L3)
  assert(getmetatable(doc.blocks) == LIST and getmetatable(lines[3].notes) == LIST and getmetatable(doc.lines) == LIST)

  S.preview({
    { op = "set", id = "ctpw0016", k = "above", v = false },
    { op = "put", list = "notes", ["in"] = "L3", v = note("n3", 0) },
    { op = "del", id = "L3" },
  })
  assert(#lines == 2 and first.above == false)
  S.cancel()
  assert(#lines == 3 and lines[3].x[1].id == "e1" and #lines[3].notes == 0 and first.above == true)

  local inv, dirty = E.apply(doc, {
    { op = "del", id = "ctpw0004" },
    { op = "set", id = "ctpw0002", k = "bpm", v = 120 },
    { op = "put", list = "bpm", v = { id = "b3", beat = 10080, bpm = 200 } },
  })
  assert(#lines == 2 and lines[2].id == "L3" and doc.bpm[2].id == "b3" and doc.bpm[3].bpm == 120 and dirty.ctpw0004)
  assert(#inv == 99 and inv[1].op == "del" and inv[1].id == "b3" and getmetatable(inv) == LIST)

  S.commit({
    { op = "set", id = "ctpw0003", k = "z", v = 9 },
    { op = "put", list = "notes", ["in"] = "ctpw0003", v = note("n4", 630) },
    { op = "set", id = "root", k = "meta", v = { title = "M", composer = "", charter = "", illustrator = "", level = "HD",
      difficulty = 1, bar = 3 } },
    { op = "put", list = "lines", v = { id = "L3", z = 10 } },
  })
  assert(doc.lines == lines and lines[1].id == "ctpw0003" and lines[1] == L1 and L1.notes == notes and L1.z == 9)
  assert(lines[2].id == "L3" and notes[2].id == "n4" and doc.meta == meta and meta.title == "M" and meta.audio == nil)
  S.undo()
  assert(lines[1] == L1 and L1.z == 0 and meta.title == "T" and meta.audio.hash == "ed815bce448d0b427d369ebd670c8391")

  S.select({ "ctpw0016", "n4" }, "L3")
  assert(S.line == "L3" and S.selection.ctpw0016 and table.concat(S.selected(), " ") == "ctpw0016 n4")
  assert(E.json(E.doc(E.json(doc))) == E.json(doc))

  -- the rest
  local copy = E.empty(doc.id)
  for _, part in ipairs(E.snapshot(doc, 1000)) do E.apply(copy, part) end
  assert(E.json(copy) == E.json(doc))
  S.load(copy)
  assert(S.doc == copy and S.line == "ctpw0003" and next(S.selection) == nil)
  raises("not an editor document", E.json, doc)
  doc = copy

  local ops, id = E.addLine(doc)
  assert(#ops == 1 and ops[1].v.id == id and ops[1].v.z == 6)
  ops = E.placeNote(doc, "ctpw0003", { type = 3, beat = 315, x = 0.25, above = true })
  assert(ops[#ops].v.hold == E.HOLD_MIN and E.HOLD_MIN == 315 and #E.move(doc, { "ctpw0016" }, 315, 0.5) == 2)
  local clip = E.copy(doc, { "ctpw0016" })
  local ids
  ops, ids = E.paste(doc, clip, 0, "L3")
  assert(#ops == 1 and ids[1] == ops[1].v.id and E.readClip(doc, clip) == clip and E.readClip(doc, "x") == nil)
  assert(#E.paste(doc, clip, 0) == 2 and E.baseBpm(doc) == 200)
  assert(table.concat(E.notesIn(doc.lines[1], 0, 0, -9, 9), " ") == "ctpw0016" and E.valueAt(doc.lines[2], "x", 315) == 1)
  assert(E.layerAt(doc.lines[2], "x", 0, 315) == 1 and E.pick(doc.lines[1], 0, 0, 1, 1) == "ctpw0016")
  assert(not E.editableAt(doc.lines[2], "x", 0, 100) and E.bpmFits(doc, 20160) and E.tapBpm({ 0, 1, 500, 1000 }) == 120)
  assert(#E.selectAll(doc, "L3") == 1 and #E.setOffset(doc, 1) == 1 and #E.reorder(doc, "L3", 1) == 1)
  local one = { "ctpw0016" }
  for _, ops in ipairs({
    E.setHold(doc, "ctpw0019", 10080), E.flipSide(doc, one), E.mirror(doc, one), E.setFields(doc, one, "x", 0.25),
    E.setFields(doc, one, "speed", 2), E.setType(doc, one, 2), E.makeEvent(doc, "ctpw0003", "x", 0, 600000, 610080),
    E.moveEdge(doc, "ctpw0009", "end", 100000), E.setFields(doc, { "ctpw0009" }, "ease", 3),
    E.setValueAt(doc, "ctpw0003", 100000, 0, { x = 0.5, alpha = 0 }), E.remove(doc, one), E.clone(doc, one, 10080),
    E.setStage(doc, "dim", 0.3), E.putFile(doc, "a.png", "h", 1, "image/png"),
    E.removeLine(doc, "L3"), E.addBpm(doc, 20160, 150, "beat"), E.moveBpm(doc, "b3", 20160, "time"),
    E.setBpm(doc, "b3", 150, "beat"), E.removeBpm(doc, "b3", "beat"),
  }) do
    assert(#ops > 0)
  end

  assert(E.bake(doc):sub(1, 30) == '{"formatVersion":3,"offset":0.')
  assert(E.bake(doc, "L3"):sub(1, 7) == '{"bpm":' and #E.phc(doc) > 100 and #E.verify(doc, 20) > 0)
  local have = { id = "a", name = "A", edited = 0, count = 1, n = 2, dirty = false, ahead = 0, v = 2 }
  assert(E.outcome(have, have) == "live" and select(2, E.outcome(have, { id = "b", name = "B", edited = 0, count = 1,
    n = 2, dirty = false, ahead = 0, v = 2 })) == "project")
  assert(select(2, E.outcome(have, { id = "a", name = "A", edited = 0, count = 1, n = 2, dirty = false, ahead = 0 }))
    == "window")
  local transport = { v = 1, playing = true, at = 2, time = 1000, rate = 1 }
  assert(E.target(transport, 2000) == 3 and E.off(transport, 0, 2000) and not E.off(transport, 3, 2000))

  local marks = E.tempo(doc.bpm)
  assert(#marks == 3 and E.secOf(marks, 10080) == 1 / 3 and math.type(E.secOf(marks, 0)) == "float")
  assert(E.tickOf(marks, 1 / 3) == 10080 and E.snap(1300, 4) == 2520 and E.gridOf(5040) == 2 and E.round(2.5) == 3)
  assert(E.ease(1, 0.25) == 0.25 and #E.EASES == 29 and E.head(doc.lines[1]).notes == nil and E.head(doc.lines[1]).z == 0)
  assert(E.TPB == 10080 and E.TRACKS[5] == "speed" and E.CHILDREN[1] == "notes" and E.BLANK.x == 0.5)
  assert(E.BLANK.text == "" and E.STAGE.dim == 0.6 and #E.uniforms("glitch") > 0 and E.step(0, 4, 1) == 2520)
  local effect
  ops, effect = E.addEffect(doc, 0, 10080, "glitch")
  E.apply(doc, ops)
  E.apply(doc, E.setVar(doc, effect, "power", { 0.5 }, { 1 }, 1))
  E.apply(doc, E.setStage(doc, "dim", 0.3))
  assert(#doc.effects == 1 and doc.vars[1].of == effect and doc.dim == 0.3)
  local chart, info = E.pez(doc, "song.ogg", "bg.png")
  assert(chart:find('"RPEVersion"', 1, true) and info:find("song.ogg", 1, true))
  assert(E.META.level == "IN" and #E.newId() == 8)

  raises("string expected", E.doc, {})
  raises("malformed", E.doc, "{")
  raises("not an editor document", E.apply, {}, {})
  raises("table expected", E.apply, doc, "x")
  raises("malformed", E.apply, doc, { { op = "x" } })
  raises("refused", E.apply, doc, { { op = "set", id = "meta", k = "level", v = "XX" } })

  -- a credit the old editors left out stays out until it is set, and goes again when that is undone
  local bare = E.doc([[{"v":1,"id":"p","meta":{"title":"","level":"IN","difficulty":0,"bar":4},"offset":0,"bpm":[],"lines":[]}]])
  assert(bare.meta.illustrator == nil and bare.meta.title == "" and not E.json(bare):find("illustrator"))
  local back = E.apply(bare, { { op = "set", id = "meta", k = "illustrator", v = "x" } })
  assert(bare.meta.illustrator == "x" and back[1].v == nil and E.json(bare):find([["illustrator":"x","level"]], 1, true))
  E.apply(bare, back)
  assert(bare.meta.illustrator == nil and E.json(bare):find([[{"title":"","level":"IN",]], 1, true))
  raises("function expected", E.session, doc, print, 1)
  raises("malformed", S.preview, { { op = "put" } })
  raises("boom", S.preview, function() error("boom") end)
  raises("running the function", S.preview, function() S.cancel() end)
  local deep = {}
  deep[1] = deep
  raises("malformed", E.apply, doc, { { op = "set", id = "root", k = "blocks", v = deep } })
  raises("table expected", S.select, "x")
  raises("holds", S.load, doc)
  raises("malformed", E.secOf, {}, 1)
  raises("number expected", E.secOf, marks, "x")
  raises("malformed", E.ease, 30, 0)
  raises("table expected", E.move, doc, "x", 1)
  raises("malformed", E.setType, doc, {}, 300)
  raises("malformed", E.makeEvent, doc, "ctpw0003", "w", 0, 1)
  raises("malformed", E.reorder, doc, "L3", 0)
  raises("malformed", E.reorder, doc, "L3", math.mininteger)
  raises("malformed", E.baseBpm, E.empty("e"))
  raises("malformed", E.notesIn, {}, 0, 1, 0, 1)
  raises("refused", E.bake, E.empty("e"))
  raises("malformed", E.bake, doc, "nope")
  raises("malformed", E.verify, E.empty("e"))
  raises("malformed", E.outcome, {}, have)
  raises("malformed", E.target, {}, 1)
  raises("malformed", E.tapBpm, { "x" })

  -- a wrong argument type for every function, corrupt bytes, and errors raised by changed and heard
  for i, case in ipairs({
    { "string expected", E.empty, {} }, { "table expected", E.json, 1 }, { "number expected", E.round, "x" },
    { "table expected", E.tempo, 1 }, { "table expected", E.tickOf, 1, 0 }, { "number expected", E.snap, 1, "x" },
    { "number expected", E.gridOf, {} }, { "table expected", E.head, 1 }, { "number expected", E.ease, "x", 0 },
    { "table expected", E.copy, 1, one }, { "table expected", E.copy, doc, 1 },
    { "string expected", E.readClip, doc, {} }, { "not an editor document", E.selectAll, {}, "L3" },
    { "number expected", E.bpmFits, doc, "x" }, { "table expected", E.tapBpm, 1 },
    { "number expected", E.notesIn, doc.lines[1], "x", 0, 0, 0 }, { "string expected", E.valueAt, doc.lines[1], {}, 0 },
    { "number expected", E.editableAt, doc.lines[1], "x", 0, {} }, { "string expected", E.bake, doc, {} },
    { "table expected", E.phc, 1 }, { "table expected", E.baseBpm, 1 },
    { "number expected", E.verify, doc, {} }, { "table expected", E.outcome, have, 1 },
    { "number expected", E.snapshot, doc, "x" }, { "table expected", E.target, 1, 0 },
    { "number expected", E.off, transport, "x", 0 }, { "table expected", E.session, 1, print, print },
    { "malformed", E.doc, text:sub(1, #text // 2) }, { "malformed", E.doc, "\0\255" .. text },
    { "table expected", E.placeNote, doc, "ctpw0003", 1 }, { "number expected", E.setHold, doc, "ctpw0019", "x" },
    { "table expected", E.flipSide, doc, 1 }, { "table expected", E.mirror, doc, "x" },
    { "string expected", E.setFields, doc, one, {}, 1 },
    { "number expected", E.setType, doc, one, "x" }, { "number expected", E.makeEvent, doc, "ctpw0003", "x", 0, "a", 1 },
    { "string expected", E.moveEdge, doc, "ctpw0009", {}, 0 },
    { "table expected", E.setValueAt, doc, "ctpw0003", 0, 0, 1 }, { "table expected", E.remove, doc, 2 },
    { "number expected", E.clone, doc, one, "x" }, { "table expected", E.addLine, 1 },
    { "string expected", E.removeLine, doc, {} }, { "number expected", E.reorder, doc, "L3", "x" },
    { "string expected", E.addBpm, doc, 0, 120, {} }, { "number expected", E.moveBpm, doc, "b3", {}, "beat" },
    { "number expected", E.setBpm, doc, "b3", "x", "beat" }, { "string expected", E.removeBpm, doc, "b3", {} },
    { "number expected", E.setOffset, doc, {} }, { "number expected", E.paste, doc, clip, "x" },
    { "table expected", S.load, 1 }, { "malformed", S.preview, 1 }, { "malformed", S.commit, true },
    { "malformed", S.remote, "x" }, { "boom", S.commit, function() error("boom") end },
  }) do
    local ok, err = pcall(table.unpack(case, 2))
    assert(not ok and tostring(err):find(case[1], 1, true), i .. ": " .. case[1] .. " expected, got " .. tostring(err))
  end
  assert(#E.paste(doc, "\0\255", 0) == 0 and E.readClip(doc, clip:sub(1, #clip // 2)) == nil)
  local T = E.session(E.doc(text), function() error("changed failed") end, function() end)
  raises("changed failed", T.preview, { { op = "set", id = "ctpw0016", k = "x", v = 0 } })
  raises("changed failed", T.cancel)
  T = E.session(E.doc(text), function() end, function() error("heard failed") end)
  raises("heard failed", T.commit, { { op = "set", id = "ctpw0016", k = "x", v = 0 } })
  raises("heard failed", T.undo)
end
