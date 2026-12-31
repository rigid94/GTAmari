-- The camera: where it looks and how far back it stays, by the ball's size. Pure maths, no vh calls.
-- It keeps the direction of the game's own camera, so the right stick turns it and the left stick still agrees with it.
local V = require("core.vec")
local C = {}

C.BACK, C.BACK_BY = 3.2, 3.0     -- m behind, plus this many radii
C.UP, C.UP_BY = 1.2, 1.0         -- m over the ground that it looks at, plus this many radii
C.CLEAR = 0.3                    -- m kept from a wall behind it
C.NEAREST = 0.5                  -- m: never closer than this to what it looks at
C.EASE = 3.0                     -- 1/s: how fast it follows a change of size, or moves back out after a wall
C.EASE_IN = 12.0                 -- 1/s: how fast it comes in for a wall. At once, every pole you pass makes it jump
C.STEADY = 12.0                  -- 1/s: how fast it follows you and the ball, so a shove doesn't shake it
C.JUMP = 6.0                     -- m: further than this in a frame is a teleport, and it goes along at once

-- What it looks at: halfway between the player and the ball, higher for a bigger ball.
function C.pivot(player, ball, ground, radius)
  return V.new((player.x + ball.x) / 2, (player.y + ball.y) / 2, ground + C.UP + C.UP_BY * radius)
end
function C.distance(radius) return C.BACK + C.BACK_BY * radius end
-- From how far away everything on a ball of RADIUS has to be drawn, m. The game may count a bit less than it is told.
C.SEEN = 1.5
function C.seen(radius) return C.SEEN * (C.distance(radius) + radius) end

-- The way a camera turned by ROT looks (radians, rotation order 2).
function C.look(rot) return V.apply(V.from_euler(rot), V.new(0, 1, 0)) end

C.TILTS, C.STEEPEST = {0, 0.3, 0.6, 0.9}, -1.35   -- rad: how much more it looks down to see over a wall behind it
C.ROOMY, C.TILT_MS = 0.7, 250   -- the share of its distance that will do; and how often it looks for a better place
function C.tilt(rot, by) return V.new(by > 0 and math.min(rot.x, math.max(C.STEEPEST, rot.x - by)) or rot.x, rot.y, rot.z) end

-- A moved towards WANT, the same way at any frame rate.
function C.ease(a, want, dt, rate) return want + (a - want) * math.exp(-(rate or C.EASE) * dt) end

-- The point it looks at, moved from A (nil: the first time) towards WANT.
function C.steady(a, want, dt)
  if not a or V.dist(a, want) > C.JUMP then return want end
  return V.add(want, V.sub(a, want), math.exp(-C.STEADY * dt))
end

-- The distance to use when a wall is ROOM m behind (nil: none).
function C.clear(distance, room)
  if not room then return distance end
  return math.min(distance, math.max(C.NEAREST, room - C.CLEAR))
end

C.WET = 0.4   -- m: how far the camera stays from the water's surface
-- The height Z on the side of the surface at TOP where the player is.
function C.sea(z, top, dived)
  if dived then return math.min(z, top - C.WET) end
  return math.max(z, top + C.WET)
end

return C
