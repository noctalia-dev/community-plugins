--!nonstrict

local DEFAULTS = { size = 96, speed = 40, pet_layer = "bottom", mood = 50 }
local SPRITE_SIZE = tonumber(noctalia.getConfig("size")) or DEFAULTS.size
local SPEED = tonumber(noctalia.getConfig("speed")) or DEFAULTS.speed
local WANDER = noctalia.getConfig("wander") ~= false
local CLICKABLE = noctalia.getConfig("clickable") == true
local SHELL_LAYERS = { bottom = "bottom", top = "top", overlay = "overlay" }
local SHELL_LAYER = SHELL_LAYERS[tostring(noctalia.getConfig("pet_layer"))] or DEFAULTS.pet_layer
local BOX_SIZE = 220
local SPRITE_ROOM = (BOX_SIZE - SPRITE_SIZE) / 2

local function anim(name, count, ms)
  local frames = {}
  for i = 0, count - 1 do frames[i + 1] = string.format("assets/frames/%s_%02d.png", name, i) end
  return { frames = frames, ms = ms }
end

local ANIM = {
  idle = anim("idle", 8, 827),
  walk = anim("walk", 6, 117),
  look = anim("look", 2, 400),
  blink = anim("blink", 2, 150),
  sleep = anim("sleep", 4, 1122),
  dance = anim("dance", 4, 224),
  sway = anim("sway", 4, 224),
  groom = anim("groom", 5, 179),
  stretch = anim("stretch", 4, 523),
}

local DANCE_SLOW = { frames = ANIM.dance.frames, ms = 450 }

local WALK_MAX_SECONDS = 6
local WALK_TARGET_MIN = 60
local WALK_TARGET_MAX = 240
local PET_MS = 1200
local BOUNCE_PX = 6
local MOOD_LOW = 30
local MOOD_HIGH = 70
local GROOM_CHANCE = 0.1
local STRETCH_CHANCE = 0.1
local VERTICAL_RATIO = 0.4
local BLINK_GAP_MIN = 2
local BLINK_GAP_MAX = 6

local pos = { x = 0, y = 0 }
local dir = { x = 0, y = 0 }

local state = "idle"
local stateSec = 0
local durationSec = 3
local frameIdx = 0
local frameMs = 0
local walkDist = 0
local walkTarget = 0
local blinkIdx = -1
local blinkMs = 0
local blinkClockSec = 0
local nextBlinkSec = 3
local petMs = -1
local dirty = true
local mood = tonumber(noctalia.state.get("mood")) or DEFAULTS.mood
local env = tostring(noctalia.state.get("env") or "normal")
local petClicks = tonumber(noctalia.state.get("petClicks")) or 0
local danceMode = "groove"
local danceAnim = ANIM.dance

local function rand(a, b)
  return a + math.random() * (b - a)
end

local function idleFactor()
  if mood < MOOD_LOW then return 1.8 end
  if mood > MOOD_HIGH then return 0.6 end
  return 1
end

local function walkChance()
  if mood < MOOD_LOW then return 0.25 end
  if mood > MOOD_HIGH then return 0.75 end
  return 0.5
end

local function petFrame()
  if petMs >= 0 then
    return ANIM.look.frames[math.floor(petMs / ANIM.look.ms) % #ANIM.look.frames + 1]
  end
end

local function envFrame()
  if env == "sleep" then
    return ANIM.sleep.frames[frameIdx + 1]
  end
  if env == "dance" then
    if danceMode == "rest" and blinkIdx >= 0 then
      return ANIM.blink.frames[blinkIdx + 1]
    end
    return danceAnim.frames[frameIdx + 1]
  end
end

local function blinkFrame()
  if blinkIdx >= 0 then
    return ANIM.blink.frames[blinkIdx + 1]
  end
end

local function stateFrame()
  return ANIM[state].frames[frameIdx + 1]
end

local function currentFrame()
  return petFrame() or envFrame() or blinkFrame() or stateFrame()
end

local function petBounce()
  if petMs < 0 then return 0 end
  local phase = (petMs % (PET_MS / 2)) / (PET_MS / 2)
  return -math.floor(BOUNCE_PX * math.sin(phase * math.pi))
end

local function render()
  layer.render(ui.column({ flexGrow = 1, align = "center", justify = "center" }, {
    ui.image({
      path = currentFrame(),
      width = SPRITE_SIZE,
      height = SPRITE_SIZE,
      translateX = math.floor(pos.x),
      translateY = math.floor(pos.y) + petBounce(),
      onClick = "onPetClick",
    }),
  }))
end

function onPetClick()
  if not CLICKABLE then return end
  petClicks = petClicks + 1
  noctalia.state.set("petClicks", petClicks)
end

local function resetFrames()
  stateSec = 0
  frameIdx = 0
  frameMs = 0
  dirty = true
end

local function setState(next)
  state = next
  resetFrames()
  blinkIdx = -1
  if next == "idle" then
    durationSec = rand(2, 5) * idleFactor()
    dir.x, dir.y = 0, 0
  elseif next == "look" then
    durationSec = 1.2
  elseif next == "walk" then
    dir.x = math.random() < 0.5 and -1 or 1
    dir.y = rand(-0.8, 0.8)
    walkDist = 0
    walkTarget = rand(WALK_TARGET_MIN, WALK_TARGET_MAX)
  end
end

local DANCE_MODES = {
  { name = "groove", anim = ANIM.dance, weight = 0.35, secs = { 2, 4 } },
  { name = "slow", anim = DANCE_SLOW, weight = 0.20, secs = { 2, 4 } },
  { name = "sway", anim = ANIM.sway, weight = 0.20, secs = { 2, 4 } },
  { name = "look", anim = ANIM.look, weight = 0.12, secs = { 1.2, 1.2 } },
  { name = "rest", anim = ANIM.idle, weight = 0.13, secs = { 2, 4 } },
}

local function pickDanceMode()
  local r = math.random()
  for _, mode in ipairs(DANCE_MODES) do
    if r < mode.weight then
      danceMode = mode.name
      danceAnim = mode.anim
      durationSec = rand(mode.secs[1], mode.secs[2])
      break
    end
    r = r - mode.weight
  end
  resetFrames()
end

local function bounce(axis)
  if pos[axis] > SPRITE_ROOM then
    pos[axis] = SPRITE_ROOM
    dir[axis] = -dir[axis]
  elseif pos[axis] < -SPRITE_ROOM then
    pos[axis] = -SPRITE_ROOM
    dir[axis] = -dir[axis]
  end
end

local function applyEnv(nextEnv)
  if nextEnv == env then return end
  env = nextEnv
  blinkIdx = -1
  if env == "normal" then
    setState("idle")
  elseif env == "agitated" then
    setState("walk")
  elseif env == "dance" then
    pickDanceMode()
  end
end

local function advanceAnim(pose)
  if frameMs >= pose.ms then
    frameMs = frameMs - pose.ms
    frameIdx = (frameIdx + 1) % #pose.frames
    dirty = true
  end
end

local function tickBlinkClock(dt)
  if blinkIdx >= 0 then return end
  blinkClockSec = blinkClockSec + dt
  if blinkClockSec >= nextBlinkSec then
    blinkIdx = 0
    blinkMs = 0
    dirty = true
  end
end

local function tickIdle(dt)
  advanceAnim(ANIM.idle)
  tickBlinkClock(dt)
  if stateSec >= durationSec then
    local r = math.random()
    if r < GROOM_CHANCE then
      setState("groom")
    elseif r < GROOM_CHANCE + STRETCH_CHANCE then
      setState("stretch")
    elseif WANDER and math.random() < walkChance() then
      setState("walk")
    else
      setState("look")
    end
  end
end

local function tickLook()
  advanceAnim(ANIM.look)
  if stateSec >= durationSec then
    setState("idle")
  end
end

local function tickPose(pose)
  advanceAnim(pose)
  if stateSec >= #pose.frames * pose.ms / 1000 then
    setState("idle")
  end
end

local function tickWalk(dt)
  advanceAnim(ANIM.walk)
  pos.x = pos.x + dir.x * SPEED * dt
  pos.y = pos.y + dir.y * SPEED * dt * VERTICAL_RATIO
  bounce("x")
  bounce("y")
  walkDist = walkDist + SPEED * dt
  if walkDist >= walkTarget or stateSec >= WALK_MAX_SECONDS then
    if env == "agitated" then
      setState("walk")
    else
      setState("idle")
    end
  end
end

local function tickDance(dt)
  advanceAnim(danceAnim)
  if danceMode == "rest" then
    tickBlinkClock(dt)
  end
  if stateSec >= durationSec then
    pickDanceMode()
  end
end

local function tickBlink(ms)
  blinkMs = blinkMs + ms
  local wantIdx = blinkMs < ANIM.blink.ms and 0 or 1
  if wantIdx ~= blinkIdx then
    blinkIdx = wantIdx
    dirty = true
  end
  if blinkMs >= ANIM.blink.ms * 2 then
    blinkIdx = -1
    blinkClockSec = 0
    nextBlinkSec = rand(BLINK_GAP_MIN, BLINK_GAP_MAX)
    dirty = true
  end
end

function onFrameTick(deltaMs)
  local ms = tonumber(deltaMs) or 16
  local dt = ms / 1000

  if petMs >= 0 then
    petMs = petMs + ms
    dirty = true
    if petMs >= PET_MS then
      petMs = -1
    end
  else
    stateSec = stateSec + dt
    frameMs = frameMs + ms

    if env == "sleep" then
      advanceAnim(ANIM.sleep)
    elseif env == "dance" then
      tickDance(dt)
    elseif state == "idle" then
      tickIdle(dt)
    elseif state == "look" then
      tickLook()
    elseif state == "groom" or state == "stretch" then
      tickPose(ANIM[state])
    else
      tickWalk(dt)
    end

    if blinkIdx >= 0 then
      tickBlink(ms)
    end
  end

  if dirty then
    dirty = false
    render()
  end
end

noctalia.state.watch("mood", function(value)
  mood = tonumber(value) or mood
end)

noctalia.state.watch("env", function(value)
  applyEnv(tostring(value or "normal"))
end)

noctalia.state.watch("pets", function()
  if env == "sleep" then return end
  petMs = 0
  blinkIdx = -1
  dirty = true
end)

noctalia.layer.configure("desk", { clickThrough = not CLICKABLE })
if SHELL_LAYER ~= "bottom" then
  noctalia.layer.configure("desk", { layer = SHELL_LAYER })
end

if env == "agitated" then
  setState("walk")
elseif env == "dance" then
  pickDanceMode()
else
  setState("idle")
end
layer.setNeedsFrameTick(true)
render()
