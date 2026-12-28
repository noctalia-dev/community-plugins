--!nonstrict
local util = require("./lib/util.luau")
local store = require("./lib/store.luau")
local ipc = require("./lib/ipc.luau")
local deps = require("./lib/deps.luau")
local outputs = require("./lib/outputs.luau")
local compositorLib = require("./lib/compositor.luau")
local rendererLib = require("./lib/renderer.luau")
local libraryLib = require("./lib/library.luau")
local stationLib = require("./lib/station.luau")
local cacheLib = require("./lib/cache.luau")
local wallhavenLib = require("./lib/wallhaven.luau")
local remoteLib = require("./lib/remote.luau")
local handlersLib = require("./lib/handlers.luau")
local selftestLib = require("./lib/selftest.luau")

local SETTING_KEYS = {
  "default_layout", "renderer", "include_gifs", "awww_transition", "awww_transition_duration",
  "awww_transition_fps", "awww_filter", "optimize_gifs", "pause_gifs_fullscreen", "rotation_enabled",
  "interval_minutes", "scope", "color_source_output", "pause_fullscreen", "no_repeat_size",
  "rotation_purity", "library_folders", "recursive", "rescan_hours", "formats", "api_key",
  "cache_max_mb", "prefetch_count", "history_size", "auto_save", "save_folder", "debug_logging",
  "dry_run", "card_size", "strip_position", "min_resolution", "ratios", "convert_watch_folder",
  "browse_purity_default", "categories_default", "sorting_default", "toplist_range_default",
}

local function cfg(key)
  return noctalia.getConfig(key)
end

local function snapshot()
  local s = {}
  for _, k in ipairs(SETTING_KEYS) do
    local v = cfg(k)
    s[k] = type(v) == "table" and noctalia.json.encode(v) or v
  end
  return s
end

local core = { cfg = cfg, features = {} }
local settings = snapshot()
local state = store.new(noctalia.pluginDataDir(), "state.json")
state.load()
store.dropForeignCachePaths(state.data, function(path)
  return util.inCache(path)
end)
if state.loadIssue == "corrupt" or state.loadIssue == "newer" then
  util.log("wallpaper-station: state file " .. state.loadIssue .. ", starting fresh")
end

local timers = util.newTimers()
-- Long loops over the library run as jobs, one slice per update tick (see util.newJobs).
local jobs = util.newJobs(timers)

local function cacheDir()
  return util.cacheRoot()
end

-- Read on nearly every tick; rebuilt when outputs or settings change, and at most a
-- second old otherwise.
-- Noctalia does not report every change as an output event (a monitor disabled or turned
-- with hyprctl may not be), so a changed set of names and sizes counts as one too: update()
-- then runs the same handling as onOutputsChanged.
local outputsCache, outputsAt = nil, 0
local outputsShape, outputsMoved = nil, false

-- Hyprland's transforms per monitor (outputs.orient), refreshed at start, on output changes
-- and every 30 s. Only on Hyprland with hyprctl present.
local hyprMonitors, hyprAt, hyprBusy = nil, 0, false
-- Outputs whose reported size changed after the last hyprctl read began: that read may be
-- older than the change (a transform just set), so it does not correct them until a newer
-- one arrives (report 15, W2). name -> time of the change.
local hyprStale, rawSizes = {}, {}
local refreshHyprMonitors
refreshHyprMonitors = function()
  if hyprBusy or noctalia.compositor.name() ~= "hyprland" or not (core.found and core.found.hyprctl) then
    return
  end
  hyprBusy = true
  local started = util.nowMs()
  hyprAt = started
  util.run({ "hyprctl", "-j", "monitors" }, function(res)
    hyprBusy = false
    local parsed = res ~= nil and res.exitCode == 0 and outputs.parseHyprMonitors(res.stdout) or nil
    if parsed then
      hyprMonitors = parsed
      outputsAt = 0
      local again = false
      for name, at in pairs(hyprStale) do
        if at <= started then
          hyprStale[name] = nil
        else
          again = true
        end
      end
      if again then
        refreshHyprMonitors()
      end
      local parts = {}
      for name, m in pairs(parsed) do
        table.insert(parts, string.format("%s %dx%d t%d", name, m.width, m.height, m.transform))
      end
      table.sort(parts)
      util.debug("hyprctl monitors: " .. table.concat(parts, ", "))
    else
      util.debug("hyprctl monitors failed: " .. (res == nil and "not run" or ("exit " .. tostring(res.exitCode))))
    end
  end, 5000)
end

local function outputsList()
  local now = util.nowMs()
  if outputsCache == nil or now - outputsAt > 1000 then
    local raw = outputs.current()
    for _, o in ipairs(raw) do
      local size = tostring(o.width) .. "x" .. tostring(o.height)
      if rawSizes[o.name] ~= nil and rawSizes[o.name] ~= size then
        hyprStale[o.name] = now
        refreshHyprMonitors()
      end
      rawSizes[o.name] = size
    end
    local hypr = hyprMonitors
    if hypr ~= nil and next(hyprStale) ~= nil then
      hypr = {}
      for name, m in pairs(hyprMonitors) do
        if hyprStale[name] == nil then
          hypr[name] = m
        end
      end
    end
    outputsCache, outputsAt = outputs.orient(raw, hypr, function(o, w, h)
      util.debug(string.format("outputs: %s reported %dx%d, turned to %dx%d by its transform", o.name, w, h, o.width, o.height))
    end), now
    local parts = {}
    for _, o in ipairs(outputsCache) do
      table.insert(parts, o.name .. ":" .. tostring(o.width) .. "x" .. tostring(o.height))
    end
    local shape = table.concat(parts, ",")
    if outputsShape ~= nil and shape ~= outputsShape then
      outputsMoved = true
      refreshHyprMonitors()
    end
    outputsShape = shape
  end
  return outputsCache
end
local function dropOutputsCache()
  outputsCache = nil
end

local function rendererMode()
  return deps.effectiveRenderer(cfg("renderer"), core.features)
end

-- Every UI entry watches these keys and renders on each change, and each change is one
-- event in that entry's bounded queue. While background work runs the status is published
-- every tick, mostly unchanged: identical values are not published again, so UI queues stay
-- short and a click is never stuck (or dropped) behind a flood of no-op updates.
local published = {}
local function publish(key, value)
  local text = noctalia.json.encode(value)
  if text ~= nil and published[key] == text then
    return
  end
  published[key] = text
  noctalia.state.set(key, value)
end

local function refreshDeps()
  local found = deps.detect()
  core.found = found
  core.features = deps.evaluate(found, {
    compositor = noctalia.compositor.name(),
    apiKey = cfg("api_key"),
    offline = noctalia.getSetting("shell.offline_mode") == true,
  })
  local hints = {}
  local family = deps.distroFamily((noctalia.readFile("/etc/os-release")))
  for tool, present in pairs(found) do
    if not present then
      hints[tool] = deps.installHint(tool, family)
    end
  end
  publish("deps", { found = found, features = core.features, renderer = rendererMode(), compositor = noctalia.compositor.name(), hints = hints })
end

refreshDeps()
util.configureLog(cfg("debug_logging"), cfg("api_key"))

-- The same error repeated within a minute (a failing source on every tick) shows once; a
-- different error always shows.
local lastErrorNotify = {}
function core.notifyError(title, body)
  util.log("wallpaper-station: " .. tostring(title) .. ": " .. tostring(body))
  local key = tostring(title) .. "\1" .. tostring(body)
  local now = util.nowMs()
  if lastErrorNotify[key] and now - lastErrorNotify[key] < 60000 then
    return
  end
  for k, at in pairs(lastErrorNotify) do
    if now - at >= 60000 then
      lastErrorNotify[k] = nil
    end
  end
  lastErrorNotify[key] = now
  noctalia.notifyError(title, body)
end

-- A mistake in what someone typed (a command, a monitor or file name): logged, and shown
-- at normal urgency, without the error sound (report 11, S20).
function core.notifyUsage(title, body)
  util.log("wallpaper-station: " .. tostring(title) .. ": " .. tostring(body))
  noctalia.notify(title, body)
end

local library = libraryLib.new({
  timers = timers,
  jobs = jobs,
  cacheDir = cacheDir,
  dataDir = noctalia.pluginDataDir(),
  thumbSize = math.floor((cfg("card_size") or 200) * 2),
  canThumb = function()
    return core.features.thumbnails ~= nil and core.features.thumbnails.ok
  end,
  canSize = function()
    return core.found ~= nil and core.found.python3 == true
  end,
  canColor = function()
    return core.found ~= nil and core.found.ffmpeg == true
  end,
  onChange = function()
    core.libraryChanged = true
  end,
})
library.load()

local renderer = rendererLib.new({
  host = noctalia,
  timers = timers,
  pluginDir = noctalia.pluginDir(),
  config = function()
    return {
      mode = rendererMode(),
      filter = cfg("awww_filter"),
      transition = cfg("awww_transition"),
      duration = cfg("awww_transition_duration"),
      fps = cfg("awww_transition_fps"),
    }
  end,
  dryRun = function()
    return cfg("dry_run") == true
  end,
  outputs = function()
    return outputs.names(outputsList())
  end,
  label = function(name)
    local o = outputs.byName(outputsList(), name)
    return o and o.label or name
  end,
  stillFor = function(file, cb)
    if core.gifStill then
      core.gifStill(file, cb)
    else
      cb(nil)
    end
  end,
  prepare = function(output, file, cb)
    if core.prepareGifFor then
      core.prepareGifFor(output, file, cb)
    else
      cb(file)
    end
  end,
  notifyError = function(title, body)
    core.notifyError(title, body)
  end,
  onChange = function()
    core.statusDirty = true
  end,
})

-- Outputs with a fullscreen window get their GIF frozen when the setting is on.
function core.syncGifFreeze()
  local set = {}
  if cfg("pause_gifs_fullscreen") == true and core.compositor then
    for name, full in pairs(core.compositor.state.perOutput or {}) do
      if full then
        set[name] = true
      end
    end
  end
  renderer.setFullscreenOutputs(set)
end

local compositor = compositorLib.new({
  timers = timers,
  canQuery = noctalia.commandExists("hyprctl"),
  onChange = function()
    core.syncGifFreeze()
    core.statusDirty = true
  end,
})

local cache = cacheLib.new({
  root = cacheDir,
  timers = timers,
  onChange = function()
    publish("cache_usage", core.cache.usage())
  end,
})

local authNotified = false
local client = wallhavenLib.newClient({
  getKey = function()
    return cfg("api_key")
  end,
  offline = function()
    return noctalia.getSetting("shell.offline_mode") == true
  end,
  timers = timers,
  onAuthError = function()
    if not authNotified then
      authNotified = true
      core.notifyError(util.tr("notify.wallhaven_auth_title"), util.tr("notify.wallhaven_auth_body"))
    end
  end,
  onChange = function()
    core.statusDirty = true
  end,
})

local remote = remoteLib.new({
  timers = timers,
  client = client,
  cache = cache,
  store = state,
  cfg = cfg,
  outputsList = outputsList,
  onChange = function()
    core.statusDirty = true
  end,
})

local station = stationLib.new({
  jobs = jobs,
  cfg = cfg,
  store = state,
  library = library,
  renderer = renderer,
  compositor = compositor,
  timers = timers,
  publish = publish,
  outputsList = outputsList,
  rendererMode = rendererMode,
  getPools = function()
    return remote.pools
  end,
  remoteAvailable = function()
    return client.available()
  end,
  -- A change waiting for a Wallhaven source with no results yet fetches them now instead of
  -- at the next minute's maintenance (report 12, T1).
  fetchPools = function()
    remote.maintain(state.data.rotation.sources, function(id)
      return core.station.memory().has(id)
    end)
  end,
  fetchItem = function(ref, cb)
    remote.fetchItem(ref, cb)
  end,
  onQueueChanged = function(queues)
    if core.sweepPrefetchCopies then
      core.sweepPrefetchCopies(queues)
    end
  end,
  prepareGif = function(path, cb, output)
    if core.prepareGifAll then
      core.prepareGifAll(path, cb, output)
    else
      cb()
    end
  end,
  afterApply = function(ref, output)
    if core.afterApply then
      core.afterApply(ref, output)
    end
  end,
  onPublish = function()
    core.markDirty()
  end,
})

core.state = state
core.timers = timers
core.jobs = jobs
core.library = library
core.renderer = renderer
core.compositor = compositor
core.cache = cache
core.client = client
core.remote = remote
core.station = station
core.cacheDir = cacheDir
core.outputsList = outputsList
core.rendererMode = rendererMode
core.publish = publish
core.refreshDeps = refreshDeps

function core.publishStatus()
  core.statusDirty = false
  local st = station.statusView()
  st.renderer = rendererMode()
  st.rendererSetting = cfg("renderer")
  st.awww = renderer.status()
  st.fullscreen = compositor.isFullscreen()
  st.compositorSupported = compositor.supported
  st.compositorSubscribed = compositor.subscribed
  st.scanning = library.scanning
  st.scanError = library.scanError
  st.libraryCount = #library.items
  st.wallhaven = client.status()
  st.poolErrors = remote.poolErrors
  -- Wallhaven sources still waiting for their first results: "Fetching…", not "0 items"
  -- (report 15, W4).
  st.poolFetching = {}
  for _, src in ipairs(state.data.rotation.sources) do
    local pool = remote.pools[src.id]
    if src.enabled and (src.kind == "wallhaven_search" or src.kind == "wallhaven_collection") and (pool == nil or #pool == 0)
      and not (remote.poolErrors and remote.poolErrors[src.id]) and client.available() and (remote.fetching[src.id] or pool == nil) then
      st.poolFetching[src.id] = true
    end
  end
  st.drawnBy = {}
  st.outputs = {}
  for _, o in ipairs(outputsList()) do
    st.drawnBy[o.name] = renderer.drawnBy(o.name)
    table.insert(st.outputs, { name = o.name, label = o.label, baseLabel = o.baseLabel, description = o.description, model = o.model, width = o.width, height = o.height,
      logicalWidth = o.logicalWidth, logicalHeight = o.logicalHeight, scale = o.scale, x = o.x, y = o.y })
  end
  st.colorSource = outputs.colorSource(outputsList(), cfg("color_source_output"))
  st.selftest = core.selftestReport
  -- Only while awww actually shows a GIF.
  local gifShown = false
  for _, path in pairs(renderer.owned) do
    if util.isGif(path) then
      gifShown = true
    end
  end
  st.gifRamMb = (gifShown and renderer.daemon.state == "ready") and core.gifRamMb or nil
  st.gifRamWarn = core.gifRamWarn
  st.firstRunDone = state.data.ui.firstRunDone == true
  st.conflictFixedAt = core.conflictFixedAt
  st.automationOn = noctalia.getSetting("wallpaper.automation.enabled") == true
  st.hiddenCount = util.count(state.data.never)
  if core.sourceCounts then
    st.sourceCounts = core.sourceCounts()
  end
  publish("status", st)
  publish("current", state.data.current)
  publish("history", state.data.history)
  -- Folders from the library_folders setting can only be removed there; the UI marks them.
  local configured = {}
  for _, f in ipairs(cfg("library_folders") or {}) do
    configured[util.expand(f)] = true
  end
  local srcView = {}
  for _, src in ipairs(state.data.rotation.sources) do
    local copy = util.copy(src)
    copy.fromSettings = src.kind == "folder" and configured[src.path] == true or nil
    table.insert(srcView, copy)
  end
  publish("rotation_sources", srcView)
  publish("saved_searches", state.data.savedSearches)
  if core.afterPublish then
    core.afterPublish()
  end
end

function core.rescan(done)
  local folders = {}
  for _, f in ipairs(cfg("library_folders") or {}) do
    table.insert(folders, util.expand(f))
  end
  for _, f in ipairs(state.data.extraFolders or {}) do
    if not util.contains(folders, f) then
      table.insert(folders, f)
    end
  end
  local params = { folders = folders, recursive = cfg("recursive"), formats = cfg("formats") }
  local signature = noctalia.json.encode(params)
  if library.scanning then
    -- Not a failure. The running scan already covers these folders unless the settings
    -- changed since it started; then one more scan follows it.
    if signature ~= core.scanSignature then
      core.rescanAfter = done or true
      noctalia.notify(util.tr("notify.scan_running_title"), util.tr("notify.scan_queued"))
    else
      noctalia.notify(util.tr("notify.scan_running_title"), util.tr("notify.scan_running"))
      if done then
        done(true)
      end
    end
    return
  end
  core.scanSignature = signature
  library.scan(params, function(ok, err)
    if core.rescanAfter ~= nil then
      local after = core.rescanAfter
      core.rescanAfter = nil
      core.rescan(type(after) == "function" and after or nil)
    end
    if ok then
      state.data.lastRescanMs = util.nowMs()
      state.markDirty()
      station.refill()
    else
      core.notifyError(util.tr("notify.scan_failed_title"), tostring(err))
    end
    core.statusDirty = true
    if done then
      done(ok, err)
    end
  end)
  core.statusDirty = true
end

-- Rescan at startup only when a library folder's mtime changed since the last scan.
local function foldersChanged()
  local changed = false
  local mt = state.data.folderMtimes or {}
  for _, f in ipairs(cfg("library_folders") or {}) do
    local path = util.expand(f)
    local info = noctalia.fileInfo(path)
    local m = info and info.mtime or 0
    if mt[path] ~= m then
      changed = true
      mt[path] = m
    end
  end
  state.data.folderMtimes = mt
  state.markDirty()
  return changed
end

function core.protectedPaths()
  local protected = {}
  for _, ref in pairs(state.data.current) do
    if type(ref) == "table" and ref.path then
      protected[ref.path] = true
    end
  end
  for _, o in ipairs(outputsList()) do
    local p = noctalia.wallpaperPath(o.name)
    if p then
      protected[p] = true
    end
  end
  for _, q in pairs(station.queues) do
    for _, e in ipairs(q) do
      if e.path then
        protected[e.path] = true
      end
    end
  end
  for _, path in pairs(renderer.owned) do
    protected[path] = true
  end
  -- A conversion still being written into the cache; one left by an interruption is not
  -- protected and goes with the cleanup.
  if core.media and core.media.runner then
    for _, j in pairs(core.media.runner.jobs) do
      if j.state == "running" and j.partFile then
        protected[j.partFile] = true
      end
    end
  end
  return protected
end

function core.configuredWallpapers()
  local current = {}
  for _, o in ipairs(outputsList()) do
    -- "" rather than nil: an output without a path must still be listed, so reconcile shows
    -- Noctalia's surface there (another tool may have left it hidden).
    current[o.name] = noctalia.wallpaperPath(o.name) or ""
  end
  return current
end

local handlers = handlersLib.build(core)
core.handlers = handlers

local function runParsed(parsed)
  -- Commands may name a monitor by connector or by its shown name.
  local args = parsed.args
  if type(args) == "table" and type(args.output) == "string" then
    local conn = outputs.resolve(outputsList(), args.output)
    local several = conn == nil and outputs.matches(outputsList(), args.output) or {}
    if #several > 1 then
      table.sort(several)
      core.notifyUsage(util.tr("ipc.title"),
        util.tr("notify.ambiguous_monitor", { name = args.output, monitors = table.concat(several, ", ") }))
      return
    end
    if conn == nil then
      local names = {}
      for _, o in ipairs(outputsList()) do
        table.insert(names, o.label and o.label ~= o.name and (o.label .. " (" .. o.name .. ")") or o.name)
      end
      core.notifyUsage(util.tr("ipc.title"),
        util.tr("notify.no_such_monitor", { name = args.output, monitors = table.concat(names, ", ") }))
      return
    end
    args.output = conn
  end
  if not ipc.dispatch(handlers, parsed) then
    util.log("wallpaper-station: unknown verb " .. tostring(parsed.verb))
  end
end
core.run = runParsed

function onIpc(event, payload)
  if core.disabled then
    return
  end
  local parsed, err = ipc.parse(event, payload)
  if parsed == nil then
    -- `noctalia msg` shows nothing of what a plugin answers, so a rejected command is
    -- reported where the user will see it.
    core.notifyUsage(util.tr("ipc.title"), tostring(err))
    return
  end
  runParsed(parsed)
end

-- Ids of the commands that asked for it, per sender, last few: UI entries re-send anything
-- not listed in time (see ipc.newChannel).
local acks = {}
function core.ackCommand(sender, id)
  local list = acks[sender] or {}
  table.insert(list, id)
  while #list > 16 do
    table.remove(list, 1)
  end
  acks[sender] = list
  noctalia.state.set("cmd_ack", acks)
end

local seenCommands, seenOrder = {}, {}
noctalia.state.watch("cmd", function(cmd)
  local parsed = ipc.parseCommand(cmd)
  if parsed == nil or parsed.id == nil then
    return
  end
  if seenCommands[parsed.id] then
    -- A re-send of a command that already ran: its acknowledgement was missed.
    if type(cmd) == "table" and cmd.ack == true and type(parsed.sender) == "string" then
      core.ackCommand(parsed.sender, parsed.id)
    end
    return
  end
  seenCommands[parsed.id] = true
  table.insert(seenOrder, parsed.id)
  if #seenOrder > 200 then
    seenCommands[table.remove(seenOrder, 1)] = nil
  end
  runParsed(parsed)
  if type(cmd) == "table" and cmd.ack == true and type(parsed.sender) == "string" then
    core.ackCommand(parsed.sender, parsed.id)
  end
end)

function onChangeNotificationAction(id, refId)
  handlers["notification-action"]({ action = id, id = refId })
end

function onConflictAction(id)
  if id == "howto" then
    noctalia.notify(util.tr("notify.conflict_title"), util.tr("notify.conflict_howto"))
  elseif id == "turn_off" then
    core.fixConflict()
  elseif id == "settings" then
    -- Notifications from older versions.
    noctalia.openSettings()
  end
end

-- Only on an explicit click: switch Noctalia's own automation off through its CLI.
function core.fixConflict()
  util.run({ "noctalia", "msg", "config-set", "wallpaper.automation.enabled", "false" }, function(res)
    if res ~= nil and res.exitCode == 0 then
      noctalia.notify(util.tr("notify.conflict_fixed_title"), util.tr("notify.conflict_fixed_body"))
      core.markDirty()
    else
      core.notifyError(util.tr("notify.conflict_title"), util.tr("notify.conflict_howto"))
    end
  end, 10000)
end

function onConvertAction(id, path)
  if core.onConvertAction then
    core.onConvertAction(id, path)
  end
end

local FAST_MS, SLOW_MS = 50, 1000
-- While background jobs run, the core ticks at the host's minimum: each tick runs one short
-- slice, so this is what decides how long a scan or a large search takes.
local JOBS_MS = 16
local currentInterval = SLOW_MS

local function setInterval(ms)
  if currentInterval ~= ms then
    currentInterval = ms
    noctalia.setUpdateInterval(ms)
  end
end
jobs.onBusy = function()
  setInterval(JOBS_MS)
end

-- Publishing is batched into the next tick; dropping to the fast interval keeps user
-- actions feeling immediate.
function core.markDirty()
  core.statusDirty = true
  if currentInterval ~= JOBS_MS then
    setInterval(FAST_MS)
  end
end
local lastMinute, lastPrune = 0, 0

-- Noctalia keeps a plugin taken out of plugins.enabled by a config reload (an edited or
-- restored settings file) running until its next plugin refresh, and drops what onExit asks
-- of it. So the core reads the list itself (which also makes Noctalia report changes to it):
-- once the plugin is not in it, rotation stops and awww hands its outputs back (report 11, S4).
local PLUGIN_ID = "ashmitw/wallpaper-station"
core.disabled = false
local function checkEnabled()
  local list = noctalia.getSetting("plugins.enabled")
  if type(list) ~= "table" then
    return
  end
  local on = util.contains(list, PLUGIN_ID)
  if not on and not core.disabled then
    core.disabled = true
    util.log("wallpaper-station: no longer in plugins.enabled; stopping rotation and awww")
    -- A moment for a tool enabled in the same change (awwwall) to start; then update()
    -- hands back, and does nothing else while switched off.
    core.handBackAt = util.nowMs() + 3000
  elseif on and core.disabled then
    core.disabled = false
    core.handBackAt = nil
    renderer.reconcile(core.configuredWallpapers())
  end
end
core.checkEnabled = checkEnabled

local function handBackWhenDue()
  if core.handBackAt == nil or util.nowMs() < core.handBackAt then
    return
  end
  core.handBackAt = nil
  util.run({ "pgrep", "-a", "-x", "awww-daemon|swww-daemon|hyprpaper|swaybg|mpvpaper|wpaperd" }, function(res)
    if core.disabled then
      renderer.handBack(#selftestLib.otherWallpaperTools(res and res.stdout or "") > 0)
    end
  end, 3000)
end

function update()
  if core.disabled then
    handBackWhenDue()
    return
  end
  -- Cached for a second; read here so a change is noticed while nothing else asks.
  outputsList()
  if util.nowMs() - hyprAt > 30000 then
    refreshHyprMonitors()
  end
  if outputsMoved then
    outputsMoved = false
    util.debug("outputs changed without an event")
    onOutputsChanged()
  end
  timers.tick()
  station.tick()
  local now = util.nowMs()
  if now - lastMinute > 60000 then
    lastMinute = now
    local hours = cfg("rescan_hours") or 0
    if hours > 0 and now - (state.data.lastRescanMs or 0) > hours * 3600000 and not library.scanning then
      core.rescan()
    end
    station.checkConflict()
    remote.maintain(state.data.rotation.sources, function(id)
      return station.memory().has(id)
    end)
    library.backfill(20)
    renderer.checkHealth(core.configuredWallpapers)
    if core.everyMinute then
      core.everyMinute()
    end
  end
  if core.pruneRequested or now - lastPrune > 600000 then
    core.pruneRequested = false
    lastPrune = now
    cache.prune(cfg("cache_max_mb"), core.protectedPaths())
  end
  if core.libraryChanged then
    core.libraryChanged = false
    core.statusDirty = true
    if core.onLibraryChanged then
      core.onLibraryChanged()
    end
  end
  if core.statusDirty then
    core.publishStatus()
  end
  library.flushIndex()
  state.flush()
  local due = timers.nextDue()
  local want = (due ~= nil and due - now < SLOW_MS) and FAST_MS or SLOW_MS
  if jobs.busy() then
    want = JOBS_MS
  end
  setInterval(want)
end

function onConfigChanged()
  checkEnabled()
  if core.disabled then
    return
  end
  dropOutputsCache()
  local fresh = snapshot()
  local changed = {}
  for _, k in ipairs(SETTING_KEYS) do
    if fresh[k] ~= settings[k] then
      changed[k] = true
    end
  end
  settings = fresh
  util.configureLog(cfg("debug_logging"), cfg("api_key"))
  refreshDeps()
  if changed.card_size then
    library.thumbSize = math.floor((cfg("card_size") or 200) * 2)
  end
  if changed.api_key then
    authNotified = false
  end
  if changed.rotation_purity or changed.include_gifs or changed.min_resolution or changed.api_key then
    remote.resetPools()
  end
  station.onConfigChanged(changed)
  if changed.library_folders or changed.recursive or changed.formats then
    core.rescan()
  end
  if changed.renderer then
    renderer.reconcile(core.configuredWallpapers())
  end
  if changed.pause_gifs_fullscreen then
    core.syncGifFreeze()
  end
  -- The browse defaults only seed a new query; once the panel has saved one they would never
  -- show again, so changing a default applies it to the Wallhaven tab.
  local q = state.data.ui.query
  if type(q) == "table" and type(q.wh) == "table" then
    if changed.browse_purity_default then
      local purity = cfg("browse_purity_default")
      q.wh.sfw, q.wh.sketchy, q.wh.nsfw = true, purity == "sfw_sketchy" or purity == "all", purity == "all"
    end
    if changed.categories_default then
      q.wh.categories = cfg("categories_default")
    end
    if changed.sorting_default then
      q.wh.sorting = cfg("sorting_default")
    end
    if changed.toplist_range_default then
      q.wh.topRange = cfg("toplist_range_default")
    end
    state.markDirty()
  end
  if core.onConfigChanged then
    core.onConfigChanged(changed)
  end
  core.publishStatus()
end

-- The size each queue was picked for. An output event drops only the queues of monitors
-- that are gone or changed size, so the others keep what they had (report 11, S24).
local queuedSizes = {}
local M_OUTPUT_SETTLE_MS = 1500
local appearedPending = {}
function onOutputsChanged()
  if core.disabled then
    return
  end
  outputsMoved = false
  dropOutputsCache()
  refreshHyprMonitors()
  renderer.checkHealth(core.configuredWallpapers)
  local sizes, anyChanged = {}, false
  for _, o in ipairs(outputsList()) do
    sizes[o.name] = tostring(o.width) .. "x" .. tostring(o.height)
  end
  for name, size in pairs(queuedSizes) do
    if sizes[name] ~= size then
      anyChanged = true
      station.queues[name] = nil
    end
  end
  local appeared = {}
  for name in pairs(sizes) do
    if queuedSizes[name] == nil then
      anyChanged = true
      table.insert(appeared, name)
    end
  end
  if anyChanged then
    station.queues["*"] = nil
  end
  queuedSizes = sizes
  -- A monitor that appears (plugged in, or turned on again after awww lost it) gets its
  -- current picture drawn again, by awww for a GIF: Noctalia alone shows a GIF frozen on its
  -- first frame (report 15, W1). A moment later, so awww has made its surface there.
  for _, name in ipairs(appeared) do
    appearedPending[name] = true
  end
  if #appeared > 0 then
    timers.after(M_OUTPUT_SETTLE_MS, function()
      local all = core.configuredWallpapers()
      local subset, names = {}, {}
      for name in pairs(appearedPending) do
        if all[name] ~= nil then
          subset[name] = all[name]
          table.insert(names, name)
        end
      end
      appearedPending = {}
      if next(subset) ~= nil then
        table.sort(names)
        util.debug("outputs: drawing again on " .. table.concat(names, ", "))
        renderer.reconcile(subset)
      end
    end, "outputs-appeared")
  end
  station.refill()
  core.statusDirty = true
end

function onSuspend()
  station.onSuspend()
  library.flushIndex(true)
  state.flush()
end

function onResume()
  station.onResume()
  compositor.requery()
end

function onExit(_signal, reason)
  renderer.shutdown(reason)
  library.flushIndex(true)
  state.flush()
end

noctalia.setUpdateInterval(SLOW_MS)
cache.ensureDirs()
cache.cleanup()
cache.startRetired(function(n)
  if n > 0 then
    util.debug("cache: deleted " .. n .. " files retired in an earlier Noctalia session")
  end
end)
station.start()
queuedSizes = {}
for _, o in ipairs(outputsList()) do
  queuedSizes[o.name] = tostring(o.width) .. "x" .. tostring(o.height)
end
compositor.start()
renderer.reconcile(core.configuredWallpapers())
renderer.startupCleanup()
checkEnabled()
if #library.items == 0 or foldersChanged() then
  core.rescan()
end
cache.refresh()
core.publishStatus()
-- Noctalia's state store outlives the plugin; overwrite a queue left by an earlier run.
station.publishQueue()

-- The first start ever: enabling a plugin gives no hint of where it went, so say how to
-- open it, once, with a button that does.
function onReadyNoticeAction(id)
  -- `open` toggles; an already open panel stays open.
  if (id == "open" or id == "default") and not core.gridIsOpen() then
    core.run({ verb = "open", args = { layout = "grid" } })
  end
end
if not core.disabled and state.data.ui.firstRunDone ~= true and state.data.ui.readyNoticeShown ~= true then
  state.data.ui.readyNoticeShown = true
  state.markDirty()
  noctalia.notify(util.tr("firstrun.notice_title"), util.tr("firstrun.notice_body"), {
    actions = { { id = "open", label = util.tr("firstrun.notice_open") }, { id = "later", label = util.tr("firstrun.notice_later") } },
    onAction = "onReadyNoticeAction",
  })
end

-- Exposed for tests; the host ignores extra globals.
wallpaperStation = core
