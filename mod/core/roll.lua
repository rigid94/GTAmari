-- The ball's movement: where it wants to be in front of the player, sliding along walls, and the turn that makes a
-- move look like rolling. Pure maths, no vh calls.
local V = require("core.vec")
local R = {}

R.GAP = 0.55          -- m between the player's middle and the ball's surface
R.TURN_SPEED = 9.0    -- m/s: the fastest the ball swings round the player
R.STEP_UP = 0.35      -- a rise of up to this share of the radius (plus 0.2 m) is climbed; more is a wall
R.LIFT_SPEED = 6.0    -- m/s: how fast the ball follows the ground up and down

R.GIANT = 2.0         -- how many times your own size you are for each m of the average radius of what the ball took, never under 1
R.GROW = 0.15         -- 1/s: how fast you get there
function R.giant(average) return math.max(1, average * R.GIANT) end
-- GIANT: your size. A giant needs more room. BODY: {reach =, hands =, head =} of the pushing player at size 1: how far in
-- front the hands are, and how high they and the top of the head. With it the hands are on the ball, whatever its size
-- (under 0 for a big one, which bulges out over you); without it, GAP.
R.CHEST = 0.5         -- the share of the reach that head and chest need
function R.gap(giant, radius, body)
  giant = giant or 1
  if not body then return R.GAP * giant end
  local function out(h) return math.sqrt(math.max(0, radius ^ 2 - (radius - h * giant) ^ 2)) end   -- the ball's side, H up
  local chest = out(math.min(body.head, radius / giant)) + body.reach * giant * R.CHEST
  return math.max(out(body.hands) + body.reach * giant, chest) - radius
end

-- Moves the angle A (a heading) towards the player's HEADING, no faster than TURN_SPEED at the ball's distance.
function R.swing(a, heading, radius, dt, giant, body)
  local most = R.TURN_SPEED / (radius + R.gap(giant, radius, body)) * dt
  local d = V.wrap(heading - a)
  return V.wrap(a + math.max(-most, math.min(most, d)))
end

-- Where the ball's middle belongs (flat: z is the player's).
function R.target(player, a, radius, giant, body)
  return V.add(player, V.forward(a), radius + R.gap(giant, radius, body))
end

-- Driving: the stick rolls the ball, and you stay behind it. (Following your own walk is slow and jerky.)
R.TURN = 3.6              -- rad/s: how fast you go round a small ball
R.PACE, R.PACE_BY, R.PACE_MOST = 4.5, 1.0, 14   -- m/s, plus this for each m of radius
R.SPRINT = 1.6            -- times as fast
R.PICK_UP = 5.0           -- 1/s: how fast the ball gets to its speed
function R.steer(a, heading, size, dt)
  local most = R.TURN / math.sqrt(size or 1) * dt
  local d = V.wrap(heading - a)
  return V.wrap(a + math.max(-most, math.min(most, d))), math.abs(d)
end
-- The new speed. MUCH: 0 to 1, how far the stick is pushed. OFF: how far the ball still has to turn.
function R.pace(now, much, sprint, radius, off, dt)
  local want = math.min(R.PACE_MOST, R.PACE + R.PACE_BY * radius) * much * (sprint and R.SPRINT or 1) * math.max(0.15, math.cos(off))
  return want + (now - want) * math.exp(-R.PICK_UP * dt)
end

-- MOVE without the part that goes into walls. HITS: {normal =, room =} each, ROOM how far the surface is from the wall
-- along the normal. The wall may be touched but not entered, and a ball already in one is pushed out.
-- MOST: how far at once, or all the way.
function R.slide(move, hits, most)
  local m = V.new(move.x, move.y, 0)
  for _ = 1, 2 do  -- twice: in a corner the second wall can push back into the first
    for _, h in ipairs(hits) do
      local n = V.new(h.normal.x, h.normal.y, 0)
      local l = V.len(n)
      if l > 0.3 then
        n = V.scale(n, 1 / l)
        local into = -V.dot(m, n) - (most and math.max(h.room, -most) or h.room)
        if into > 0 then m = V.add(m, n, into) end
      end
    end
  end
  return m
end

-- ROT (a matrix) after the ball rolled MOVE over the ground.
function R.spin(rot, move, radius)
  local d = math.sqrt(move.x * move.x + move.y * move.y)
  if d < 1e-6 then return rot end
  -- the axis is up x direction, so the top goes the way the ball goes
  return V.orthonormal(V.mul(V.axis_angle(V.new(-move.y / d, move.x / d, 0), d / radius), rot))
end

function R.climb(radius) return radius * R.STEP_UP + 0.2 end
function R.climbable(rise, radius) return rise <= R.climb(radius) end

-- What you step over grows with what the ball rolls over, so a wall behind the ball never holds you up.
R.STRIDE = 0.25                  -- m more than the ball climbs
R.STEP_LONG, R.STEP_MOST = 0.25, 0.7   -- s, however low or wide it is
function R.step(radius) return R.climb(radius) + R.STRIDE end
-- From A over something TOP high (over A's ground) to B, T of the way (0..1). GIANT: a big one only lifts the feet.
function R.stride(a, b, top, giant, t)
  local p = V.add(a, V.scale(V.sub(b, a), t))
  local over = math.max(0, top - math.max(0, b.z - a.z)) / math.max(1, giant or 1)
  p.z = a.z + (b.z - a.z) * math.min(1, t * 2) + over * math.sin(math.pi * t)
  return p
end

-- The height Z moved towards WANT, no faster than LIFT_SPEED.
function R.follow(z, want, dt)
  local most = R.LIFT_SPEED * dt
  return z + math.max(-most, math.min(most, want - z))
end

R.DIVED = 1.0         -- m under the surface: you are diving, and the ball comes down with you
-- The height of a ball's lowest point in water with its surface at TOP: half sunk, or beside a diver at height Z.
function R.float(top, radius, z) return (z and z < top - R.DIVED and z or top) - radius end

-- The same when water carries it: only a bit of it is wet.
function R.ride(top, radius) return top - math.min(0.3, radius * 0.15) end

R.SLACK = 0.2         -- m the player may come nearer before being put back. Someone put back every frame can't even turn round.
-- Where the player must stand so the ball is not on top of them, or nil when they are fine.
function R.push_back(player, ball, radius, giant, body)
  local d = V.new(player.x - ball.x, player.y - ball.y, 0)
  local gap = R.gap(giant, radius, body)
  local l, want = V.len(d), radius + gap - math.abs(gap) * 0.4
  if l >= want - R.SLACK or l < 1e-4 then return nil end
  return V.new(ball.x + d.x / l * want, ball.y + d.y / l * want, player.z)
end

return R
