--!nonstrict

local shared = require("./vanish_shared.luau")

local cfg = shared.readConfig()
local prefs = shared.loadPrefs()
local showGuide = false
local startingUp = false
local startupStartedAt = 0
local customExcuseDraft = ""
local inputRev = 0
local bgPickerRunning = false

local state = noctalia.state.get("vanish_cam_state") or shared.readState(cfg, prefs, false)

local render

local function capChars(str, maxLen)
  if type(str) ~= "string" then
    return ""
  end
  if utf8 and utf8.len then
    local len = utf8.len(str)
    if len and len > maxLen then
      local bytePos = utf8.offset(str, maxLen + 1)
      if bytePos then
        return string.sub(str, 1, bytePos - 1)
      end
    end
    return str
  end
  return string.sub(str, 1, maxLen)
end

local function syncFromDisk()
  cfg = shared.readConfig()
  prefs = shared.loadPrefs()
  if startingUp and (os.time() - startupStartedAt) >= 6 then
    startingUp = false
  end
  state = shared.readState(cfg, prefs, startingUp)
  if state.camRunning then
    startingUp = false
  end
  shared.publishState(state)
  render()
end

local function runAndSync(args)
  shared.runCli(cfg, args, function()
    syncFromDisk()
  end)
end

local function launchBg(targetMode)
  startingUp = true
  startupStartedAt = os.time()
  state.startingUp = true
  if targetMode and targetMode ~= "" then
    state.camMode = targetMode
  end
  shared.publishState(state)
  render()
  shared.runCli(cfg, shared.buildBgArgs(cfg, prefs, targetMode), function()
    syncFromDisk()
  end)
end

local function togglePower()
  if state.camRunning then
    startingUp = false
    runAndSync({ "stop" })
  else
    launchBg(state.camMode or cfg.defaultMode)
  end
end

local function triggerAction()
  if not state.camRunning then
    launchBg(state.camMode or cfg.defaultMode)
  else
    runAndSync({ "action" })
  end
end

local function toggleMirror()
  local nextVal = not (state.mirrorCam == true)
  prefs.mirrorCam = nextVal
  shared.savePrefs(prefs)
  state.mirrorCam = nextVal
  shared.publishState(state)
  render()
  if state.camRunning then
    runAndSync({ "mirror", nextVal and "on" or "off" })
  end
end

local function switchMode(newMode)
  prefs.selectedMode = newMode
  prefs.selectedModeBase = cfg.defaultMode or "snap"
  shared.savePrefs(prefs)
  state.camMode = newMode
  shared.publishState(state)
  render()
  if state.camRunning then
    runAndSync({ "mode", newMode })
  else
    launchBg(newMode)
  end
end

local function setExcuse(text)
  local cleaned = capChars(noctalia.string.trim(text or ""), 22)
  if cleaned == "" then
    return
  end
  local upper = string.upper(cleaned)
  prefs.customSnapMessage = upper
  shared.savePrefs(prefs)
  state.snapMessage = upper
  shared.publishState(state)
  render()
  if state.camRunning then
    runAndSync({ "snap-text", upper })
  end
end

local function submitCustomExcuse()
  local trimmed = capChars(noctalia.string.trim(customExcuseDraft or ""), 22)
  if trimmed == "" then
    return
  end
  customExcuseDraft = ""
  inputRev += 1
  setExcuse(trimmed)
end

local function setVirtualBg(spec)
  local cleaned = noctalia.string.trim(spec or "")
  local nextVal = (cleaned == "" or cleaned == "off" or cleaned == "none") and "" or cleaned
  prefs.virtualBgPath = nextVal
  shared.savePrefs(prefs)
  state.virtualBg = nextVal
  shared.publishState(state)
  render()
  if state.camRunning then
    runAndSync({ "bg-image", nextVal ~= "" and nextVal or "off" })
  end
end

local function browseVirtualBg()
  if bgPickerRunning then
    return
  end
  bgPickerRunning = true
  noctalia.runAsync({
    "zenity",
    "--file-selection",
    "--title=Choose Virtual Background",
    "--file-filter=Images | *.png *.jpg *.jpeg *.webp *.bmp",
  }, function(result)
    bgPickerRunning = false
    if result and result.exitCode == 0 and type(result.stdout) == "string" then
      local picked = noctalia.string.trim(result.stdout)
      if picked ~= "" then
        setVirtualBg(picked)
      end
    end
  end)
end

local function basename(path)
  if not path or path == "" then
    return "Real Room"
  end
  local parts = string.split(path, "/")
  return parts[#parts] or path
end

local function styledPillButton(opts)
  local enabled = opts.enabled ~= false
  local fill = opts.fill or "surface"
  local color = opts.color or "on_surface"
  local hasExplicitBorder = opts.border ~= nil
  local border = hasExplicitBorder and opts.border or (fill == "surface" and "outline_variant/0.25" or nil)
  local borderWidth = opts.borderWidth ~= nil and opts.borderWidth or (border ~= nil and 1 or 0)

  return ui.row({
    key = opts.key,
    flexGrow = opts.flexGrow,
    paddingV = opts.paddingV or 7,
    paddingH = opts.paddingH or 10,
    radius = opts.radius or 8,
    fill = fill,
    border = border,
    borderWidth = borderWidth,
    opacity = enabled and 1 or 0.45,
    align = "center",
    justify = "center",
    tooltip = opts.tooltip,
    onClick = enabled and opts.onClick or nil,
  }, {
    ui.label({
      text = opts.text,
      fontSize = opts.fontSize or 11,
      fontWeight = opts.fontWeight or "medium",
      color = color,
      maxLines = 1,
    }),
  })
end

render = function()
  local running = state.camRunning == true
  local isCalibrating = running and state.camPhase == "calibrating"
  local isFrozen = running and state.camPhase == "frozen"
  local isVanished = running and shared.isVanishedPhase(state.camPhase)
  local activeModeInfo = shared.getModeInfo(state.camMode)

  local headerIcon = "video-off"
  local headerIconColor = "on_surface_variant"
  local headerBadgeFill = "surface"
  if running then
    if isVanished or isFrozen then
      headerIcon = "eye-off"
      headerIconColor = "secondary"
      headerBadgeFill = "secondary/0.22"
    else
      headerIcon = "video"
      headerIconColor = "primary"
      headerBadgeFill = "primary/0.22"
    end
  end

  local subtitleText = "Stopped (virtual cam idle)"
  local subtitleColor = "on_surface_variant"
  if not running and state.startingUp then
    subtitleText = "Starting virtual camera..."
    subtitleColor = "secondary"
  elseif running then
    subtitleColor = "primary"
    if isCalibrating then
      subtitleText = "Active: " .. string.upper(state.camMode or "snap") .. "  ·  CALIBRATING (Step out)"
    else
      subtitleText = "Active: " .. string.upper(state.camMode or "snap") .. "  ·  Phase: " .. string.upper(state.camPhase or "ready")
    end
  end

  -- 1. Header & Power Card
  local headerCard = ui.row({
    padding = 12,
    gap = 10,
    radius = 12,
    fill = "surface_container",
    align = "center",
  }, {
    ui.row({
      width = 40,
      height = 40,
      radius = 10,
      fill = headerBadgeFill,
      align = "center",
      justify = "center",
    }, {
      ui.glyph({ name = headerIcon, size = 20, color = headerIconColor }),
    }),
    ui.column({ flexGrow = 1, gap = 2 }, {
      ui.label({
        text = "VanishCam Studio",
        fontSize = 15,
        fontWeight = "bold",
        color = "on_surface",
        maxLines = 1,
      }),
      ui.label({
        text = subtitleText,
        fontSize = 11,
        color = subtitleColor,
        maxLines = 1,
      }),
    }),
    ui.row({
      key = "btn-guide",
      width = 30,
      height = 30,
      radius = 999,
      fill = showGuide and "primary" or "surface",
      border = showGuide and nil or "outline_variant/0.25",
      borderWidth = showGuide and 0 or 1,
      align = "center",
      justify = "center",
      tooltip = showGuide and "Hide Gesture Guide" or "Gesture Guide",
      onClick = function()
        showGuide = not showGuide
        render()
      end,
    }, {
      ui.glyph({
        name = "question-mark",
        size = 15,
        color = showGuide and "on_primary" or "on_surface",
      }),
    }),
    ui.row({
      key = "btn-settings",
      width = 30,
      height = 30,
      radius = 999,
      fill = "surface",
      border = "outline_variant/0.25",
      borderWidth = 1,
      align = "center",
      justify = "center",
      tooltip = "Plugin Settings",
      onClick = function()
        noctalia.openSettings()
      end,
    }, {
      ui.glyph({ name = "settings", size = 15, color = "on_surface_variant" }),
    }),
    styledPillButton({
      key = "btn-power",
      text = running and "Stop" or "Start",
      fill = running and "error" or "primary",
      color = running and "on_error" or "on_primary",
      fontWeight = "bold",
      paddingV = 7,
      paddingH = 14,
      radius = 10,
      onClick = togglePower,
    }),
  })

  local cards = { headerCard }

  -- 1b. Collapsible Gesture Guide
  if showGuide then
    local guideRows = {
      ui.row({ align = "center" }, {
        ui.label({ text = "Gesture Guide", fontSize = 12, fontWeight = "bold", color = "on_surface" }),
        ui.spacer({ flexGrow = 1 }),
        ui.label({ text = activeModeInfo.label, fontSize = 11, fontWeight = "bold", color = "primary" }),
      }),
    }
    for _, m in ipairs(shared.MODES) do
      local isActive = (m.id == state.camMode)
      table.insert(guideRows, ui.row({
        key = "guide-" .. m.id,
        paddingV = 5,
        paddingH = 8,
        gap = 6,
        radius = 8,
        fill = isActive and "primary/0.16" or "surface",
        border = isActive and "primary/0.45" or nil,
        borderWidth = isActive and 1 or 0,
        align = "center",
      }, {
        ui.label({
          text = m.label,
          width = 90,
          fontSize = 11,
          fontWeight = isActive and "bold" or "medium",
          color = isActive and "primary" or "on_surface",
          maxLines = 1,
        }),
        ui.label({
          text = m.vanishHint,
          flexGrow = 1,
          fontSize = 10,
          color = "on_surface_variant",
          maxLines = 1,
        }),
        ui.label({
          text = "↺ " .. m.reappearHint,
          width = 108,
          fontSize = 10,
          color = isActive and "secondary" or "on_surface_variant",
          textAlign = "end",
          maxLines = 1,
        }),
      }))
    end
    table.insert(cards, ui.column({
      padding = 12,
      gap = 6,
      radius = 12,
      fill = "surface_container",
      align = "stretch",
    }, guideRows))
  end

  -- 2. Primary Meeting Controls Card
  local primaryText = "Start & Ready Camera"
  if not running and state.startingUp then
    primaryText = "Starting camera..."
  elseif running then
    if isCalibrating then
      primaryText = "Capturing Empty Room... Step Out"
    elseif isVanished or isFrozen then
      primaryText = "Reappear Smoothly Now (R)"
    else
      primaryText = "Vanish Now (V)"
    end
  end

  local primaryFill = "surface"
  local primaryColor = "on_surface"
  if running then
    if isVanished or isFrozen then
      primaryFill = "secondary"
      primaryColor = "on_secondary"
    else
      primaryFill = "primary"
      primaryColor = "on_primary"
    end
  end

  local controlsCard = ui.column({
    padding = 12,
    gap = 8,
    radius = 12,
    fill = "surface_container",
    align = "stretch",
  }, {
    styledPillButton({
      key = "btn-primary-action",
      text = primaryText,
      fill = primaryFill,
      color = primaryColor,
      fontSize = 12,
      fontWeight = "bold",
      paddingV = 9,
      radius = 9,
      enabled = (not state.startingUp) or running,
      onClick = triggerAction,
    }),
    ui.row({ gap = 6, align = "stretch" }, {
      styledPillButton({
        key = "btn-freeze",
        text = isFrozen and "Unfreeze Frame (Z)" or "Freeze Frame (Z)",
        fill = isFrozen and "secondary/0.28" or "surface",
        color = isFrozen and "secondary" or "on_surface",
        flexGrow = 1,
        enabled = running,
        onClick = function()
          runAndSync({ "freeze" })
        end,
      }),
      styledPillButton({
        key = "btn-blur",
        text = state.blurBg and "Blur Room: ON (W)" or "Blur Room: OFF (W)",
        fill = state.blurBg and "primary/0.25" or "surface",
        color = state.blurBg and "primary" or "on_surface",
        flexGrow = 1,
        enabled = running,
        onClick = function()
          runAndSync({ "blur" })
        end,
      }),
    }),
    ui.row({ gap = 6, align = "stretch" }, {
      styledPillButton({
        key = "btn-echo",
        text = state.ghostEcho and "Ghost Echo: ON (E)" or "Ghost Echo: OFF (E)",
        fill = state.ghostEcho and "primary/0.25" or "surface",
        color = state.ghostEcho and "primary" or "on_surface",
        flexGrow = 1,
        enabled = running,
        onClick = function()
          runAndSync({ "echo" })
        end,
      }),
      styledPillButton({
        key = "btn-pause",
        text = state.gesturesPaused and "Resume Gestures (G)" or "Pause Gestures (G)",
        fill = state.gesturesPaused and "error/0.25" or "surface",
        color = state.gesturesPaused and "error" or "on_surface",
        flexGrow = 1,
        enabled = running,
        onClick = function()
          runAndSync({ "pause" })
        end,
      }),
    }),
    ui.row({ gap = 6, align = "stretch" }, {
      styledPillButton({
        key = "btn-preview",
        text = state.previewVisible and "Hide Preview (P)" or "Show Preview (P)",
        fill = (running and state.previewVisible) and "secondary/0.22" or "surface",
        color = (running and state.previewVisible) and "secondary" or "on_surface",
        flexGrow = 1,
        enabled = running,
        onClick = function()
          runAndSync({ "preview" })
        end,
      }),
      styledPillButton({
        key = "btn-mirror",
        text = state.mirrorCam and "Mirror: ON (M)" or "Mirror: OFF (M)",
        fill = state.mirrorCam and "primary/0.25" or "surface",
        color = state.mirrorCam and "primary" or "on_surface",
        flexGrow = 1,
        enabled = true,
        onClick = toggleMirror,
      }),
    }),
  })
  table.insert(cards, controlsCard)

  -- 3. Live Effect Mode Switcher (3x2 grid)
  local modeRow1 = {}
  local modeRow2 = {}
  for idx, m in ipairs(shared.MODES) do
    local isSelected = (state.camMode == m.id)
    local btn = styledPillButton({
      key = "mode-" .. m.id,
      text = m.label,
      fill = isSelected and "primary" or "surface",
      color = isSelected and "on_primary" or "on_surface",
      fontWeight = isSelected and "bold" or "medium",
      flexGrow = 1,
      onClick = function()
        switchMode(m.id)
      end,
    })
    if idx <= 3 then
      table.insert(modeRow1, btn)
    else
      table.insert(modeRow2, btn)
    end
  end

  local modeCard = ui.column({
    padding = 12,
    gap = 8,
    radius = 12,
    fill = "surface_container",
    align = "stretch",
  }, {
    ui.label({
      text = "Effect Mode (Live Hot-Swap)",
      fontSize = 12,
      fontWeight = "bold",
      color = "on_surface",
    }),
    ui.row({ gap = 6, align = "stretch" }, modeRow1),
    ui.row({ gap = 6, align = "stretch" }, modeRow2),
  })
  table.insert(cards, modeCard)

  -- 4. Snap Void Particle Excuse Card
  local excuseRow1 = {}
  local excuseRow2 = {}
  for idx, exc in ipairs(shared.EXCUSES) do
    local isSelected = (state.snapMessage == exc)
    local btn = styledPillButton({
      key = "excuse-" .. tostring(idx),
      text = exc,
      fill = isSelected and "primary/0.25" or "surface",
      color = isSelected and "primary" or "on_surface",
      fontSize = 10,
      fontWeight = isSelected and "bold" or "medium",
      paddingH = 6,
      flexGrow = 1,
      onClick = function()
        setExcuse(exc)
      end,
    })
    if idx <= 3 then
      table.insert(excuseRow1, btn)
    else
      table.insert(excuseRow2, btn)
    end
  end
  table.insert(excuseRow2, styledPillButton({
    key = "excuse-next",
    text = "Cycle Next (T)",
    fill = "surface",
    color = "secondary",
    fontSize = 10,
    fontWeight = "medium",
    paddingH = 6,
    flexGrow = 1,
    onClick = function()
      if running then
        runAndSync({ "next-text" })
      end
    end,
  }))

  local snapCard = ui.column({
    padding = 12,
    gap = 8,
    radius = 12,
    fill = "surface_container",
    align = "stretch",
  }, {
    ui.row({ align = "center" }, {
      ui.label({ text = "Snap Void Particle Excuse", fontSize = 12, fontWeight = "bold", color = "on_surface" }),
      ui.spacer({ flexGrow = 1 }),
      ui.label({
        text = state.snapMessage or "BRB...",
        fontSize = 11,
        fontWeight = "bold",
        color = "primary",
        maxLines = 1,
      }),
    }),
    ui.row({ gap = 6, align = "center" }, {
      ui.input({
        key = "excuse-input-" .. tostring(inputRev),
        value = customExcuseDraft,
        placeholder = "",
        controlSize = "sm",
        flexGrow = 1,
        onChange = function(v)
          customExcuseDraft = capChars(tostring(v or ""), 22)
        end,
        onSubmit = submitCustomExcuse,
      }),
      styledPillButton({
        key = "btn-excuse-set",
        text = "Set",
        fill = "primary",
        color = "on_primary",
        fontWeight = "bold",
        paddingV = 7,
        paddingH = 14,
        onClick = submitCustomExcuse,
      }),
    }),
    ui.row({ gap = 6, align = "stretch" }, excuseRow1),
    ui.row({ gap = 6, align = "stretch" }, excuseRow2),
  })
  table.insert(cards, snapCard)

  -- 5. Virtual Background & Room Calibration Card
  local vbgButtons = {}
  for _, preset in ipairs(shared.VBG_PRESETS) do
    local active = ((state.virtualBg or "") == preset.id)
    table.insert(vbgButtons, styledPillButton({
      key = "vbg-" .. (preset.id ~= "" and preset.id or "real"),
      text = preset.label,
      fill = active and "primary" or "surface",
      color = active and "on_primary" or "on_surface",
      fontSize = 10,
      fontWeight = active and "bold" or "medium",
      paddingH = 6,
      flexGrow = (preset.id == "") and 1.35 or 1,
      onClick = function()
        setVirtualBg(preset.id)
      end,
    }))
  end
  local isCustomPath = (state.virtualBg ~= nil and string.find(state.virtualBg, "/", 1, true) ~= nil)
  table.insert(vbgButtons, styledPillButton({
    key = "vbg-browse",
    text = "Browse",
    fill = isCustomPath and "secondary" or "surface",
    color = isCustomPath and "on_secondary" or "on_surface",
    fontSize = 10,
    fontWeight = isCustomPath and "bold" or "medium",
    paddingH = 8,
    onClick = browseVirtualBg,
  }))

  local vbgCard = ui.column({
    padding = 12,
    gap = 8,
    radius = 12,
    fill = "surface_container",
    align = "stretch",
  }, {
    ui.row({ align = "center" }, {
      ui.label({ text = "Virtual Background", fontSize = 12, fontWeight = "bold", color = "on_surface" }),
      ui.spacer({ flexGrow = 1 }),
      ui.label({
        text = basename(state.virtualBg),
        fontSize = 11,
        fontWeight = "bold",
        color = (state.virtualBg and state.virtualBg ~= "") and "primary" or "on_surface_variant",
        maxLines = 1,
      }),
    }),
    ui.row({ gap = 6, align = "stretch" }, vbgButtons),
    ui.row({ gap = 6, align = "stretch" }, {
      styledPillButton({
        key = "btn-load-bg",
        text = "Load Saved Room (B)",
        fill = "surface",
        color = "on_surface",
        flexGrow = 1,
        enabled = running,
        onClick = function()
          runAndSync({ "load-bg" })
        end,
      }),
      styledPillButton({
        key = "btn-recapture",
        text = "Recapture Room (7s)",
        fill = "surface",
        color = "on_surface",
        flexGrow = 1,
        enabled = running,
        onClick = function()
          runAndSync({ "recapture" })
        end,
      }),
    }),
  })
  table.insert(cards, vbgCard)

  panel.render(ui.column({
    padding = 12,
    gap = 10,
    align = "stretch",
  }, cards))
end

noctalia.state.watch("vanish_cam_state", function(value)
  if type(value) == "table" then
    state = value
    if value.camRunning then
      startingUp = false
    end
    render()
  end
end)

function onOpen()
  syncFromDisk()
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
  syncFromDisk()
end

render()
