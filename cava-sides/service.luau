--!nonstrict
-- Headless runtime for the Cava Wallpaper plugin.
--
-- Owns everything persistent: builds and supervises the native frame
-- renderer, writes the cava capture config and the live renderer config,
-- publishes the palette colours, and shows or hides the spectrum layer.
-- The panel is a thin client that edits the "tuning" state table; this
-- service saves it and pushes it to the renderer.

local config = require("./config.luau")

local DIR = noctalia.pluginDataDir() or ""
local CAVA_CONF = DIR .. "/cava.conf"
local RUNTIME_CONF = DIR .. "/runtime.conf"
local PAUSED_FILE = DIR .. "/paused"
local SOCKET = DIR .. "/stream.sock"
local HELPER = (noctalia.pluginDir() or "") .. "/bin/cava-spectrum"

local FALLBACK_PRIMARY = "#8fd8ff"
local FALLBACK_CONTAINER = "#2b4c66"

local STATE_TUNING = "tuning"
local STATE_PAUSED = "paused"
local STATE_HEIGHT = "layer_height"
local STATE_STATUS = "status"

local MAX_FRAME_PIXELS = 4194304
local MAX_FRAME_SIDE = 4096
local POLL_MS = 1000

local tuning = config.load()
local paused = noctalia.fileExists(PAUSED_FILE)
local colors = { primary = FALLBACK_PRIMARY, container = FALLBACK_CONTAINER }
local started = false
local stopped = false
local lastRuntime = nil
local lastCava = nil
local lastHeight = nil
local publishedHeight = nil
local layerShown = false

local function log(message)
  noctalia.log("cava-sides: " .. message)
end

-- POSIX single-quote escaping for values passed through runStream, which only
-- accepts a command string. Every value is a host-resolved plugin directory or
-- plugin data directory path, never user input.
local function shellQuote(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function roleColor(role, fallback)
  if type(noctalia.getColor) ~= "function" then
    return fallback
  end
  local ok, value = pcall(noctalia.getColor, role)
  if ok and type(value) == "string" and value:match("^#[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]$") then
    return value
  end
  return fallback
end

local function writeAtomic(path, content)
  local temporary = path .. ".tmp"
  if not noctalia.writeFile(temporary, content) then
    log("could not write " .. temporary)
    return false
  end
  if not noctalia.renameFile(temporary, path) then
    pcall(noctalia.removeFile, temporary)
    log("could not replace " .. path)
    return false
  end
  return true
end

local function setStatus(nextStatus)
  noctalia.state.set(STATE_STATUS, nextStatus)
end

-- ── Frame geometry ─────────────────────────────────────────────────────────

local function frameWidth(height)
  local widest = 0
  for _, output in ipairs(noctalia.outputs() or {}) do
    local width = tonumber(output.width) or 0
    if width > widest then
      widest = width
    end
  end
  local width = math.floor(widest + 0.5)
  if width < 16 then
    width = 1920
  end
  width = math.min(width, MAX_FRAME_SIDE)
  local maxByPixels = math.floor(MAX_FRAME_PIXELS / math.max(1, height))
  if width > maxByPixels then
    width = maxByPixels
  end
  return math.max(16, width)
end

-- ── Generated configs ──────────────────────────────────────────────────────

local function writeCavaConfig(force)
  local content = config.cavaConf(tuning)
  if not force and content == lastCava then
    return
  end
  lastCava = content
  writeAtomic(CAVA_CONF, content)
end

local function integer(value)
  return tostring(math.floor(value + 0.5))
end

local function decimal(value)
  return string.format("%.4f", value)
end

local function flag(value)
  if value then
    return "1"
  end
  return "0"
end

local function runtimeText()
  local height = config.layerHeight(tuning)
  local width = frameWidth(height)
  local lines = {
    "width=" .. integer(width),
    "height=" .. integer(height),
    "bars=" .. integer(tuning.bars),
    "fill=" .. decimal(tuning.fill),
    "opacity=" .. integer(tuning.opacity),
    "radius=" .. integer(tuning.radius),
    "peaks=" .. flag(tuning.peaks),
    "mirror=" .. flag(tuning.mirror),
    "gain=" .. decimal(tuning.gain),
    "bottom_margin=" .. integer(tuning.bottom_margin),
    "side_margin=" .. integer(tuning.side_margin),
    "max_height=" .. integer(tuning.max_height),
    "silence_level=" .. decimal(tuning.silence_level),
    "cooldown_percent=" .. decimal(tuning.cooldown_percent),
    "primary=" .. colors.primary,
    "container=" .. colors.container,
    "paused=" .. flag(paused),
  }
  return table.concat(lines, "\n") .. "\n"
end

local function writeRuntime(force)
  local content = runtimeText()
  if not force and content == lastRuntime then
    return
  end
  lastRuntime = content
  writeAtomic(RUNTIME_CONF, content)
end

-- ── Layer + state ──────────────────────────────────────────────────────────

local function syncLayer()
  local height = config.layerHeight(tuning)
  if lastHeight ~= height then
    lastHeight = height
    noctalia.layer.configure("spectrum", { height = height })
  end
  if publishedHeight ~= height then
    publishedHeight = height
    noctalia.state.set(STATE_HEIGHT, height)
  end
  local wantShown = started and not paused
  if wantShown and not layerShown then
    noctalia.layer.show("spectrum")
    layerShown = true
  elseif not wantShown and layerShown then
    noctalia.layer.hide("spectrum")
    layerShown = false
  end
end

local function applyTuning(nextTuning)
  tuning = config.sanitize(nextTuning)
  if not config.save(tuning) then
    log("could not save tuning.json")
  end
  writeCavaConfig(false)
  syncLayer()
  writeRuntime(false)
end

local function setPaused(value, publish)
  if paused == value then
    return
  end
  paused = value
  if paused then
    writeAtomic(PAUSED_FILE, "")
  else
    pcall(noctalia.removeFile, PAUSED_FILE)
  end
  syncLayer()
  writeRuntime(false)
  if publish and noctalia.state.get(STATE_PAUSED) ~= paused then
    noctalia.state.set(STATE_PAUSED, paused)
  end
end

-- ── Companion process ──────────────────────────────────────────────────────

local function startCompanion()
  if stopped then
    return
  end
  started = true
  writeCavaConfig(true)
  writeRuntime(true)
  syncLayer()
  setStatus({ state = "running" })

  local command = table.concat({
    shellQuote(HELPER),
    "--socket " .. shellQuote(SOCKET),
    "--cava-conf " .. shellQuote(CAVA_CONF),
    "--runtime " .. shellQuote(RUNTIME_CONF),
  }, " ")
  -- runStream has no exit callback or restart policy and is terminated when
  -- the plugin stops, so the retry loop and child cleanup both live in the
  -- one managed shell process.
  local loop = "P=$PPID; C=; "
    .. "trap 'if [ -n \"$C\" ]; then kill \"$C\" 2>/dev/null; fi; exit 0' TERM INT HUP; "
    .. "while kill -0 \"$P\" 2>/dev/null; do "
    .. command
    .. " & C=$!; wait \"$C\"; C=; sleep 1; done"

  local ok = noctalia.runStream(loop, function(line)
    if type(line) == "string" and line:sub(1, 1) == "#" then
      log(line:sub(2):gsub("^%s+", ""))
    end
  end)
  if not ok then
    log("could not start " .. command)
    setStatus({ state = "error", reason = "start_failed" })
  end
end

local function ensureBuilt(thenRun)
  if noctalia.fileExists(HELPER) then
    thenRun()
    return
  end
  local dir = noctalia.pluginDir() or ""
  setStatus({ state = "building" })
  log("building native renderer (make -C native)")
  local startedBuild = noctalia.runAsync({ "make", "-C", dir .. "/native" }, function(result)
    if stopped then
      return
    end
    if result ~= nil and result.exitCode == 0 and noctalia.fileExists(HELPER) then
      thenRun()
      return
    end
    local detail = ""
    if result ~= nil and type(result.stderr) == "string" then
      detail = result.stderr
    end
    log("build failed: " .. detail)
    setStatus({ state = "error", reason = "build_failed" })
  end, 60000)
  if not startedBuild then
    log("could not start make")
    setStatus({ state = "error", reason = "build_failed" })
  end
end

local function start()
  if DIR == "" then
    log("plugin data directory is unavailable")
    setStatus({ state = "error", reason = "no_data_dir" })
    return
  end
  tuning = config.load()
  colors.primary = roleColor("primary", FALLBACK_PRIMARY)
  colors.container = roleColor("primary_container", FALLBACK_CONTAINER)
  noctalia.state.set(STATE_TUNING, tuning)
  noctalia.state.set(STATE_PAUSED, paused)
  publishedHeight = config.layerHeight(tuning)
  noctalia.state.set(STATE_HEIGHT, publishedHeight)

  if not noctalia.commandExists("cava") then
    log("cava is not installed")
    setStatus({ state = "error", reason = "missing_cava" })
    return
  end

  ensureBuilt(startCompanion)
end

-- ── Entry lifecycle ────────────────────────────────────────────────────────

noctalia.state.watch(STATE_TUNING, function(value)
  if stopped or type(value) ~= "table" then
    return
  end
  applyTuning(value)
end)

noctalia.state.watch(STATE_PAUSED, function(value)
  if stopped then
    return
  end
  setPaused(value == true, false)
end)

noctalia.setUpdateInterval(POLL_MS)

function update()
  if stopped then
    return
  end
  local primary = roleColor("primary", FALLBACK_PRIMARY)
  local container = roleColor("primary_container", FALLBACK_CONTAINER)
  if primary ~= colors.primary or container ~= colors.container then
    colors.primary = primary
    colors.container = container
    writeRuntime(false)
  end
end

function onOutputsChanged()
  if stopped then
    return
  end
  lastHeight = nil
  layerShown = false
  syncLayer()
  writeRuntime(false)
end

function onExit(_signal, _reason)
  stopped = true
  layerShown = false
  pcall(noctalia.layer.hide, "spectrum")
end

start()
