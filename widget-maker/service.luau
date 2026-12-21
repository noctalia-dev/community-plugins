--!nonstrict
-- Background service for Widget Maker: telemetry polling, preset persistence, and overlay layer control.

local Presets = require("./lib/presets.luau")
local Storage = require("./lib/storage.luau")

local OVERLAY_LAYER = "overlay"

local customPresets = {}
local activePresetId = "swiss-lab"
local overlayEnabled = true
local lastHandledCmdSeq = 0
local staticInfo = nil
local lastStaticMs = 0
local lastConfigFontPath = nil
local loadedFontPath = ""
local loadedFontFamily = ""
local lastPublished = {
  activePreset = nil,
  overlayEnabled = nil,
  desktopWidgetsEnabled = nil,
  respectDesktopWidgets = nil,
  overlayVisible = nil,
  showSeconds = nil,
  use24h = nil,
  presetsRev = -1,
}
local presetsRev = 0

local function cfg(key, fallback)
  local v = noctalia.getConfig(key)
  if v == nil then
    return fallback
  end
  return v
end

local function trim(s)
  if type(s) ~= "string" then
    return ""
  end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function readFirstLine(path)
  local okE, exists = pcall(function() return noctalia.fileExists(path) end)
  if not okE or not exists then return "" end
  local okR, content = pcall(function() return noctalia.readFile(path) end)
  if not okR or type(content) ~= "string" then return "" end
  local line = content:match("([^\r\n]+)")
  return trim(line or "")
end

local function readOsName()
  local okR, raw = pcall(function() return noctalia.readFile("/etc/os-release") end)
  if not okR or type(raw) ~= "string" then return "Linux" end
  local pretty = raw:match('PRETTY_NAME="([^"]+)"') or raw:match("PRETTY_NAME=([^\r\n]+)")
  local name = raw:match('NAME="([^"]+)"') or raw:match("NAME=([^\r\n]+)")
  return trim(pretty or name or "Linux")
end

local function readUptime()
  local raw = readFirstLine("/proc/uptime")
  local secs = tonumber(raw:match("^([%d%.]+)"))
  if not secs then return "--" end
  local total = math.floor(secs)
  local days = math.floor(total / 86400)
  local hours = math.floor((total % 86400) / 3600)
  local mins = math.floor((total % 3600) / 60)
  if days > 0 then
    return string.format("%dd %dh %dm", days, hours, mins)
  elseif hours > 0 then
    return string.format("%dh %dm", hours, mins)
  end
  return string.format("%dm", mins)
end

local function detectCompositor()
  local ok, desktop = pcall(function() return noctalia.getenv("XDG_CURRENT_DESKTOP") end)
  if ok and type(desktop) == "string" and desktop ~= "" then
    return desktop
  end
  local ok2, hypr = pcall(function() return noctalia.getenv("HYPRLAND_INSTANCE_SIGNATURE") end)
  if ok2 and type(hypr) == "string" and hypr ~= "" then
    return "Hyprland"
  end
  local ok3, niri = pcall(function() return noctalia.getenv("NIRI_SOCKET") end)
  if ok3 and type(niri) == "string" and niri ~= "" then
    return "Niri"
  end
  return "Wayland"
end

local function getStaticInfo()
  local nowMs = 0
  pcall(function() nowMs = noctalia.nowMs() end)
  if staticInfo == nil or (nowMs - lastStaticMs) > 60000 then
    local host = readFirstLine("/etc/hostname")
    if host == "" then
      local okH, h = pcall(function() return noctalia.getenv("HOSTNAME") end)
      host = (okH and type(h) == "string" and h ~= "") and h or "HOST"
    end
    local kernel = readFirstLine("/proc/sys/kernel/osrelease")
    if kernel == "" then kernel = "linux" end
    local okU, user = pcall(function() return noctalia.getenv("USER") end)
    staticInfo = {
      host = host,
      kernel = kernel,
      os = readOsName(),
      user = (okU and type(user) == "string" and user ~= "") and user or "user",
      compositor = detectCompositor(),
    }
    lastStaticMs = nowMs
  end
  return staticInfo
end

local function loadFontFromPath(path)
  local p = trim(path)
  if p == "" then
    loadedFontPath = ""
    loadedFontFamily = ""
    noctalia.state.set("wm.customFontFamily", "")
    noctalia.state.set("wm.fontError", "")
    return ""
  end
  if type(noctalia.loadFont) ~= "function" then
    loadedFontPath = p
    loadedFontFamily = ""
    noctalia.state.set("wm.customFontFamily", "")
    noctalia.state.set("wm.fontError", "noctalia.loadFont is unavailable in this runtime")
    return ""
  end
  local ok, family = pcall(function() return noctalia.loadFont(p) end)
  if ok and type(family) == "string" and family ~= "" then
    loadedFontPath = p
    loadedFontFamily = family
    noctalia.state.set("wm.customFontFamily", family)
    noctalia.state.set("wm.fontError", "")
    return family
  end
  loadedFontPath = p
  loadedFontFamily = ""
  noctalia.state.set("wm.customFontFamily", "")
  noctalia.state.set("wm.fontError", "Failed to load font: " .. p)
  return ""
end

local function syncCustomFont()
  local cfgPath = trim(cfg("custom_font_path", ""))
  -- Only apply config changes so fonts loaded via the Studio panel are not wiped on the next tick.
  if lastConfigFontPath == nil then
    lastConfigFontPath = cfgPath
    if cfgPath ~= "" then
      loadFontFromPath(cfgPath)
    end
  elseif cfgPath ~= lastConfigFontPath then
    lastConfigFontPath = cfgPath
    loadFontFromPath(cfgPath)
  end
  return loadedFontFamily
end

local function persistState()
  Storage.save({
    activePreset = activePresetId,
    overlayEnabled = overlayEnabled,
    customPresets = customPresets,
  })
end

local function isDesktopWidgetsEnabled()
  if type(noctalia.getSetting) ~= "function" then
    return true
  end
  local ok, val = pcall(function() return noctalia.getSetting("desktop_widgets.enabled") end)
  if ok and val == false then
    return false
  end
  return true
end

local function isOverlayVisible()
  if not overlayEnabled then
    return false
  end
  if cfg("respect_desktop_widgets", true) == true and not isDesktopWidgetsEnabled() then
    return false
  end
  return true
end

local function syncOverlayLayer()
  if not noctalia.layer then return end
  if isOverlayVisible() then
    if type(noctalia.layer.show) == "function" then
      pcall(function() noctalia.layer.show(OVERLAY_LAYER) end)
    end
  else
    if type(noctalia.layer.hide) == "function" then
      pcall(function() noctalia.layer.hide(OVERLAY_LAYER) end)
    end
  end
end

local function publishPresets()
  local dwEnabled = isDesktopWidgetsEnabled()
  local respectDw = cfg("respect_desktop_widgets", true) == true
  local overlayVisible = overlayEnabled and (not respectDw or dwEnabled)
  local showSeconds = cfg("show_seconds", false) == true
  local use24h = cfg("use_24h", true) ~= false

  if lastPublished.presetsRev ~= presetsRev then
    lastPublished.presetsRev = presetsRev
    noctalia.state.set("wm.customPresets", customPresets)
  end
  if lastPublished.activePreset ~= activePresetId then
    lastPublished.activePreset = activePresetId
    noctalia.state.set("wm.activePreset", activePresetId)
  end
  if lastPublished.overlayEnabled ~= overlayEnabled then
    lastPublished.overlayEnabled = overlayEnabled
    noctalia.state.set("wm.overlayEnabled", overlayEnabled)
  end
  if lastPublished.desktopWidgetsEnabled ~= dwEnabled then
    lastPublished.desktopWidgetsEnabled = dwEnabled
    noctalia.state.set("wm.desktopWidgetsEnabled", dwEnabled)
  end
  if lastPublished.respectDesktopWidgets ~= respectDw then
    lastPublished.respectDesktopWidgets = respectDw
    noctalia.state.set("wm.respectDesktopWidgets", respectDw)
  end
  if lastPublished.overlayVisible ~= overlayVisible then
    lastPublished.overlayVisible = overlayVisible
    noctalia.state.set("wm.overlayVisible", overlayVisible)
  end
  if lastPublished.showSeconds ~= showSeconds or lastPublished.use24h ~= use24h then
    lastPublished.showSeconds = showSeconds
    lastPublished.use24h = use24h
    noctalia.state.set("wm.opts", {
      showSeconds = showSeconds,
      use24h = use24h,
    })
  end
end

local function collectSnapshot()
  local info = getStaticInfo()
  local stats = nil
  if type(noctalia.systemStats) == "function" then
    local ok, res = pcall(function() return noctalia.systemStats() end)
    if ok and type(res) == "table" then stats = res end
  end

  local outputs = {}
  if type(noctalia.outputs) == "function" then
    local ok, res = pcall(function() return noctalia.outputs() end)
    if ok and type(res) == "table" then outputs = res end
  end

  local focusedOutput = ""
  if type(noctalia.focusedOutputName) == "function" then
    local ok, res = pcall(function() return noctalia.focusedOutputName() end)
    if ok and type(res) == "string" then focusedOutput = res end
  end

  local disk = nil
  if type(noctalia.diskStats) == "function" then
    local mount = "/"
    if type(noctalia.diskMounts) == "function" then
      local okM, mounts = pcall(function() return noctalia.diskMounts() end)
      if okM and type(mounts) == "table" and #mounts > 0 and type(mounts[1].path) == "string" then
        mount = mounts[1].path
      end
    end
    local okD, d = pcall(function() return noctalia.diskStats(mount) end)
    if okD and type(d) == "table" then
      disk = {
        mount = mount,
        usedBytes = d.usedBytes,
        freeBytes = d.freeBytes,
        availableBytes = d.availableBytes,
        totalBytes = d.totalBytes,
      }
    end
  end

  local media = nil
  if type(noctalia.mediaPlayer) == "function" then
    local okP, m = pcall(function() return noctalia.mediaPlayer() end)
    if okP and type(m) == "table" then
      media = {
        title = m.title,
        artist = m.artist,
        album = m.album,
        status = m.status,
        player = m.player or m.identity,
      }
    end
  end

  local darkMode = true
  if type(noctalia.isDarkMode) == "function" then
    local okDM, dm = pcall(function() return noctalia.isDarkMode() end)
    if okDM then darkMode = (dm == true) end
  end

  local wallPath = ""
  if focusedOutput ~= "" and type(noctalia.wallpaperPath) == "function" then
    local okW, wp = pcall(function() return noctalia.wallpaperPath(focusedOutput) end)
    if okW and type(wp) == "string" then wallPath = wp end
  end

  return {
    host = info.host,
    user = info.user,
    os = info.os,
    kernel = info.kernel,
    compositor = info.compositor,
    uptime = readUptime(),
    stats = stats,
    outputs = outputs,
    focusedOutput = focusedOutput,
    disk = disk,
    media = media,
    isDarkMode = darkMode,
    wallpaperPath = wallPath,
  }
end

local function handleCommand(cmd)
  if type(cmd) ~= "table" then return end
  local seq = tonumber(cmd.seq) or 0
  if seq <= lastHandledCmdSeq then return end
  lastHandledCmdSeq = seq

  local action = cmd.action
  if action == "setPreset" and type(cmd.id) == "string" and cmd.id ~= "" then
    activePresetId = cmd.id
    persistState()
    publishPresets()
  elseif action == "setOverlayEnabled" then
    overlayEnabled = (cmd.enabled == true)
    persistState()
    publishPresets()
    syncOverlayLayer()
  elseif action == "toggleOverlay" then
    overlayEnabled = not overlayEnabled
    persistState()
    publishPresets()
    syncOverlayLayer()
  elseif action == "savePreset" and type(cmd.preset) == "table" and type(cmd.preset.id) == "string" then
    local p = Presets.deepCopy(cmd.preset)
    p.builtin = false
    local replaced = false
    for i, existing in ipairs(customPresets) do
      if existing.id == p.id then
        customPresets[i] = p
        replaced = true
        break
      end
    end
    if not replaced then
      table.insert(customPresets, p)
    end
    if cmd.activate == true then
      activePresetId = p.id
    end
    presetsRev = presetsRev + 1
    persistState()
    publishPresets()
  elseif action == "deletePreset" and type(cmd.id) == "string" then
    for i = #customPresets, 1, -1 do
      if customPresets[i].id == cmd.id then
        table.remove(customPresets, i)
      end
    end
    if activePresetId == cmd.id then
      activePresetId = "swiss-lab"
    end
    presetsRev = presetsRev + 1
    persistState()
    publishPresets()
  elseif action == "loadFont" and type(cmd.path) == "string" then
    loadFontFromPath(cmd.path)
  end
  noctalia.state.set("wm.lastCmdSeq", lastHandledCmdSeq)
end

local initialized = false
local function ensureInit()
  if initialized then return end
  initialized = true
  lastHandledCmdSeq = tonumber(noctalia.state.get("wm.lastCmdSeq")) or 0
  local saved = Storage.load()
  customPresets = saved.customPresets or {}
  if type(saved.activePreset) == "string" and saved.activePreset ~= "" then
    activePresetId = saved.activePreset
  else
    activePresetId = cfg("active_preset", "swiss-lab")
  end
  if type(saved.overlayEnabled) == "boolean" then
    overlayEnabled = saved.overlayEnabled
  else
    overlayEnabled = (cfg("overlay_enabled", true) == true)
  end
  presetsRev = presetsRev + 1
  publishPresets()
  syncOverlayLayer()
end

local function processCommands()
  local pendingQueue = noctalia.state.get("wm.commandQueue")
  if type(pendingQueue) == "table" and #pendingQueue > 0 then
    for _, cmd in ipairs(pendingQueue) do
      handleCommand(cmd)
    end
  else
    local pendingCmd = noctalia.state.get("wm.command")
    if pendingCmd ~= nil then
      handleCommand(pendingCmd)
    end
  end
end

function update()
  ensureInit()

  local gpuEnabled = cfg("gpu_monitoring", false) == true
  if type(noctalia.setGpuMonitoring) == "function" then
    pcall(function() noctalia.setGpuMonitoring(gpuEnabled) end)
  end

  local showSeconds = cfg("show_seconds", false) == true
  local refreshMs = tonumber(cfg("refresh_ms", 2000)) or 2000
  refreshMs = math.max(500, math.min(10000, refreshMs))
  if showSeconds and refreshMs > 1000 then
    refreshMs = 1000
  end
  if type(noctalia.setUpdateInterval) == "function" then
    noctalia.setUpdateInterval(refreshMs)
  end

  processCommands()
  syncCustomFont()
  publishPresets()
  noctalia.state.set("wm.snapshot", collectSnapshot())
  syncOverlayLayer()
end

if noctalia.state and type(noctalia.state.watch) == "function" then
  noctalia.state.watch("wm.commandQueue", function()
    ensureInit()
    processCommands()
  end)
  noctalia.state.watch("wm.command", function()
    ensureInit()
    processCommands()
  end)
end
