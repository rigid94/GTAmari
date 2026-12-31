# GTAmari on the PS5

A fork of [StackOwOFlow/GTAmari](https://github.com/StackOwOFlow/GTAmari) 0.1.2 that also runs on a PS5, under
[VIModLoader](https://github.com/flashierpeak/VIModLoader). The mod, its character, music and sounds are StackOwOFlow's.
On a PC use the original.

**Tested on one console only:** firmware 13.60, GTA VI 01.002.001, VIModLoader beta 0.36 (a build of it with some changes of
my own) and before that beta 0.35. Other versions of the game haven't been tried here. It can crash the game. Back up your
save first, and use one you can spare.

## Install

You need a console that already runs VIModLoader, and your own copy of the game.

1. Close GTA VI.
2. Unzip `gtamari-ps5-0.2.zip` and copy what is in its `GTAVI-MODS` folder to `/data/GTAVI-MODS`. You get
   `/data/GTAVI-MODS/scripts/gtamari/main.lua` and `/data/GTAVI-MODS/GTAmariMap.asi`. The `scripts` part matters: without
   it the mod says it couldn't load its files.
3. Copy `ViceLua.asi` to `/data/GTAVI-MODS` too. It is in the `bin` folder of `ViceHook-0.34.0-windows-x64.zip`, from
   [ViceHook 0.34.0](https://github.com/0x000NULL/vicehook/releases/tag/v0.34.0). Other versions haven't been tried here.
4. Restart the console if the loader was running, send VIModLoader, open the game and load your save.
5. On foot, press **L1 + D-pad Down**. The same turns it off.

**Remove:** turn the mode off, close the game, and delete `scripts/gtamari`, `GTAmariMap.asi` and, if no other mod needs
it, `ViceLua.asi`.

## Do I need this version?

The original 0.1.2 runs on a PS5 too since VIModLoader beta 0.36: the loader took over the frames that were skipped, the
map and two crashes. What was left with beta 0.36.1, and what this version does about it:

- **A big ball stays in sight.** In the original's code nothing keeps the game from hiding it once the camera is far enough
  back, on a PS5 from about 40 m across.
- **Water carries you and the ball.** In the original you dive with it.

## What works

- Props, people, vehicles, walls and whole buildings stick, and you grow with the ball. Played up to 52 m across.
- The ball and you float on water, and the ball climbs out over canal walls, so a canal is no longer the end of a round.
  An idea of David's. `float = off` in `gtamari.ini` brings the diving back. This one is new on the PC side as well.

## What to expect

- **Use VIModLoader beta 0.36 or newer.** Beta 0.35 can skip some of the game's frames, and then the ball stutters.
- Around a big ball some things don't stick any more. That is on purpose. Two of the game's tables have a fixed size, and
  the game ends itself when one is full, so beta 0.36 stops short of that. Under beta 0.35 the mod does it, and the ball is
  full at about 50 m.
- Parts of a car stayed in the air after a round in early tests. There is a fix, but nobody has confirmed it in the game.
- Whether every single thing comes back after a round hasn't been checked closely either.
- The other known problems are in the [README](README.md#known-problems).

If something goes wrong, `/data/GTAVI-MODS/VIModLoader.log` says what.

## For developers

- Everything for the PS5 in `mod/game.lua` and `plugin/map.cpp` is behind a check of the game's own tables, and is marked
  "on a PS5".
- `lua tools/test.lua` runs the mod's tests, `tests/test_ps5.lua` has the PS5's. `plugin/test/run.sh` tests the plugin
  against a made-up PS5 memory (WSL, with Visual Studio 2019 and the Windows SDK).
- `sh plugin/build-ps5-pc.sh` builds the plugin the same way.

The port was written with Claude Code. MIT, like the original: see [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md).
