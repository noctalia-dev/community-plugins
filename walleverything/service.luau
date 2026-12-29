--!nonstrict
-- WallEverything service: applies wallpapers and keeps video wallpapers running.
--
-- Images go through noctalia.setWallpaper(output, path), which Noctalia persists itself.
-- Videos run one mpvpaper per output, Wallpaper Engine scene/web wallpapers ("live", path =
-- <item>/project.json) one linux-wallpaperengine per output; Noctalia's own wallpaper surface
-- is disabled on that output while it plays. These assignments are persisted here and
-- restored on start.
-- The service also runs the timed wallpaper rotation, the video optimization jobs (walls.py
-- optimize, one at a time) and the game mode: while a game runs, or free video memory is low, the
-- players are stopped (Noctalia shows the video's still frame) and started again afterwards.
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

-- walls.py optimize writes its progress here; the panel reads it while a job runs.
local OPT_PROGRESS_FILE = CACHE_DIR .. "/optimize.json"
local OPT_TIMEOUT_MS = 4 * 3600 * 1000
-- Cancel an optimize job by creating its cancel file ($1 = dir, $2 = file). The helper watches for the
-- file and stops itself (and its ffmpeg): no pid is recorded or signalled, so no other process can be
-- hit. The name is unique per job, so a late cancel cannot stop the next job either.
local CANCEL_OPT_SCRIPT = 'mkdir -p "$1" && : > "$2"'
-- Game mode probe. $1 = 1: look for Steam game scopes (steam-launch-wrapper puts every game,
-- Proton included, in app-steam-app<id>-<pid>.scope); $2 = 1: report free video memory (MiB,
-- NVIDIA through nvidia-smi, AMD through sysfs); then process names to look for (pgrep -x).
local GAME_PROBE_SCRIPT = [[
steam=$1; vram=$2; shift 2
if [ "$steam" = 1 ]; then
  u=$(systemctl --user list-units --type=scope --state=running --plain --no-legend 'app-steam-app*' 2>/dev/null | awk 'NR==1{print $1}')
  [ -n "$u" ] && echo "game steam:$(echo "$u" | sed -E 's/^app-steam-app([0-9]+).*/\1/')"
fi
for p in "$@"; do pgrep -x -- "$p" >/dev/null 2>&1 && { echo "game $p"; break; }; done
if [ "$vram" = 1 ]; then
  if command -v nvidia-smi >/dev/null 2>&1; then
    f=$(nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits 2>/dev/null | sort -n | head -1)
    [ -n "$f" ] && echo "free $f"
  else
    for d in /sys/class/drm/card*/device; do
      [ -r "$d/mem_info_vram_total" ] || continue
      echo "free $(( ($(cat "$d/mem_info_vram_total") - $(cat "$d/mem_info_vram_used")) / 1048576 ))"
      break
    done
  fi
fi
exit 0
]]
local GAME_CHECK_MS = 5000
local GAME_MIN_PAUSE_MS = 20000 -- no restart sooner than this after a stop (no flapping)
local GAME_VRAM_MARGIN_MB = 512

local videos = {}      -- output -> video path (persisted)
local running = {}     -- output -> true while our mpvpaper runs there
-- Game mode: nil while players may run, else { reason, sinceMs, freeAtStop, freed, okChecks }
local suspended = nil
local gameCheckBusy = false
local lastGameCheckMs = 0
-- Optimization jobs: { path, params, outputs? } waiting; optJob = the running one
local optQueue = {}
local optJob = nil
local optJobCount = 0 -- makes the cancel file names unique
local gameCheck -- defined with the game mode below, called from update()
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
  noctalia.state.set("suspended", if suspended then { reason = suspended.reason } else false)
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
  if suspended then
    -- game mode: no player now (startAllVideos runs it once the game is gone); show its frame if known
    local cached = if live then nil else videoStillPath(name, path)
    if cached and noctalia.fileExists(cached) then
      noctalia.setWallpaper(name, cached)
    elseif type(still) == "string" and still ~= "" and noctalia.fileExists(still) then
      noctalia.setWallpaper(name, still)
    end
    noctalia.setWallpaperEnabled(name, true)
    return
  end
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
  local now = noctalia.nowMs()
  if not gameCheckBusy and now - lastGameCheckMs >= GAME_CHECK_MS then
    lastGameCheckMs = now
    gameCheck()
  end
  if cfg("rotation_enabled") ~= true then
    return
  end
  local minutes = math.max(1, tonumber(cfg("rotation_minutes")) or 30)
  if noctalia.nowMs() - lastRotationMs >= minutes * 60000 then
    rotate()
  end
end

-- ---------------------------------------------------------------- optimization

local function publishOptimize()
  local queued = {}
  for _, j in ipairs(optQueue) do
    table.insert(queued, j.path)
  end
  noctalia.state.set("optimize", if optJob
    then { path = optJob.path, progressFile = OPT_PROGRESS_FILE, queued = queued }
    else { queued = queued })
end

-- A video file changed under the players (optimized or restored, maybe renamed .webm -> .mp4):
-- point the outputs playing it at the new path and restart them on the new file.
local function videoReplaced(oldPath, newPath)
  local changed = false
  for name, path in pairs(videos) do
    if path == oldPath then
      videos[name] = newPath
      changed = true
      if isPresent(name) and noctalia.fileExists(newPath) then
        startVideo(name, newPath)
      end
    end
  end
  if changed then
    persist()
    publish()
  end
end

local runNextOptimize

local function stopOptimizeHelper(job)
  noctalia.runAsync({ "sh", "-c", CANCEL_OPT_SCRIPT, "walleverything", RUN_DIR, job.cancelFile })
end

local function optimizeDone(job, res)
  optJob = nil
  if job.interrupted then -- stopped by game mode, back at the head of the queue
    runNextOptimize()
    return
  end
  local data = res and res.exitCode == 0 and noctalia.json.decode(res.stdout or "") or nil
  if type(data) ~= "table" then
    data = { ok = false, error = if res and res.timedOut then "timeout" else (noctalia.string.trim(res and res.stderr or "") or "?") }
  end
  local title = job.path:match("([^/]+)$") or job.path
  if data.ok and not data.skipped then
    videoReplaced(job.path, data.path)
    local before, after = tonumber(data.before) or 0, tonumber(data.after) or 0
    noctalia.notify("WallEverything", `{noctalia.tr("optimize.done")}: {title} ({math.floor(before / 1048576 + 0.5)} → {math.floor(after / 1048576 + 0.5)} MB)`)
  elseif data.ok then
    if not job.quiet then
      noctalia.notify("WallEverything", `{noctalia.tr("optimize.skipped")}: {title}`)
    end
  elseif data.error ~= "cancelled" and not job.cancelled then
    noctalia.notifyError("WallEverything", `{noctalia.tr("optimize.failed")}: {title}: {tostring(data.error)}`)
  end
  noctalia.state.set("optimizeResult", { path = job.path, newPath = data.path, ok = data.ok == true,
    skipped = data.skipped == true, error = data.error, nonce = noctalia.nowMs() })
  runNextOptimize()
end

runNextOptimize = function()
  -- game mode: NVENC and the decoder need video memory too; jobs wait until the game is gone
  if optJob ~= nil or #optQueue == 0 or suspended ~= nil then
    publishOptimize()
    return
  end
  local job = table.remove(optQueue, 1)
  if not noctalia.fileExists(job.path) then
    return runNextOptimize()
  end
  optJob = job
  optJobCount += 1
  job.cancelFile = `{RUN_DIR}/optimize-{noctalia.nowMs()}-{optJobCount}.cancel`
  local p = job.params or {}
  local argv = helperArgs("optimize")
  local function add(...)
    for _, a in ipairs({ ... }) do
      table.insert(argv, tostring(a))
    end
  end
  add("--path", job.path, "--progress", OPT_PROGRESS_FILE, "--cancel-file", job.cancelFile)
  add("--width", math.max(0, math.floor(tonumber(p.width) or 0)), "--height", math.max(0, math.floor(tonumber(p.height) or 0)))
  add("--fps", math.max(0, math.floor(tonumber(p.fps) or 0)))
  add("--crf", math.clamp(math.floor(tonumber(p.crf) or 20), 10, 40))
  add("--codec", if p.codec == "hevc" then "hevc" else "h264")
  add("--encoder", if p.encoder == "gpu" or p.encoder == "cpu" then p.encoder else "auto")
  if p.keepRes == true or (tonumber(p.width) or 0) <= 0 then
    add("--keep-res")
  end
  if p.force == true then
    add("--force")
  end
  noctalia.removeFile(OPT_PROGRESS_FILE)
  publishOptimize()
  noctalia.runAsync({ "mkdir", "-p", RUN_DIR, CACHE_DIR }, function()
    noctalia.runAsync(argv, function(res)
      optimizeDone(job, res)
    end, OPT_TIMEOUT_MS)
  end)
end

local function queueOptimize(path, params, quiet)
  if type(path) ~= "string" or path == "" then
    return
  end
  if optJob and optJob.path == path then
    return
  end
  for _, j in ipairs(optQueue) do
    if j.path == path then
      j.params = params -- newer settings win
      publishOptimize()
      return
    end
  end
  table.insert(optQueue, { path = path, params = if type(params) == "table" then params else {}, quiet = quiet == true })
  runNextOptimize()
end

local function cancelOptimize(path)
  for i = #optQueue, 1, -1 do
    if path == nil or optQueue[i].path == path then
      table.remove(optQueue, i)
    end
  end
  if optJob and (path == nil or optJob.path == path) then
    optJob.cancelled = true
    stopOptimizeHelper(optJob)
  end
  publishOptimize()
end

local function restoreOriginal(path)
  local argv = helperArgs("restore")
  table.insert(argv, "--path")
  table.insert(argv, path)
  noctalia.runAsync(argv, function(res)
    local data = res and res.exitCode == 0 and noctalia.json.decode(res.stdout or "") or nil
    if type(data) == "table" and data.ok then
      videoReplaced(path, data.path)
      noctalia.notify("WallEverything", noctalia.tr("optimize.restored"))
    else
      noctalia.notifyError("WallEverything", `{noctalia.tr("optimize.failed")}: {tostring(type(data) == "table" and data.error or "?")}`)
    end
    noctalia.state.set("optimizeResult", { path = path, newPath = type(data) == "table" and data.path or nil,
      ok = type(data) == "table" and data.ok == true, restored = true, nonce = noctalia.nowMs() })
  end, HELPER_TIMEOUT_MS)
end

-- ---------------------------------------------------------------- game mode

local function gameProcesses()
  local list = {}
  for name in string.gmatch(cfgString("game_processes"), "[^,%s]+") do
    table.insert(list, name)
  end
  return list
end

local function suspendPlayers(reason)
  suspended = { reason = reason, sinceMs = noctalia.nowMs(), freeAtStop = nil, freed = nil, okChecks = 0 }
  noctalia.log("walleverything: game mode: stopping video wallpapers (" .. reason .. ")")
  for name in pairs(running) do
    stopVideo(name, function()
      noctalia.setWallpaperEnabled(name, true) -- shows the video's still frame
    end)
  end
  if optJob then -- starts over once the game is gone
    optJob.interrupted = true
    table.insert(optQueue, 1, { path = optJob.path, params = optJob.params, quiet = optJob.quiet })
    stopOptimizeHelper(optJob)
  end
  publish()
  publishOptimize()
end

local function resumePlayers()
  noctalia.log("walleverything: game mode: starting video wallpapers again")
  suspended = nil
  startAllVideos()
  publish()
  runNextOptimize()
end

gameCheck = function()
  local enabled = cfg("game_mode") ~= false
  if not enabled then
    if suspended then
      resumePlayers()
    end
    return
  end
  if next(videos) == nil and optJob == nil and #optQueue == 0 then
    if suspended then -- nothing left to stop or hold back
      resumePlayers()
    end
    return
  end
  local minFree = math.max(0, tonumber(cfg("game_vram_min_free")) or 0)
  -- free memory is also read while stopped by a game: what the players gave back is measured then
  local argv = { "sh", "-c", GAME_PROBE_SCRIPT, "walleverything",
    if cfg("game_steam") ~= false then "1" else "0", if minFree > 0 or suspended then "1" else "0" }
  for _, p in ipairs(gameProcesses()) do
    table.insert(argv, p)
  end
  gameCheckBusy = true
  noctalia.runAsync(argv, function(res)
    gameCheckBusy = false
    local game, free = nil, nil
    for line in string.gmatch((res and res.stdout) or "", "[^\n]+") do
      local g = line:match("^game (.+)$")
      if g then
        game = g
      end
      local f = tonumber(line:match("^free (%d+)$") or "")
      if f then
        free = f
      end
    end
    local lowVram = minFree > 0 and free ~= nil and free < minFree
    if suspended == nil then
      if game then
        suspendPlayers(game)
      elseif lowVram then
        suspendPlayers("vram")
        suspended.freeAtStop = free
      end
      return
    end
    local s = suspended
    if game then
      s.okChecks = 0
      if s.reason ~= game then
        s.reason = game
        publish()
      end
      return
    end
    -- The players' own memory: what the stop gave back, measured on the first check after it.
    -- They get it again on restart, so free memory must cover the threshold plus that (no flapping).
    if free ~= nil and s.freed == nil then
      s.freed = if s.freeAtStop then math.max(0, free - s.freeAtStop) else 0
    end
    local vramOk = minFree <= 0 or free == nil or free >= minFree + (s.freed or 0) + GAME_VRAM_MARGIN_MB
    if vramOk and noctalia.nowMs() - s.sinceMs >= GAME_MIN_PAUSE_MS then
      s.okChecks += 1
      if s.okChecks >= 2 then
        resumePlayers()
      end
    else
      s.okChecks = 0
      if not vramOk and s.reason ~= "vram" then
        s.reason = "vram"
        publish()
      end
    end
  end, 15000)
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
    if type(cmd.optimize) == "table" then -- auto-optimization of a just-downloaded video
      queueOptimize(cmd.path, cmd.optimize, true)
    end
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
  elseif cmd.action == "optimize" then
    queueOptimize(cmd.path, cmd.params, cmd.quiet)
  elseif cmd.action == "optimize-cancel" then
    cancelOptimize(cmd.path)
  elseif cmd.action == "restore-original" and type(cmd.path) == "string" then
    restoreOriginal(cmd.path)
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
  elseif event == "optimize" and type(payload) == "string" and payload ~= "" then
    -- the auto settings: the largest monitor, the frame rate from the settings
    local w, h = 0, 0
    for _, o in ipairs(noctalia.outputs() or {}) do
      local sc = tonumber(o.scale) or 1
      w = math.max(w, math.floor((tonumber(o.width) or 0) * sc + 0.5))
      h = math.max(h, math.floor((tonumber(o.height) or 0) * sc + 0.5))
    end
    local fps = tonumber(cfgString("video_optimize_fps")) or 0
    queueOptimize(noctalia.expandPath(noctalia.string.trim(payload)), { width = w, height = h, fps = fps })
  elseif event == "optimize-cancel" then
    cancelOptimize(nil)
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
  if optJob then
    stopOptimizeHelper(optJob)
  end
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
publishOptimize()
noctalia.setUpdateInterval(GAME_CHECK_MS)
