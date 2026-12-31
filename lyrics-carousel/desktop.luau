--!nonstrict
-- Desktop widget entry: the carousel on the wallpaper.
--
-- The host owns the position; the size is this widget's own setting. The
-- frames are the same Pillow renderer the floating window uses, served over
-- a pixel stream socket: a headless companion runs the script with --stream
-- and this entry keeps it alive and points the ui.pixelStream node at its
-- socket.
--
-- The socket path carries the frame size (desktop-<w>x<h>.sock): changing
-- the size builds a different path and a different node key, so the host
-- connects to the new companion instead of keeping the previous buffer.

local DEFAULT_WIDTH, DEFAULT_HEIGHT = 900, 520
local MIN_WIDTH, MAX_WIDTH = 200, 3840
local MIN_HEIGHT, MAX_HEIGHT = 120, 2160
-- A redundant launch takes the companion lock and exits at once when the
-- companion is alive: trying again every few seconds heals a socket left
-- behind by a companion that died without cleaning up.
local RESPAWN_EVERY_MS = 10000
-- How long a just-spawned companion is given to bind its socket before
-- another one is tried.
local START_GRACE_MS = 3000

local function numberIn(value, low, high, fallback)
  local number = tonumber(value)
  if number == nil then
    return fallback
  end
  number = math.floor(number)
  if number < low then
    return low
  end
  if number > high then
    return high
  end
  return number
end

local function dataDirectory()
  local ok, dir = pcall(function()
    return noctalia.pluginDataDir()
  end)
  if ok and type(dir) == "string" and dir ~= "" then
    return dir
  end
  local stateHome = noctalia.getenv("XDG_STATE_HOME")
    or ((noctalia.getenv("HOME") or "") .. "/.local/state")
  return stateHome .. "/noctalia/plugins/data/faminec/lyrics-carousel"
end

local function readSize()
  local width = numberIn(noctalia.getConfig("width"), MIN_WIDTH, MAX_WIDTH, DEFAULT_WIDTH)
  local height = numberIn(noctalia.getConfig("height"), MIN_HEIGHT, MAX_HEIGHT, DEFAULT_HEIGHT)
  return width, height
end

local directory = dataDirectory()
local pluginDir = noctalia.pluginDir() or ""
local WIDTH, HEIGHT = readSize()
local SOCKET = directory .. "/desktop-" .. WIDTH .. "x" .. HEIGHT .. ".sock"
local NODE_KEY = "lyrics-desktop-" .. WIDTH .. "x" .. HEIGHT
local lastSpawnMs = -RESPAWN_EVERY_MS

local function spawnCompanion()
  if pluginDir == "" then
    return
  end
  lastSpawnMs = noctalia.nowMs()
  -- Detached: the companion outlives this call and exits by itself when no
  -- desktop widget is connected for a while.
  local started = noctalia.runAsync({
    "python3",
    pluginDir .. "/bin/lyrics-carousel",
    "--stream",
    SOCKET,
    "--stream-width",
    tostring(WIDTH),
    "--stream-height",
    tostring(HEIGHT),
  })
  if started == false then
    noctalia.log("lyrics-carousel: could not start the desktop companion")
  end
end

local function ensureCompanion(force)
  local now = noctalia.nowMs()
  if not force then
    if noctalia.fileExists(SOCKET) then
      if now - lastSpawnMs < RESPAWN_EVERY_MS then
        return
      end
    elseif now - lastSpawnMs < START_GRACE_MS then
      return
    end
  end
  spawnCompanion()
end

local function draw()
  -- The host's pixel stream control always registers a click handler, which
  -- makes the pointer a hand over the widget. A transparent box laid over it
  -- (the negative gap stacks both children at the same origin) is the top hit
  -- target and keeps the default arrow cursor.
  desktopWidget.render(ui.column({
    width = WIDTH,
    height = HEIGHT,
    align = "center",
    justify = "center",
    gap = -HEIGHT,
  }, {
    ui.pixelStream({
      key = NODE_KEY,
      path = SOCKET,
      width = WIDTH,
      height = HEIGHT,
    }),
    ui.box({
      key = "pointer-guard",
      width = WIDTH,
      height = HEIGHT,
      fill = "#00000000",
    }),
  }))
end

local function refreshSize()
  local width, height = readSize()
  if width == WIDTH and height == HEIGHT then
    return false
  end
  WIDTH, HEIGHT = width, height
  SOCKET = directory .. "/desktop-" .. WIDTH .. "x" .. HEIGHT .. ".sock"
  NODE_KEY = "lyrics-desktop-" .. WIDTH .. "x" .. HEIGHT
  lastSpawnMs = -RESPAWN_EVERY_MS
  draw()
  ensureCompanion(true)
  return true
end

draw()
ensureCompanion(true)
noctalia.setUpdateInterval(1000)

function update()
  if refreshSize() then
    return
  end
  ensureCompanion(false)
end

function onConfigChanged()
  if not refreshSize() then
    draw()
  end
end

function onIpc(event, _payload)
  if event == "refresh" then
    draw()
    ensureCompanion(false)
  end
end

function onExit(_signal, _reason)
  -- The host unloaded the widget (plugin reload, disable or shutdown): stop
  -- the companion now instead of waiting for its idle timeout. A reload
  -- starts a fresh companion with the new code.
  if pluginDir ~= "" then
    noctalia.runAsync({
      "python3",
      pluginDir .. "/bin/window-control.py",
      "stop-desktop",
    })
  end
end
