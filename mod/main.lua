-- GTAmari: a ball in front of you that everything small enough sticks to. Page Down, or L1 + D-pad Down, turns it
-- on and off (gtamari.ini has the key and other settings). Off puts everything back where it was. How it works: docs/HOW-IT-WORKS.md.
local V = require("core.vec")
local roll = require("core.roll")
local size = require("core.size")
local stick = require("core.stick")
local knock = require("core.knock")
local camera = require("core.camera")
local goal = require("core.goal")
local map = require("core.map")
local model_key = require("core.hash")
local settings = require("core.settings")
local game = require("game")
local sound = require("sound")

local BALL_RADIUS = 0.425   -- used when the ball can't be measured
local FEET = 1.0           -- a ped's position is about 1 m above its feet
local SCAN_MS, BIG_SCAN_MS = 100, 200   -- a big ball (over 2 m) covers more ground at a time, among more things
local MOST_ITEMS = 180
local FULL_LOOK = 90       -- things shown on the ball: down to this many the smallest make room when handles get low
local BURY_MS = 500        -- one at a time
local SNAP = 20.0          -- m: further than this from its place, the ball jumps there (you were teleported)

local HURRY = 2.5          -- times as fast as the game would have you walk and run
local BLOCKED_MS = 300     -- not while the ball is stuck, or you are put back all the harder
local HIT_MS = 700         -- one crash counts once
local LOOSE_MS = 1500      -- what was knocked off can't stick again for this long
local BUDGET = 0.0015      -- s: the search for things to pick up goes on next frame after this long
local COPY_MS, COPY_SLOW_MS = 60, 400   -- a copy costs a hitch: this long until the next one, and while the game is slow
local PASSES = 12          -- how many things a ray goes on through
local MAP_MS = 1000        -- how often the plugin is asked for the buildings and walls around
local MOST_COPIES = 150    -- pieces of rows, see split()
local HANDLES_LOW, HANDLES_OUT = 420, 330   -- handles left, see game.handles(): from the first the smallest things on the ball make room, under the second nothing is searched or copied
local SPARE = 60           -- places left to the game, see game.room()
local LARGE = 0.5          -- of the ball's radius: from here on a thing lands with a thud
local AHEAD = 5            -- m: a row this near gets its copies
local REACH = 0.7          -- m in front of you: an invisible wall this near is stepped through
local PACE = 0.8           -- m/s towards a wall: from here on you mean to go over it
local HOP = 0.9            -- m past it, or the next floor up to HOP_MOST m on: many buildings have no floor inside
local HOP_MOST = 40
local HOP_MS = 500         -- after finding none, how long until the next look
local DEEP = 300           -- m: with nothing solid this far down you are under the map
local SINK = 1.5           -- m/s: after a fall the street isn't suddenly something high up that the ball could take

-- nil while the mode is off: {entity, pos, rot, radius, least, angle, items, count, scan_at, last, vel, stood,
-- hit_at, loose, goal, cam}. GOAL: see core/goal.lua. CAM: {id =, radius =, distance =}, id nil when the game refused a camera. LOOSE: what was knocked off: {item =, free_at =} each. It still goes home when the mode ends. BURIED: items past the limit, see bury().
-- NEAR: map pieces the plugin listed. FIT: those of them the ball can take now. TAKEN: by id. GONE: the taken ones, see
-- core/map.lua. REACH: how far from the ball's middle they stick out.
-- LEVEL: the height of the ground you are on. GROUND: that under the ball. SEA: {top =, bed =} heights while the ball floats. LIFT: it is on its way out.
local ball

local cfg   -- see core/settings.lua
local refused = {}   -- models the game can't attach, by key

-- Reads the settings file, and makes it when there is none.
local function read_settings()
  local text = vh.read_file(settings.FILE)
  if not text then
    local ok, err = pcall(vh.write_file, settings.FILE, settings.TEXT)
    if not ok then vh.log("could not make " .. settings.FILE .. ": " .. tostring(err)) end
  end
  local problems
  cfg, problems = settings.parse(text)
  for _, line in ipairs(problems) do vh.log(settings.FILE .. ": not understood, the default counts: " .. line) end
  map.STREETS = cfg.streets
  sound.loudness, sound.tune = cfg.volume / 100, cfg.music / 100
  sound.music_file, sound.set = cfg.music_file, cfg.sounds
end

-- The character setting: you are that model for the round. A VicePeds custom character isn't in the game's lists of
-- names, so its key counts: worked out from the name, or written as the setting itself (0x and 16 digits, from VicePeds'
-- list.txt).
local as   -- while you are one: see game.become
local again_at = 0
local CALM_MS = {300, 1000}

local function become(name)
  if as then return end   -- still the one from the last round
  local key = name:match("^0[xX]%x+$") and math.tointeger(tonumber(name)) or vh.find_model(name) or model_key(name)
  as = game.become(key)
  if not as then vh.log(settings.FILE .. ": the game has no character " .. name .. ", so you stay yourself") end
end

local function own_again()
  if not as then return end
  local ok, done = pcall(game.unbecome, as)
  if not ok then vh.log("could not give your character back: " .. tostring(done)) end
  if not ok or done then
    as = nil
    -- by now the game has your character walking about like people in the street, and clearing that at once is too early
    for _, ms in ipairs(CALM_MS) do vh.after(ms, function() if not ball then game.calm(game.me()) end end) end
  end
end

-- ITEM off the ball: the game draws it no further than before. See look_far.
local function near_again(item)
  if item.seen_was then game.see_from(item.entity, item.seen_was) end
  item.seen_to, item.seen_was = nil, nil
end

-- ITEM.original: ITEM.entity is only a copy of it, and it waits, hidden, where it was. ITEM.pin is the original's then.
local function put_back(item)
  if item.piece then   -- the piece itself comes back with all the others, in stop()
    if not game.delete(item.entity) then vh.log("a copy could not be deleted") end
    return
  end
  if item.original then
    if not game.delete(item.entity) then vh.log("a copy could not be deleted") end
    local original = game.held(item.original, item.pin)
    if game.exists(original) then game.show(original, true) end
    return game.let_go(item.pin)
  end
  item.entity = game.held(item.entity, item.pin)
  if not game.exists(item.entity) then return game.let_go(item.pin) end
  item.sunk = nil
  near_again(item)
  game.detach(item.entity, item.pin == nil)   -- people and cars awake
  game.move(item.entity, item.pos)
  game.turn(item.entity, item.rot)
  game.show(item.entity, true)
  if item.frozen then game.freeze(item.entity, false) end
  game.let_go(item.pin)
end

local push, lead, double_back
local function things(n) return n == 1 and "1 thing" or n .. " things" end

local function stop(why)
  local b = ball
  if not b then return end
  if b.sweep then pcall(game.swept, b.sweep) end
  ball = nil   -- first, so an error below can't bring us back here
  sound.music(false)
  if b.over then pcall(game.solid, b.over.me, true) end
  if b.carried then pcall(game.weigh, b.carried, true) end
  if b.pusher then
    pcall(game.pose, b.pusher, false)
    pcall(game.steady, b.pusher, false)
  end
  if b.cam and b.cam.id then
    local ok, err = pcall(game.drop_camera, b.cam.id)
    if not ok then vh.log("could not give the camera back: " .. tostring(err)) end
  end
  pcall(game.inflate, nil)
  if b.giant then
    local ok, err = pcall(game.resize, 1)
    local ok2, err2 = pcall(game.lift, b.giant, 0)
    if not (ok and ok2) then vh.log("could not give you your size back: " .. tostring(err or err2)) end
  end
  for _, h in ipairs(b.homes) do
    local ok, err = pcall(double_back, h)
    if not ok then vh.log("could not show one again: " .. tostring(err)) end
  end
  for _, item in ipairs(b.items) do   -- one that fails must not leave the others stuck
    local ok, err = pcall(put_back, item)
    if not ok then vh.log("could not put one back: " .. tostring(err)) end
  end
  for _, item in ipairs(b.buried) do
    local ok, err = pcall(put_back, item)
    if not ok then vh.log("could not put one back: " .. tostring(err)) end
  end
  for _, l in ipairs(b.loose) do
    local ok, err = pcall(function()   -- not the car you just got into
      if l.item.original then return put_back(l.item) end
      l.item.entity = game.held(l.item.entity, l.item.pin)
      if not game.exists(l.item.entity) or game.inside(game.me(), l.item.entity) then return game.let_go(l.item.pin) end
      -- it is awake, and would fall over at home: only being let go by the ball puts it to rest
      if l.item.pin then game.attach(l.item.entity, b.entity, V.new(0, 0, 0), V.new(0, 0, 0)) end
      put_back(l.item)
    end)
    if not ok then vh.log("could not put one back: " .. tostring(err)) end
  end
  if next(b.taken) or #b.copies > 0 then game.map_back() end
  for _, p in ipairs(b.copies) do game.delete(p.copy) end   -- those on the ball are gone already
  if not game.delete(b.entity) then vh.log("the ball itself could not be deleted") end
  own_again()
  vh.notify(why or string.format("GTAmari over: %s, %s", size.text(b.radius), things(b.count)))
end

-- An error would turn the mod off with everything still stuck to the ball. So put it all back first.
local function safely(f)
  local ok, err = pcall(f)
  if ok then return end
  vh.log("error: " .. tostring(err))
  local cleaned, again = pcall(stop, "GTAmari stopped: an error (see ViceHook.log)")
  if not cleaned then vh.log("while putting things back: " .. tostring(again)) end
end

-- " in 3:00", or nothing when the timer is off
local function in_time(g) return cfg.timer and " in " .. goal.clock(g.left) or "" end

local function start()
  local ok, why = game.init()
  if not ok then return vh.notify("GTAmari can't run here: " .. why) end
  local me = game.me()
  if not game.exists(me) or game.dead(me) then return end
  if game.driving(me) then return vh.notify("Get out of the vehicle first") end
  read_settings()
  if cfg.character ~= "" then
    become(cfg.character)
    me = game.me()
  end
  local p, angle = game.pos(me), game.heading(me)
  local at = roll.target(p, angle, BALL_RADIUS)
  at.z = p.z - FEET + BALL_RADIUS
  local e = game.spawn(vh.find_model(cfg.ball) or model_key(cfg.ball), at)
  if not e and cfg.ball ~= settings.DEFAULTS.ball then
    vh.log(settings.FILE .. ": the game refused the ball " .. cfg.ball .. ", so it is the usual one")
    e = game.spawn(model_key(settings.DEFAULTS.ball), at)
  end
  if not e then
    own_again()
    return vh.notify("The game refused the ball")
  end
  local d = game.dims(e, "object")
  local radius = d and size.longest(d) / 2 or BALL_RADIUS
  game.solid(e, false)
  ball = {entity = e, pos = at, rot = V.identity(), radius = radius, least = radius, angle = angle, items = {},
    count = 0, look = 0, homes = {}, home = 0, scan_at = 0, last = vh.ticks(), vel = V.new(0, 0, 0), stood = p, level = p.z - FEET, ground = p.z - FEET, hit_at = 0, hits = {n = 0, last = 0}, loose = {}, buried = {},
    near = {}, fit = {}, taken = {}, gone = {}, rows = {}, copies = {}, map_at = 0, fit_at = 0, hop_at = 0, reach = 0,
    size = 1, asked = 1, sized = 1, lifted = 0, radii = 0, frame = 16, slow = 0, copy_at = 0, kind = 0,
    base = radius, core = radius, core_to = radius, scale = 1, asked_scale = 1, bury_at = 0, goal = goal.new()}
  sound.music(true)
  game.resize(1)   -- in case an earlier round was cut off
  local g = ball.goal
  vh.notify("GTAmari on: roll it up to " .. size.text(goal.target(g)) .. in_time(g))
end

-- Knocked off a moment ago: it can't stick yet, and it isn't in the way.
local function flying(e, model)
  for i, l in ipairs(ball.loose) do
    if l.item.model == model and not l.item.original then l.item.entity = game.held(l.item.entity, l.item.pin) end
    if l.item.model == model and game.same(l.item.entity, e) then return vh.ticks() < l.free_at, i end
  end
  return false
end

-- The size of a thing the ball can pick up now, else nil.
local function pickable(e, kind)
  if e == ball.entity then return nil end
  local d, model = game.dims(e, kind)   -- the cheapest first: there can be hundreds around a big ball
  if not d or not size.sticks(d, ball.radius) or refused[model] or not game.free(e, kind, ball.entity) or not game.visible(e)
    or e == game.me() or flying(e, model) then return nil end
  return d
end

local bury

-- The blue ball is drawn with its own radius, CORE, and always touches the ground: it is lower than the middle of the whole pile.
-- SCALE: what the plugin made of it; without the plugin it stays as it is, in the middle.
local function core_pos()
  local b = ball
  local sunk = b.inflated and math.max(0, b.radius - b.scale * b.base) or 0
  return V.new(b.pos.x, b.pos.y, b.pos.z - sunk)
end
local function hold(e, offset, rot) return game.attach(e, ball.entity, V.scale(offset, 1 / ball.scale), rot) end
game.on_inflated(function(s) if ball then ball.inflated = s end end)

-- A goal is reached: the ball itself grows to where the things on it are.
local function swell()
  local b, sum = ball, 0
  for _, item in ipairs(b.items) do sum = sum + (item.far or 0) end
  b.core_to = math.max(b.core_to, size.core(b.radius, #b.items > 0 and sum / #b.items))
end
local SWELL = 2.5   -- 1/s
local function inflate(dt)
  local b = ball
  if b.inflated and b.radius ~= b.tall then   -- it grew: up at once, its underside stays where it was
    b.pos = V.new(b.pos.x, b.pos.y, b.pos.z + b.radius - (b.tall or b.radius))
  end
  b.tall = b.radius
  if b.core_to < b.radius * size.CORE_LEAST then swell() end
  b.core_to = math.min(b.core_to, math.max(b.radius, b.least))
  b.core = b.core_to + (b.core - b.core_to) * math.exp(-SWELL * dt)
  if math.abs(b.core - b.core_to) < 0.005 * b.core_to then b.core = b.core_to end
  local want = b.core / b.base
  if math.abs(want - b.asked_scale) > 0.015 * b.asked_scale or b.core == b.core_to and math.abs(want - b.asked_scale) > 1e-3 then
    b.asked_scale = want
    game.inflate(b.entity, want)
  end
  if b.inflated and b.inflated ~= b.scale then   -- everything on it again, or it would move out with the surface
    b.scale = b.inflated
    for _, item in ipairs(b.items) do
      if item.offset then
        item.offset, item.far = stick.lift(item.offset, item.offset_rot, item.dims, b.scale * b.base)
        if item.pin and not item.original then item.entity = game.held(item.entity, item.pin) end
        if game.exists(item.entity) then hold(item.entity, item.offset, item.offset_rot) end
      end
    end
  end
end

-- The smallest thing that is shown, but not one that has just stuck. COPY: only one that holds one of the game's places.
local JUST = 5
local function smallest(copy)
  local best, least
  for i = 1, #ball.items - JUST do
    local item = ball.items[i]
    local l = size.longest(item.dims)
    if (not copy or item.piece or item.original) and (not least or l < least) then best, least = i, l end
  end
  return best
end

-- Before one more copy. When the game is nearly out of places the oldest copy goes inside the ball: its place is free
-- some frames later, so half of SPARE will do meanwhile.
local function make_room()
  if game.handles() < HANDLES_OUT then return false end
  if game.room(1, SPARE) then return true end
  local i = smallest(true)
  if i then bury(i) end
  return game.room(1, SPARE / 2)
end

-- For a thing the game can't attach: a copy of it goes on the ball. False when there can't be one.
local function swap(item, offset, rot)
  local b = ball
  local copy = make_room() and game.twin(item.entity)
  local original = game.held(item.entity, item.pin)
  if not copy then return false end
  game.solid(copy, false)
  if ball ~= b or not game.exists(original) or not hold(copy, offset, rot) then
    game.delete(copy)
    return false
  end
  game.show(original, false)
  item.entity, item.original = copy, original
  return true
end

-- See game.sink. The car may be home again before its time to hide has come.
local SINK_FRAMES = 4
local function sink(item)
  local b, n = ball, 0
  item.sunk = true
  game.sink(item.entity, item.pos)
  local function later()
    n = n + 1
    if ball ~= b or not item.sunk or not game.exists(item.entity) then return end
    if n < SINK_FRAMES then return vh.after(0, later) end
    game.show(item.entity, false)
    game.freeze(item.entity, true)
    item.frozen = true
  end
  vh.after(0, later)
end

-- The Ith thing, the oldest when there are too many, goes inside the ball: at home, but hidden until the mode ends.
function bury(i)
  local old = table.remove(ball.items, i or 1)
  if old.piece then return put_back(old) end
  if old.original then
    game.delete(old.entity)
    old.entity, old.original, old.seen_to, old.seen_was = old.original, nil, nil, nil   -- those were the copy's
    ball.buried[#ball.buried + 1] = old
    return
  end
  old.entity = game.held(old.entity, old.pin)
  if not game.exists(old.entity) then
    old.lost = true
    return game.let_go(old.pin)
  end
  near_again(old)
  game.detach(old.entity, old.pin == nil)   -- people and cars awake
  if old.car and game.sinks() then
    sink(old)
    ball.buried[#ball.buried + 1] = old
    return
  end
  game.move(old.entity, old.pos)
  game.turn(old.entity, old.rot)
  game.show(old.entity, false)
  if not old.pin then game.freeze(old.entity, true) old.frozen = true end   -- or it falls through the ground
  ball.buried[#ball.buried + 1] = old
end

-- The game forgets objects it is far from, also those the ball has, and puts a new one in the old place when you come
-- back. So one place a frame is looked at, and a new one there is hidden too. HOMES: {item =, pos =, double =, pin =}.
local HOME_NEAR = 200   -- m from the ball
local function look_home()
  local b = ball
  if #b.homes == 0 or game.handles() < HANDLES_OUT then return end
  b.home = b.home % #b.homes + 1
  local h = b.homes[b.home]
  if V.dist(h.pos, b.pos) > HOME_NEAR + b.radius then return end
  for _, e in ipairs(game.objects(h.pos, 0.5)) do
    if vh.model_key(e) == h.item.model and game.visible(e) and V.dist(game.pos(e), h.pos) < 0.3
      and not game.on(e, b.entity) and not select(2, flying(e, h.item.model)) then
      game.let_go(h.pin)
      h.double, h.pin = e, game.pin(e, "object")
      game.show(e, false)
    end
  end
end

-- At the end, before anything is put back: the new one takes the place of a thing the game forgot.
function double_back(h)
  if not h.double then return end
  local item = h.item
  local own = game.held(item.original or item.entity, item.pin)
  local double = game.held(h.double, h.pin)
  if game.exists(double) and (item.lost or not game.exists(own)) then game.show(double, true) end
  game.let_go(h.pin)
end

local function take(e, kind, d)
  local model = vh.model_key(e)
  local item = {entity = e, pin = game.pin(e, kind), dims = d, model = model, pos = game.pos(e), rot = game.rot(e)}
  local offset, rot = stick.place({pos = core_pos(), rot = ball.rot, radius = ball.radius}, item)
  if ball.inflated then offset, item.far = stick.lift(offset, rot, d, ball.scale * ball.base) end
  item.offset, item.offset_rot = offset, rot
  item.car = kind == "vehicle"
  local _, i = flying(e, model)
  if i then   -- it was on the ball before: home is still where it was first found
    local old = table.remove(ball.loose, i).item
    item.pos, item.rot = old.pos, old.rot
    for _, h in ipairs(ball.homes) do if h.item == old then h.item = item end end
    if old.original then
      game.let_go(item.pin)
      item.original, item.pin = old.original, old.pin
    else
      game.let_go(old.pin)
    end
  end
  if kind == "object" and not i then ball.homes[#ball.homes + 1] = {item = item, pos = item.pos} end
  if size.speck(d, ball.radius, ball.slow) and not item.original then
    ball.buried[#ball.buried + 1] = item
    if item.car and game.sinks() then
      sink(item)
    else
      game.show(e, false)
      if not item.pin then game.freeze(e, true) item.frozen = true end
    end
    ball.radius = size.grow(ball.radius, d)
    ball.count, ball.radii = ball.count + 1, ball.radii + size.radius(d)
    return sound.play("pop")
  end
  ball.items[#ball.items + 1] = item   -- first, so an error below still puts it back
  if kind == "ped" then game.rouse(e) end
  item.ped = kind == "ped"
  game.solid(e, false)
  if not hold(e, offset, rot) and not (item.pin and swap(item, offset, rot)) then
    refused[model] = true
    if not ball then return end   -- the mode ended while the copy was being made, and put it back
    table.remove(ball.items)
    if ball.homes[#ball.homes] and ball.homes[#ball.homes].item == item then table.remove(ball.homes) end
    e = game.held(e, item.pin)
    if game.exists(e) then game.solid(e, true) end
    return game.let_go(item.pin)
  end
  ball.radius, item.grown = size.grow(ball.radius, d)
  ball.count, ball.radii = ball.count + 1, ball.radii + size.radius(d)
  sound.play(size.radius(d) > ball.radius * LARGE and "thud" or "pop")
  if #ball.items > game.most(MOST_ITEMS, ball.slow) then bury(smallest()) end
end

-- One thing a frame: a person who isn't where they stuck (the game gave them something to do) goes back on the ball.
local ASTRAY = 2   -- m
local function look_after()
  ball.look = ball.look % math.max(1, #ball.items) + 1
  local item = ball.items[ball.look]
  if not item or not item.ped or not game.exists(item.entity) then return end
  local e = item.entity
  if game.on(e, ball.entity) and V.dist(game.pos(e), core_pos()) < V.len(item.offset) + ASTRAY then return end
  game.rouse(e)
  game.solid(e, false)
  hold(e, item.offset, item.offset_rot)
end

-- The camera moves back as the ball grows, and the game stops drawing a small thing long before that: the ball itself, which
-- is a small one drawn big, went first. So all of it is drawn from further away: the ball at once, one thing on it a frame.
local FURTHER = 1.25   -- in steps, or a growing ball would need it every frame
local function look_far()
  local b = ball
  local need = camera.seen(math.max(b.radius, b.reach / camera.BACK_BY))
  local function far(t)   -- true when it was changed
    if need <= (t.seen_to or 0) then return false end
    local was = game.seen_from(t.entity)
    if was >= need then t.seen_to = was return false end
    t.seen_was, t.seen_to = t.seen_was or was, math.ceil(need * FURTHER)
    game.see_from(t.entity, t.seen_to)
    return true
  end
  local before = b.seen_to
  if far(b) then vh.log(string.format("the ball, %.0f m, is drawn from up to %d m away; before %d", b.radius * 2, b.seen_to, before or b.seen_was)) end
  b.far = (b.far or 0) % math.max(1, #b.items) + 1
  local item = b.items[b.far]
  if item and need > (item.seen_to or 0) then
    if not item.original and not item.piece then item.entity = game.held(item.entity, item.pin) end
    if game.exists(item.entity) then far(item) end
  end
end

-- The ball ran into something that pushed it AWAY: hard hits in a row cost the items that stuck last, the outermost ones.
local function crash(away, walk)
  local now = vh.ticks()
  -- the ball swings round faster than you walk, and turning on the spot next to a wall is not a crash
  local n = knock.count(math.min(knock.impact(ball.vel, away), walk), #ball.items)
  if n == 0 or now < ball.hit_at then return end
  ball.hit_at = now + HIT_MS
  sound.play("crash")
  if not knock.row(ball.hits, now) then return end
  for i = 1, n do
    local last = #ball.items
    while last > 0 and ball.items[last].piece do last = last - 1 end   -- a building stays on
    if last == 0 then return end
    local item = table.remove(ball.items, last)
    if not item.original then item.entity = game.held(item.entity, item.pin) end
    ball.loose[#ball.loose + 1] = {item = item, free_at = now + LOOSE_MS}   -- first, as in take
    ball.radius = math.max(ball.least, size.shrink(ball.radius, item.grown or 0))
    ball.count, ball.radii = ball.count - 1, ball.radii - size.radius(item.dims)
    if game.exists(item.entity) then
      local way, d = knock.way(away, i), item.dims
      near_again(item)
      local mid = V.apply(V.from_euler(item.rot), V.scale(V.add(d.min, d.max), 0.5))
      game.detach(item.entity, true)
      game.move(item.entity, V.sub(V.add(ball.pos, way, ball.radius + size.longest(d) / 2 + 0.1), mid))
      game.turn(item.entity, item.rot)
      game.solid(item.entity, true)
      game.throw(item.entity, V.new(way.x * knock.THROW, way.y * knock.THROW, knock.THROW))
    end
  end
end

-- False while the game has little room left for changed things of the map: then only people, cars and walls stick.
local function spare_change()
  local yes = game.may_change()
  if not yes and not ball.tight then
    ball.tight = true
    vh.log("no more small things from here on, the game is nearly out of room for them: " .. game.fullness())
  end
  return yes
end

-- One kind of thing after the other, a bit each frame.
local function scan()
  if ball.radius >= game.full() then
    if not ball.full then
      ball.full = true
      vh.notify("The ball is as big as this city can take. Keep rolling!")
    end
    return
  end
  local b, began = ball, os.clock()
  if not b.sweep then
    if vh.ticks() < b.scan_at then return end
    local left = game.handles()
    if game.spares() and vh.ticks() >= b.bury_at and #b.items > game.most(MOST_ITEMS, b.slow) then
      b.bury_at = vh.ticks() + BURY_MS
      bury(smallest())
    elseif left < HANDLES_LOW and vh.ticks() >= b.bury_at and #b.items > (left < HANDLES_OUT and JUST or FULL_LOOK) then
      b.bury_at = vh.ticks() + BURY_MS
      bury(smallest())
    end
    if left < HANDLES_OUT then
      b.scan_at = vh.ticks() + BIG_SCAN_MS
      return
    end
    b.scan_at = vh.ticks() + (b.radius > 1 and BIG_SCAN_MS or SCAN_MS) / game.SWEEPS
    b.kind = b.kind % game.SWEEPS + 1
    b.sweep = game.sweep(b.pos, b.radius * 2 + 2, b.kind)
  end
  repeat
    local e, kind = game.next(b.sweep)
    if e == nil then
      game.swept(b.sweep)
      b.sweep = nil
      return
    end
    local d = e and pickable(e, kind)
    if d and stick.touches(b, {pos = game.pos(e), rot = game.rot(e), dims = d}) and (kind ~= "object" or spare_change()) then
      take(e, kind, d)
      if ball ~= b then return end   -- it can wait for a copy
    end
  until os.clock() - began > BUDGET
end

-- True when a copy may be made now.
local function paced()
  if vh.ticks() < ball.copy_at then return false end
  ball.copy_at = vh.ticks() + COPY_MS + (COPY_SLOW_MS - COPY_MS) * ball.slow
  return true
end

-- A row of the same piece can only be hidden as a whole. So before the ball gets to it, each of its pieces gets a copy
-- in its place, and the ball takes those. ROWS: by the row's entity, true once the copies stand there.
local function split(list)
  local b = ball
  if not b or not list[1] or b.rows[list[1].e] ~= false then return end
  local e, copies = list[1].e, {}
  local function drop() for _, p in ipairs(copies) do game.delete(p.copy) end end
  for _, n in ipairs(list) do
    local p = map.piece(n)
    if p then
      p.copy = game.map_copy(p)
      if p.copy then copies[#copies + 1] = p end
      if ball ~= b then return drop() end   -- the mode ended meanwhile
      if not p.copy then
        refused[p.key] = true
        return drop()
      end
      vh.wait(math.floor(COPY_MS + (COPY_SLOW_MS - COPY_MS) * b.slow))
      if ball ~= b then return drop() end
    end
  end
  b.rows[e] = true
  for _, p in ipairs(copies) do b.copies[#b.copies + 1] = p end
  game.map_hide(e)
end
game.map_whole(function(list) vh.after(0, function() safely(function() split(list) end) end) end)

-- A building or a wall sticks: COPY, a copy of it, goes on the ball and the plugin hides the real one.
local function stick_piece(p, copy)
  local b = ball
  local item = {entity = copy, piece = p, dims = p.dims, pos = p.pos, rot = p.rot}
  local offset, rot = stick.place({pos = core_pos(), rot = b.rot, radius = b.radius}, p.ground and map.flip(p) or item)
  if b.inflated then offset, item.far = stick.lift(offset, rot, p.dims, b.scale * b.base) end
  item.offset, item.offset_rot = offset, rot
  b.items[#b.items + 1] = item
  if not hold(copy, offset, rot) then
    table.remove(b.items)
    refused[p.key] = true
    if not p.copy then game.delete(copy) end
    return
  end
  if not p.ground then b.gone[#b.gone + 1] = p end   -- you and the ball go on standing on the ground
  b.reach = math.max(b.reach, map.reach(p, offset, rot))
  if not p.copy then game.map_hide(p.e) end
  b.radius = size.grow(b.radius, p.dims, map.GROWTH)
  b.count, b.radii = b.count + 1, b.radii + size.radius(p.dims)
  sound.play(size.radius(p.dims) > b.radius * LARGE and "thud" or "pop")
  if #b.items > game.most(MOST_ITEMS, b.slow) then bury(smallest()) end
end

-- The copy takes some frames, and the ball rolls on meanwhile. COPYING: the piece it is made of, one at a time.
local function take_piece(p)
  local b = ball
  if not p.copy and (b.copying or not (paced() and make_room())) then return end
  b.taken[p.id] = true   -- first, so one that fails isn't tried again and again
  if p.copy then return stick_piece(p, p.copy) end
  b.copying = p
  vh.after(0, function()
    safely(function()
      local copy = game.map_copy(p)
      b.copying = nil
      if not copy then refused[p.key] = true return end
      if ball ~= b then return game.delete(copy) end   -- the mode ended meanwhile
      stick_piece(p, copy)
    end)
  end)
end

-- Pieces that are specks next to the ball: a copy costs a hitch, so it takes them, the whole row, without one.
local function swallow(p)
  local b = ball
  local n = 0
  for _, q in ipairs(b.near) do
    if q.e == p.e and not b.taken[q.id] then
      b.taken[q.id], n = true, n + 1
      if not q.ground then b.gone[#b.gone + 1] = q end
    end
  end
  b.rows[p.e] = true
  game.map_hide(p.e)
  b.radius = size.grow(b.radius, p.dims, map.GROWTH * n)
  b.count, b.radii = b.count + n, b.radii + n * size.radius(p.dims)
  sound.play("pop")
end

local function scan_map()
  local b = ball
  if b.radius >= game.full() then
    b.fit = {}
    return
  end
  local all, fit, feet = {}, {}, b.level
  for _, list in ipairs({b.near, b.copies}) do
    for _, p in ipairs(list) do
      if not b.taken[p.id] and not refused[p.key] and (p.copy or not b.rows[p.e]) then
        local fits = map.fits(p, b.radius, feet, b.sea)
        p.ground = fits == "ground"
        if fits then all[#all + 1] = p end
        if fits and not p.ground then fit[#fit + 1] = p end
      end
    end
  end
  if b.copying and not b.copying.ground then fit[#fit + 1] = b.copying end   -- on its way: no wall any more
  b.fit = fit
  for _, p in ipairs(all) do
    if not p.copy and size.speck(p.dims, b.radius, b.slow) then
      if not b.taken[p.id] and b.rows[p.e] == nil and stick.touches(b, p) then swallow(p) end
    elseif p.n > 1 and not p.copy then
      if b.rows[p.e] == nil and #b.copies < MOST_COPIES and game.room(p.n, SPARE) and stick.touches({pos = b.pos, radius = b.radius + AHEAD}, p) then
        b.rows[p.e] = false
        return game.map_row(p.e)
      end
    elseif stick.touches(b, p) then
      return take_piece(p)
    end
  end
end

game.map_listen(function(list)
  if not ball then return end
  ball.near = {}
  for _, n in ipairs(list) do ball.near[#ball.near + 1] = map.piece(n) end
end)

-- You grow with the ball, by the plugin, and from the hips: once it says so you are lifted, back onto your feet. Not in
-- water, where you lie at the surface. GIANT: the character that is lifted. FRAME: ms, average. SLOW: 0 to 1, see size.slow. SWEEP: see scan(). RADII: of all the things together. SIZE: what you are growing to. SIZED: what the plugin did.
game.on_sized(function(s) if ball then ball.sized = s end end)
local function grow_up(me, swims, dt)
  local b = ball
  if not b.giant or not game.same(b.giant, me) then
    if b.giant then game.lift(b.giant, 0) end   -- you switched to the other character
    b.giant, b.lifted = me, 0
  end
  local want = math.max(roll.giant(b.count > 0 and b.radii / b.count or 0), game.grown(b.radius))
  b.size = want + (b.size - want) * math.exp(-roll.GROW * dt)
  if math.abs(want - b.size) < 0.01 then b.size = want end
  if math.abs(b.size - b.asked) > 0.01 * b.asked or b.size == want and b.asked ~= want then
    b.asked = b.size
    game.resize(b.size)
  end
  local up = swims and 0 or (b.sized - 1) / b.sized * FEET   -- it is in your own size
  if math.abs(up - b.lifted) > 0.002 or up == 0 and b.lifted ~= 0 then
    b.lifted = up
    game.lift(me, up)
  end
end

-- Is this hit only the invisible rest of a taken building, or one the ball is about to take? What you could stand on
-- at FEET still counts.
local function leftover(h, feet, fits_too)
  if h.normal.z > 0.7 and math.abs(h.point.z - feet) < map.STEP then return false end
  for _, p in ipairs(ball.gone) do if map.holds(p, h.point) then return true end end
  for _, p in ipairs(fits_too and ball.fit or {}) do if map.holds(p, h.point) then return true end end
  return false
end

-- A ray that goes on through what the ball is about to pick up or has just lost, to what is behind it.
local function solid_ray(from, to, flags, me)
  local l = V.dist(from, to)
  local dir = V.scale(V.sub(to, from), 1 / l)
  for _ = 1, PASSES do
    local h = game.ray(from, to, flags, me)
    if not h then return nil end
    if h.entity and game.exists(h.entity) and game.on(h.entity, ball.entity) then   -- on the ball already: not in its way
    elseif not h.entity or not game.exists(h.entity) then
      if not leftover(h, ball.stood.z - FEET, true) then return h end
    elseif not flying(h.entity, vh.model_key(h.entity)) and not pickable(h.entity, game.kind(h.entity)) then return h end
    from = V.add(h.point, dir, 0.01)
    if V.dot(V.sub(to, from), dir) <= 0 then return nil end
  end
end

-- Walls in the way of MOVE: rays ahead and to both sides of it, at the ball's middle and just over what it can climb.
local EVERYTHING = game.WORLD + game.VEHICLES + game.OBJECTS
local THIN = 0.4   -- of the radius, to both sides
local function walls(move, me)
  local l = math.sqrt(move.x * move.x + move.y * move.y)
  local hits = {}
  if l < 1e-4 then return hits end
  local ahead = math.atan(-move.x, move.y)   -- as a heading
  local low = roll.climb(ball.radius) + 0.02 - ball.radius
  if ball.sea then low = math.min(low + ball.radius, ball.radius * 0.9) end   -- half sunk: it climbs from the surface
  for _, up in ipairs(ball.sea and {low} or low < 0 and {0, low} or {0}) do
    local reach = math.sqrt(ball.radius ^ 2 - up ^ 2)   -- the ball is narrower down there
    local from = V.add(ball.pos, V.new(0, 0, up))
    local ahead_hit, sides = nil, 0
    for _, turn in ipairs({0, 0.8, -0.8}) do
      local dir = V.forward(ahead + turn)
      local h = solid_ray(from, V.add(from, dir, reach + l + 0.1), EVERYTHING, me)
      if h and math.abs(h.normal.z) < 0.7 then
        local n = V.dot(h.normal, dir) > 0 and V.scale(h.normal, -1) or h.normal
        local hit = {normal = n, room = V.dot(V.sub(from, h.point), n) - reach}
        if turn == 0 then ahead_hit = hit else
          sides = sides + 1
          hits[#hits + 1] = hit
        end
      end
    end
    if ahead_hit then   -- a post or a thin trunk doesn't stop the ball: nothing beside it, on either side
      local thin = sides == 0
      if thin then
        local dir, side = V.forward(ahead), V.scale(V.forward(ahead + math.pi / 2), reach * THIN)
        for _, s in ipairs({side, V.scale(side, -1)}) do
          local at = V.add(from, s)
          if thin and solid_ray(at, V.add(at, dir, reach + l + 0.1), EVERYTHING, me) then thin = false end
        end
      end
      if thin then ball.thin_at = ball.last else table.insert(hits, 1, ahead_hit) end
    end
  end
  return hits
end

-- The same, but on a PS5 every other frame goes without rays: the walls of the last one, seen from where the ball is now.
-- SEEN: {hits =, pos =, radius =, way =}, nil when the next frame has to look again.
local LOOK_ON = 3      -- times as far ahead as this frame goes, for the next one
local function walls_ahead(move, me)
  if not game.spares() then return walls(move, me) end
  local b, way = ball, math.atan(-move.x, move.y)
  local s = b.seen
  b.seen = nil
  if s and s.radius == b.radius and s.sea == (b.sea ~= nil) and s.gone == #b.gone and math.abs(V.wrap(way - s.way)) < 0.2
    and V.len(move) < s.far and V.dist(b.pos, s.pos) < s.far then
    local hits, by = {}, V.sub(b.pos, s.pos)
    for i, h in ipairs(s.hits) do hits[i] = {normal = h.normal, room = h.room + V.dot(by, h.normal)} end
    if s.thin then b.thin_at = b.last end
    return hits
  end
  local hits = walls(V.scale(move, LOOK_ON), me)
  b.seen = {hits = hits, pos = b.pos, radius = b.radius, sea = b.sea ~= nil, gone = #b.gone, way = way, far = V.len(move) * 1.4 + 1e-3,
    thin = b.thin_at == b.last}
  return hits
end

-- Is there room for the whole width of the ball in direction DIR, LOOK m past it?
local function clear(dir, look, me)
  local r = ball.radius
  local side = V.new(dir.y, -dir.x, 0)
  for _, up in ipairs(ball.sea and {math.min(roll.climb(r) + 0.05, r * 0.9)} or {math.min(0, roll.climb(r) + 0.05 - r), 0}) do
    local wide = math.sqrt(r ^ 2 - up ^ 2) * 0.95
    for _, edge in ipairs({0, -1, 1, -0.5, 0.5}) do
      local from = V.add(V.add(ball.pos, V.new(0, 0, up)), side, edge * wide)
      local h = solid_ray(from, V.add(from, dir, math.sqrt(math.max(0, r ^ 2 - up ^ 2 - (edge * wide) ^ 2)) + look), EVERYTHING, me)
      if h and math.abs(h.normal.z) < 0.7 then return false end
    end
    if up >= 0 then break end
  end
  return true
end

-- Something stands in the way of the ball that you drive: the way past it (a unit vector), as near to where you steer as
-- there is room, or nil. It keeps to the side it chose, or it would dither at a corner.
local AROUND, AROUND_MS = {0.3, 0.6, 0.9, 1.2, 1.5, 1.8, 2.3, 2.8}, 1500
local BACK_MS = 500   -- out of a dead end it goes on for this long, or it would roll right back in
local function around(me)
  local b, now = ball, vh.ticks()
  if b.out and now < b.out.till then return b.out.way end
  local kept = b.side and now < b.side.till and b.side.s
  local look = 0.3 + b.radius * 0.25
  local function try(s)
    for _, off in ipairs(AROUND) do
      local dir = V.forward(b.angle + off * s)
      if clear(dir, look, me) then return dir, off end
    end
  end
  local way, off = try(kept or 1)
  local s = kept or 1
  if not way or not kept then
    local other, less = try(-s)
    if other and (not way or less < off) then way, off, s = other, less, -s end
  end
  b.side = way and {s = s, till = now + AROUND_MS} or nil
  b.out = way and off > 1.6 and {way = way, till = now + BACK_MS} or nil
  return way
end

-- The game still stops you at the invisible walls of a taken building: right in front of one you are put behind it.
-- Gives where you are then.
local function walk_through(p, me)
  if #ball.gone == 0 or vh.ticks() < ball.hop_at then return p end
  local ahead = V.forward(game.heading(me))
  local h = game.ray(p, V.add(p, ahead, REACH), game.WORLD, me)
  if not h or not leftover(h, p.z - FEET) then return p end
  for d = HOP, HOP_MOST do
    local at = V.add(h.point, ahead, d)
    local floor = game.ray(V.add(at, V.new(0, 0, map.STEP)), V.add(at, V.new(0, 0, -FEET - map.STEP)), game.WORLD, me)
    if floor and floor.normal.z > 0.7 and floor.point.z < p.z - FEET + map.STEP then
      at.z = floor.point.z + FEET
      game.move(me, at)
      return at
    end
  end
  ball.hop_at = vh.ticks() + HOP_MS
  return p
end

-- A wall you walk up to and the ball could roll over: you step over it, or up onto it when it is wide. No jump needed.
-- Gives where you are then. OVER: {me =, from =, to =, top =, t =, long =} while you are on the way.
local function stride(p, me, dt)
  local o = ball.over
  if o and game.same(o.me, me) then
    o.t = math.min(1, o.t + dt / o.long)
    local at = roll.stride(o.from, o.to, o.top, ball.size, o.t)
    game.move(me, at)
    if o.t >= 1 then
      ball.over = nil
      game.solid(me, true)
    end
    return at
  end
  ball.over = nil
  local ahead = V.forward(game.heading(me))
  local gone = V.new(p.x - ball.stood.x, p.y - ball.stood.y, 0)
  local pace = dt > 0 and V.dot(gone, ahead) / dt or 0
  local pad = vh.pad()
  -- with a controller only the stick counts, or being shoved looks like walking
  if pad and pad.lx * pad.lx + pad.ly * pad.ly <= 0.25 or not pad and pace < PACE then return p end
  local feet, high = p.z - FEET, roll.step(ball.radius)
  local flags = game.WORLD + game.OBJECTS
  local function ray(from, to) return solid_ray(from, to, flags, me) end   -- never onto what is on the ball
  local hit
  for _, up in ipairs({0.3, 0.6, 1.0, 1.5}) do   -- the lowest thing in the way
    if up > high then break end
    local from = V.new(p.x, p.y, feet + up)
    hit = ray(from, V.add(from, ahead, REACH + math.max(0, pace) * 0.1))
    if hit and math.abs(hit.normal.z) < 0.7 then break end
    hit = nil
  end
  if not hit or hit.entity and game.same(hit.entity, ball.entity) then return p end
  local top, to = 0, nil
  for d = 0.05, 0.65 + ball.size, 0.15 do
    local at = V.new(hit.point.x + ahead.x * d, hit.point.y + ahead.y * d, 0)
    local floor = ray(V.new(at.x, at.y, feet + high + 0.1), V.new(at.x, at.y, feet - high - 0.5))
    if floor and floor.normal.z > 0.7 then
      local rise = floor.point.z - feet
      top = math.max(top, rise)
      at.z = floor.point.z + FEET
      if d > 0.45 and rise < map.STEP then to = at break end   -- down on the other side
      if d > 0.45 and not to then to = at end                  -- or onto it
    end
  end
  if not to then return p end
  local over = feet + math.max(top, 0.3) + 0.15                -- nothing above it either
  if ray(V.new(p.x, p.y, over), V.new(to.x, to.y, over)) then return p end
  local far = V.dist(V.new(p.x, p.y, 0), V.new(to.x, to.y, 0))
  ball.over = {me = me, from = p, to = to, top = math.max(top, to.z - p.z), t = 0,
    long = math.max(roll.STEP_LONG, math.min(roll.STEP_MOST, far / math.max(pace, 2.5)))}
  game.solid(me, false)
  return p
end

-- The goal and its clock. True when time ran out, and the mode ended with it. DT is at most 0.05 s, so the clock stands
-- still while the game is paused.
local function race(dt)
  local g = ball.goal
  local what = goal.step(g, ball.radius, cfg.timer and dt or 0)
  local target = goal.target(g)
  if what == "over" then
    sound.play("over")
    stop(string.format("Time's up: %s of %s, %s", size.text(ball.radius), size.text(target), things(ball.count)))
    return true
  elseif what == "reached" then
    swell()
    sound.play("goal")
    vh.notify(target and "You made it! Next: " .. size.text(target) .. in_time(g)
      or "You made the last goal! Keep rolling as long as you like")
  end
end

-- White on a bright sky can't be read, so every line gets a dark copy under it.
local function line(text, y, size_, color, font)
  vh.draw.text(text, 0.0415, y + 0.0025, size_, 0x000000C0, 0, font)
  vh.draw.text(text, 0.04, y, size_, color, 0, font)
end

local function hud()
  line(size.text(ball.radius), 0.06, 0.07, 0xFFFFFFFF, 1)
  line(things(ball.count), 0.135, 0.03, 0xFFE066FF, 2)
  local g = ball.goal
  local target = goal.target(g)
  if not target then return end
  line("Goal " .. size.text(target), 0.17, 0.03, 0xFFFFFFFF, 2)
  if not cfg.timer then return end
  line(goal.clock(g.left), 0.205, 0.05, g.left <= goal.HURRY and 0xFF5050FF or 0xFFFFFFFF, 1)
end

-- The camera, behind the ball and the player at P, further away the bigger the ball.
local function film(p, me, dt)
  local c = ball.cam
  local new = not c
  local radius = math.max(ball.radius, ball.reach / camera.BACK_BY)   -- so a building on the ball swings past in front of it
  if new then
    c = {id = game.camera(), radius = radius, distance = camera.distance(radius)}
    ball.cam = c   -- before anything else can fail, so stop() gives it back
    if not c.id then vh.log("the game refused a camera: keeping the game's own") end
  end
  if not c.id then return end
  c.radius = camera.ease(c.radius, radius, dt)
  local rot = game.view_rot()
  c.pivot = camera.steady(c.pivot, camera.pivot(p, ball.pos, ball.pos.z - ball.radius, c.radius), dt)
  local pivot = c.pivot
  local want = camera.ease(c.distance, camera.distance(c.radius), dt)
  local function room(tilt)   -- how far back it can go when it looks down TILT more than ROT
    local way = camera.look(camera.tilt(rot, tilt))
    local hit = solid_ray(pivot, V.add(pivot, way, -want - camera.CLEAR), game.WORLD, me)
    return camera.clear(want, hit and V.dist(pivot, hit.point))
  end
  if dt > 0 and vh.ticks() >= (c.tilt_at or 0) then   -- a wall behind it: over the wall rather than into your neck
    c.tilt_at, c.up = vh.ticks() + camera.TILT_MS, 0
    for _, tilt in ipairs(camera.TILTS) do
      if room(tilt) > want * camera.ROOMY then c.up = tilt break end
    end
  end
  c.tilt = camera.ease(c.tilt or 0, c.up or 0, dt)
  rot = camera.tilt(rot, c.tilt)
  local look = camera.look(rot)
  c.odd = not c.odd
  local clear = c.odd and game.spares() and c.clear or room(0)   -- how far back there is room
  c.clear = clear
  c.distance = clear < c.distance and camera.ease(c.distance, clear, dt, camera.EASE_IN) or clear
  local eye = V.add(pivot, look, -c.distance)
  if ball.sea then eye.z = camera.sea(eye.z, ball.sea.top, p.z < ball.sea.top - roll.DIVED) end
  game.aim_camera(c.id, eye, rot)
  for _, item in ipairs(ball.items) do   -- one that has the camera inside isn't shown
    local hide = item.piece ~= nil and map.around({pos = core_pos(), rot = ball.rot, radius = ball.radius}, item, eye)
    if hide ~= (item.unseen or false) then
      game.see(item.entity, not hide)
      item.unseen = hide
    end
  end
  if new then game.show_camera(c.id) end
end

-- Under the map there is nothing to land on: back to where you last had ground under you.
local function rescue(p, me, swims)
  local b = ball
  local below = game.ray(p, V.add(p, V.new(0, 0, -DEEP)), game.WORLD, me)
  if below or swims then
    if below and p.z - below.point.z < 2 * FEET then b.safe = p end
    return p
  end
  if game.water(p) or not b.safe or p.z > b.safe.z - FEET then return p end
  game.move(me, b.safe)
  b.stood, b.level = b.safe, b.safe.z - FEET
  return b.safe
end

-- Both hands on the ball, except while you swim. The reach is measured once, a moment after the arms went up.
local POSE_MS = 400
local STRIDE, STEPS_MOST = 1.7, 3.5   -- m that one step of each leg takes you, at size 1; and at most so many of them in a s
function push(me, swims, now, dt, drive)
  local b = ball
  local hands_on = not swims
  if b.pusher and (not hands_on or not game.same(b.pusher, me)) then
    game.pose(b.pusher, false)
    game.steady(b.pusher, false)
    b.pusher = nil
  end
  if hands_on and not b.pusher then
    b.pusher, b.posed_at = me, now
    game.pose(me, true)
    game.steady(me, true)
  end
  if b.pusher and not b.measured and now - b.posed_at >= POSE_MS then
    b.measured, b.body = true, game.body(me, FEET)
  end
  if b.pusher and b.measured then   -- after it is measured: a swinging arm would be measured wrong
    local fast = drive and math.sqrt(b.vel.x ^ 2 + b.vel.y ^ 2) or 0
    b.strut = (b.strut or 0) + (math.min(1, fast / 3) - (b.strut or 0)) * math.min(1, 8 * dt)
    if b.strut > 0.03 then
      b.step = (b.step or 0) + math.min(fast / (STRIDE * b.size), STEPS_MOST) * 2 * math.pi * dt
      game.steps(me, b.step, b.strut)
      b.strutting = true
    elseif b.strutting then
      b.strut, b.strutting = 0, false
      game.pose(me, true)
      game.steps(me, 0, 0)
    end
  end
end

-- What takes how long, in s, for tests: vh.exports.spent().
local spent = {}
local function timed(name, f, ...)
  local t = os.clock()
  local r = f(...)
  local s = spent[name] or {sum = 0, n = 0, most = 0}
  spent[name] = s
  t = os.clock() - t
  s.sum, s.n, s.most = s.sum + t, s.n + 1, math.max(s.most, t)
  return r
end
local ray = game.ray
function game.ray(...)
  if not game.spares() then return ray(...) end
  return timed("rays", ray, ...)
end
-- On a PS5 the log says once a minute where the time went: ms a frame (the longest), and how often a frame. BEGAN: this frame.
local TELL_MS = 60000
local told = {at = 0, frames = 0, before = {}}
local function tell(began, now)
  if not game.spares() then return end
  timed("all", function() end)
  local all = spent.all
  all.sum = all.sum + os.clock() - began
  told.frames = told.frames + 1
  if now - told.at < TELL_MS then return end
  if told.at > 0 and told.frames > 1 then
    local list = {}
    for name, s in pairs(spent) do
      local was = told.before[name] or {sum = 0, n = 0}
      list[#list + 1] = {name = name, ms = (s.sum - was.sum) * 1000 / told.frames, most = s.most * 1000, n = (s.n - was.n) / told.frames}
    end
    table.sort(list, function(a, b) return a.ms > b.ms end)
    for i, l in ipairs(list) do list[i] = string.format("%s %.1f (%.0f) x%.1f", l.name, l.ms, l.most, l.n) end
    vh.log(string.format("time: %d frames of %.0f ms, %s, %d on it: %s", told.frames, (now - told.at) / told.frames, size.text(ball.radius), #ball.items, table.concat(list, ", ")))
  end
  if told.at > 0 then vh.log("room: " .. game.fullness()) end
  told = {at = now, frames = 0, before = {}}
  for name, s in pairs(spent) do
    told.before[name] = {sum = s.sum, n = s.n}
    s.most = 0
  end
end

-- You, behind the ball that you drive. Gives where you are then.
-- The water's surface at AT, nil where there is none. The game only says so when nothing is between the height it is asked
-- from and the surface, and beside a canal wall there is: so once more from above, and then what you swim in counts.
local OVER_WATER = 3
local function surface(at, z, p, swims)
  local top = game.water(V.new(at.x, at.y, z))
  if top or not cfg.float then return top end
  top = game.water(V.new(at.x, at.y, z + OVER_WATER))
  if top then return top end
  if swims then
    if not ball.unseen then
      ball.unseen = true
      vh.log(string.format("you swim at %.1f %.1f %.1f, but the game knows no water there: its surface is taken to be at your head", p.x, p.y, p.z))
    end
    return math.max(p.z + 0.3, ball.sea and ball.sea.top or -math.huge)
  end
end

-- Water carries you: your feet are on it, and you don't weigh anything meanwhile, or you'd sink in between two frames.
-- FLOOR: the height of the ground there, if any.
local function carry(p, me, dt, swims, floor)
  local top = cfg.float and surface(p, p.z, p, swims)
  local on = top and (not floor or floor < top) and p.z - FEET < top + 3
  if on then
    if not ball.carried then
      ball.carried = me
      game.weigh(me, false)
    end
    return V.new(p.x, p.y, roll.follow(p.z, top + FEET, dt))
  end
  if ball.carried then
    game.weigh(ball.carried, true)
    ball.carried = nil
  end
end

-- In the water in front of a wall it can't climb: up over it, if there is ground behind its edge. True while it does.
local HOIST_AFTER, HOIST_MS, HOIST = 500, 3000, 9   -- ms without progress; ms it lasts at most; m over the water
local function hoist(heading, now)
  local b = ball
  if b.hoist then
    if now < b.hoist.till and heading and (b.sea or V.dist(b.pos, b.hoist.pos) < 2 * b.radius + 2) then return true end
    b.hoist = nil
  end
  if not cfg.float or not heading or not b.sea then b.shore = nil return false end
  local s = b.shore
  if not s then b.shore = {at = now, pos = b.pos} return false end
  if now - s.at < HOIST_AFTER then return false end
  local ahead = V.forward(heading)
  local gone = V.dot(V.sub(b.pos, s.pos), ahead)
  b.shore = {at = now, pos = b.pos}
  if gone >= roll.PACE * 0.3 * HOIST_AFTER / 1000 then return false end
  local up = V.new(b.pos.x, b.pos.y, b.sea.top + HOIST)
  for _, far in ipairs({b.radius + 0.5, b.radius + 1.5, 2 * b.radius + 2}) do
    local over = V.add(up, ahead, far)
    if solid_ray(up, over, game.WORLD, b.pusher) then return false end   -- a house, not a quay
    local h = solid_ray(over, V.add(over, V.new(0, 0, -HOIST - 0.5)), game.WORLD, b.pusher)
    if h and h.normal.z > 0.6 and h.point.z > b.sea.top then
      b.hoist = {till = now + HOIST_MS, pos = b.pos}
      vh.log(string.format("out of the water, over a wall of %.1f m", h.point.z - b.sea.top))
      return true
    end
  end
  return false
end

function lead(p, me, dt, swims)
  local b = ball
  local ahead = V.forward(b.angle)
  local far = b.radius + roll.gap(b.size, b.radius, b.body)
  local from = V.new(b.pos.x, b.pos.y, p.z)
  local h = solid_ray(from, V.add(from, ahead, -far - 0.3), game.WORLD, me)   -- a wall behind you: closer to the ball
  if h and math.abs(h.normal.z) < 0.7 then far = math.max(0.2, math.min(far, V.dist(from, h.point) - 0.3)) end
  local at = V.add(from, ahead, -far)
  local feet = p.z - FEET
  local high = math.max(feet, not b.sea and b.ground or feet) + roll.step(b.radius)   -- the ball may be up on something already
  local floor = solid_ray(V.new(at.x, at.y, high), V.new(at.x, at.y, feet - 4), game.WORLD, me)
  local wet = carry(V.new(at.x, at.y, p.z), me, dt, swims, floor and floor.point.z)
  if wet then at.z = wet.z
  elseif swims and not cfg.float then   -- the ball is out of the water: up you come after it
    if not b.sea and b.ground then at.z = roll.follow(p.z, math.max(p.z, b.ground + FEET), dt) end
  elseif floor and floor.normal.z > 0.5 then at.z = roll.follow(p.z, floor.point.z + FEET, dt) end
  game.move(me, at)
  game.face(me, b.angle)
  b.stood, b.level = at, at.z - FEET
  return at
end

-- A big ball that you push against something it can't take, and that gets nowhere, goes through it: true while it does.
local PLOW, PLOW_AFTER, PLOW_MS = 2.5, 600, 1500   -- m of radius from which it can; ms without progress; ms it lasts at least
local function plow(heading, now)
  local b = ball
  if not heading or b.radius < PLOW then
    b.tried = nil
    return false
  end
  if b.plow and now < b.plow then return true end
  local t = b.tried
  if not t then b.tried = {at = now, pos = b.pos} return false end
  if now - t.at < PLOW_AFTER then return false end
  local gone = V.dot(V.new(b.pos.x - t.pos.x, b.pos.y - t.pos.y, 0), V.forward(heading))   -- sideways along a wall doesn't count
  b.tried = {at = now, pos = b.pos}
  if gone < roll.PACE * 0.3 * PLOW_AFTER / 1000 then
    b.plow, b.tried = now + PLOW_MS, nil
    return true
  end
  return false
end

-- Wedged: you push, a ball too small to plow gets nowhere, and there is no way round. It rolls back the way it came, past
-- whatever holds it. Gives the move, or nil.
local WEDGED_MS, WEDGED = 1500, 0.4   -- it got less than this many m (and 0.6 of its radius) further in that time
local TRAIL, TRAIL_MOST = 0.4, 40     -- m between the places it remembers, and how many
local BACK_OUT_MS = 4000              -- at most
local function back_out(heading, now, dt)
  local b = ball
  b.trail = b.trail or {}
  local function flat(a, c) return V.len(V.new(a.x - c.x, a.y - c.y, 0)) end
  local o = b.backing
  if o then
    while #b.trail > 0 and flat(b.trail[#b.trail], b.pos) < 0.15 do table.remove(b.trail) end
    local to = b.trail[#b.trail]
    if to and now < o.till and flat(b.pos, o.from) < 1.5 + b.radius then
      local d = flat(to, b.pos)
      return V.scale(V.new(to.x - b.pos.x, to.y - b.pos.y, 0), math.min(1, roll.PACE * dt / d))
    end
    b.backing, b.wedge, b.side, b.out = nil, nil, nil, nil
  end
  local last = b.trail[#b.trail]
  if not last or flat(last, b.pos) >= TRAIL then
    b.trail[#b.trail + 1] = b.pos
    if #b.trail > TRAIL_MOST then table.remove(b.trail, 1) end
  end
  if not heading or b.radius >= PLOW then b.wedge = nil return nil end
  local w = b.wedge
  if not w or flat(w.pos, b.pos) >= WEDGED + 0.6 * b.radius then b.wedge = {at = now, pos = b.pos}
  elseif now - w.at >= WEDGED_MS then b.backing = {from = b.pos, till = now + BACK_OUT_MS} end
  return nil
end

local ROUND_MS, ROUND_EASE = 400, 7   -- how long after going round something its way is smoothed; 1/s
local OUT = 2.5   -- m/s: how fast a driven ball is eased out of what it touches; all at once is a jolt back
local function step()
  local began, now = os.clock(), vh.ticks()
  local dt = now > ball.last and math.min(game.frame_time() or (now - ball.last) / 1000, 0.05) or 0
  ball.frame = ball.frame + (math.min(now - ball.last, 250) - ball.frame) * 0.05
  size.GOOD, size.BAD = game.pace(size.GOOD, size.BAD)
  ball.slow = size.slow(ball.slow, ball.frame, dt)
  ball.last = now
  local me = game.me()
  if not game.exists(me) or game.dead(me) or game.driving(me) then return stop() end
  if not game.exists(ball.entity) then return stop("GTAmari over: the game took the ball away") end
  if dt <= 0 then return end

  local p, swims = game.pos(me), game.swimming(me)
  game.hurry(me, now - (ball.put_at or -BLOCKED_MS) >= BLOCKED_MS and HURRY or 1)
  if now >= ball.fit_at then p = rescue(p, me, swims) end
  local heading, much, sprint = game.stick()
  local dives = not cfg.float and swims and ball.sea and p.z < ball.sea.top - roll.DIVED   -- you swim down yourself, the ball comes along
  if dives then heading = nil end
  ball.pace = ball.pace or 0
  local drive = not dives and (heading ~= nil or ball.pace > 0.3)
  if drive and ball.over then
    ball.over = nil
    game.solid(me, true)
  end
  if drive then   -- the ball leads, see lead()
  elseif cfg.float and (swims or ball.carried or ball.sea) then   -- you stand still on the water
    local h = solid_ray(p, V.add(p, V.new(0, 0, -FEET - 1)), game.WORLD, me)
    local wet = carry(p, me, dt, swims, h and h.point.z)
    if wet then
      game.move(me, wet)
      p = wet
    end
  elseif not swims then
    if not ball.over then p = timed("walk", walk_through, p, me) end
    p = timed("stride", stride, p, me, dt)
  elseif ball.over then
    ball.over = nil
    game.solid(me, true)
  end
  push(me, swims, now, dt, drive)
  local want
  if drive then
    local off = 0
    if heading then ball.angle, off = roll.steer(ball.angle, heading, ball.size, dt) end
    ball.pace = roll.pace(ball.pace, heading and much or 0, sprint, ball.radius, off, dt)
    want = V.add(ball.pos, V.forward(ball.angle), ball.pace * dt)
  else
    ball.pace = 0
    ball.angle = roll.swing(ball.angle, game.heading(me), ball.radius, dt, ball.size, ball.body)
    want = roll.target(p, ball.angle, ball.radius, ball.size, ball.body)
  end
  local move = V.new(want.x - ball.pos.x, want.y - ball.pos.y, 0)
  local far = V.dist(V.new(want.x, want.y, p.z), ball.pos) > SNAP + ball.radius
  local feet = p.z - FEET
  local walk = V.dist(V.new(p.x, p.y, 0), V.new(ball.stood.x, ball.stood.y, 0)) / dt
  ball.stood = p
  ball.level = math.max(feet, ball.level - SINK * dt)
  if far then
    ball.ground, ball.trail, ball.backing, ball.wedge = nil, nil, nil, nil
    ball.pos, ball.vel = V.new(want.x, want.y, feet + ball.radius), V.new(0, 0, 0)
  else
    local free = move
    local top = surface(V.add(ball.pos, move), p.z, p, swims)
    -- you climbed out of the water and the ball is still in it: up it comes, whatever quay is in between
    local lift = ball.lift or ball.sea and not swims and feet > ball.sea.top
    local up = drive and hoist(heading, now)
    local through = up or drive and plow(heading, now)
    local out = drive and not through and back_out(heading, now, dt)
    if out then move, free, through = out, out, true end
    if not lift and not through then move = roll.slide(move, timed("walls", walls_ahead, move, me), drive and OUT * dt) end
    if drive and heading and not lift and not through and (V.len(move) < 0.8 * V.len(free) or ball.out and now < ball.out.till) then
      local way = timed("around", around, me)
      if way then
        local m = V.scale(way, math.max(ball.pace, roll.PACE * 0.8) * dt)
        ball.round = now
        move = roll.slide(m, walls(m, me), OUT * dt)
        free = move   -- no crash
      end
    end
    if drive and not lift and not through and now - (ball.round or -1000) < ROUND_MS then   -- one smooth line round it, no zigzag
      local m = V.scale(ball.vel, dt)
      m.z = 0
      m = V.add(move, V.sub(m, move), math.exp(-ROUND_EASE * dt))
      move = roll.slide(m, walls(m, me), OUT * dt)
    end
    local at = V.new(ball.pos.x + move.x, ball.pos.y + move.y, ball.pos.z)
    local over, under = V.add(at, V.new(0, 0, ball.radius * 0.5)), V.add(at, V.new(0, 0, -ball.radius - 5))
    if lift then over.z = math.max(over.z, feet + 1) end
    if ball.sea then over.z = math.max(over.z, ball.sea.top + roll.climb(ball.radius) + 0.05) end   -- the edge it climbs is over the water
    if up then over.z = math.max(over.z, (top or ball.sea and ball.sea.top or feet) + HOIST) end
    local h = solid_ray(over, under, game.WORLD + game.OBJECTS, me)
    if not h and #ball.gone == 0 then h = game.ray(over, under, game.WORLD, me) end
    local ground = h and h.point.z or drive and ball.ground or feet
    local was = ball.sea   -- it climbs out from the surface
    local float = top and cfg.float and roll.ride(top, ball.radius) or top and roll.float(top, ball.radius, swims and p.z)
    ball.sea = nil
    if float and (not h or float > ground) then
      ball.sea = {top = top, bed = h and h.point.z or under.z}
      ground = float
    elseif swims and top and not cfg.float then ball.sea = {top = top, bed = ground} end
    -- a ball that has just grown is still sunk in: what it stood on counts, not its lowest point
    local low = math.max(ball.pos.z - ball.radius, ball.ground or -math.huge)
    if was and drive then low = math.max(low, was.top) end
    if not lift and not up and not ball.sea and not roll.climbable(ground - low, ball.radius) then
      if ball.thin_at == now or through then ground = low else at, move, ground = ball.pos, V.new(0, 0, 0), low end
    end
    ball.ground = ground
    -- when you drive, only a sprint into something is a crash
    crash(V.sub(move, free), drive and (sprint and ball.pace or 0) or walk)
    if drive then ball.pace = math.min(ball.pace, V.len(move) / dt + 1) end
    ball.vel = V.scale(move, 1 / dt)
    ball.rot = roll.spin(ball.rot, move, ball.radius)
    ball.pos = V.new(at.x, at.y, roll.follow(ball.pos.z, ground + ball.radius, dt))
    ball.lift = lift and not ball.sea and ball.pos.z < ground + ball.radius - 0.05   -- until it is up there
    if drive then p = lead(p, me, dt, swims) end
    local back = not drive and roll.push_back(p, ball.pos, ball.radius, ball.size, ball.body)
    if back then   -- on the ground there: at the same height it could be under a street that rises
      local floor = not swims and solid_ray(V.add(back, V.new(0, 0, 2 + V.dist(back, p) / 2)), V.add(back, V.new(0, 0, -4)), game.WORLD + game.OBJECTS, me)
      if floor then back.z = math.max(floor.point.z + FEET, back.z) end
      ball.put_at = now
      game.move(me, back)
      ball.stood, p = back, back
    end
  end
  timed("inflate", inflate, dt)
  game.move(ball.entity, core_pos())
  game.turn(ball.entity, V.to_euler(ball.rot))
  grow_up(me, swims, dt)
  if cfg.camera then timed("film", film, p, me, dt) end

  timed("scan", scan)
  if not ball then return end
  look_after()
  look_far()
  look_home()
  if now >= ball.fit_at then
    ball.fit_at = now + BIG_SCAN_MS / 2
    timed("map", scan_map)
    if not ball then return end
  end
  if now >= ball.map_at then
    ball.map_at = now + MAP_MS
    game.map_ask(ball.pos, ball.radius + 12, ball.radius * map.LEAST, map.LONGEST)
  end
  tell(began, now)
  if not race(dt) then hud() end
end

local function toggle() safely(ball and stop or start) end
vh.exports.toggle = toggle
vh.exports.spent = function() return spent end
vh.exports.is_active = function() return ball ~= nil end
vh.exports.where = function() if ball then return ball.pos, ball.sea and "afloat" or "ashore", ball.items, ball.cam end end   -- for tests
vh.exports.round = function() return ball end
vh.exports.size = function() if ball then return ball.radius * 2, ball.count end end   -- m across, things on it

read_settings()
if not pcall(vh.hotkey, cfg.key, toggle) then
  vh.log(settings.FILE .. ": no key is called " .. cfg.key .. ", so it is " .. settings.DEFAULTS.key)
  vh.hotkey(settings.DEFAULTS.key, toggle)
end
local held = false
vh.on_frame(function()
  local pad = vh.pad()
  local combo = pad ~= nil and pad.lb and pad.down
  if combo and not held then toggle() end
  held = combo
  if ball then timed("step", safely, step)
  elseif as and vh.ticks() >= again_at then   -- you died as the character, or were driving
    again_at = vh.ticks() + 1000
    own_again()
  end
end)
for _, event in ipairs({"player_died", "mission_started"}) do vh.on(event, function() safely(stop) end) end
vh.on_unload(function(reason)
  if not ball then return own_again() end
  safely(stop)
  vh.log("gtamari off: " .. reason)
end)
