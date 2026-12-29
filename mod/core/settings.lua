-- The settings file: its text, and what a player made of it. Pure text work, no vh calls.
local S = {}

S.FILE = "gtamari.ini"
S.DEFAULTS = {key = "PAGEDOWN", volume = 100, music = 50, music_file = "", sounds = "", ball = "prop_am_swissball_01a", camera = true, timer = true, streets = false, float = true, character = ""}

-- What the file says when the mod makes it. A test checks that it gives the defaults.
S.TEXT = [[
# GTAmari settings. Delete this file to get the defaults back.
# A changed key counts from the next game start, everything else from the next time you turn the mode on.

# The key that turns the mode on and off: PAGEUP, PAGEDOWN, F13 to F24, K, NUMPAD5, ...
# L1 + D-pad Down on a controller always works.
key = PAGEDOWN

# How loud the mod's sounds are, 0 (none) to 100
volume = 100

# The music during a round, 0 (none) to 100
music = 50

# Your own music: the name of a file in the mod's folder (mp3, flac, m4a or wav). Empty: the mod's own tune
music_file = 

# Your own sounds: with "mine" the mod plays mine-pop1.wav, mine-goal.wav and so on from its folder, and its own
# sound for each one that isn't there. Empty: the mod's own sounds
sounds = 

# The ball you push: a model name of the game. Round ones about 0.5 to 1.5 m wide work best
ball = prop_am_swissball_01a

# The camera that moves back as the ball grows. off: the game's own camera
camera = on

# The clock. off: roll as long as you like, the goals stay
timer = on

# on: a ball over 10 m also picks up streets, ground and bridge decks. off: it rolls over them
streets = off

# on: water carries the ball and you, and the ball climbs out over canal walls. off: you swim and dive with it
float = on

# The model you play as during a round: a VicePeds custom character (mods\Custom Characters)
# such as csw_rivet_10 (characters\rivet.glb in the source), or any ped model. Empty: you stay your own character.
character = 
]]

local WORDS = {on = true, yes = true, ["true"] = true, ["1"] = true,
  off = false, no = false, ["false"] = false, ["0"] = false}

-- The settings in TEXT (nil: no file), and a list of what is wrong with it. What is missing or wrong gets its default.
function S.parse(text)
  local out, problems = {}, {}
  for k, v in pairs(S.DEFAULTS) do out[k] = v end
  text = (text or ""):gsub("^\xEF\xBB\xBF", "")   -- Notepad may put this first
  for raw in text:gmatch("[^\r\n]+") do
    local line = raw:gsub("[#;].*", ""):match("^%s*(.-)%s*$")
    if line ~= "" then
      local k, v = line:match("^([%w_]+)%s*=%s*(.-)$")
      k = k and k:lower()
      local default, value = S.DEFAULTS[k or ""], nil
      if type(default) == "boolean" then
        value = WORDS[v:lower()]
      elseif type(default) == "number" then
        local n = tonumber(v)
        if n and n >= 0 and n <= 100 then value = n end
      elseif type(default) == "string" and (v ~= "" or default == "") then
        value = k == "key" and v:upper() or v   -- the on/off key is a constant's name; a model name keeps its case
      end
      if value == nil then problems[#problems + 1] = line else out[k] = value end
    end
  end
  return out, problems
end

return S
