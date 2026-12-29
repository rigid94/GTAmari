-- The sea: the ball floats, comes down with a diver and gets out again, and fish stick. Run offline: lua tools/test.lua
local W = dofile("tools/world.lua")
local V = require("core.vec")

-- Land up to y = 5 with its top at 0; beyond it the sea, its bed at -8.
local function coast()
  W.load()
  W.walls = {{min = V.new(-500, -500, -20), max = V.new(500, 5, 0)}, {min = V.new(-500, 5, -20), max = V.new(500, 500, -8)}}
  W.sea = {top = -0.5, from = 5}
  fake.files["gtamari.ini"] = "float = off\n"   -- the tests of FLOAT are at the end
end
local function on() fake.press("PAGEDOWN") if not fake.mod_vh.exports.is_active() then error(fake.last_note(), 2) end end

test("water: the ball floats in front of a swimmer, dives with them, and climbs the quay after them", function()
  coast()
  fake.player.pos = V.new(0, 20, -0.6)
  on()
  W.walk(0, 1.5, 200)
  local b = W.ball.pos
  ok(math.abs(b.z + 0.5) < 0.05, "half sunk, at " .. b.z)
  ok(b.y > fake.player.pos.y + 0.5, "in front")
  ok(W.cam.pos.z > -0.2, "the camera is over the water")
  fake.player.pos = V.new(0, fake.player.pos.y, -5)
  W.walk(0, 1.5, 120)
  ok(math.abs(W.ball.pos.z + 5) < 0.1, "beside the diver, at " .. W.ball.pos.z)
  fake.player.pos = V.new(0, fake.player.pos.y, -7.9)
  W.walk(0, 1.5, 60)
  ok(W.cam.pos.z < -0.8, "the camera is under water too")
  ok(W.ball.pos.z > -7.7, "not in the sea bed, at " .. W.ball.pos.z)
  fake.player.pos = V.new(0, 8, -0.6)
  W.walk(math.pi, 1.5, 200)
  fake.player.pos = V.new(0, 3, 1)
  W.walk(math.pi, 1.5, 120)
  ok(W.ball.pos.z > 0.3, "on land, at " .. W.ball.pos.z)
  ok(math.abs(fake.player.pos.z - 1) < 0.01, "and you stand on it")
end)

test("water: off the quay the ball falls in and floats", function()
  coast()
  on()
  W.walk(0, 1.5, 200)
  ok(math.abs(W.ball.pos.z + 0.5) < 0.05, "afloat, at " .. W.ball.pos.z)
end)

test("water: a fish has its own size and sticks; a person of the same ball doesn't", function()
  coast()
  fake.player.pos = V.new(0, 20, -0.6)
  local fish = W.thing("ped", V.new(0, 23, -0.6), V.new(0.05, 0.25, 0.1), {fish = true})
  local person = W.thing("ped", V.new(0.3, 25, -0.6), V.new(0.05, 0.25, 0.1))
  on()
  W.walk(0, 1.5, 250)
  ok(fish.parent == W.ball, "the fish")
  ok(person.parent == nil, "the person")
  fake.press("PAGEDOWN")
  ok(fish.parent == nil and V.dist(fish.pos, V.new(0, 23, -0.6)) < 0.01, "back in the sea")
end)

test("the stick rolls the ball through a pool and out again, you behind it", function()
  coast()
  W.sea = {top = -0.3, from = 5, to = 15}
  W.walls[2].min.z, W.walls[2].max = -20, V.new(500, 15, -2)
  W.walls[3] = {min = V.new(-500, 15, -20), max = V.new(500, 500, 0)}
  W.view = V.new(0, 0, 0)
  on()
  fake.pad_state = {lx = 0, ly = 1}
  for _ = 1, 420 do fake.frame() end
  ok(W.ball.pos.y > 18, "out of it: " .. W.ball.pos.y .. " z " .. W.ball.pos.z)
  ok(fake.player.pos.y > 15 and fake.player.pos.z > 0.5, "you too: " .. fake.player.pos.y .. " " .. fake.player.pos.z)
end)

local function carried()
  coast()
  fake.files["gtamari.ini"] = nil
  W.view = V.new(0, 0, 0)
end
local function drive(n)
  fake.pad_state = {lx = 0, ly = 1}
  for _ = 1, n do fake.frame() end
end

test("water carries the ball and you, and lets go of you at the end", function()
  carried()
  local weight = {}
  fake.natives["ENTITY::SET_ENTITY_HAS_GRAVITY"] = function(e, yes) assert(e == fake.player) weight[#weight + 1] = yes end
  on()
  drive(300)
  ok(fake.player.pos.y > 8, "out on the water: " .. fake.player.pos.y)
  ok(math.abs(fake.player.pos.z - 0.5) < 0.05, "your feet are on it: " .. fake.player.pos.z)
  ok(W.ball.pos.z > -0.5 + 0.2, "the ball too: " .. W.ball.pos.z)
  fake.pad_state = {lx = 0, ly = 0}
  for _ = 1, 60 do fake.player.pos.z = fake.player.pos.z - 0.02 fake.frame() end
  ok(math.abs(fake.player.pos.z - 0.5) < 0.05, "standing still as well: " .. fake.player.pos.z)
  eq(weight[#weight], false, "no weight")
  fake.press("PAGEDOWN")
  eq(weight[#weight], true, "weight again")
end)

test("a small ball gets out over a canal wall far too high to climb, but not up a house", function()
  for _, high in ipairs({3, 30}) do
    carried()
    W.sea.to = 15
    W.walls[2].max.y = 15
    W.walls[3] = {min = V.new(-500, 15, -20), max = V.new(500, 500, high)}
    on()
    drive(700)
    if high == 3 then
      ok(W.ball.pos.y > 17 and W.ball.pos.z > 3, "out: " .. W.ball.pos.y .. " " .. W.ball.pos.z)
      ok(fake.player.pos.y > 15 and math.abs(fake.player.pos.z - 4) < 0.1, "you too: " .. fake.player.pos.y .. " " .. fake.player.pos.z)
    else
      ok(W.ball.pos.y < 15 and W.ball.pos.z < 1, "still in front of it: " .. W.ball.pos.y .. " " .. W.ball.pos.z)
    end
  end
end)

test("you sink in water the game doesn't tell of: up you both come", function()
  carried()
  fake.natives["WATER::GET_WATER_HEIGHT"] = function() return false end
  fake.player.pos = V.new(0, 20, -1.5)
  on()
  drive(200)
  ok(fake.player.pos.z > -0.7, "you: " .. fake.player.pos.z)
  ok(W.ball.pos.z > -1.2, "the ball: " .. W.ball.pos.z)
end)
