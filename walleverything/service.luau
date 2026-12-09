--!nonstrict
-- WallEverything service: applies wallpapers and keeps video wallpapers running.
--
-- Images go through noctalia.setWallpaper(output, path), which Noctalia persists itself.
-- Videos run one mpvpaper per output; Noctalia's own wallpaper surface is disabled on that
-- output while it plays. Video assignments are persisted here and restored on start.
-- The service also runs the timed wallpaper rotation.
--
-- Talks to the panel through noctalia.state ("command" in, "current" out) and to the CLI
-- through onIpc (see README).

local HELPER = noctalia.pluginDir() .. "/walls.py"
-- runAsync kills a command after 5 s unless given a timeout (3rd argument, ms).
local HELPER_TIMEOUT_MS = 120000
local DATA_DIR = noctalia.pluginDataDir()
local STATE_FILE = DATA_DIR .. "/state.json"
local CACHE_DIR = (noctalia.getenv("XDG_CACHE_HOME") or ((noctalia.getenv("HOME") or "") .. "/.cache")) .. "/noctalia/walleverything"
-- mpvpaper pid files, one per output. XDG_RUNTIME_DIR is cleared at logout and reboot, so a
-- pid file left by a crash cannot outlive the session (fallback: the cache dir).
local RUNTIME_DIR = noctalia.getenv("XDG_RUNTIME_DIR") or ""
local RUN_DIR = if RUNTIME_DIR ~= "" then RUNTIME_DIR .. "/noctalia-walleverything" else CACHE_DIR .. "/run"
-- Kill the pid in file $1 only if it still is an mpvpaper: after a crash the pid may have
-- been reused by an unrelated process. Removes the pid file either way.
local KILL_SCRIPT = 'if [ -f "$1" ]; then p=$(cat "$1"); '
  .. 'if [ -n "$p" ] && [ "$(cat "/proc/$p/comm" 2>/dev/null)" = mpvpaper ]; then kill "$p" 2>/dev/null; fi; '
  .. 'rm -f "$1"; fi'

local videos = {}      -- output -> video path (persisted)
local running = {}     -- output -> true while our mpvpaper runs there
local lastRotationMs = 0
local available = noctalia.commandExists("mpvpaper")

-- ---------------------------------------------------------------- helpers

local function cfg(key)
  return noctalia.getConfig(key)
end

local function cfgString(key)
  local v = cfg(key)
  return if type(v) == "string" then v else ""
end

local function outputNames()
  local names = {}
  for _, o in ipairs(noctalia.outputs() or {}) do
    table.insert(names, o.name)
  end
  return names
end

local function isPresent(name)
  for _, n in ipairs(outputNames()) do
    if n == name then
      return true
    end
  end
  return false
end

local function persist()
  noctalia.writeFile(STATE_FILE, noctalia.json.encode({ videos = videos, lastRotationMs = lastRotationMs }))
end

local function load()
  local text = noctalia.fileExists(STATE_FILE) and noctalia.readFile(STATE_FILE) or nil
  local data = text and noctalia.json.decode(text) or nil
  if type(data) == "table" then
    if type(data.videos) == "table" then
      videos = data.videos
    end
    lastRotationMs = tonumber(data.lastRotationMs) or 0
  end
end

local function publish()
  local current = {}
  for _, name in ipairs(outputNames()) do
    if videos[name] then
      current[name] = { kind = "video", path = videos[name] }
    else
      current[name] = { kind = "image", path = noctalia.wallpaperPath(name) or "" }
    end
  end
  noctalia.state.set("current", current)
  noctalia.state.set("mpvpaperAvailable", available)
end

local function pidFile(name)
  return RUN_DIR .. "/" .. name:gsub("[^%w%-_]", "_") .. ".pid"
end

-- ---------------------------------------------------------------- mpvpaper

local function mpvpaperArgs(name, path)
  local mpvOpts = { "loop-file=inf", "panscan=1.0" }
  if cfg("video_mute") ~= false then
    table.insert(mpvOpts, "no-audio")
  end
  table.insert(mpvOpts, "hwdec=" .. (if cfg("video_hwdec") == false then "no" else "auto"))
  local args = { "-o", table.concat(mpvOpts, " ") }
  local mode = cfgString("video_auto_pause")
  if mode == "hidden" then
    table.insert(args, "--auto-pause")
  elseif mode == "full" or mode == "max" then
    table.insert(args, "--auto-pause")
    table.insert(args, "--auto-mode")
    table.insert(args, string.upper(mode))
  end
  table.insert(args, name)
  table.insert(args, path)
  return args
end

local function stopVideo(name, done)
  running[name] = nil
  -- kill by the pid we recorded at launch; never pkill by pattern (could hit other mpvpapers)
  noctalia.runAsync({ "sh", "-c", KILL_SCRIPT, "walleverything", pidFile(name) },
    function()
      if done then
        done()
      end
    end)
end

local function startVideo(name, path)
  if not available then
    noctalia.notifyError("WallEverything", noctalia.tr("errors.no_mpvpaper"))
    return
  end
  stopVideo(name, function()
    noctalia.setWallpaperEnabled(name, false)
    running[name] = true
    -- setsid -f: mpvpaper outlives this callback; the wrapper records its pid, then execs it.
    local argv = { "setsid", "-f", "sh", "-c", 'pid="$1"; shift; echo $$ > "$pid"; exec mpvpaper "$@"',
      "walleverything", pidFile(name) }
    for _, a in ipairs(mpvpaperArgs(name, path)) do
      table.insert(argv, a)
    end
    noctalia.runAsync({ "mkdir", "-p", RUN_DIR }, function()
      noctalia.runAsync(argv)
    end)
  end)
end

local function startAllVideos()
  for name, path in pairs(videos) do
    if isPresent(name) and noctalia.fileExists(path) then
      startVideo(name, path)
    end
  end
end

-- ---------------------------------------------------------------- apply

local function targets(outputs)
  if type(outputs) == "table" and #outputs > 0 then
    return outputs
  end
  return outputNames()
end

local function applyImage(path, outputs)
  for _, name in ipairs(targets(outputs)) do
    -- Set the path before re-enabling: enabling creates Noctalia's wallpaper instance from
    -- the stored path, and a path change that lands while that instance is still loading
    -- is lost (the old image comes back after a video).
    noctalia.setWallpaper(name, path)
    if videos[name] then
      videos[name] = nil
      stopVideo(name)
    end
    noctalia.setWallpaperEnabled(name, true)
  end
  persist()
  publish()
end

local function applyVideo(path, outputs)
  for _, name in ipairs(targets(outputs)) do
    videos[name] = path
    startVideo(name, path)
  end
  persist()
  publish()
end

local function apply(path, kind, outputs)
  if type(path) ~= "string" or path == "" or not noctalia.fileExists(path) then
    noctalia.notifyError("WallEverything", noctalia.tr("errors.file_missing"))
    return
  end
  if kind == "video" then
    applyVideo(path, outputs)
  else
    applyImage(path, outputs)
  end
end

local function stopVideos(outputs)
  for _, name in ipairs(targets(outputs)) do
    if videos[name] then
      videos[name] = nil
      stopVideo(name, function()
        noctalia.setWallpaperEnabled(name, true)
      end)
    end
  end
  persist()
  publish()
end

local function kindOf(path)
  local ext = string.lower(path:match("%.(%w+)$") or "")
  if ext == "mp4" or ext == "webm" or ext == "mkv" or ext == "mov" then
    return "video"
  end
  return "image"
end

-- ---------------------------------------------------------------- rotation

local function helperArgs(cmd)
  local argv = { "python3", HELPER, cmd, "--data-dir", DATA_DIR, "--cache-dir", CACHE_DIR }
  local imageDir, videoDir = cfgString("image_dir"), cfgString("video_dir")
  if imageDir ~= "" then
    table.insert(argv, "--image-dir")
    table.insert(argv, noctalia.expandPath(imageDir))
  end
  if videoDir ~= "" then
    table.insert(argv, "--video-dir")
    table.insert(argv, noctalia.expandPath(videoDir))
  end
  return argv
end

local function pickRandom(exclude, done)
  local argv = helperArgs("random")
  table.insert(argv, "--source")
  table.insert(argv, if cfgString("rotation_source") ~= "" then cfgString("rotation_source") else "favorites")
  if exclude and exclude ~= "" then
    table.insert(argv, "--exclude")
    table.insert(argv, exclude)
  end
  noctalia.runAsync(argv, function(res)
    local data = res and res.exitCode == 0 and noctalia.json.decode(res.stdout or "") or nil
    if type(data) == "table" and data.ok then
      done(data.path, data.kind)
    else
      noctalia.log("walleverything: rotation: " .. tostring(type(data) == "table" and data.error or "helper failed"))
    end
  end, HELPER_TIMEOUT_MS)
end

local function currentPath(name)
  return videos[name] or noctalia.wallpaperPath(name) or ""
end

local function rotate()
  lastRotationMs = noctalia.nowMs()
  persist()
  if cfg("rotation_per_output") == true then
    for _, name in ipairs(outputNames()) do
      pickRandom(currentPath(name), function(path, kind)
        apply(path, kind, { name })
      end)
    end
  else
    local names = outputNames()
    pickRandom(names[1] and currentPath(names[1]) or "", function(path, kind)
      apply(path, kind, nil)
    end)
  end
end

function update()
  if cfg("rotation_enabled") ~= true then
    return
  end
  local minutes = math.max(1, tonumber(cfg("rotation_minutes")) or 30)
  if noctalia.nowMs() - lastRotationMs >= minutes * 60000 then
    rotate()
  end
end

-- ---------------------------------------------------------------- events

noctalia.state.watch("command", function(cmd)
  if type(cmd) ~= "table" then
    return
  end
  if cmd.action == "apply" then
    apply(cmd.path, cmd.kind, cmd.outputs)
  elseif cmd.action == "stop-video" then
    stopVideos(cmd.outputs)
  elseif cmd.action == "rotate" then
    rotate()
  end
end)

-- noctalia msg plugin v1rus-dev/walleverything:service all <event> [payload]
function onIpc(event, payload)
  if event == "next" then
    rotate()
  elseif event == "apply" and type(payload) == "string" and payload ~= "" then
    local path = noctalia.expandPath(noctalia.string.trim(payload))
    apply(path, kindOf(path), nil)
  elseif event == "stop-video" then
    stopVideos(if type(payload) == "string" and payload ~= "" then { payload } else nil)
  elseif event == "reapply" then
    startAllVideos()
  end
end

function onOutputsChanged()
  for name, path in pairs(videos) do
    local present = isPresent(name)
    if present and not running[name] and noctalia.fileExists(path) then
      startVideo(name, path)
    elseif not present and running[name] then
      stopVideo(name)
    end
  end
  publish()
end

function onResume()
  startAllVideos() -- mpvpaper does not always survive a suspend
end

function onConfigChanged()
  startAllVideos() -- mute / hwdec / auto-pause only apply to a fresh mpvpaper
end

function onExit()
  -- Detached kills (no callback) so they finish after this VM is gone; give the
  -- outputs their Noctalia wallpaper back in case only the plugin is being disabled.
  for name in pairs(running) do
    noctalia.runAsync({ "sh", "-c", KILL_SCRIPT, "walleverything", pidFile(name) })
    noctalia.setWallpaperEnabled(name, true)
  end
end

-- ---------------------------------------------------------------- boot

load()
startAllVideos()
publish()
noctalia.setUpdateInterval(60000)
