--!nonstrict
-- WallEverything service: applies wallpapers and keeps video wallpapers running.
--
-- Images go through noctalia.setWallpaper(output, path), which Noctalia persists itself.
-- Videos run one mpvpaper per output, Wallpaper Engine scene/web wallpapers ("live", path =
-- <item>/project.json) one linux-wallpaperengine per output; Noctalia's own wallpaper surface
-- is disabled on that output while it plays. These assignments are persisted here and
-- restored on start.
-- The service also runs the timed wallpaper rotation.
--
-- Talks to the panel through noctalia.state ("command" in, "current" out) and to the CLI
-- through onIpc (see README).

local HELPER = noctalia.pluginDir() .. "/walls.py"
-- runAsync kills a command after 5 s unless given a timeout (3rd argument, ms).
local HELPER_TIMEOUT_MS = 120000
local DATA_DIR = noctalia.pluginDataDir()
local STATE_FILE = DATA_DIR .. "/state.json"
-- Per-wallpaper Wallpaper Engine settings written by the panel:
-- { [workshop id] = { engine = { volume, silent, fps, scaling, clamp, disable_* ... }, properties = { key = value } } }
local WE_OPTIONS_FILE = DATA_DIR .. "/we-options.json"
-- Full-size frames of video and live wallpapers (ffmpeg / linux-wallpaperengine --screenshot), one
-- per output, used as Noctalia's wallpaper: the lock screen, the greeter sync and the theme colors
-- read that image (mpvpaper gives Noctalia none, and the Workshop preview is tiny, often 224x224).
local STILLS_DIR = DATA_DIR .. "/stills"
-- Waits for the screenshot file ($1) to appear (the player writes it after a few frames).
local WAIT_STILL_SCRIPT = 'for i in $(seq 120); do [ -s "$1" ] && sleep 1 && exit 0; sleep 0.5; done; exit 1'
-- Video files: one full-size frame of video $1 into $2 (at 1 s, or the first frame of a shorter
-- clip), written to a temp file first so a half-written frame is never picked up as cached.
local VIDEO_STILL_SCRIPT = 'tmp="$2.part.jpg"; '
  .. 'ffmpeg -v error -nostdin -y -ss 1 -i "$1" -frames:v 1 -q:v 2 "$tmp" || true; '
  .. '[ -s "$tmp" ] || ffmpeg -v error -nostdin -y -i "$1" -frames:v 1 -q:v 2 "$tmp"; '
  .. '[ -s "$tmp" ] && mv -f "$tmp" "$2"'
local CACHE_DIR = (noctalia.getenv("XDG_CACHE_HOME") or ((noctalia.getenv("HOME") or "") .. "/.cache")) .. "/noctalia/walleverything"
-- mpvpaper pid files, one per output. XDG_RUNTIME_DIR is cleared at logout and reboot, so a
-- pid file left by a crash cannot outlive the session (fallback: the cache dir).
local RUNTIME_DIR = noctalia.getenv("XDG_RUNTIME_DIR") or ""
local RUN_DIR = if RUNTIME_DIR ~= "" then RUNTIME_DIR .. "/noctalia-walleverything" else CACHE_DIR .. "/run"
-- Kill the pid in file $1 only if it still is one of our players (the kernel cuts comm to 15
-- chars: "linux-wallpaper"): after a crash the pid may have been reused by an unrelated
-- process. Removes the pid file either way.
local KILL_SCRIPT = 'if [ -f "$1" ]; then p=$(cat "$1"); '
  .. 'case "$(cat "/proc/$p/comm" 2>/dev/null)" in mpvpaper|linux-wallpaper) kill "$p" 2>/dev/null;; esac; '
  .. 'rm -f "$1"; fi'

local videos = {}      -- output -> video path (persisted)
local running = {}     -- output -> true while our mpvpaper runs there
local lastRotationMs = 0
local available = noctalia.commandExists("mpvpaper")
local lwpeAvailable = noctalia.commandExists("linux-wallpaperengine")
local weAssets = ""    -- Wallpaper Engine assets dir, reported by the panel (walls.py finds it)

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
  noctalia.writeFile(STATE_FILE, noctalia.json.encode({ videos = videos, lastRotationMs = lastRotationMs, weAssets = weAssets }))
end

local function load()
  local text = noctalia.fileExists(STATE_FILE) and noctalia.readFile(STATE_FILE) or nil
  local data = text and noctalia.json.decode(text) or nil
  if type(data) == "table" then
    if type(data.videos) == "table" then
      videos = data.videos
    end
    lastRotationMs = tonumber(data.lastRotationMs) or 0
    weAssets = if type(data.weAssets) == "string" then data.weAssets else ""
  end
end

local function isLive(path)
  return type(path) == "string" and path:sub(-13) == "/project.json"
end

local function publish()
  local current = {}
  for _, name in ipairs(outputNames()) do
    if videos[name] then
      current[name] = { kind = if isLive(videos[name]) then "live" else "video", path = videos[name] }
    else
      current[name] = { kind = "image", path = noctalia.wallpaperPath(name) or "" }
    end
  end
  noctalia.state.set("current", current)
  noctalia.state.set("mpvpaperAvailable", available)
  noctalia.state.set("lwpeAvailable", lwpeAvailable)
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

local function weOptions(dir)
  local text = noctalia.fileExists(WE_OPTIONS_FILE) and noctalia.readFile(WE_OPTIONS_FILE) or nil
  local all = text and noctalia.json.decode(text) or nil
  local entry = type(all) == "table" and all[dir:match("([^/]+)$") or ""] or nil
  if type(entry) ~= "table" then
    return {}, {}
  end
  return (if type(entry.engine) == "table" then entry.engine else {}),
    (if type(entry.properties) == "table" then entry.properties else {})
end

-- linux-wallpaperengine on the background layer, like mpvpaper: Noctalia's wallpaper surface is
-- destroyed while it is disabled, and on niri only background surfaces can be placed in the
-- overview backdrop (layer-rule place-within-backdrop). Per-wallpaper settings override the plugin settings (fps, mute, mouse).
local function lwpeArgs(name, projectJson)
  local dir = projectJson:sub(1, -14)
  local engine, props = weOptions(dir)
  local function pick(key, default)
    local v = engine[key]
    return if v == nil then default else v
  end
  -- --scaling / --clamp bind to the --bg before them
  local args = { "--screen-root", name, "--bg", dir, "--scaling", tostring(pick("scaling", "fill")) }
  if pick("clamp", "") ~= "" then
    table.insert(args, "--clamp")
    table.insert(args, tostring(engine.clamp))
  end
  table.insert(args, "--layer")
  table.insert(args, "background")
  table.insert(args, "--fps")
  table.insert(args, tostring(math.clamp(math.floor(tonumber(pick("fps", cfg("we_fps"))) or 30), 5, 240)))
  if pick("silent", cfg("video_mute") ~= false) == true then
    table.insert(args, "--silent")
  elseif tonumber(engine.volume) then
    table.insert(args, "--volume")
    table.insert(args, tostring(math.clamp(math.floor(tonumber(engine.volume)), 0, 100)))
  end
  local interactive = cfg("we_interactive") ~= false
  local flags = {
    { "noautomute", false, "--noautomute" },
    { "no_audio_processing", false, "--no-audio-processing" },
    { "disable_particles", false, "--disable-particles" },
    { "disable_mouse", not interactive, "--disable-mouse" },
    { "disable_parallax", not interactive, "--disable-parallax" },
    { "no_fullscreen_pause", false, "--no-fullscreen-pause" },
  }
  for _, f in ipairs(flags) do
    if pick(f[1], f[2]) == true then
      table.insert(args, f[3])
    end
  end
  -- Sorted: unchanged settings give an identical command line.
  local keys = {}
  for k in pairs(props) do
    table.insert(keys, k)
  end
  table.sort(keys)
  for _, k in ipairs(keys) do
    local v = props[k]
    table.insert(args, "--set-property")
    table.insert(args, `{k}={if type(v) == "boolean" then (if v then "true" else "false") else tostring(v)}`)
  end
  if weAssets ~= "" then
    table.insert(args, "--assets-dir")
    table.insert(args, weAssets)
  end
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

-- djb2 of the player's command line: same wallpaper + same settings -> same still file
local function hashString(text)
  local h = 5381
  for i = 1, #text do
    h = bit32.band(h * 33 + string.byte(text, i), 0xFFFFFFFF)
  end
  return string.format("%08x", h)
end

local function safeName(name)
  return (name:gsub("[^%w%-_]", "_"))
end

local function stillPath(name, args)
  return `{STILLS_DIR}/{safeName(name)}-{hashString(table.concat(args, "\0"))}.png`
end

-- Video files: the frame depends only on the file, not on the mpvpaper options.
local function videoStillPath(name, path)
  return `{STILLS_DIR}/{safeName(name)}-v{hashString(path)}.jpg`
end

-- Sets the frame as Noctalia's wallpaper once job (argv) has made it, and removes this output's
-- older frames.
local function useStill(name, path, shot, job, timeoutMs)
  noctalia.runAsync(job, function(res)
    if res.exitCode ~= 0 or videos[name] ~= path or not noctalia.fileExists(shot) then
      return
    end
    noctalia.setWallpaper(name, shot)
    noctalia.runAsync({ "find", STILLS_DIR, "-maxdepth", "1", "-name", safeName(name) .. "-*",
      "!", "-path", shot, "-delete" })
  end, timeoutMs)
end

-- still: an image for Noctalia's wallpaper while the player runs (theme colors, lock screen).
-- For a live wallpaper it is only a stand-in until the player's own full-size frame is captured.
local function startVideo(name, path, still)
  local live = isLive(path)
  if live and not lwpeAvailable then
    noctalia.notifyError("WallEverything", noctalia.tr("errors.no_lwpe"))
    return
  elseif not live and not available then
    noctalia.notifyError("WallEverything", noctalia.tr("errors.no_mpvpaper"))
    return
  end
  stopVideo(name, function()
    noctalia.setWallpaperEnabled(name, false)
    running[name] = true
    local args = if live then lwpeArgs(name, path) else mpvpaperArgs(name, path)
    -- live: the player takes the frame (--screenshot); video file: ffmpeg cuts one
    local shot = nil
    local cached = if live then stillPath(name, args) else videoStillPath(name, path)
    if noctalia.fileExists(cached) then
      still = cached
    else
      shot = cached
    end
    if type(still) == "string" and still ~= "" and noctalia.fileExists(still) then
      noctalia.setWallpaper(name, still)
    end
    -- setsid -f: the player outlives this callback; the wrapper records its pid, then execs it.
    local argv = { "setsid", "-f", "sh", "-c", 'pid="$1"; shift; echo $$ > "$pid"; exec "$@"',
      "walleverything", pidFile(name), if live then "linux-wallpaperengine" else "mpvpaper" }
    for _, a in ipairs(args) do
      table.insert(argv, a)
    end
    if shot and live then
      -- a few more frames than the default 5, so slow scenes have their textures loaded
      table.insert(argv, "--screenshot")
      table.insert(argv, shot)
      table.insert(argv, "--screenshot-delay")
      table.insert(argv, "30")
    end
    noctalia.runAsync({ "mkdir", "-p", RUN_DIR, STILLS_DIR }, function()
      noctalia.runAsync(argv)
      if shot and live then
        useStill(name, path, shot, { "sh", "-c", WAIT_STILL_SCRIPT, "walleverything", shot }, 70000)
      elseif shot then
        useStill(name, path, shot, { "sh", "-c", VIDEO_STILL_SCRIPT, "walleverything", path, shot }, 60000)
      end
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

local function applyVideo(path, outputs, still)
  for _, name in ipairs(targets(outputs)) do
    -- A still image of the live wallpaper becomes Noctalia's wallpaper (see startVideo), so the
    -- theme colors follow it; the surface itself stays disabled while the player runs.
    videos[name] = path
    startVideo(name, path, still)
  end
  persist()
  publish()
end

local function apply(path, kind, outputs, still)
  if type(path) ~= "string" or path == "" or not noctalia.fileExists(path) then
    noctalia.notifyError("WallEverything", noctalia.tr("errors.file_missing"))
    return
  end
  if kind == "video" or kind == "live" then
    applyVideo(path, outputs, still)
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
  if isLive(path) then
    return "live"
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
      done(data.path, data.kind, data.still)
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
      pickRandom(currentPath(name), function(path, kind, still)
        apply(path, kind, { name }, still)
      end)
    end
  else
    local names = outputNames()
    pickRandom(names[1] and currentPath(names[1]) or "", function(path, kind, still)
      apply(path, kind, nil, still)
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
    if type(cmd.weAssets) == "string" and cmd.weAssets ~= "" then
      weAssets = cmd.weAssets
    end
    apply(cmd.path, cmd.kind, cmd.outputs, cmd.still)
  elseif cmd.action == "stop-video" then
    stopVideos(cmd.outputs)
  elseif cmd.action == "we-restart" then
    -- the panel saved new Wallpaper Engine settings: restart the outputs playing that wallpaper
    for name, path in pairs(videos) do
      if path == cmd.path and isPresent(name) then
        startVideo(name, path)
      end
    end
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
  startAllVideos() -- mute / hwdec / auto-pause / fps only apply to a fresh player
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
