--!nonstrict
-- Video service: plays a theme's intro once and then its loop behind the
-- desktop with mpvpaper, one player per output, the way Omarchy's wallpaper
-- engine plays them in place of the still.
--
-- Hand-overs never leave a gap. Noctalia's own wallpaper always holds the
-- new still underneath (it is every intro's last frame and every loop's
-- first). Intros play on the `bottom` layer, above it. A small mpv script
-- (mpv/handoff.lua) reports STARTED when a player's first frame is up and
-- EOF when a clip ends; with keep-open the last frame stays up meanwhile.
-- So: a new player starts, and only once it reports STARTED is the old one
-- stopped; an intro with no loop to follow is stopped at EOF, revealing the
-- identical still below.
--
-- Loops play on `bottom` too, unless Noctalia's desktop widgets are on
-- (they live on that layer). Then loops go on `background` and Noctalia's
-- wallpaper is switched off under them, as Noctalia's mpvpaper plugin does.
--
-- Also: theme IPC for keybinds and scripts, since this entry is always running.
--   noctalia msg plugin iwasironman/omarchy-themes:video all apply tokyo-night
--   … next | previous | random | wallpaper-next | wallpaper-previous | stop-video
--   … install <themes.omarchy.org link | name | git URL>
--   … rotate [theme | wallpaper] | star [name] | unstar [name] | toggle-star [name]
--
-- And the auto-switcher: rotates themes (all or starred) and/or the active
-- theme's wallpapers on a timer, at login and after waking from sleep.

local themes = require("./lib/themes.luau")

local HANDOFF = (noctalia.pluginDir() or ".") .. "/mpv/handoff.lua"

-- Player events go through one file, not one stream per player. Noctalia
-- runs at most four runStream processes per entry and refuses the rest, so a
-- stream per player meant four outputs filled the cap with their loops and
-- every later intro, loop and still was silently dropped. Players now run
-- detached; a shell wrapper and mpv/handoff.lua append "<id> <event>" lines
-- here, and a single tail stream routes them back. The ids carry this
-- runtime's start time, so lines from a previous runtime's players never
-- match.
local EVENTS = (noctalia.pluginDataDir() or "/tmp") .. "/players.events"
local RUN = tostring(noctalia.nowMs())
local nextId = 0
local listeners = {} -- id -> function(event)
local INTRO_TIMEOUT = 30 -- seconds, in case a player never reports EOF

local entries = {} -- running players: { output, kind, layer, gen, pid, dead }
local generation = 0
local current = { intro = nil, loop = nil }
local onBattery = false

local function shq(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function available()
  return noctalia.commandExists("mpvpaper")
end

local function outputs()
  local names = {}
  for _, o in ipairs(noctalia.outputs()) do table.insert(names, o.name) end
  return names
end

local function loopAllowed()
  return not onBattery or noctalia.getConfig("loops_on_battery") == true
end

-- On KDE Plasma, Noctalia draws its wallpaper on the bottom layer (above
-- Plasma's desktop), not the background layer, so a player can't count on
-- sitting above it. There the wallpaper is switched off while a video
-- plays, and back on (before the player is stopped) for the still.
local KDE = (noctalia.getenv("XDG_CURRENT_DESKTOP") or ""):upper():find("KDE") ~= nil

local function hidesWallpaper(layer)
  return KDE or layer == "background"
end

local function loopLayer()
  return if noctalia.getSetting("desktop_widgets.enabled") == true then "background" else "bottom"
end

local function remove(e)
  for i, o in ipairs(entries) do
    if o == e then
      table.remove(entries, i)
      return
    end
  end
end

local function kill(pid)
  if pid then noctalia.runAsync({ "kill", tostring(pid) }) end
end

-- Stops a player, now or after `delay` seconds (so a player that has just
-- come up over it gets a few frames on screen first).
local function stop(e, delay)
  if e.dead then return end
  e.dead = true
  remove(e)
  -- A refused timer would leave the player running untracked: kill now.
  if delay and noctalia.runAsync({ "sleep", tostring(delay) }, function() kill(e.pid) end) then return end
  kill(e.pid)
end

local function on(output, kind)
  local out = {}
  for _, e in ipairs(entries) do
    if e.output == output and (kind == nil or e.kind == kind) then table.insert(out, e) end
  end
  return out
end

local function retireOthers(keep, delay)
  for _, e in ipairs(on(keep.output)) do
    if e ~= keep then stop(e, delay) end
  end
end

local function spawn(output, kind, file, layer, handlers)
  local e = { output = output, kind = kind, layer = layer, gen = generation }
  nextId += 1
  local id = RUN .. "." .. nextId
  local opts = table.concat({
    -- load-scripts=no: skip scripts mpv would auto-load (mpv-mpris would
    -- list the wallpaper as a media player and let media keys pause it);
    -- our own hand-off script is named explicitly and still loads.
    "no-audio", "panscan=1.0", "hwdec=auto-safe", "really-quiet", "keep-open=yes", "load-scripts=no",
    if kind == "loop" then "loop-file=inf" else "loop-file=no",
    "script=" .. HANDOFF,
  }, " ")
  -- The wrapper reports the player's PID and its exit; handoff.lua reports
  -- STARTED and EOF, reading the id and the file from the environment.
  local ev = shq(EVENTS)
  local player = "OMARCHY_THEMES_ID=" .. id .. " OMARCHY_THEMES_EVENTS=" .. ev
    .. " mpvpaper -l " .. layer .. " -o " .. shq(opts) .. " " .. shq(output) .. " " .. shq(file)
    .. " </dev/null >/dev/null 2>&1 & p=$!; echo \"" .. id .. " PID $p\" >>" .. ev
    .. "; wait $p; echo \"" .. id .. " END\" >>" .. ev
  local function live()
    return not e.dead and e.gen == generation
  end
  listeners[id] = function(event)
    local pid = event:match("^PID (%d+)")
    if pid then
      e.pid = tonumber(pid)
      if e.dead then kill(e.pid) end
    elseif event == "STARTED" then
      if live() and handlers.started then handlers.started(e) end
    elseif event == "EOF" then
      if live() and handlers.eof then handlers.eof(e) end
    elseif event == "END" then
      listeners[id] = nil
      local wasLive = live()
      e.dead = true
      remove(e)
      if wasLive and handlers.ended then handlers.ended(e) end
    end
  end
  -- setsid -f returns at once, so runAsync's time limit never applies, and
  -- the player holds no stream slot however long it plays.
  if not noctalia.runAsync("setsid -f sh -c " .. shq(player) .. " </dev/null >/dev/null 2>&1") then
    noctalia.log("omarchy-themes: could not start mpvpaper on " .. output)
    listeners[id] = nil
    e.dead = true
    return e
  end
  table.insert(entries, e)
  return e
end

local startLoop

-- Hands an output to Noctalia's own wallpaper.
local function toStill(output)
  local covered = false
  for _, e in ipairs(on(output)) do
    if hidesWallpaper(e.layer) then covered = true end
  end
  noctalia.setWallpaperEnabled(output, true)
  for _, e in ipairs(on(output)) do
    -- A background-layer loop sits where Noctalia's wallpaper draws, so give
    -- that a moment to come back before the loop goes.
    stop(e, if covered then 0.4 else nil)
  end
end

startLoop = function(output)
  local layer = loopLayer()
  spawn(output, "loop", current.loop, layer, {
    started = function(e)
      if hidesWallpaper(layer) then noctalia.setWallpaperEnabled(output, false) end
      retireOthers(e, 0.15)
    end,
    ended = function()
      -- The player died; fall back to the still.
      toStill(output)
    end,
  })
end

local function intoNext(e)
  if current.loop and loopAllowed() then
    startLoop(e.output) -- retires the intro once the loop is up
  elseif KDE then
    toStill(e.output)
  else
    stop(e) -- the still is right below
  end
end

-- The new still waits until the intro covers the screen, so a theme
-- change never flashes its final wallpaper before the intro plays.
local function setStill(output, still, gen)
  if still and gen == generation then noctalia.setWallpaper(output, still) end
end

local function playIntro(output)
  local still, gen = current.still, generation
  local stillSet = false
  local function placeStill()
    if stillSet then return end
    stillSet = true
    setStill(output, still, gen)
  end
  local e = spawn(output, "intro", current.intro, "bottom", {
    started = function(intro)
      -- The intro now covers the desktop background: put the new still in
      -- Noctalia's wallpaper under it and drop whatever played before.
      placeStill()
      noctalia.setWallpaperEnabled(output, not KDE)
      retireOthers(intro, 0.3)
    end,
    eof = intoNext,
    ended = function(intro)
      placeStill()
      if current.loop and loopAllowed() then
        startLoop(intro.output)
      else
        toStill(intro.output)
      end
    end,
  })
  e.deadline = os.time() + INTRO_TIMEOUT
  -- If the player is slow to show a frame, don't hold the wallpaper back.
  -- runAsync, not runStream: a stream per output here also counted against
  -- the four-stream cap. If runAsync's time limit ever cuts the sleep short,
  -- the callback still fires, just sooner.
  -- If the timer is refused, STARTED (or the intro deadline) still places it.
  noctalia.runAsync({ "sleep", "3" }, function() placeStill() end)
end

local function play(video)
  generation += 1
  current = { intro = video and video.intro, loop = video and video.loop, still = video and video.still }
  for _, output in ipairs(outputs()) do
    if current.still and not (current.intro and available()) then
      setStill(output, current.still, generation)
    end
    if not available() then
      toStill(output)
    elseif current.intro then
      playIntro(output)
    elseif current.loop and loopAllowed() then
      startLoop(output)
    else
      toStill(output)
    end
  end
end

---------------------------------------------------------------------------
-- Power: Omarchy stops loops on battery, since decoding one costs a laptop
-- several watts. Checked every 10 s.
---------------------------------------------------------------------------

local function readBattery()
  for _, name in ipairs(noctalia.listDir("/sys/class/power_supply") or {}) do
    local dir = "/sys/class/power_supply/" .. name
    if noctalia.string.trim(noctalia.readFile(dir .. "/type") or "") == "Battery" then
      if noctalia.string.trim(noctalia.readFile(dir .. "/status") or "") == "Discharging" then return true end
    end
  end
  return false
end

local function refreshLoops()
  for _, output in ipairs(outputs()) do
    if #on(output, "intro") == 0 then
      local loops = on(output, "loop")
      if loopAllowed() and current.loop and #loops == 0 then
        startLoop(output)
      elseif (not loopAllowed() or not current.loop) and #loops > 0 then
        toStill(output)
      end
    end
  end
end

local rotationDue -- defined with the auto-switcher, below

noctalia.setUpdateInterval(10000)
function update()
  -- Never let the switcher stop this timer: it also ends stuck intros.
  local ok, err = pcall(rotationDue)
  if not ok then noctalia.log("omarchy-themes: auto-switch: " .. tostring(err)) end
  local battery = readBattery()
  if battery ~= onBattery then
    onBattery = battery
    refreshLoops()
  end
  for _, e in ipairs(table.clone(entries)) do
    if e.kind == "intro" and e.deadline and os.time() > e.deadline and not e.dead then
      e.deadline = nil
      intoNext(e)
    end
  end
end

local function outputsChanged()
  local present = {}
  for _, name in ipairs(outputs()) do present[name] = true end
  for _, e in ipairs(table.clone(entries)) do
    if not present[e.output] then stop(e) end
  end
  -- Restart loops so each player matches its output's new geometry.
  for _, name in ipairs(outputs()) do
    if #on(name, "loop") > 0 then startLoop(name) end
  end
end

-- Output changes arrive in bursts: a theme change can make the compositor
-- reload and report every output at once, four calls on a four-output setup.
-- Restarting the loops on each call started overlapping generations of
-- players on every output, and some escaped retirement and kept playing
-- with nothing tracking them. Handle a burst once, after it settles.
local outputsPending = false
function onOutputsChanged()
  if outputsPending then return end
  outputsPending = true
  if not noctalia.runAsync({ "sleep", "0.5" }, function()
    outputsPending = false
    outputsChanged()
  end) then
    outputsPending = false
    outputsChanged()
  end
end

---------------------------------------------------------------------------
-- Auto-switcher
---------------------------------------------------------------------------

-- Last rotation times live in their own file, so they never race the
-- theme state that applying a theme rewrites.
local function rotationPath() return (noctalia.pluginDataDir() or ".") .. "/rotation.json" end

local function loadRotation()
  local raw = noctalia.readFile(rotationPath())
  local ok, decoded = pcall(function() return raw and noctalia.json.decode(raw) end)
  if ok and type(decoded) == "table" then return decoded end
  return {}
end

local rotation = loadRotation()
local rotating = false

local function saveRotation()
  noctalia.writeFile(rotationPath(), noctalia.json.encode(rotation))
end

local function themeRotation() return noctalia.getConfig("theme_rotation") or "off" end
local function wallpaperRotation() return noctalia.getConfig("wallpaper_rotation") == true end

-- A rotation's clock starts when it is switched on, not at its last switch
-- (which may be long past, and would make it fire at once).
local wasRotating = { theme = themeRotation() ~= "off", wallpaper = wallpaperRotation() }
local function restartClocksIfTurnedOn()
  local now = os.time()
  local themeOn, wallOn = themeRotation() ~= "off", wallpaperRotation()
  local changed = false
  if themeOn and not wasRotating.theme then
    rotation.theme = now
    changed = true
  end
  if wallOn and not wasRotating.wallpaper then
    rotation.wallpaper = now
    changed = true
  end
  wasRotating = { theme = themeOn, wallpaper = wallOn }
  if changed then saveRotation() end
end
local function minutes(key)
  local m = tonumber(noctalia.getConfig(key)) or 0
  return if m > 0 then m * 60 else nil
end

-- The themes the switcher picks from: all of them, or the starred ones.
local function pool(list)
  if themeRotation() ~= "starred" then return list end
  local starred = themes.starred()
  local out = {}
  for _, t in ipairs(list) do
    if starred[t.id] then table.insert(out, t) end
  end
  return out
end

local function pickTheme(list)
  local candidates = pool(list)
  local id = themes.activeId(list) or themes.loadState().current
  local others = {}
  local idx = 0
  for i, t in ipairs(candidates) do
    if t.id == id then idx = i else table.insert(others, t) end
  end
  if #others == 0 then return nil end
  if noctalia.getConfig("rotation_order") == "in_order" then
    return candidates[idx % #candidates + 1]
  end
  return others[math.random(1, #others)]
end

local function quiet(ok, msg)
  if not ok then noctalia.log("omarchy-themes: auto-switch: " .. tostring(msg)) end
end

-- what: "theme", "wallpaper", or nil for whichever rotation is on
-- (the theme, when both are, since a new theme brings a new wallpaper).
-- Returns false when there was nothing to rotate.
local function rotate(what, cb)
  cb = cb or quiet
  if what == nil then
    if themeRotation() ~= "off" then what = "theme"
    elseif wallpaperRotation() then what = "wallpaper"
    else return false end
  end
  if rotating then return true end
  rotating = true
  local now = os.time()
  if what == "theme" then rotation.theme = now end
  rotation.wallpaper = now
  saveRotation()
  themes.scanAllAsync(function(list)
    local active = themes.find(list, themes.activeId(list) or themes.loadState().current or "")
    if what == "theme" then
      local t = pickTheme(list)
      if t then
        themes.apply(t, function(ok, msg) rotating = false; cb(ok, msg) end)
        return
      end
      rotating = false
      cb(false, if themeRotation() == "starred" then "Star at least two themes to rotate between" else "No other theme to switch to")
    elseif active then
      local step = if noctalia.getConfig("rotation_order") == "in_order" then 1 else "random"
      themes.stepWallpaper(active, step, function(ok, msg) rotating = false; cb(ok, msg) end)
    else
      rotating = false
      cb(false, "No active Omarchy theme")
    end
  end)
  return true
end

rotationDue = function()
  local now = os.time()
  local themeEvery = minutes("theme_interval")
  if themeRotation() ~= "off" and themeEvery and now - (rotation.theme or now) >= themeEvery then
    rotate("theme")
    return
  end
  local wallEvery = minutes("wallpaper_interval")
  if wallpaperRotation() and wallEvery and now - (rotation.wallpaper or now) >= wallEvery then
    rotate("wallpaper")
  end
end

-- A login (or a Noctalia restart) is a new boot id or a new Noctalia
-- process; a plugin reload is neither.
local function sessionKey()
  local boot = noctalia.string.trim(noctalia.readFile("/proc/sys/kernel/random/boot_id") or "")
  local stat = noctalia.readFile("/proc/self/stat") or ""
  -- Field 22 is the start time; fields after the ")" of the command name.
  local rest = stat:match("%) (.*)$") or ""
  local fields = {}
  for f in rest:gmatch("%S+") do table.insert(fields, f) end
  return boot .. "/" .. (fields[20] or "")
end

function onResume()
  if noctalia.getConfig("rotate_on_wake") == true then rotate(nil) end
end

---------------------------------------------------------------------------
-- IPC
---------------------------------------------------------------------------

local function notifyResult(ok, msg)
  if ok then
    noctalia.osd.show("palette", msg)
  else
    noctalia.notifyError("Omarchy Themes", msg)
  end
end

local function relative(list, step)
  local id = themes.activeId(list) or themes.loadState().current
  local idx = 0
  for i, t in ipairs(list) do
    if t.id == id then idx = i end
  end
  if idx == 0 then return list[1] end
  return list[(idx - 1 + step) % #list + 1]
end

function onIpc(event, payload)
  if event == "install" then
    themes.installCommunity(payload, function(ok, result)
      if ok then
        noctalia.notify("Omarchy Themes", "Installed " .. themes.titleize(result))
      else
        noctalia.notifyError("Omarchy Themes", tostring(result))
      end
    end)
    return
  end
  if event == "stop-video" then
    play(nil)
    return
  end
  if event == "rotate" then
    local what = if payload == "theme" or payload == "wallpaper" then payload else nil
    if not rotate(what, notifyResult) then
      noctalia.notifyError("Omarchy Themes", "Turn on theme or wallpaper rotation in the plugin's settings, or use: rotate theme")
    end
    return
  end
  if event == "update" then
    themes.updateAll(function(ok, failed, count)
      if ok then
        noctalia.notify("Omarchy Themes", `Updated {count} theme source{if count == 1 then "" else "s"}`)
      else
        noctalia.notifyError("Omarchy Themes", if count == 0 then failed else "Some updates failed: " .. failed)
      end
    end)
    return
  end
  -- Scan in steps (its own callbacks) and only then convert and apply:
  -- doing both inside this callback can exceed the CPU budget.
  themes.scanAllAsync(function(list)
    handleThemeEvent(event, payload, list)
  end)
end

function handleThemeEvent(event, payload, list)
  if #list == 0 and event ~= "stop-video" then
    noctalia.notifyError("Omarchy Themes", "No themes yet. Open the panel to download Omarchy's themes.")
    return
  end
  if event == "apply" then
    local t = themes.find(list, payload)
    if not t then
      noctalia.notifyError("Omarchy Themes", "No theme called " .. tostring(payload))
      return
    end
    themes.apply(t, notifyResult)
  elseif event == "remove" then
    local t = themes.find(list, payload)
    if not t or t.source ~= "community" then
      noctalia.notifyError("Omarchy Themes", "No installed community theme called " .. tostring(payload))
      return
    end
    themes.removeCommunity(t, function(ok)
      if ok then noctalia.notify("Omarchy Themes", "Removed " .. t.title) end
    end)
  elseif event == "star" or event == "unstar" or event == "toggle-star" then
    local key = if payload and payload ~= "" then payload else (themes.activeId(list) or themes.loadState().current or "")
    local t = themes.find(list, key)
    if not t then
      noctalia.notifyError("Omarchy Themes", "No theme called " .. tostring(key))
      return
    end
    local on = if event == "toggle-star" then not themes.starred()[t.id] else event == "star"
    themes.setStarred(t.id, on)
    noctalia.osd.show(if on then "star-filled" else "star", (if on then "Starred " else "Unstarred ") .. t.title)
  elseif event == "next" or event == "previous" then
    themes.apply(relative(list, if event == "next" then 1 else -1), notifyResult)
  elseif event == "random" then
    themes.apply(list[math.random(1, #list)], notifyResult)
  elseif event == "wallpaper-next" or event == "wallpaper-previous" then
    local t = themes.find(list, themes.activeId(list) or themes.loadState().current)
    if t then themes.stepWallpaper(t, if event == "wallpaper-next" then 1 else -1, notifyResult) end
  end
end

---------------------------------------------------------------------------

-- Until the start-up sweep below has run (stale players stopped, and older
-- downloads checked for links), hold any request to play.
local sweeping = true
local heldVideo = nil

noctalia.state.watch("video", function(video)
  if sweeping then
    heldVideo = { video = video }
    return
  end
  play(video)
end)

-- Defined so that a theme change (which this entry reads through
-- getSetting) updates in place instead of reloading the service, which
-- would cut off a playing intro.
function onConfigChanged()
  restartClocksIfTurnedOn()
  local anim = themes.animations()
  if anim == "off" then
    play(nil)
  elseif anim == "intros" then
    current.loop = nil
    refreshLoops()
  end
end

-- On uninstall, also take back what the plugin put on the system: its
-- palettes (switching Noctalia to its default scheme if one is in use) and
-- its downloads. The commands are detached so they outlive this runtime.
local function uninstallCleanup()
  local ours = themes.writtenPalettes()
  local active = noctalia.getSetting("theme.custom_palette")
  if noctalia.getSetting("theme.source") == "custom" and table.find(ours, active) then
    noctalia.runAsync({ "noctalia", "msg", "color-scheme-set", "builtin", "Noctalia" })
  end
  for _, name in ipairs(ours) do
    if type(name) == "string" and name ~= "" and not name:find("/", 1, true) and name:sub(1, 1) ~= "." then
      noctalia.removeFile(themes.palettesDir() .. "/" .. name .. ".json")
    end
  end
  local data = noctalia.pluginDataDir()
  if data and data:find("/omarchy%-themes$") then
    noctalia.runAsync({ "rm", "-rf", "--", data })
  end
end

function onExit(_signal, reason)
  for _, e in ipairs(table.clone(entries)) do stop(e) end
  for _, name in ipairs(outputs()) do noctalia.setWallpaperEnabled(name, true) end
  if reason == "uninstall" then uninstallCleanup() end
end

-- Timers count from the last rotation; start them now if there is none.
do
  local now = os.time()
  local key = sessionKey()
  local newSession = rotation.session ~= key
  rotation.session = key
  rotation.theme = rotation.theme or now
  rotation.wallpaper = rotation.wallpaper or now
  saveRotation()
  if newSession and noctalia.getConfig("rotate_on_login") == true then
    -- In its own callback: scanning and applying here could exceed the budget.
    themes.defer(function() rotate(nil) end)
  end
end

-- The one stream: route every player event to its listener. Truncated first,
-- and read from the top (-n +1) so nothing written before tail opens the file
-- is missed.
noctalia.writeFile(EVENTS, "")
if not noctalia.runStream("exec tail -n +1 -F " .. shq(EVENTS) .. " 2>/dev/null", function(line)
  local id, event = line:match("^(%S+) (.+)$")
  local listener = id and listeners[id]
  if listener then listener(event) end
end) then
  noctalia.log("omarchy-themes: could not watch " .. EVENTS .. "; players will not hand over")
end

-- On start this runtime owns no players, so any mpvpaper still running our
-- hand-off script was left behind by an earlier one (a crash, or a reload
-- mid-intro): stop those first, then bring the last loop back (no intro).
onBattery = readBattery()
noctalia.runAsync({ "pkill", "-f", "--", "script=" .. HANDOFF }, function()
  -- Nothing is played from a download until it has been checked for links
  -- (lib/themes.luau). If that fails, play nothing now; it is retried on
  -- the next scan.
  themes.hardenCheckouts(function(safe)
    sweeping = false
    if not safe then
      heldVideo = nil
      return
    end
    if heldVideo then
      play(heldVideo.video)
      return
    end
    local saved = themes.loadState().video
    if available() and saved and saved.loop and noctalia.fileExists(saved.loop) and themes.animations() == "all" then
      current = { loop = saved.loop }
      refreshLoops()
    end
  end)
end)
