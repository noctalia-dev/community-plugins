--!nonstrict

local MOOD_DEFAULT = 50
local MOOD_MIN = 0
local MOOD_MAX = 100
local PET_BOOST = 6
local MUSIC_BOOST = 2
local MUSIC_BOOST_MS = 5 * 60 * 1000
local DECAY_MS = 8 * 60 * 1000
local SAVE_MS = 60 * 1000
local UPDATE_MS = 5000
local SLEEP_AFTER_MIN_DEFAULT = 10

local statePath = nil
local mood = MOOD_DEFAULT
local idleMs = 0
local musicMs = 0
local saveMs = 0
local savedMood = nil
local inputIdle = false
local env = "normal"
local pets = 0
local SLEEP_AFTER_SECONDS = math.max(1, tonumber(noctalia.getConfig("sleep_after_min")) or SLEEP_AFTER_MIN_DEFAULT) * 60
local CPU_BUSY_PERCENT = 85
local BOX = 220
local posX = 300
local posY = 300

local function loadState()
  local dir = noctalia.pluginDataDir()
  if not dir then return end
  statePath = dir .. "/state.json"
  local raw = noctalia.readFile(statePath)
  if not raw then return end
  local ok, data = pcall(noctalia.json.decode, raw)
  if ok and type(data) == "table" then
    if type(data.mood) == "number" then
      mood = math.max(MOOD_MIN, math.min(MOOD_MAX, math.floor(data.mood)))
    end
    if type(data.x) == "number" and type(data.y) == "number" then
      posX = data.x
      posY = data.y
    end
  end
end

local function saveState()
  if statePath then
    noctalia.writeFile(statePath, noctalia.json.encode({ v = 1, mood = mood, x = posX, y = posY }))
  end
end

local function publishMood()
  noctalia.state.set("mood", mood)
end

local function publishEnv()
  noctalia.state.set("env", env)
end

local function decayTick()
  idleMs = idleMs + UPDATE_MS
  if idleMs >= DECAY_MS then
    idleMs = 0
    if mood > MOOD_MIN then
      mood = mood - 1
      publishMood()
    end
  end
end

local function musicTick()
  if env == "dance" then
    musicMs = musicMs + UPDATE_MS
    if musicMs >= MUSIC_BOOST_MS then
      musicMs = 0
      if mood < MOOD_MAX then
        mood = math.min(MOOD_MAX, mood + MUSIC_BOOST)
        publishMood()
      end
    end
  else
    musicMs = 0
  end
end

local function saveTick()
  saveMs = saveMs + UPDATE_MS
  if saveMs >= SAVE_MS then
    saveMs = 0
    if mood ~= savedMood then
      savedMood = mood
      saveState()
    end
  end
end

local function detectEnv()
  local nextEnv = "normal"
  local player = noctalia.mediaPlayer()
  if player ~= nil and player.status == "Playing" then
    nextEnv = "dance"
  else
    local stats = noctalia.systemStats()
    if stats ~= nil and stats.cpu ~= nil and stats.cpu.usagePercent ~= nil
      and stats.cpu.usagePercent > CPU_BUSY_PERCENT then
      nextEnv = "agitated"
    elseif inputIdle then
      nextEnv = "sleep"
    end
  end
  if nextEnv ~= env then
    env = nextEnv
    publishEnv()
  end
end

function update()
  decayTick()
  musicTick()
  saveTick()
  detectEnv()
end

local function applyPet()
  idleMs = 0
  mood = math.min(MOOD_MAX, mood + PET_BOOST)
  pets = pets + 1
  publishMood()
  noctalia.state.set("pets", pets)
end

local function screenBounds()
  local w, h = 0, 0
  for _, out in ipairs(noctalia.outputs() or {}) do
    w = math.max(w, out.width or 0)
    h = math.max(h, out.height or 0)
  end
  return w, h
end

local function clampPos(x, y)
  local w, h = screenBounds()
  if w <= 0 or h <= 0 then
    return math.floor(x), math.floor(y)
  end
  return math.floor(math.max(0, math.min(x, w - BOX))),
    math.floor(math.max(0, math.min(y, h - BOX)))
end

local function showDesk()
  local x, y = clampPos(posX, posY)
  noctalia.layer.show("desk")
  noctalia.layer.configure("desk", { margins = { top = y, left = x } })
end

function onIpc(event, _payload)
  if event == "pet" then
    applyPet()
  elseif event == "detach" then
    noctalia.state.set("detached", true)
  elseif event == "recall" then
    noctalia.state.set("detached", false)
  end
end

function onExit()
  saveState()
end

loadState()
savedMood = mood
publishMood()
local startDetached = noctalia.state.get("detached") == true
  or noctalia.getConfig("start_detached") == true
noctalia.state.set("detached", startDetached)
if startDetached then
  showDesk()
end
noctalia.idle.watch(SLEEP_AFTER_SECONDS, function(idle)
  inputIdle = idle
end)
noctalia.setUpdateInterval(UPDATE_MS)

local petSeen = tonumber(noctalia.state.get("petClicks")) or 0
noctalia.state.watch("petClicks", function(value)
  local n = tonumber(value)
  if n ~= nil and n > petSeen then
    petSeen = n
    applyPet()
  end
end)

noctalia.state.watch("detached", function(value)
  if value then
    showDesk()
  else
    noctalia.layer.hide("desk")
  end
end)

noctalia.state.watch("place", function(value)
  if value ~= true then
    noctalia.layer.hide("place")
    return
  end
  if noctalia.state.get("detached") ~= true then
    noctalia.state.set("detached", true)
  end
  noctalia.layer.show("place")
end)

noctalia.state.watch("place_pos", function(value)
  if type(value) ~= "table" then return end
  posX, posY = clampPos(tonumber(value.x) or 0, tonumber(value.y) or 0)
  saveState()
  showDesk()
  noctalia.state.set("place", false)
end)
