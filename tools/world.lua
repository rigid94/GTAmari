-- A small solid world for the tests, on top of fake-game.lua: flat ground, walls, and box-shaped things that rays hit,
-- that can be attached to each other and found near a point. local W = dofile("tools/world.lua"); W.setup()
package.path = "./mod/?.lua;" .. package.path
local V = require("core.vec")
local W = {}
local BALL = 0x3825F6DC8F9E6116

-- Where E is now, through whatever it is attached to: position, rotation matrix.
function W.frame(e)
  local rot = V.from_euler(e.rot or {x = 0, y = 0, z = e.heading or 0})
  if not e.parent or e.scene then return e.pos, rot end   -- SCENE: attached or not, it holds a person in their place
  local p, r = W.frame(e.parent)
  return V.add(p, V.apply(r, e.offset)), V.mul(r, V.from_euler(e.offset_rot))
end

-- The first time the ray o + t*d (t in 0..1) enters the box MIN..MAX, with the side's normal. From inside: nothing.
local function ray_box(o, d, min, max)
  local t0, t1, normal = -math.huge, math.huge, nil
  for _, k in ipairs({"x", "y", "z"}) do
    if math.abs(d[k]) < 1e-9 then
      if o[k] < min[k] or o[k] > max[k] then return nil end
    else
      local a, b, s = (min[k] - o[k]) / d[k], (max[k] - o[k]) / d[k], -1
      if a > b then a, b, s = b, a, 1 end
      if a > t0 then t0, normal = a, {x = 0, y = 0, z = 0} normal[k] = s end
      t1 = math.min(t1, b)
    end
  end
  if t0 > t1 or t0 < 0 or t0 > 1 then return nil end
  return t0, normal
end

function W.thing(kind, pos, half, extra)
  local e = fake.vehicle(#fake.entities + 100, pos)
  e.kind, e.box, e.rot = kind, {min = V.scale(half, -1), max = half}, {x = 0, y = 0, z = 0}
  for k, v in pairs(extra or {}) do e[k] = v end
  W.model(fake.mod_vh.model_key(e), e.box)
  return e
end
function W.wall(min, max) W.walls[#W.walls + 1] = {min = min, max = max} end

local FLAG = {vehicle = 2, object = 16}
local function cast(from, to, flags, ignore)
  local d, best = V.sub(to, from), {t = 2}
  local len2 = math.max(V.dot(d, d), 1e-9)
  if flags & 1 ~= 0 then
    for _, w in ipairs(W.walls) do
      local t, n = ray_box(from, d, w.min, w.max)
      if t and t < best.t then best = {t = t, normal = n} end
    end
  end
  for _, e in ipairs(fake.entities) do
    if e.box and not e.deleted and (not e.ghost or W.rays_hit_attached and e.kind == "vehicle" and e.parent) and e ~= ignore and flags & (FLAG[e.kind] or 0) ~= 0 then
      local p = e.parent and W.frame(e) or e.pos
      local along = math.max(0, math.min(1, V.dot(V.sub(p, from), d) / len2))
      if V.dist(p, V.add(from, d, along)) <= V.len(e.box.max) then   -- else it can't touch the box
        local _, r = W.frame(e)
        local back = V.transpose(r)
        local t, n = ray_box(V.apply(back, V.sub(from, p)), V.apply(back, d), e.box.min, e.box.max)
        if t and t < best.t then best = {t = t, normal = V.apply(r, n), entity = e} end
      end
    end
  end
  if best.t <= 1 then best.point = V.add(from, d, best.t) return best end
end

local function write(address, fmt, ...)
  assert(address % 16 == 0, "a pointer that isn't 16-byte aligned: the game would crash")
  local b, off = fake.at(address)
  assert(b, "a pointer to nowhere")
  local bytes = string.pack(fmt, ...)
  assert(off + 16 <= #b.bytes, "the native writes past the buffer")
  b.bytes = b.bytes:sub(1, off) .. bytes .. b.bytes:sub(off + #bytes + 1)
end

function W.setup()
  W.walls = {{min = V.new(-1000, -1000, -10), max = V.new(1000, 1000, 0)}}
  fake.version = "0.30.0"
  fake.player.pos, fake.player.kind = {x = 0, y = 0, z = 1}, "ped"
  fake.models[BALL] = {name = "prop_am_swissball_01a", kind = "object"}
  W.models()
  local n, sets, results = fake.natives, {}, {}
  n["ENTITY::GET_ENTITY_COORDS"] = function(e) local p = W.frame(e) return V.new(p.x, p.y, p.z) end
  n["ENTITY::GET_ENTITY_ROTATION"] = function(e) local _, r = W.frame(e) return V.to_euler(r) end
  n["ENTITY::SET_ENTITY_ROTATION"] = function(e, r) e.rot = V.new(r.x, r.y, r.z) end
  n["ENTITY::SET_ENTITY_COORDS_NO_OFFSET"] = function(e, p) e.pos = V.new(p.x, p.y, p.z) end
  n["ENTITY::SET_ENTITY_COLLISION"] = function(e, on) e.ghost = not on end
  n["ENTITY::GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS"] = function(e, o)
    local p, r = W.frame(e)
    return V.add(p, V.apply(r, o))
  end
  n["ENTITY::IS_ENTITY_A_PED"] = function(e) return e.kind == "ped" end
  n["ENTITY::IS_ENTITY_A_VEHICLE"] = function(e) return e.kind == "vehicle" end
  n["ENTITY::IS_ENTITY_A_MISSION_ENTITY"] = function(e) return e.mission == true end
  n["ENTITY::IS_ENTITY_ATTACHED"] = function(e) return e.parent ~= nil end
  n["ENTITY::IS_ENTITY_ATTACHED_TO_ENTITY"] = function(e, to) return e.parent ~= nil and e.parent == to end
  n["ENTITY::IS_ENTITY_ATTACHED_TO_ANY_OBJECT"] = function(e) return e.parent ~= nil and e.parent.kind == "object" end
  n["TASK::CLEAR_PED_TASKS_IMMEDIATELY"] = function(e) e.scene = nil end
  n["ENTITY::IS_ENTITY_DEAD"] = function(e) return e.dead == true end
  n["ENTITY::ATTACH_ENTITY_TO_ENTITY"] = function(e, to, _, offset, rot)
    assert(e.kind ~= "object" or (e.pins or 0) > 0, "an object that isn't pinned: the game would forget its handle")
    e.parent, e.offset, e.offset_rot = to, offset, rot
  end
  n["ENTITY::SET_ENTITY_VISIBLE"] = function(e, on) e.hidden = not on end
  n["ENTITY::IS_ENTITY_VISIBLE"] = function(e) return not e.hidden end
  -- W.sea: {top =, from =}: water with its surface at TOP where y is over FROM. The player swims when under it.
  W.sea = nil
  n["PED::IS_PED_HUMAN"] = function(e) return not e.fish end
  n["PED::IS_PED_SWIMMING"] = function(e) return W.sea ~= nil and e.pos.y > W.sea.from and e.pos.y < (W.sea.to or 1e9) and e.pos.z < W.sea.top + 0.1 end
  n["PED::IS_PED_SWIMMING_UNDER_WATER"] = function() return false end
  n["WATER::GET_WATER_HEIGHT"] = function(at, address)
    if not W.sea or at.y < W.sea.from or at.y > (W.sea.to or 1e9) then return false end
    write(address, "<ffff", W.sea.top, 0, 0, 0)
    return true
  end
  W.pins = 0   -- not let go yet
  local pinned = {}
  n["ENTITY::_PIN_MAP_ENTITY"] = function(e)
    pinned[#pinned + 1], e.pins, W.pins = e, (e.pins or 0) + 1, W.pins + 1
    return #pinned
  end
  n["ENTITY::_GET_PINNED_MAP_ENTITY"] = function(pin) return pinned[pin] end
  n["ENTITY::_UNPIN_MAP_ENTITY"] = function(pin)
    local e = assert(pinned[pin], "no such pin")
    pinned[pin], e.pins, W.pins = false, e.pins - 1, W.pins - 1
  end
  n["ENTITY::DETACH_ENTITY"] = function(e) e.pos = W.frame(e) e.parent = nil end
  n["ENTITY::DELETE_ENTITY"] = function(address)
    local b, off = fake.at(address)
    local e = b:entity(off)
    assert(e and e ~= fake.player, "DELETE_ENTITY of nothing, or of the player")
    e.deleted = true
  end
  n["ENTITY::SET_ENTITY_VELOCITY"] = function(e, v) e.vel = V.new(v.x, v.y, v.z) end   -- noted; things don't fly here
  n["PHYSICS::ACTIVATE_PHYSICS"] = function(e) e.awake = true end
  n["PED::IS_PED_IN_VEHICLE"] = function(p, v) return p == fake.player and fake.player_vehicle == v end
  n["ITEMSET::CREATE_ITEMSET"] = function() sets[#sets + 1] = {} W.open = (W.open or 0) + 1 return #sets end
  n["ITEMSET::DESTROY_ITEMSET"] = function(s) sets[s] = {} W.open = W.open - 1 end
  n["ITEMSET::GET_ITEMSET_SIZE"] = function(s) return #sets[s] end
  n["ITEMSET::GET_INDEXED_ITEM_IN_ITEMSET"] = function(i, s) return sets[s][i + 1] end
  n["ENTITY::_GET_ENTITIES_NEAR_POINT"] = function(at, radius, s, kind)
    local names = {"ped", "vehicle", "object"}
    local all = {fake.player, table.unpack(fake.entities)}
    for _, e in ipairs(all) do
      if not e.deleted and e.kind == names[kind] and V.dist(W.frame(e), at) <= radius then
        table.insert(sets[s], e.id)
      end
    end
    return #sets[s]
  end
  -- One script camera: W.cam = {pos, rot, shown}. W.view: how the game's own camera is turned. W.cams: not destroyed yet.
  W.cam, W.cams, W.view = nil, 0, V.new(0, 0, 0)
  local function cam(id) assert(id == 7 and W.cam, "no such camera") return W.cam end
  n["CAM::CREATE_CAMERA"] = function() W.cam, W.cams = {}, W.cams + 1 return 7 end
  n["CAM::DESTROY_CAM"] = function(id) assert(not cam(id).shown, "destroyed while shown") W.cam, W.cams = nil, W.cams - 1 end
  n["CAM::SET_CAM_COORD"] = function(id, p) cam(id).pos = V.new(p.x, p.y, p.z) end
  n["CAM::SET_CAM_ROT"] = function(id, r) cam(id).rot = V.new(r.x, r.y, r.z) end
  n["CAM::SET_CAM_FOV"] = function(id, f) cam(id).fov = f end
  n["CAM::SET_CAM_ACTIVE"] = function(id, on) cam(id).active = on end
  n["CAM::RENDER_SCRIPT_CAMS"] = function(on)
    if on then assert(W.cam and W.cam.active and W.cam.pos, "nothing to show") end
    if W.cam then W.cam.shown = on end
  end
  n["CAM::GET_GAMEPLAY_CAM_ROT"] = function() return W.view end
  n["CAM::GET_GAMEPLAY_CAM_FOV"] = function() return 50.0 end
  local function by_id(id)
    if id == fake.player.id then return fake.player end
    for _, e in ipairs(fake.entities) do if e.id == id then return e end end
  end
  for _, k in ipairs({"PED", "VEHICLE", "OBJECT"}) do n["MISC::_GET_" .. k .. "_FROM_INDEXED_ITEM"] = by_id end
  n["SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE"] = function(from, to, flags, ignore)
    results[#results + 1] = cast(from, to, flags, ignore) or false
    return #results
  end
  n["SHAPETEST::GET_SHAPE_TEST_RESULT"] = function(id, hit, point, normal, entity)
    local r = results[id]
    results[id] = false
    write(hit, "<i8", r and 1 or 0)
    if r then
      write(point, "<ffff", r.point.x, r.point.y, r.point.z, 0)
      write(normal, "<ffff", r.normal.x, r.normal.y, r.normal.z, 0)
      write(entity, "<i8i8", r.entity and r.entity.id or 0, 0)
    end
    return 2
  end
end

-- The game's table of model sizes, as mod/game.lua reads it: KEY (one key per bucket is enough) has the box MIN..MAX.
local TABLE, BUCKETS = 0x76D5CD0, 10007
function W.model(key, box)
  local base, m = fake.game_base, fake.memory
  local at = base + TABLE + 0x58 * (((key >> 1) % BUCKETS * 2 + (key & 1)) % BUCKETS)
  W.slots = W.slots + 1
  local i = W.slots
  local keys, slots, record = 0x10000000 + i * 0x1000, 0x20000000 + i * 0x1000, 0x30000000 + i * 0x1000
  m[at + 0xC], m[at + 0x10], m[at + 0x20] = string.pack("<I4", 2), string.pack("<i8", keys), string.pack("<i8", slots)
  m[keys] = string.pack("<i8i8", ~key, key)   -- the second of two
  m[slots + 4] = string.pack("<I4", i | 0xC00000)   -- the top bits are something else's
  m[0x40000000 + i * 16] = string.pack("<i8", record)
  m[record + 0x30] = string.pack("<ffffffff", box.min.x, box.min.y, box.min.z, 200, box.max.x, box.max.y, box.max.z, 15)
end
function W.models()
  local base, m = fake.game_base, fake.memory
  W.slots = 0
  m[base + TABLE + 4] = string.pack("<I4", BUCKETS)
  m[base + 0x76D5C98], m[base + 0x76D5CA0] = string.pack("<i8", 0x40000000), string.pack("<I4", 16)
  local f = assert(io.open("mod/game.lua"))
  for at, code in f:read("a"):gmatch("%[(0x%x+)%] = \"(%x+)\"") do
    m[base + math.tointeger(tonumber(at))] = code:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end)
  end
  f:close()
  W.model(BALL, {min = V.new(-0.35, -0.35, -0.35), max = V.new(0.35, 0.35, 0.35)})
end

-- The same world on a PS5: none of the PC's code or tables, and the PS5 game's table of models at its own addresses, with
-- a bit for each record that counts. For the tests that follow in this one: call it after W.load.
local PC_MODEL
function W.ps5()
  local text = assert(io.open("mod/game.lua")):read("a")
  local line = assert(text:match("name = \"01%.002%.001\"(.-)}"), "no PS5 addresses")
  local at = {}
  for name, v in line:gsub("_", ""):gmatch("(%u+) = (0x%x+)") do at[name] = math.tointeger(tonumber(v)) end
  W.ps5_at = at
  local base, m = fake.game_base, fake.memory
  local bits = {}
  local function move()
    local first, last = base + TABLE, base + TABLE + 8 + 0x58 * BUCKETS
    local moved = {}
    for from, bytes in pairs(m) do
      if from >= first and from <= last then moved[from] = bytes end
    end
    for from, bytes in pairs(moved) do m[from], m[from - first + at.TABLE] = nil, bytes end
    for i = 1, W.slots do
      if bits[i] == nil then bits[i] = true end
    end
    for byte = 0, W.slots // 8 do
      local v = 0
      for bit = 0, 7 do if bits[byte * 8 + bit] then v = v | 1 << bit end end
      m[0x50000000 + byte] = string.char(v)
    end
  end
  m[at.POOL], m[at.STRIDE], m[at.THERE] = string.pack("<i8", 0x40000000), string.pack("<I4", 16), string.pack("<i8", 0x50000000)
  for from in pairs(m) do if from >= base and not (from >= base + TABLE and from <= base + TABLE + 8 + 0x58 * BUCKETS) then m[from] = nil end end
  move()
  PC_MODEL = PC_MODEL or W.model
  W.model = function(key, box) PC_MODEL(key, box) move() return W.slots end
  W.forget = function(slot) bits[slot] = false move() end   -- its record is no longer there
  return W.model(fake.mod_vh.model_key(fake.player), {min = V.new(-0.9, -0.3, -1), max = V.new(0.9, 0.3, 0.9)})
end

-- What the mod spawned last, at first the ball: a script's own object needs no pin (it gets its real shape as it is spawned, before the mod measures it).
function W.load(big)   -- BIG: the ball's radius, else its own
  W.model = PC_MODEL or W.model
  W.setup()
  fake.load("mod")
  local spawn, g = fake.mod_vh.spawn_object, fake.modules.game
  local dims = g.dims
  g.dims = function(e, kind)
    if big and e == W.ball then return {min = V.new(-big, -big, -big), max = V.new(big, big, big)}, 1 end
    return dims(e, kind)
  end
  fake.mod_vh.spawn_object = function(...)
    local e = spawn(...)
    if e then e.pins = 1 local r = 0.35 e.box = {min = V.new(-r, -r, -r), max = V.new(r, r, r)} W.ball = e end
    return e
  end
end
function W.walk(heading, speed, frames)
  fake.player.heading = heading
  for _ = 1, frames do
    fake.player.pos = V.add(fake.player.pos, V.forward(heading), speed * fake.frame_ms / 1000)
    fake.frame()
  end
end

return W
