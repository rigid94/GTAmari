-- On a PS5, under VIModLoader: the game's memory is laid out differently, and its limits can't be read.
local W = dofile("tools/world.lua")
local V = require("core.vec")
local function active() return fake.mod_vh.exports.is_active() end

test("PS5: it finds the table of models, starts, and things stick by their size", function()
  W.load()
  W.ps5()
  local can = W.thing("object", V.new(0, 3, 0.1), V.new(0.05, 0.05, 0.1))
  local shed = W.thing("object", V.new(6, 3, 1), V.new(1, 1, 1))
  fake.press("PAGEDOWN")
  ok(active(), "active: " .. tostring(fake.last_note()))
  W.walk(0, 2, 200)
  eq(can.parent, W.ball, "the can")
  eq(shed.parent, nil, "the shed")
end)

test("PS5: your character has an odd box, but the ball is round: it starts", function()
  W.load()
  W.ps5()
  W.model(fake.mod_vh.model_key(fake.player), {min = V.new(0, 0, 0), max = V.new(0, 0, 0)})
  fake.press("PAGEDOWN")
  ok(active(), "active: " .. tostring(fake.last_note()))
end)

test("PS5: neither your character nor the ball is as it should be: it refuses to start", function()
  W.load()
  W.ps5()
  W.model(fake.mod_vh.model_key(fake.player), {min = V.new(-9, -9, -9), max = V.new(9, 9, 9)})
  W.model(0x3825F6DC8F9E6116, {min = V.new(-9, -1, -9), max = V.new(9, 1, 9)})
  fake.press("PAGEDOWN")
  eq(active(), false, "active")
  ok(fake.last_note():find("version of the game", 1, true), fake.last_note())
  eq(#fake.spawned, 0, "spawned")
end)

test("PS5: nothing known at those addresses: it refuses to start", function()
  W.load()
  W.ps5()
  for at in pairs(fake.memory) do fake.memory[at] = nil end
  fake.press("PAGEDOWN")
  eq(active(), false, "active")
  eq(#fake.spawned, 0, "spawned")
end)

test("PS5: a record that no longer counts isn't read", function()
  W.load()
  W.ps5()
  local can = W.thing("object", V.new(0, 3, 0.1), V.new(0.05, 0.05, 0.1), {model = 0x1122334455667788})
  W.forget(W.slots)
  local other = W.thing("object", V.new(0, 4, 0.1), V.new(0.05, 0.05, 0.1), {model = 0x1122334455667799})
  fake.press("PAGEDOWN")
  ok(active(), "active")
  W.walk(0, 2, 200)
  eq(can.parent, nil, "left alone")
  eq(other.parent, W.ball, "the one that counts")
end)

test("PS5: it counts its own things and handles, and stays far from the game's limits", function()
  W.load()
  local game = fake.modules.game
  eq(game.full(), 50, "how big a ball gets on a PC")
  W.ps5()
  fake.press("PAGEDOWN")
  ok(active(), "active")
  eq(game.full(), 10, "how big a ball gets")
  ok(game.room(1, 60), "room at first")
  local before = game.handles()
  for i = 1, 40 do W.thing("object", V.new(200 + i, 0, 0), V.new(0.1, 0.1, 0.1)) end
  game.swept(game.sweep(V.new(220, 0, 0), 60, 3))
  eq(before - game.handles(), 40, "each thing found takes one")
  fake.frame()
  fake.frame()
  ok(game.handles() > before - 40, "they come back a frame later")
  local mine = {}
  while #mine < 200 and game.room(1, 60) do mine[#mine + 1] = game.spawn(W.ball.model, V.new(0, 0, 50)) end
  ok(#mine > 50 and #mine < 100, "its own things: " .. #mine)
  for _, e in ipairs(mine) do game.delete(e) end
  ok(game.room(1, 60), "room again")
end)

-- The game's own tables: how many places there are, how many are used.
local function tables(places, used, handles, taken)
  local at = W.ps5_at
  for i, t in ipairs({{at.PLACES, places, used}, {at.HANDLES, handles, taken}}) do
    local p = 0x7100000 + i * 4096
    fake.memory[t[1]] = string.pack("<I8", p)
    fake.memory[p] = string.pack("<I8I4I4I4", 0, 16, t[2], t[3])
  end
end

test("PS5: with the game's own counters the ball gets bigger, and stops taking things in time", function()
  W.load()
  local game = fake.modules.game
  W.ps5()
  tables(400, 100, 1850, 500)
  fake.press("PAGEDOWN")
  ok(active(), "active")
  eq(game.full(), 25, "how big a ball gets")
  eq(game.handles(), 1350, "handles left")
  ok(game.room(1, 60), "room")
  tables(400, 345, 1850, 1700)
  for _ = 1, 10 do fake.frame() end
  ok(not game.room(1, 60), "nearly out of places")
  eq(game.handles(), 150, "nearly out of handles")
end)

test("PS5: counters that make no sense are not used", function()
  W.load()
  W.ps5()
  tables(3, 900, 1850, 500)
  fake.press("PAGEDOWN")
  ok(active(), "active")
  eq(fake.modules.game.full(), 10, "how big a ball gets")
end)

test("PS5: a car that goes inside the ball is under the ground before it is hidden, and comes home", function()
  W.load()
  W.ps5()
  tables(400, 100, 1850, 500)
  W.model(0x3825F6DC8F9E6116, {min = V.new(-12, -12, -12), max = V.new(12, 12, 12)})   -- a 24 m ball
  local car = W.thing("vehicle", V.new(0, 15, 0.4), V.new(0.4, 1, 0.4))
  local home = car.pos
  fake.press("PAGEDOWN")
  for _ = 1, 200 do
    W.walk(0, 2, 1)
    if car.pos ~= home or car.hidden then break end
  end
  ok(car.pos.z < home.z - 20, "under the ground: " .. car.pos.z)
  ok(not car.hidden, "still shown there")
  for _ = 1, 10 do fake.frame() end
  ok(car.hidden, "hidden later")
  fake.press("PAGEDOWN")
  for _ = 1, 10 do fake.frame() end
  ok(V.dist(car.pos, home) < 0.01, "home")
  ok(not car.hidden, "shown at home")
end)

test("PS5: a wall stops the ball at any speed, with rays every other frame only", function()
  for _, speed in ipairs({1, 3, 7}) do
    W.load()
    W.ps5()
    W.wall(V.new(-20, 8, 0), V.new(20, 9, 10))
    fake.press("PAGEDOWN")
    local far = -100
    for _ = 1, 400 do
      if fake.player.pos.y < 9 then W.walk(0, speed, 1) else W.walk(0, 0, 1) end
      local at = fake.mod_vh.exports.where()
      far = math.max(far, at.y + fake.mod_vh.exports.size() / 2)
    end
    ok(far < 8.05, "at " .. speed .. " m/s it got to " .. far)
    ok(far > 7.5, "it got there: " .. far)
  end
end)

test("PS5: you grow with the ball", function()
  W.load()
  local game = fake.modules.game
  eq(game.grown(12), 1, "on a PC only with the things on it")
  W.ps5()
  fake.press("PAGEDOWN")
  eq(game.grown(2), 1, "a small ball")
  eq(game.grown(12), 3, "a big ball")
end)

test("PS5: the log says where the time goes", function()
  W.load()
  W.ps5()
  fake.press("PAGEDOWN")
  W.walk(0, 1, math.ceil(130000 / fake.frame_ms))
  local n = 0
  for _, l in ipairs(fake.logs) do if tostring(l):find("time: ", 1, true) then n = n + 1 end end
  ok(n == 1 or n == 2, "lines: " .. n)
end)

-- The game's table from handle to object, and the one that says which parts an object has. LIST: {e =, place =, part =}.
local function objects(list)
  local at, hash = W.ps5_at, fake.modules.game.handle_hash
  local bytes, entries = {}, {}
  for i, t in ipairs(list) do
    local a, b = tostring(t.e):match("^entity 0?[xX]?(%x+):0?[xX]?(%x+)$")
    a, b = math.tointeger(tonumber(a, 16)), math.tointeger(tonumber(b, 16))
    local record, object, p = 0x7300000 + i * 4096, 0x7400000 + i * 4096, W.frame(t.e)
    bytes[i], entries[i] = string.char(hash(a, b) & 0x7F), string.pack("<i8i8i8", a, b, record)
    fake.memory[record + 0x18] = string.pack("<i8", object)
    fake.memory[object + 0x70] = string.pack("<fffi2i2", p.x - 32, p.y, p.z, 1, 0)
    fake.memory[object + 0x9C] = string.pack("<I4I4", 3 << 17 | i, t.place)
    fake.memory[object + 0xA0] = string.pack("<I4", t.place)
    fake.memory[0x7500000 + (i * 2 + 1) * 2] = string.pack("<I2", t.part and 7 or 0xFFFF)
  end
  local n = #list
  fake.memory[at.OBJECTS], fake.memory[at.OBJECTS + 8] = string.pack("<I4", 1), string.pack("<i8", 0x7200000)
  fake.memory[0x7200000] = table.concat(bytes) .. string.rep("\x80", 16 - n) .. table.concat(entries) .. string.rep("\0", (16 - n) * 24)
  local kind = at.PARTS + 3 * 0x238
  fake.memory[kind + 0x14], fake.memory[kind + 0x68], fake.memory[kind + 0x20] = string.pack("<I4", 2), "\x01", string.pack("<i8", 0x7500000)
end

test("PS5: a thing in another place without the part the game writes to is never attached: that ended the game", function()
  for _, c in ipairs({{1, true, true}, {1, false, true}, {2, true, true}, {2, false, false}}) do
    W.load()
    W.ps5()
    objects({{e = fake.player, place = 1, part = true}})
    local can = W.thing("object", V.new(0, 3, 0.1), V.new(0.05, 0.05, 0.1))
    fake.press("PAGEDOWN")
    ok(active(), "active")
    objects({{e = fake.player, place = 1, part = true}, {e = W.ball, place = 1, part = true}, {e = can, place = c[1], part = c[2]}})
    local tried = false
    local attach = fake.natives["ENTITY::ATTACH_ENTITY_TO_ENTITY"]
    fake.natives["ENTITY::ATTACH_ENTITY_TO_ENTITY"] = function(e, ...)
      if e == can then tried = true end
      return attach(e, ...)
    end
    W.walk(0, 2, 200)
    eq(tried, c[3], "place " .. c[1] .. ", part " .. tostring(c[2]))
    ok(active(), "still on")
  end
end)

test("PS5: when you aren't in that table, nothing is checked and all goes on as before", function()
  W.load()
  W.ps5()
  local can = W.thing("object", V.new(0, 3, 0.1), V.new(0.05, 0.05, 0.1))
  fake.press("PAGEDOWN")
  W.walk(0, 2, 200)
  eq(can.parent, W.ball, "the can")
end)

test("PS5: before the game's table of changed things is full only small things stop, people still stick", function()
  for _, used in ipairs({100, 390}) do
    W.load()
    W.ps5()
    tables(400, 100, 1850, 500)
    local at = W.ps5_at
    for i, k in ipairs({"PARTSCHANGED", "THINGSCHANGED"}) do
      local p = 0x7600000 + i * 4096
      fake.memory[at[k]], fake.memory[p] = string.pack("<I8", p), string.pack("<I8I4I4I4", 0, 16, 400, used)
    end
    local can = W.thing("object", V.new(0, 3, 0.1), V.new(0.05, 0.05, 0.1))
    local cat = W.thing("ped", V.new(0.1, 3, 0.1), V.new(0.05, 0.05, 0.1), {fish = true})
    fake.press("PAGEDOWN")
    W.walk(0, 2, 200)
    eq(can.parent, used == 100 and W.ball or nil, "the can with " .. used)
    eq(cat.parent, W.ball, "the cat with " .. used)
  end
end)

test("PS5: 33 ms a frame isn't slow, and fewer things show when it is", function()
  W.load()
  local game = fake.modules.game
  eq(game.most(180, 1), 180, "a PC")
  W.ps5()
  fake.press("PAGEDOWN")
  eq(game.pace(24, 30), 36, "good")
  eq(game.most(180, 0), 120, "all well")
  eq(game.most(180, 1), 60, "slow")
end)

-- What plugin/map.cpp does there: an answer in memory, and an event that says where.
local PIECE = "<I8I8I4I4" .. string.rep("f", 18)
local function answers(list, number)
  local at = 0x7000000
  fake.models[0x1234] = {name = "wall", kind = "object"}
  local function pack()
    local s = {string.pack("<I4I4", number or 1, #list)}
    for _, p in ipairs(list) do
      local v = {p.key, p.e, p.i, p.n}
      for _, t in ipairs({p.m, p.lo, p.hi}) do for _, x in ipairs(t) do v[#v + 1] = x end end
      s[#s + 1] = string.pack(PIECE, table.unpack(v))
    end
    local bytes = table.concat(s)
    for from = 0, #bytes - 1, 4096 do fake.memory[at + from] = bytes:sub(from + 1, from + 4096) end
  end
  fake.mod_vh.on("gtamap_near", function()
    pack()
    fake.mod_vh.emit("gtamap_list", {at = string.format("%x", at), number = 1, count = #list})
  end)
  fake.mod_vh.on("gtamap_make", function(_, v)
    local e = fake.mod_vh.spawn_object(tonumber(v.key), V.new(v.x, v.y, v.z))
    local a, b = tostring(e):match("^entity 0?[xX]?(%x+):0?[xX]?(%x+)$")
    fake.mod_vh.emit("gtamap_made", {id = v.id, a = a or "0", b = b or "0"})
  end)
end
local function wall(e, at, half)
  return {key = 0x1234, e = e, i = 0, n = 1, m = {1, 0, 0, at.x, 0, 1, 0, at.y, 0, 0, 1, at.z}, lo = {-half.x, -half.y, -half.z}, hi = {half.x, half.y, half.z}}
end
local function sent(name, has)
  local n = 0
  for _, e in ipairs(fake.emitted) do if e.name == name and (not has or e.json:find(has, 1, true)) then n = n + 1 end end
  return n
end

test("PS5: the plugin's answer is read from memory, over 4096 bytes too, and the wall sticks", function()
  W.load()
  W.ps5()
  local list, half = {}, V.new(1, 0.05, 0.5)
  for i = 1, 95 do list[i] = wall(0xA000 + i, V.new(500 + i, 500, 0.5), half) end
  list[96] = wall(0xFFFFFFFF0000BEEF, V.new(0, 4, 0.5), half)
  answers(list)
  fake.press("PAGEDOWN")
  ok(active(), "active: " .. tostring(fake.last_note()))
  W.walk(0, 2, 200)
  eq(sent("gtamap_take"), 1, "taken")
  eq(sent("gtamap_take", "0xFFFFFFFF0000BEEF"), 1, "that one")
end)

test("PS5: an answer that was overwritten meanwhile is left alone", function()
  W.load()
  W.ps5()
  answers({wall(0xBEEF, V.new(0, 4, 0.5), V.new(1, 0.05, 0.5))}, 2)
  fake.press("PAGEDOWN")
  W.walk(0, 2, 200)
  eq(sent("gtamap_take"), 0, "taken")
end)

test("PS5: what finds no room among the events goes the next frame, unless all is back already", function()
  W.load()
  W.ps5()
  fake.press("PAGEDOWN")
  local g, emit, room = fake.modules.game, fake.mod_vh.emit, 0
  fake.mod_vh.emit = function(...)
    if room == 0 then return false end
    room = room - 1
    return emit(...)
  end
  for i = 1, 5 do g.map_hide("0x" .. i) end
  eq(sent("gtamap_take"), 0, "no room")
  room = 3
  fake.frame()
  eq(sent("gtamap_take"), 3, "three")
  g.map_back()
  room = 9
  fake.frame()
  eq(sent("gtamap_take"), 3, "no more of them")
  ok(sent("gtamap_back") >= 1, "back")
end)

test("a big ball and what is on it are drawn from as far as its camera goes, and as before once they are off it", function()
  for _, ps5 in ipairs({true, false}) do
    W.load(9.5)   -- a PS5's ball stops growing at 10 here, where the size of its tables isn't known
    if ps5 then W.ps5() end
    local shed = W.thing("object", V.new(0, 25, 4), V.new(4, 4, 4), {seen = 45})
    local tower = W.thing("object", V.new(5, 34, 4), V.new(4, 4, 4), {seen = 3000})
    fake.press("PAGEDOWN")
    ok(active(), "active: " .. tostring(fake.last_note()))
    W.walk(0, 3, 600)
    local round = fake.mod_vh.exports.round()
    ok(W.ball.seen >= 3.2 + 4 * round.radius, "the ball: " .. tostring(W.ball.seen) .. " with a radius of " .. round.radius)
    eq(shed.parent, W.ball, "the shed")
    ok(shed.seen >= 3.2 + 4 * round.radius, "the shed: " .. shed.seen)
    eq(tower.seen, 3000, "one that was seen from further away already")
    fake.press("PAGEDOWN")
    eq(shed.seen, 45, "the shed, afterwards")
    eq(tower.seen, 3000, "the tower, afterwards")
  end
end)

test("a small ball leaves the game's own distances alone", function()
  W.load()
  W.ps5()
  local set, n = fake.natives["ENTITY::SET_ENTITY_LOD_DIST"], 0
  fake.natives["ENTITY::SET_ENTITY_LOD_DIST"] = function(...) n = n + 1 set(...) end
  local can = W.thing("object", V.new(0, 3, 0.1), V.new(0.05, 0.05, 0.1))
  fake.press("PAGEDOWN")
  W.walk(0, 2, 200)
  eq(can.parent, W.ball, "the can")
  eq(n, 0, "changes")
end)
