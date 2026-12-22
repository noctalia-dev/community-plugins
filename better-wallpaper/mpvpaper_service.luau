--!nonstrict
-- Playback and per-output assignment logic adapted from Noctalia Video Wallpaper.
noctalia.setUpdateInterval(1000)

-- ==============================================================================
-- ── PATHS AND STATE ────────────────────────────────────────────────────────
-- ==============================================================================

local CACHE_DIR = (noctalia.getenv("XDG_CACHE_HOME") or ((noctalia.getenv("HOME") or "") .. "/.cache")) .. "/noctalia/better-wallpaper"
local STATE_ROOT = noctalia.getenv("NOCTALIA_STATE_HOME") or noctalia.getenv("XDG_STATE_HOME")
  or ((noctalia.getenv("HOME") or "") .. "/.local/state")
local STATE_DIR = STATE_ROOT .. "/noctalia/better-wallpaper"
local STATE_FILE = STATE_DIR .. "/assignments.json"

local VIDEO_EXTENSIONS = { mp4 = true, webm = true, mkv = true, mov = true, gif = true }
local assignments = {}      -- Map of physical connector name to video path
local lastAssignments = {}  -- Map of connector -> video path last applied (feeds IPC "reapply")
local launchedAsSystemd = {} -- Map of connector -> boolean (true if launched as systemd)
local lastPresent = {}      -- Map of connector -> true (monitors seen last tick)
local isPaused = {}         -- Map of connector -> true (paused monitors)
local currentPath = {}      -- Map of connector -> file mpv is actually showing right now (slideshow only)
local available = false     -- Is mpvpaper binary installed?
local mpvpaperSupportsAutoMode = false -- resolved at boot, before any launch

-- Slideshow interval in seconds, set exclusively from the picker's slider (no
-- manifest setting backs this anymore). 0 means disabled. Persisted to disk so
-- it survives a service restart.
local slideshowOverride = 0
local pendingSlideshowInterval = nil -- seconds waiting to be applied, or nil

-- ==============================================================================
-- ── HELPERS ────────────────────────────────────────────────────────────────
-- ==============================================================================

local operations = {}
local exiting = false
local nativeEnabled = noctalia.getSetting("wallpaper.enabled") ~= false
local enabled = noctalia.getConfig("better_enabled") ~= false
local videoReady = {}
local imageOverrides = {}
local nextRotation = 0
local rotationCheck = false
local rotate
local function setVideoReady(connector, ready)
  videoReady[connector] = ready or nil
  noctalia.state.set("videoReady", videoReady)
end
local function competingPluginEnabled()
  return table.find(noctalia.getSetting("plugins.enabled") or {}, "noctalia/mpvpaper") ~= nil
end
local competing = competingPluginEnabled()

local handoffs = {}
local pendingPlayers = {}

local function publishHandoffs()
  noctalia.state.set("handoffs", handoffs)
  if next(handoffs) then noctalia.layer.show("handoff") else noctalia.layer.hide("handoff") end
end

local function cancelHandoff(name)
  pendingPlayers[name] = nil
  if handoffs[name] then
    handoffs[name] = nil
    publishHandoffs()
  end
end

local function nextOperation(connector)
  cancelHandoff(connector)
  local operation = (operations[connector] or 0) + 1
  operations[connector] = operation
  return operation
end

local function cfg(key)
  return noctalia.getConfig(key)
end

local function playbackSettings()
  local parts = {}
  for _, key in ipairs({ "mute", "hardware_decode", "auto_pause", "mpv_options", "run_as_systemd",
    "cpu_quota", "allowed_cpus", "memory_max", "cpu_weight", "nice" }) do
    table.insert(parts, tostring(cfg(key)))
  end
  return table.concat(parts, "\0")
end

local lastPlaybackSettings = playbackSettings()

-- Safely quotes strings for shell execution to prevent injection.
local function shellQuote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

-- Returns the systemd unit name for a given connector.
-- Keep transient scopes separate from the official plugin.
local function unitNameFor(connector)
  if connector == "*" then
    return "better-wallpaper.scope"
  end
  return "better-wallpaper-" .. connector:gsub("[^%w%-]", "_") .. ".scope"
end

-- Builds a precise pkill -f pattern that matches only the exact connector.
-- Targets the '-p <connector>' argument followed by a space, preventing partial
-- matches (e.g., DP-1 accidentally matching DP-10 or DP-11).
local function pkillPattern(connector)
  -- Escape POSIX ERE metacharacters in the connector name (e.g., '*' for wildcard).
  local escaped = connector:gsub("([%.%*%+%?%(%)%[%]%^%$|\\{}])", "\\%1")
  return shellQuote("(^|/)mpvpaper .*input-ipc-server=[^ ]*/noctalia/better-wallpaper/ipc-" ..
    escaped .. "[.]sock.* " .. escaped .. " ")
end

-- Executes a function for every affected physical output.
-- Avoids massive code duplication for wildcard ("*") assignments.
local function forEachOutput(connector, fn)
  if connector == "*" then
    for _, output in ipairs(noctalia.outputs()) do
      fn(output.name)
    end
  else
    fn(connector)
  end
end

-- Effective slideshow interval, driven solely by the picker's slider.
-- 0 (or anything non-positive) disables the slideshow.
local function slideshowInterval()
  if ((noctalia.getSetting("wallpaper") or {}).automation or {}).enabled then return nil end
  local v = slideshowOverride
  if type(v) ~= "number" or v <= 0 then return nil end
  return math.floor(v)
end

-- Path to the mpv JSON IPC socket for a given connector. Used to poll which
-- file mpv is currently showing while a slideshow playlist is active.
local function ipcSocketPath(connector)
  return STATE_DIR .. "/ipc-" .. connector:gsub("[^%w%-]", "_") .. ".sock"
end

-- ==============================================================================
-- ── STATE PERSISTENCE ──────────────────────────────────────────────────────
-- ==============================================================================

local function persist()
  local temporary = STATE_FILE .. ".tmp"
  local ok = noctalia.writeFile(temporary, noctalia.json.encode({
    assignments = assignments,
    lastAssignments = lastAssignments,
    launchedAsSystemd = launchedAsSystemd
  }) or "")
  if ok then noctalia.renameFile(temporary, STATE_FILE) end
end

local function expandLegacyWildcard(assignmentsMap)
  local wildcard = assignmentsMap["*"]
  if type(wildcard) ~= "string" then return end
  local outputs = noctalia.outputs()
  if #outputs == 0 then return end
  for _, output in ipairs(outputs) do
    if not assignmentsMap[output.name] then assignmentsMap[output.name] = wildcard end
  end
  assignmentsMap["*"] = nil
end

local function loadAssignments()
  local content = noctalia.readFile(STATE_FILE)
  if type(content) == "string" and content ~= "" then
    local decoded = noctalia.json.decode(content)
    if type(decoded) == "table" then
      if decoded.assignments then
        assignments = decoded.assignments
        lastAssignments = decoded.lastAssignments or {}
        launchedAsSystemd = decoded.launchedAsSystemd or {}
      else
        assignments = decoded
      end
      expandLegacyWildcard(assignments)
      expandLegacyWildcard(lastAssignments)
    end
  end
end

-- Persists the slider-driven slideshow interval so it survives restarts.
local function persistSlideshowOverride()
  noctalia.writeFile(STATE_DIR .. "/slideshow_override.json", noctalia.json.encode({ interval = slideshowOverride }) or "")
end

local function loadSlideshowOverride()
  local content = noctalia.readFile(STATE_DIR .. "/slideshow_override.json")
  if type(content) == "string" and content ~= "" then
    local decoded = noctalia.json.decode(content)
    if type(decoded) == "table" and type(decoded.interval) == "number" then
      slideshowOverride = decoded.interval
    end
  end
end

-- Publishes the internal state so the panel can read it (e.g., to render paused UI).
local function publish()
  noctalia.state.set("assignments", assignments)
  noctalia.state.set("available", available)
  noctalia.state.set("paused", isPaused)
  noctalia.state.set("playingPaths", currentPath)
  noctalia.state.set("competingPlugin", competing)
  noctalia.state.set("nativeEnabled", nativeEnabled)
end

-- ==============================================================================
-- ── COMMAND BUILDERS ───────────────────────────────────────────────────────
-- ==============================================================================

-- Builds the -o options string forwarded to the internal mpv process.
local function mpvOptions(connector, paused)
  local parts = { "loop-file=inf", "panscan=1.0" }
  if cfg("mute") then table.insert(parts, "no-audio") end
  table.insert(parts, "hwdec=" .. (cfg("hardware_decode") and "auto" or "no"))
  table.insert(parts, "input-ipc-server=" .. ipcSocketPath(connector))

  local extra = cfg("mpv_options")
  if type(extra) == "string" and extra ~= "" then table.insert(parts, extra) end
  if paused then table.insert(parts, "pause=yes") end
  return table.concat(parts, " ")
end

local function probeAutoModeSupport(callback)
  noctalia.runAsync("mpvpaper --help", function(result)
    mpvpaperSupportsAutoMode = type(result) == "table"
      and type(result.stdout) == "string"
      and result.stdout:find("--auto%-mode") ~= nil
    if callback then callback() end
  end)
end

local function normalizedAutoPauseMode()
  local mode = cfg("auto_pause")
  if mode == true then return "full" end   -- legacy boolean schema
  if mode == false then return "off" end   -- legacy boolean schema
  if type(mode) == "string" then return mode end
  return "off"
end

local function autoPauseFlag()
  local mode = normalizedAutoPauseMode()
  if mode == "off" then return "" end

  if mpvpaperSupportsAutoMode then
    if mode == "max" then return "--auto-pause --auto-mode MAX" end
    if mode == "full" then return "--auto-pause --auto-mode FULL" end
  end

  -- mpvpaper ≤ 1.8 fallback: only plain --auto-pause exists.
  return "--auto-pause"
end

-- Builds mpvpaper flags from config, including auto-pause modes and slideshow.
-- When a slideshow interval is present, we append `--slideshow <seconds>` so
-- mpvpaper cycles through the playlist built for that connector.
local function mpvpaperFlags()
  local options = autoPauseFlag()

  local interval = slideshowInterval()
  if interval then
    options = options .. (options ~= "" and " " or "") .. "--slideshow " .. tostring(interval)
  end

  return options
end

-- Collects systemd-specific cgroup properties (e.g., CPUQuota).
local function systemdProperties()
  local props = {}
  local cpu_quota = cfg("cpu_quota")
  if type(cpu_quota) == "number" and cpu_quota > 0 then table.insert(props, "CPUQuota=" .. tostring(cpu_quota) .. "%") end

  local allowed_cpus = cfg("allowed_cpus")
  if type(allowed_cpus) == "string" and allowed_cpus ~= "" then table.insert(props, "AllowedCPUs=" .. allowed_cpus) end

  local memory_max = cfg("memory_max")
  if type(memory_max) == "string" and memory_max ~= "" then table.insert(props, "MemoryMax=" .. memory_max) end

  local cpu_weight = cfg("cpu_weight")
  if type(cpu_weight) == "number" and cpu_weight > 0 then table.insert(props, "CPUWeight=" .. tostring(cpu_weight)) end

  return props
end

-- ==============================================================================
-- ── THUMBNAILS & FRAME EXTRACTION ──────────────────────────────────────────
-- ==============================================================================

-- When systemd is disabled, we cannot freeze the process. We fallback to killing
-- the video and extracting a static frame to use as the Noctalia wallpaper.
local function extractStaticWallpaper(connector, videoPath, operation, onReady)
  if not cfg("extract_last_frame") then
    forEachOutput(connector, function(name) setVideoReady(name, false) end)
    return
  end

  noctalia.runAsync("mkdir -p " .. shellQuote(CACHE_DIR), function()
    if operations[connector] ~= operation then return end
    local outPath = CACHE_DIR .. "/" .. connector:gsub("[^%w%-]", "_") .. "_" .. operation .. "_static.jpg"
    local cmd = "ffmpeg -y -ss 1 -i " .. shellQuote(videoPath) .. " -frames:v 1 -q:v 2 " .. shellQuote(outPath)

    noctalia.runAsync(cmd, function(result)
      if exiting or operations[connector] ~= operation then return end
      if result and result.exitCode == 0 and noctalia.fileExists(outPath) then
        forEachOutput(connector, function(name)
          imageOverrides[name] = outPath
          noctalia.state.set("imageOverrides", imageOverrides)
          noctalia.setWallpaper(name, outPath)
          if onReady then onReady(name) end
          setVideoReady(name, false)
        end)
      else
        forEachOutput(connector, function(name) setVideoReady(name, false) end)
      end
    end)
  end)
end

-- ── Slideshow ──────────────────────────────────────────────────────────────
-- ==========================================================================

-- Builds a deterministic slideshow playlist for a connector. It gathers all
-- supported video files from the directory of the selected path, sorts them,
-- and rotates the list so the chosen file is first. mpvpaper then loops this
-- playlist when `--slideshow` is enabled.
local function buildSlideshowPlaylist(connector, selectedPath)
  local dir = selectedPath:match("^(.*)/[^/]+$") or "."
  local entries = noctalia.listDir(dir) or {}
  local files = {}
  for _, name in ipairs(entries) do
    local ext = name:match("%.([%a%d]+)$")
    if ext and VIDEO_EXTENSIONS[ext:lower()] then
      table.insert(files, dir .. "/" .. name)
    end
  end

  if #files == 0 then
    noctalia.log("mpvpaper: slideshow directory has no video files, falling back to single file: " .. dir)
    return selectedPath
  end

  table.sort(files)

  local startIdx = 1
  for i, f in ipairs(files) do
    if f == selectedPath then
      startIdx = i
      break
    end
  end
  local ordered = {}
  for i = 0, #files - 1 do
    table.insert(ordered, files[((startIdx - 1 + i) % #files) + 1])
  end

  local playlistPath = CACHE_DIR .. "/playlist_" .. connector:gsub("[^%w%-]", "_") .. ".m3u"
  noctalia.writeFile(playlistPath, table.concat(ordered, "\n"))
  return playlistPath
end

-- Resolves the actual target path for mpvpaper: either the raw file (no
-- slideshow) or the playlist built above when a slideshow interval is active.
local function resolveTarget(connector, path)
  if slideshowInterval() then
    return buildSlideshowPlaylist(connector, path)
  end
  return path
end

local function queryCurrentFile(connector, callback)
  local sock = ipcSocketPath(connector)
  if not noctalia.fileExists(sock) then return end
  noctalia.runAsync({ "python3", noctalia.pluginDir() .. "/mpv_ipc.py", sock }, function(result)
    if result and result.exitCode == 0 then
      local ok, path = pcall(noctalia.json.decode, result.stdout)
      if ok and type(path) == "string" then callback(path) end
    end
  end, 1000)
end

local function refreshCurrentFile(connector)
  local operation = operations[connector]
  queryCurrentFile(connector, function(current)
    if operations[connector] ~= operation or type(current) ~= "string" or current == "" then return end
    if currentPath[connector] == current then return end

    currentPath[connector] = current
    publish()
  end)
end

-- ==============================================================================
-- ── PROCESS MANAGEMENT ─────────────────────────────────────────────────────
-- ==============================================================================

-- Kills the mpvpaper process.
-- Note on pkill: The sandboxed noctalia.runAsync API does not return PIDs. Thus,
-- without systemd, matching by command line via pkill is the only reliable way to terminate it.
local function killMpvpaper(connector, callback, signal)
  local sig = (type(signal) == "number" and signal > 0) and signal or 15
  local killCmd
  local pattern = pkillPattern(connector)
  if launchedAsSystemd[connector] then
    local unitName = unitNameFor(connector)
    if isPaused[connector] then
      -- A frozen cgroup ignores SIGTERM. We must thaw it right before stopping.
      killCmd = "systemctl --user thaw " .. shellQuote(unitName) .. " ; systemctl --user stop " .. shellQuote(unitName)
    else
      killCmd = "systemctl --user stop " .. shellQuote(unitName)
    end
  elseif isPaused[connector] then
    -- A SIGSTOP'd process ignores SIGTERM. We must resume it right before killing.
    killCmd = "pkill -CONT -f -- " .. pattern .. " ; pkill -" .. sig .. " -f -- " .. pattern
  else
    killCmd = "pkill -" .. sig .. " -f -- " .. pattern
  end

  isPaused[connector] = false
  currentPath[connector] = nil

  if callback then
    noctalia.runAsync(killCmd, callback)
  else
    noctalia.runAsync(killCmd)
  end
end

local function videoControl(name, action, callback, output)
  local args = { "python3", noctalia.pluginDir() .. "/video_frame.py", action, ipcSocketPath(name) }
  if output then table.insert(args, output) end
  return noctalia.runAsync(args, callback, 6500)
end

local function completeHandoff(name, pending)
  if pendingPlayers[name] ~= pending or not pending.ready or not pending.done or pending.resuming then return end
  pending.resuming = true
  videoControl(name, "resume", function(result)
    if pendingPlayers[name] ~= pending then return end
    if not result or result.exitCode ~= 0 then
      pending.fail()
      killMpvpaper(name)
      return
    end
    setVideoReady(name, true)
    cancelHandoff(name)
  end)
end

-- Spawns a new mpvpaper instance for the given connector.
-- When a slideshow is active, we start mpvpaper against the generated
-- playlist; when it is disabled, we just point it at the single file.
local function startMpvpaper(connector, path, pending)
  if nativeEnabled or not enabled or competing or exiting or not noctalia.fileExists(path) then return end
  local operation = pending and pending.id or nextOperation(connector)
  local target = resolveTarget(connector, path)

  killMpvpaper(connector, function()
    if exiting or operations[connector] ~= operation or assignments[connector] ~= path then return end
    setVideoReady(connector, false)
    launchedAsSystemd[connector] = cfg("run_as_systemd")
    persist()
    local flags = mpvpaperFlags()
    local cmd = "mpvpaper "
    if flags ~= "" then cmd = cmd .. flags .. " " end
    cmd = cmd .. "-o " .. shellQuote(mpvOptions(connector, pending ~= nil)) .. " " .. shellQuote(connector) .. " " .. shellQuote(target) -- mpvpaper -o [mpv-options] [connector] [video-path]

    local nice = cfg("nice")
    if type(nice) == "number" and nice ~= 0 then
      cmd = "nice -n " .. tostring(nice) .. " " .. cmd
    end

    if launchedAsSystemd[connector] then
      local unitName = unitNameFor(connector)
      local propsCmd = ""
      for _, prop in ipairs(systemdProperties()) do
        propsCmd = propsCmd .. "--property=" .. shellQuote(prop) .. " "
      end
      cmd = "systemd-run --user --scope " .. propsCmd .. "--unit=" .. shellQuote(unitName) .. " " .. cmd
    end

    noctalia.removeFile(ipcSocketPath(connector))
    local marker = "__better_wallpaper_player_exited__"
    local function current()
      return not exiting and operations[connector] == operation and assignments[connector] == path
    end
    local function failed()
      if not current() then return end
      nextOperation(connector)
      setVideoReady(connector, false)
      noctalia.notifyError(noctalia.tr("title"), noctalia.tr("playback_failed") .. connector)
    end
    local started = noctalia.runStream(cmd .. " 2>&1; printf '%s\n' " .. shellQuote(marker), function(line)
      if line == marker then failed() else noctalia.log("Better Wallpaper: " .. line) end
    end)
    if not started then failed() return end
    if pending then pending.fail = failed end
    videoControl(connector, "ready", function(result)
      if not current() then return end
      if not result or result.exitCode ~= 0 then
        failed()
        killMpvpaper(connector)
      elseif pending then
        pending.ready = true
        completeHandoff(connector, pending)
      else
        setVideoReady(connector, true)
      end
    end)
  end)
end

-- ==============================================================================
-- ── PAUSE / RESUME / TOGGLE ────────────────────────────────────────────────
-- ==============================================================================

local function freezeMpvpaper(connector)
  isPaused[connector] = true
  if launchedAsSystemd[connector] then
    local unitName = unitNameFor(connector)
    noctalia.runAsync("systemctl --user freeze " .. shellQuote(unitName))
  else
    -- Send SIGSTOP to freeze the process in place, preserving the last frame on screen.
    noctalia.runAsync("pkill -STOP -f -- " .. pkillPattern(connector))
  end
end

local function thawMpvpaper(connector)
  isPaused[connector] = false
  if launchedAsSystemd[connector] then
    local unitName = unitNameFor(connector)
    noctalia.runAsync("systemctl --user thaw " .. shellQuote(unitName))
  else
    -- Send SIGCONT to resume the frozen process.
    noctalia.runAsync("pkill -CONT -f -- " .. pkillPattern(connector))
  end
end

local function toggleMpvpaper(connector)
  if isPaused[connector] then
    thawMpvpaper(connector)
  else
    freezeMpvpaper(connector)
  end
end

-- ==============================================================================
-- ── CORE ASSIGNMENT LOGIC ──────────────────────────────────────────────────
-- ==============================================================================

-- Remembers the live assignments as the "last applied" set for the IPC
-- "reapply" verb. Skipped when empty so repeated clears never overwrite it.
-- The copy matters: clearVideo mutates `assignments` in place.
local function snapshotAssignments()
  if next(assignments) == nil then return end
  lastAssignments = {}
  for k, v in pairs(assignments) do lastAssignments[k] = v end
end

-- Clears an assigned video and restores the host wallpaper.
-- When a slideshow was in effect, the static wallpaper frame comes from the
-- currently displayed slideshow file (tracked via refreshCurrentFile).
local function clearVideo(connector)
  if type(connector) ~= "string" or connector == "" then return end

  snapshotAssignments()
  local operation = nextOperation(connector)
  local path = currentPath[connector] or assignments[connector]
  assignments[connector] = nil
  persist()

  killMpvpaper(connector, function()
    if exiting or operations[connector] ~= operation then return end
    if path then
      extractStaticWallpaper(connector, path, operation)
    else
      forEachOutput(connector, function(name) setVideoReady(name, false) end)
    end
  end)

  publish()
end

local function beginPlayback(name, pending)
  if pending.image then
    if pending.done then
      setVideoReady(name, false)
      killMpvpaper(name)
      assignments[name] = nil
      cancelHandoff(name)
      persist()
      publish()
    end
    return
  end
  if pending.launched then return end
  pending.launched = true
  startMpvpaper(name, pending.path, pending)
end

noctalia.state.watch("handoffEvent", function(event)
  if type(event) ~= "table" then return end
  local pending = pendingPlayers[event.name]
  if not pending or pending.id ~= event.id then return end
  if event.stage == "done" then pending.done = true end
  beginPlayback(event.name, pending)
  completeHandoff(event.name, pending)
end)

local function switchMedia(output, path, seed, cachedPoster, image)
  local name = output.name
  local prior = pendingPlayers[name]
  local oldPath = assignments[name]
  local operation = nextOperation(name)
  local pending = { id = operation, path = path, image = image }
  pendingPlayers[name] = pending
  local function current()
    return pendingPlayers[name] == pending and operations[name] == operation and not exiting
      and not nativeEnabled and enabled and not competing
  end
  local function show(poster, previous)
    if not current() then return end
    local config = noctalia.getSetting("wallpaper") or {}
    local effects = config.transition or {}
    if config.sync_transitions == false then seed = math.random(1, 1000000) end
    local effect = #effects > 0 and effects[seed % #effects + 1] or "fade"
    local width, height = output.width, output.height
    local scale = output.scale or 1
    local duration = config.transition_duration or 0
    handoffs[name] = {
      id = operation, previous = previous or "color:#000000", current = poster, poster = poster,
      effect = effect, seed = seed, smoothness = config.edge_smoothness or 0.3,
      duration = duration, fill = noctalia.getColor("surface") or "#000000",
      geometry = { size = { output.pixelWidth or width * scale, output.pixelHeight or height * scale },
        mode = "crop", bounds = { 0, 0, width, height, 0, 0, width, height } },
    }
    if not image then assignments[name] = path end
    persist()
    publish()
    publishHandoffs()
    noctalia.runAsync({ "sleep", tostring(duration / 1000 + 3) }, function()
      if not current() then return end
      pending.done = true
      beginPlayback(name, pending)
      completeHandoff(name, pending)
    end, duration + 5000)
  end
  local function prepare(poster)
    if not current() then return end
    if videoReady[name] and isPaused[name] then thawMpvpaper(name) end
    local previous = imageOverrides[name] or noctalia.wallpaperPath(name)
    if videoReady[name] and oldPath and not isPaused[name] then
      local snapshot = CACHE_DIR .. "/outgoing-" .. name:gsub("[^%w%-]", "_") .. "-" .. operation % 2 .. ".jpg"
      noctalia.removeFile(snapshot)
      videoControl(name, "capture", function(result)
        if not current() then return end
        if result and result.exitCode == 0 and noctalia.fileExists(snapshot) then
          previous = snapshot
        end
        show(poster, previous)
      end, snapshot)
    else
      show(poster, prior and prior.poster or previous)
    end
  end
  noctalia.mkdirAll(CACHE_DIR)
  local function prepared(result)
    if not current() then return end
    if result and result.exitCode == 0 then
      pending.poster = result.stdout:gsub("\n$", "")
      prepare(pending.poster)
    else
      cancelHandoff(name)
      assignments[name] = path
      startMpvpaper(name, path)
      persist()
      publish()
    end
  end
  if image then
    prepare(path)
  elseif cachedPoster and noctalia.fileExists(cachedPoster) then
    pending.poster = cachedPoster
    prepare(cachedPoster)
  else
    noctalia.runAsync({ "python3", noctalia.pluginDir() .. "/video_frame.py", "poster", path, CACHE_DIR }, prepared, 15000)
  end
end

-- Assigns a video to a specific monitor or globally ("*").
-- If a slideshow interval is active, this actually starts a playlist beginning
-- at `path`; otherwise it just starts a single-file wallpaper.
local function setVideo(connector, path, cachedPoster)
  if not available or type(connector) ~= "string" or connector == "" or type(path) ~= "string" or path == "" then return end

  if competing then
    noctalia.notifyError(noctalia.tr("title"), noctalia.tr("disable_video_plugin"))
    return
  end
  if nativeEnabled or not enabled then
    noctalia.notifyError(noctalia.tr("title"), noctalia.tr("enable_takeover"))
    return
  end

  if not noctalia.fileExists(path) then return end
  local seed = math.random(1, 1000000)
  for _, output in ipairs(noctalia.outputs()) do
    if connector == "*" or output.name == connector then
      switchMedia(output, path, seed, cachedPoster, false)
    end
  end
end

-- ==============================================================================
-- ── LIFECYCLE ──────────────────────────────────────────────────────────────
-- ==============================================================================

-- Returns a quick dictionary of currently attached physical monitors.
local function presentOutputs()
  local present = {}
  for _, output in ipairs(noctalia.outputs()) do present[output.name] = true end
  return present
end

-- Applies saved video assignments upon plugin startup.
-- When a slideshow interval is present, this will reapply playlists as needed.
local function applyAll()
  for _, output in ipairs(noctalia.outputs()) do
    local path = assignments[output.name]
    if path then startMpvpaper(output.name, path) end
  end
end

function update()
  if nativeEnabled or competing or not enabled then return end
  if rotate then rotate() end
  if not available then return end

  if pendingSlideshowInterval ~= nil then
    slideshowOverride = pendingSlideshowInterval
    pendingSlideshowInterval = nil
    persistSlideshowOverride()
    noctalia.state.set("slideshowOverride", slideshowOverride)
    applyAll()
  end

  if not slideshowInterval() then return end
  for connector in pairs(lastPresent) do
    if assignments[connector] and not isPaused[connector] then refreshCurrentFile(connector) end
  end
end

-- Triggers when a monitor connects or disconnects.
function onOutputsChanged()
  if not available then return end
  expandLegacyWildcard(assignments)
  expandLegacyWildcard(lastAssignments)
  local present = presentOutputs()

  -- Relaunch specific assignments for monitors that just connected.
  for connector, path in pairs(assignments) do
    if connector ~= "*" then
      if present[connector] and not lastPresent[connector] then
        startMpvpaper(connector, path)
      end
    end
  end

  for conn in pairs(lastPresent) do
    if not present[conn] and (assignments[conn] or pendingPlayers[conn]) then
      nextOperation(conn)
      killMpvpaper(conn)
    end
  end
  lastPresent = present
end

-- Called when the plugin is disabled, removed, or Noctalia is shutting down.
-- Terminates every active mpvpaper instance so no orphan processes remain.
-- Handles both direct processes (pkill) and systemd scopes (systemctl stop),
-- including thawing frozen/paused instances before sending SIGTERM.
function onExit(signal)
  exiting = true
  noctalia.layer.hide("handoff")
  for connector in pairs(assignments) do
    setVideoReady(connector, false)
    killMpvpaper(connector, nil, signal)
  end
end

-- ==============================================================================
-- ── IPC (COMMUNICATION WITH PANEL) ─────────────────────────────────────────
-- ==============================================================================

function onIpc(event, payload)
  if event == "clear-all" then
    snapshotAssignments()
    local connectors = {}
    for connector in pairs(assignments) do table.insert(connectors, connector) end
    for _, connector in ipairs(connectors) do clearVideo(connector) end

  elseif event == "clear" then
    clearVideo(payload)

  elseif event == "reapply" then
    if not available then
      noctalia.log("mpvpaper: reapply requested but mpvpaper is not installed")
      return
    end
    -- Nothing currently assigned (e.g. a lock hook ran clear-all): restore the
    -- last applied set. Copy, never alias — `assignments` is mutated in place
    -- elsewhere (picker apply, slideshow tick) and must not corrupt the snapshot.
    if next(assignments) == nil then
      assignments = {}
      for k, v in pairs(lastAssignments) do assignments[k] = v end
      persist()
    end
    applyAll()
    publish()

  elseif event == "pause" or event == "freeze" then
    if type(payload) == "string" and payload ~= "" then
      freezeMpvpaper(payload)
    else
      for conn in pairs(assignments) do freezeMpvpaper(conn) end
    end
    publish()

  elseif event == "resume" or event == "thaw" then
    if type(payload) == "string" and payload ~= "" then
      thawMpvpaper(payload)
    else
      for conn in pairs(assignments) do thawMpvpaper(conn) end
    end
    publish()

  elseif event == "toggle" then
    if type(payload) == "string" and payload ~= "" then
      toggleMpvpaper(payload)
    else
      for conn in pairs(assignments) do toggleMpvpaper(conn) end
    end
    publish()

  elseif event == "slideshow" then
    local minutes = tonumber(payload)
    if minutes == nil then
      noctalia.log("mpvpaper: invalid slideshow IPC payload: " .. tostring(payload))
      return
    end
    slideshowOverride = math.max(0, math.floor(minutes)) * 60
    persistSlideshowOverride()
    noctalia.state.set("slideshowOverride", slideshowOverride)
    applyAll()
  end
end

local function applyImage(connector, path)
  if nativeEnabled or not enabled then return end
  if type(connector) ~= "string" or type(path) ~= "string" then return end
  if not path:match("^color:#%x%x%x%x%x%x$") and not noctalia.fileExists(path) then return end
  if competing then
    noctalia.notifyError(noctalia.tr("title"), noctalia.tr("disable_video_plugin"))
    return
  end
  snapshotAssignments()
  if connector == "" then
    forEachOutput("*", function(name) imageOverrides[name] = path end)
    noctalia.setWallpaper(path)
  else
    imageOverrides[connector] = path
    noctalia.setWallpaper(connector, path)
  end
  local seed = math.random(1, 1000000)
  noctalia.state.set("transitionSeed", seed)
  noctalia.state.set("imageOverrides", imageOverrides)
  local screens = {}
  for _, output in ipairs(noctalia.outputs()) do screens[output.name] = output end
  local function restore(name)
    if screens[name] and videoReady[name] then
      switchMedia(screens[name], path, seed, nil, true)
      return
    end
    nextOperation(name)
    assignments[name] = nil
    if videoReady[name] or launchedAsSystemd[name] ~= nil then killMpvpaper(name) end
    setVideoReady(name, false)
  end
  if connector == "" then
    local targets = {}
    for name in pairs(assignments) do targets[name] = true end
    forEachOutput("*", function(name) targets[name] = true end)
    for name in pairs(targets) do restore(name) end
  else
    restore(connector)
  end
  persist()
  publish()
  noctalia.state.set("imageChanged", (noctalia.state.get("imageChanged") or 0) + 1)
end

local lastRotationPath = {}
local randomHistory = {}
local rotating = {}
local function scanRotation(wallpaper, settings, mode, daylight, snapshot)
  local monitorConfig = wallpaper.monitor or {}
  local folder = noctalia.wallpaperDirectory()
  for _, output in ipairs(noctalia.outputs()) do
    local connector = output.name
    local monitor = monitorConfig[connector] or {}
    local override = mode == "light" and monitor.directory_light or monitor.directory_dark
    if override == nil or override == "" then override = monitor.directory end
    local root = wallpaper.per_monitor_directories and override and override ~= ""
      and noctalia.expandPath(override) or folder
    local media = cfg("rotation_media") or "image"
    local videoRoot = cfg("video_directory")
    videoRoot = videoRoot and videoRoot ~= "" and noctalia.expandPath(videoRoot) or root
    if operations[connector] == snapshot[connector] and not pendingPlayers[connector] and not isPaused[connector] and not rotating[connector]
      and (root or videoRoot) then
      rotating[connector] = true
      local operation = operations[connector]
      noctalia.runAsync({ "python3", noctalia.pluginDir() .. "/catalog.py", root or "", media,
        tostring(settings.recursive ~= false), videoRoot or "", daylight }, function(result)
        rotating[connector] = nil
        if nativeEnabled or not enabled or exiting or competing or isPaused[connector]
          or operations[connector] ~= operation or not result or result.exitCode ~= 0 then return end
        local ok, candidates = pcall(noctalia.json.decode, result.stdout)
        if not ok or type(candidates) ~= "table" then return end
        local paths, videos = {}, {}
        for _, entry in ipairs(candidates) do
          if not entry.folder then
            table.insert(paths, entry.path)
            if entry.video then videos[entry.path] = entry.poster or "" end
          end
        end
        if #paths == 0 then return end
        table.sort(paths)
        local previous = currentPath[connector] or assignments[connector] or imageOverrides[connector] or lastRotationPath[connector] or noctalia.wallpaperPath(connector)
        local selected
        if settings.order == "alphabetical" then
          local index = table.find(paths, previous) or 0
          selected = paths[index % #paths + 1]
        else
          local history = randomHistory[connector] or {}
          local options = {}
          for _, path in ipairs(paths) do
            if not history[path] and path ~= previous then table.insert(options, path) end
          end
          if #options == 0 then
            history = {}
            for _, path in ipairs(paths) do
              if path ~= previous then table.insert(options, path) end
            end
          end
          selected = #options > 0 and options[math.random(#options)] or paths[1]
          history[selected] = true
          randomHistory[connector] = history
        end
        lastRotationPath[connector] = selected
        if videos[selected] then
          local poster = videos[selected]
          setVideo(connector, selected, noctalia.fileExists(poster) and poster or nil)
        else
          applyImage(connector, selected)
        end
      end, 30000)
    end
  end
end

local function rotateMedia(wallpaper, settings)
  local snapshot = {}
  for name, n in pairs(operations) do snapshot[name] = n end
  local match = cfg("daylight_rotation") ~= false
  -- Query the resolved mode even when the gallery has never been opened.
  noctalia.runAsync({"noctalia", "msg", "theme-mode-get"}, function(result)
    if nativeEnabled or not enabled or exiting or competing then return end
    local mode = result and result.exitCode == 0 and (result.stdout or ""):match("^%s*(%a+)%s*$")
    if mode == "light" or mode == "dark" then
      noctalia.state.set("themeMode", mode)
    elseif match then
      return
    else
      mode = noctalia.state.get("themeMode")
    end
    scanRotation(wallpaper, settings, mode, match and mode or "off", snapshot)
  end, 2000)
end

local rotationInterval
rotate = function()
  local wallpaper = noctalia.getSetting("wallpaper") or {}
  local settings = wallpaper.automation or {}
  if not settings.enabled then nextRotation = 0 return end
  local now = os.time()
  if nextRotation == 0 or rotationInterval ~= settings.interval_seconds then
    rotationInterval = settings.interval_seconds
    nextRotation = now + (rotationInterval or 1800)
    return
  end
  if now < nextRotation then return end
  nextRotation = now + (settings.interval_seconds or 1800)
  if settings.pause_on_fullscreen and noctalia.getenv("NIRI_SOCKET") then
    if rotationCheck then return end
    rotationCheck = true
    noctalia.runAsync({ "python3", noctalia.pluginDir() .. "/fullscreen.py",
      noctalia.json.encode(noctalia.outputs()) }, function(result)
      rotationCheck = false
      if result and result.exitCode == 0 and result.stdout:match("true") then
        nextRotation = os.time() + 1
      elseif not nativeEnabled and enabled and not competing and not exiting then
        rotateMedia(wallpaper, settings)
      end
    end, 2500)
  else
    rotateMedia(wallpaper, settings)
  end
end

local function syncBackground()
  if nativeEnabled or not enabled or competing then
    noctalia.layer.hide("background")
  else
    noctalia.layer.show("background")
  end
end

-- Persistent renderer. Separate request files prevent a hotplug or rapid
-- selection on one monitor from invalidating another monitor's decoder.
local binary = noctalia.pluginDir() .. "/bw-renderer"
if noctalia.fileExists(binary) then
  local jobs, due, posters, automatic = {}, {}, {}, {}
  local copies, hiddenSince, decoders = {}, {}, {}
  local function decoder(name, value)
    if decoders[name] ~= value then
      decoders[name] = value
      noctalia.state.set("decoders", decoders)
    end
  end
  local function blocked() return exiting or nativeEnabled or competing or not enabled end
  local function write(file, request)
    if noctalia.writeFile(file .. ".tmp", noctalia.json.encode(request)) then
      noctalia.renameFile(file .. ".tmp", file)
    end
  end
  local function stop(name)
    if jobs[name] then write(jobs[name], {quit=true}) end
    jobs[name], due[name], copies[name], hiddenSince[name] = nil, nil, nil, nil
    decoder(name, nil)
  end
  local function send(name, seed)
    if blocked() then return end
    local screen
    local l,t,r,b = math.huge,math.huge,-math.huge,-math.huge
    for _,o in ipairs(noctalia.outputs()) do
      if o.name == name then screen = o end
      local x,y = o.x or 0,o.y or 0
      l,t,r,b = math.min(l,x),math.min(t,y),math.max(r,x+o.width),math.max(b,y+o.height)
    end
    if not screen then return end
    local path = currentPath[name] or assignments[name] or imageOverrides[name] or noctalia.wallpaperPath(name)
    if not path or path == "" then path = "color:#000000" end
    local config = noctalia.getSetting("wallpaper") or {}
    local monitor = (config.monitor or {})[name] or {}
    local fill = monitor.fill_color or config.fill_color or ""
    if fill:sub(1,1) ~= "#" then fill = noctalia.getColor(fill == "" and "surface" or fill) or "#000000" end
    local effects = config.transition or {}
    if not seed or config.sync_transitions == false then seed = math.random(1,1000000) end
    local file = jobs[name] or (STATE_DIR .. "/render-" .. name:gsub("[^%w%-]", "_") .. "-" .. math.random(1,1000000000) .. ".json")
    local video = assignments[name] ~= nil
    local paused = isPaused[name] or automatic[name] or false
    local profile = cfg("power_profile")
    local eco = video and cfg("eco_cache") == true and profile ~= "original"
    local mode = monitor.fill_mode or config.fill_mode or "crop"
    local width = screen.pixelWidth or math.floor(screen.width * (screen.scale or 1))
    local height = screen.pixelHeight or math.floor(screen.height * (screen.scale or 1))
    local size = profile == "saver" and "720" or cfg("eco_size")
    local fps = profile == "saver" and 24 or tonumber(cfg("eco_fps")) or 30
    if size == "source" or mode == "center" or mode == "repeat" or mode == "span" then
      width, height = 0, 0
    elseif tonumber(size) and height > tonumber(size) then
      width, height = math.floor(width * tonumber(size) / height), tonumber(size)
    end
    local budget = cfg("eco_mib") or 2048
    local key = table.concat({path,tostring(width),tostring(height),tostring(fps),tostring(budget)}, "\n")
    local copy = copies[name]
    if not eco then copies[name] = nil
    elseif not copy or copy.key ~= key or (copy.path and not noctalia.fileExists(copy.path)) then
      copies[name] = {key=key, original=path, after=os.time()+3, width=width, height=height, fps=fps, budget=budget}
    end
    copy = copies[name]
    if not video then decoder(name,nil) end
    write(file, {
      path=copy and copy.path or path, original=path, video=video, eco=eco,
      release=automatic[name] and hiddenSince[name] and os.time()-hiddenSince[name]>=5 and cfg("release_hidden")==true or false,
      startup=config.transition_on_startup, poster=posters[path], seed=seed, paused=paused,
      mute=cfg("mute"), hardware=cfg("hardware_decode"), options=cfg("mpv_options"),
      mode=({center=0,crop=1,fit=2,stretch=3,["repeat"]=4,span=5})[monitor.fill_mode or config.fill_mode] or 1,
      fill=fill, x=(screen.x or 0)-l, y=(screen.y or 0)-t, width=screen.width, height=screen.height,
      totalWidth=r-l, totalHeight=b-t, smoothness=config.edge_smoothness or 0.3,
      duration=config.transition_duration or 0, effect=#effects>0 and effects[seed % #effects+1] or "fade",
    })
    if jobs[name] then return end
    jobs[name] = file
    local cmd = shellQuote(binary) .. " " .. shellQuote(name) .. " " .. shellQuote(file)
      .. " " .. shellQuote(noctalia.pluginDir() .. "/noctalia-v5.8-shaders.json")
    if tonumber(cfg("nice")) then cmd = "nice -n " .. tonumber(cfg("nice")) .. " " .. cmd end
    if cfg("run_as_systemd") then
      local prefix = "systemd-run --user --scope --quiet "
      for _,prop in ipairs(systemdProperties()) do prefix = prefix .. "--property=" .. shellQuote(prop) .. " " end
      cmd = prefix .. cmd
    end
    local accepted = noctalia.runStream(cmd .. " 2>&1; echo BW_EXIT", function(line)
      local value = line:match("^BW_DECODER (%S+)")
      if value then
        if jobs[name] == file and assignments[name] then decoder(name,value) end
      elseif line == "BW_EXIT" then
        noctalia.removeFile(file)
        if jobs[name] == file then
          jobs[name] = nil
          noctalia.notifyError(noctalia.tr("title"), noctalia.tr("renderer_stopped") .. name)
        end
      else noctalia.log("Better Wallpaper: " .. line) end
    end)
    if accepted == false then jobs[name] = nil end
  end
  applyAll = function()
    local present = presentOutputs()
    for name in pairs(jobs) do if blocked() or not present[name] then stop(name) end end
    for name in pairs(present) do send(name) end
  end
  freezeMpvpaper = function(name) isPaused[name]=true send(name) end
  thawMpvpaper = function(name) isPaused[name]=nil send(name) end
  toggleMpvpaper = function(name) isPaused[name]=not isPaused[name] or nil send(name) end
  clearVideo = function(name)
    if not name then return end
    local old = currentPath[name] or assignments[name]
    local operation = nextOperation(name)
    assignments[name],currentPath[name],isPaused[name],due[name]=nil,nil,nil,nil
    if old and cfg("extract_last_frame") then
      extractStaticWallpaper(name,old,operation,send)
    end
    send(name)
    persist()
    publish()
  end
  local function choose(connector,path,video,poster)
    if blocked() or type(path)~="string" or type(connector)~="string" then return end
    if not path:match("^color:#%x%x%x%x%x%x$") and not noctalia.fileExists(path) then return end
    snapshotAssignments()
    local seed = math.random(1,1000000)
    posters[path] = poster
    forEachOutput(connector=="" and "*" or connector,function(name)
      nextOperation(name)
      assignments[name],currentPath[name],isPaused[name],due[name]=video and path or nil,nil,nil,nil
      if not video then imageOverrides[name]=path end
      send(name,seed)
    end)
    if not video then
      if connector=="" or connector=="*" then noctalia.setWallpaper(path) else noctalia.setWallpaper(connector,path) end
      noctalia.state.set("imageOverrides",imageOverrides)
    end
    persist()
    publish()
  end
  applyImage = function(name,path) choose(name,path,false) end
  setVideo = function(name,path,poster) choose(name,path,true,poster) end
  noctalia.state.watch("command",function(cmd)
    if type(cmd)~="table" then return end
    if cmd.action=="set" or cmd.action=="image" then choose(cmd.connector,cmd.path,cmd.action=="set",cmd.poster)
    else onIpc(cmd.action,cmd.connector) end
  end)
  noctalia.state.watch("slideshowCommand",function(cmd)
    if type(cmd)=="table" and type(cmd.interval)=="number" then
      due={}
      onIpc("slideshow",cmd.interval/60)
    end
  end)
  function onConfigChanged()
    nativeEnabled=noctalia.getSetting("wallpaper.enabled")~=false
    enabled=cfg("better_enabled")~=false
    competing=competingPluginEnabled()
    local settings=playbackSettings()
    if normalizedAutoPauseMode()=="off" and not cfg("pause_locked") then automatic={} hiddenSince={} end
    if settings~=lastPlaybackSettings then
      for name in pairs(jobs) do stop(name) end
      lastPlaybackSettings=settings
      automatic={}
    end
    applyAll()
    publish()
  end
  function onOutputsChanged() applyAll() end
  function onExit()
    exiting=true
    for name in pairs(jobs) do stop(name) end
  end
  local energy = noctalia.pluginDir() .. "/energy.py"
  noctalia.state.watch("clearEnergy",function()
    copies={}
    applyAll()
    for _,copy in pairs(copies) do copy.after=nil end
    noctalia.runAsync({"python3",energy,"clear",CACHE_DIR},function(result)
      if not result or result.exitCode~=0 then noctalia.notifyError(noctalia.tr("title"),noctalia.tr("cache_cleanup_failed")) end
    end,60000)
  end)
  local function prepare(name)
    local copy=copies[name]
    if not copy or not copy.after or os.time()<copy.after or not jobs[name] or automatic[name] or isPaused[name] then return end
    copy.after=nil
    noctalia.runAsync({"python3",energy,"prepare",CACHE_DIR,copy.original,tostring(copy.width),
      tostring(copy.height),tostring(copy.fps),tostring(copy.budget),jobs[name]},function(result)
      if copies[name]~=copy or blocked() then return end
      local dest=result and result.exitCode==0 and result.stdout:match("([^\r\n]+)")
      if dest and dest~=copy.original and noctalia.fileExists(dest) then
        copy.path=dest
        send(name)
      elseif automatic[name] or isPaused[name] then copy.after=os.time()+3 end
    end,1800000)
  end
  local checking=false
  function update()
    if blocked() then return end
    rotate()
    local interval=slideshowInterval()
    local outputs=noctalia.outputs()
    if next(assignments) and not checking and (normalizedAutoPauseMode()~="off" or cfg("pause_locked")) then
      checking=true
      noctalia.runAsync({"python3",noctalia.pluginDir().."/fullscreen.py",noctalia.json.encode(outputs),
        normalizedAutoPauseMode(),tostring(cfg("pause_locked")==true)},function(result)
        checking=false
        if blocked() or not result or result.exitCode~=0 then return end
        local ok,hidden=pcall(noctalia.json.decode,result.stdout)
        if not ok or type(hidden)~="table" then return end
        for _,o in ipairs(outputs) do
          local name=o.name
          local paused=hidden[name]==true and assignments[name]~=nil
          if paused~=(automatic[name] or false) then
            automatic[name]=paused
            hiddenSince[name]=paused and os.time() or nil
            send(name)
          elseif paused and hiddenSince[name] and os.time()-hiddenSince[name]>=5 and cfg("release_hidden") and decoders[name]~="released" then
            send(name)
          end
        end
      end,3500)
    end
    for _,output in ipairs(outputs) do
      local name=output.name
      if assignments[name] then
        prepare(name)
        if interval and not isPaused[name] and not automatic[name] then
          due[name]=due[name] or os.time()+interval
          if os.time()>=due[name] then
            due[name]=os.time()+interval
            local path=currentPath[name] or assignments[name]
            local playlist=buildSlideshowPlaylist(name,path)
            if playlist~=path then
              local files=noctalia.readFile(playlist) or ""
              currentPath[name]=files:match("^[^\n]+\n([^\n]+)") or path
              send(name)
              publish()
            end
          end
        else due[name]=nil end
      end
    end
  end
  noctalia.mkdirAll(STATE_DIR)
  noctalia.mkdirAll(CACHE_DIR)
  loadAssignments()
  loadSlideshowOverride()
  available=true
  noctalia.layer.hide("background")
  noctalia.layer.hide("handoff")
  publish()
  noctalia.state.set("slideshowOverride",slideshowOverride)
  applyAll()
  return
end

-- Listen to the panel UI commands.
noctalia.state.watch("command", function(cmd)
  if type(cmd) ~= "table" then return end
  if cmd.action == "image" then applyImage(cmd.connector, cmd.path)
  elseif cmd.action == "set" then setVideo(cmd.connector, cmd.path, cmd.poster)
  elseif cmd.action == "clear" then clearVideo(cmd.connector)
  elseif cmd.action == "clear-all" then onIpc("clear-all", nil)
  elseif cmd.action == "freeze" then onIpc("freeze", cmd.connector)
  elseif cmd.action == "thaw" then onIpc("thaw", cmd.connector)
  elseif cmd.action == "toggle" then onIpc("toggle", cmd.connector) end
end)

-- Listen to the picker's slideshow interval slider. This is now the ONLY
-- source of truth for the interval — there is no manifest setting fallback.
-- The slider sends seconds via `slideshowCommand`, which we store and then
-- reapply all assignments so every output picks up the new interval.
noctalia.state.watch("slideshowCommand", function(cmd)
  if type(cmd) ~= "table" or type(cmd.interval) ~= "number" then return end
  pendingSlideshowInterval = cmd.interval
end)

-- ==============================================================================
-- ── BOOT ───────────────────────────────────────────────────────────────────
-- ==============================================================================

noctalia.mkdirAll(STATE_DIR)
loadAssignments()
loadSlideshowOverride()

available = noctalia.commandExists("mpvpaper")
if available then
  probeAutoModeSupport(function()
    lastPresent = presentOutputs()
    applyAll()
  end)
else
  noctalia.log("Better Wallpaper: mpvpaper is unavailable; image wallpapers remain usable")
end

publish()
syncBackground()
noctalia.state.set("slideshowOverride", slideshowOverride)

-- Called when any configuration setting is changed.
-- Because auto-pause and resource limits affect how mpvpaper is spawned,
-- we simply reapply all assignments so the running instances pick up the
-- new configuration (including slideshow interval changes coming from the
-- slider).
function onConfigChanged()
  local wasBlocked = nativeEnabled or not enabled or competing
  local currentPlaybackSettings = playbackSettings()
  nativeEnabled = noctalia.getSetting("wallpaper.enabled") ~= false
  enabled = noctalia.getConfig("better_enabled") ~= false
  competing = competingPluginEnabled()
  if nativeEnabled or not enabled or competing then
    if not wasBlocked then
      for connector in pairs(pendingPlayers) do nextOperation(connector) end
      for connector in pairs(assignments) do
        nextOperation(connector)
        killMpvpaper(connector)
        setVideoReady(connector, false)
      end
    end
  elseif wasBlocked or currentPlaybackSettings ~= lastPlaybackSettings then
    applyAll()
  end
  lastPlaybackSettings = currentPlaybackSettings
  syncBackground()
  publish()
end
