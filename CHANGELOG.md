# Changelog

## PS5 0.2

- A big ball no longer disappears when the camera is far back: the game stopped drawing it 90 m away. It and what is on it
  are now drawn from further away. Seen to work on a PS5.

## PS5 0.1 (this fork, from 0.1.2)

- Runs on a PS5 under VIModLoader, buildings and growing too. See [PS5.md](PS5.md).
- Water carries the ball and you, and the ball climbs out over canal walls (`float`, on by default). Idea: David.

## 0.1.2

- Works with ViceHook 0.31.0 and newer too. It refused to start there: "a buffer isn't where it was expected".
- When the mod's folder is in the wrong place, `ViceHook.log` says so, and so does the game when you press Page Down.

## 0.1.1

- One zip with everything in it, the plugin too: drop it on ViceHook's `install.bat`.
- Buildings the ball took stay gone when you look back from far away or return later.
- People who sit, lean or stand in a scene come along with the ball.
- A new copy the game puts where the ball took an object is hidden for the round.
- Faster: the walk costs about a third of what it did, and the ball no longer stops while a building is copied. The plugin and the
  scripts have to be from the same version.

## 0.1.0

First public version.

- A ball that rolls ahead of you and picks up props, people and vehicles by size. Everything goes back when the round ends.
- Buildings, walls, fences, trees and, if you want, streets, with the plugin `GTAmariMap.asi`.
- The ball, your character and the camera grow along.
- Goals from 2 to 40 m against a clock that can be turned off.
- Crashes that knock things off, floating and diving, fish.
- Settings for your own character, ball, music and sounds.
- Rivet, a character made for this project, as a source model.
