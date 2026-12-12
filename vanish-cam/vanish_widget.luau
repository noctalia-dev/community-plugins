--!nonstrict

local shared = require("./vanish_shared.luau")

local cfg = shared.readConfig()
local prefs = shared.loadPrefs()
local startingUp = false
local startupStartedAt = 0
local currentInterval = 2500
local state = shared.readState(cfg, prefs, false)

local function setPollInterval(ms)
  if currentInterval ~= ms then
    currentInterval = ms
    noctalia.setUpdateInterval(ms)
  end
end

local function renderWidget()
  local running = state.camRunning == true
  local isFrozen = running and state.camPhase == "frozen"
  local isVanished = running and shared.isVanishedPhase(state.camPhase)
  local isCalibrating = running and state.camPhase == "calibrating"
  local paused = running and state.gesturesPaused == true

  if barWidget.setVisible ~= nil then
    barWidget.setVisible(not cfg.hideWhenOff or running)
  end

  local statusIcon = "video-off"
  if running then
    if isFrozen then
      statusIcon = "snowflake"
    elseif isVanished then
      statusIcon = "eye-off"
    elseif paused then
      statusIcon = "player-pause"
    else
      statusIcon = "video"
    end
  end

  local statusColor = "on_surface_variant"
  if running then
    if isFrozen or isVanished then
      statusColor = "secondary"
    elseif paused then
      statusColor = "error"
    else
      statusColor = "primary"
    end
  end

  local statusLabel = "OFF"
  if running then
    if isCalibrating then
      statusLabel = "CALIB"
    elseif isFrozen then
      statusLabel = "FROZEN"
    elseif isVanished then
      statusLabel = "VANISHED"
    elseif paused then
      statusLabel = "PAUSED"
    else
      statusLabel = string.upper(state.camMode or "SNAP")
    end
  end

  local children = {
    ui.glyph({
      name = statusIcon,
      size = 16,
      color = statusColor,
    }),
  }

  local vertical = barWidget.isVertical ~= nil and barWidget.isVertical()
  local showText = not vertical and not cfg.compactBar and running
  if showText then
    table.insert(children, ui.label({
      text = statusLabel,
      fontSize = 11,
      fontWeight = "bold",
      color = statusColor,
    }))
  end

  local container = vertical and ui.column or ui.row
  barWidget.render(container({
    gap = 5,
    align = "center",
    radius = 10,
    paddingH = showText and 7 or 4,
    paddingV = 2,
    fill = (isVanished or isFrozen) and "secondary/0.18" or nil,
    border = running and statusColor or nil,
    borderWidth = running and 1 or 0,
  }, children))

  if barWidget.setTooltip ~= nil then
    local tip = running
      and ("VanishCam · " .. string.upper(state.camMode or "snap") .. " (" .. string.upper(state.camPhase or "ready") .. ")\nLeft click: Studio panel · Middle click: Vanish/Reappear · Right click: Quick menu")
      or "VanishCam · Stopped (virtual cam idle)\nLeft click: Studio panel · Middle click: Start · Right click: Quick menu"
    barWidget.setTooltip(tip)
  end
end

local function refresh()
  prefs = shared.loadPrefs()
  if startingUp and (os.time() - startupStartedAt) >= 6 then
    startingUp = false
  end
  state = shared.readState(cfg, prefs, startingUp)
  if state.camRunning then
    startingUp = false
  end
  setPollInterval((state.camRunning or startingUp) and 850 or 2500)
  shared.publishState(state)
  renderWidget()
end

local function launchBg(targetMode)
  startingUp = true
  startupStartedAt = os.time()
  setPollInterval(850)
  state.startingUp = true
  shared.publishState(state)
  renderWidget()
  shared.runCli(cfg, shared.buildBgArgs(cfg, prefs, targetMode), function()
    refresh()
  end)
end

local function togglePower()
  if state.camRunning then
    startingUp = false
    shared.runCli(cfg, { "stop" }, function()
      refresh()
    end)
  else
    launchBg(cfg.defaultMode)
  end
end

local function triggerAction()
  if not state.camRunning then
    launchBg(cfg.defaultMode)
  else
    shared.runCli(cfg, { "action" }, function()
      refresh()
    end)
  end
end

noctalia.state.watch("vanish_cam_state", function(value)
  if type(value) == "table" then
    state = value
    if value.startingUp then
      startingUp = true
      startupStartedAt = os.time()
      setPollInterval(850)
    elseif value.camRunning then
      startingUp = false
      setPollInterval(850)
    end
    renderWidget()
  end
end)

function update()
  refresh()
end

function onClick()
  noctalia.togglePanel("mhdomer/vanish-cam:panel")
end

function onMiddleClick()
  triggerAction()
end

function onRightClick()
  noctalia.togglePanel("mhdomer/vanish-cam:menu")
end

function onConfigChanged()
  local oldDefault = cfg.defaultMode
  cfg = shared.readConfig()
  if cfg.defaultMode ~= oldDefault then
    prefs = shared.loadPrefs()
    prefs.selectedMode = ""
    prefs.selectedModeBase = ""
    shared.savePrefs(prefs)
  end
  refresh()
end

function onIpc(event, payload)
  refresh()

  if event == "toggle" then
    togglePower()
  elseif event == "action" then
    triggerAction()
  elseif event == "freeze" and state.camRunning then
    shared.runCli(cfg, { "freeze" }, refresh)
  elseif event == "blur" and state.camRunning then
    shared.runCli(cfg, { "blur" }, refresh)
  elseif event == "echo" and state.camRunning then
    shared.runCli(cfg, { "echo" }, refresh)
  elseif event == "pause" and state.camRunning then
    shared.runCli(cfg, { "pause" }, refresh)
  elseif event == "preview" and state.camRunning then
    shared.runCli(cfg, { "preview" }, refresh)
  elseif event == "mirror" then
    prefs.mirrorCam = not (prefs.mirrorCam ~= false)
    shared.savePrefs(prefs)
    if state.camRunning then
      shared.runCli(cfg, { "mirror", prefs.mirrorCam and "on" or "off" }, refresh)
    else
      refresh()
    end
  elseif event == "mode" and type(payload) == "string" and payload ~= "" then
    prefs.selectedMode = payload
    prefs.selectedModeBase = cfg.defaultMode or "snap"
    shared.savePrefs(prefs)
    if state.camRunning then
      shared.runCli(cfg, { "mode", payload }, refresh)
    else
      launchBg(payload)
    end
  elseif event == "bg" and type(payload) == "string" then
    local cleaned = noctalia.string.trim(payload)
    local nextVal = (cleaned == "" or cleaned == "off" or cleaned == "none") and "" or cleaned
    prefs.virtualBgPath = nextVal
    shared.savePrefs(prefs)
    if state.camRunning then
      shared.runCli(cfg, { "bg-image", nextVal ~= "" and nextVal or "off" }, refresh)
    else
      refresh()
    end
  end
end

noctalia.setUpdateInterval(currentInterval)
refresh()
