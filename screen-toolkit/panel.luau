--!nonstrict
-- Screen Toolkit — main [[panel]].
--
-- Thin client for the toolkit. Two layouts are provided, selected by the
-- "panel-mode" plugin setting:
--   * standard — the default dense grid grouped into tinted sections
--   * legacy   — recreates the Noctalia-v4 layout
-- The panel entry to open (and thus its host-owned size) is chosen by the
-- bar [[widget]] / control-center [[shortcut]] from the same setting.
-- It only dispatches actions to the [[service]] through the "command"
-- state channel. Capture tools close the panel first so the capture never
-- includes it.

local activeView = "main"
local recordAudioOut = (noctalia.getConfig("record-audio-out") == true)
local recordAudioIn = false
local hoveredAudioIn = false
local hoveredAudioOut = false
local hoveredBack = false

local timerMinutes = 0
local timerSeconds = 5
local timerEndsAt = noctalia.state.get("timerEndsAt")
local timerDuration = noctalia.state.get("timerDuration")
local timerField = "seconds"
local timerHovered = nil

local panelOpen = false
local recording = noctalia.state.get("recording") == true
local hoveredTool = nil
local focusedTool local focusedIndex = 0
local hoveredClose = false
local hoveredStop = false
local render

-- Forward declarations: runTool / getActiveItems are compiled before these
-- helpers are defined, and a local declared after a function that calls it
-- binds globally (nil) instead. Declare the names up top, assign below.
local updateFocusedTool
local timerActiveItems
local timerRunning
local SubpanelHeader

-- ── Helpers ────────────────────────────────────────────────────────────────

local function tr(key, subst)
  if subst then return noctalia.tr(key, subst) end
  return noctalia.tr(key)
end

local function send(action, payload)
  noctalia.state.set("command", { action = action, payload = payload })
end

local function getMode()
  local mode = noctalia.getConfig("panel-mode")
  if mode == "standard" or mode == "legacy" then return mode end
  return "standard"
end

-- Capture tools must not see the panel in the frame, so close it first.
-- `timer` switches to the built-in timer view instead of capturing.
local CAPTURE_ACTIONS = {
  colorPicker = true, ocr = true, qr = true, palette = true, lens = true, measure = true,
  annotate = true, annotateFullscreen = true, annotateWindow = true,
  record = true, recordMp4 = true, recordFullscreen = true, recordFullscreenMp4 = true,
}

local function runTool(action)
  if action == "timer" then
    activeView = "timer"
    timerField = "seconds"
    timerHovered = nil
    focusedIndex = 0
    updateFocusedTool()
    render()
    return
  end
  if action == "record" or action == "recordFullscreen" then noctalia.state.set("recordFormat", "gif")
  elseif action == "recordMp4" or action == "recordFullscreenMp4" then noctalia.state.set("recordFormat", "mp4") end
  if CAPTURE_ACTIONS[action] then panel.close() end
  send(action)
end

local RECORD_THUMB = "/tmp/screen-toolkit-record-thumb.png"
local lastCapturePath, lastRecordPath, lastThumbPath = nil, nil, nil

local function refreshPreview()
  local annotateResult = noctalia.state.get("annotateResult")
  local recordPath = noctalia.state.get("recordPath")
  local recordThumb = noctalia.state.get("recordThumb")
  if annotateResult and type(annotateResult) == "table" and annotateResult.capturePath and annotateResult.capturePath ~= "" then
    lastCapturePath = annotateResult.capturePath
  end
  if recordPath and type(recordPath) == "string" and recordPath ~= "" then lastRecordPath = recordPath end
  if type(recordThumb) == "string" and recordThumb ~= "" then lastThumbPath = recordThumb end
end

-- ── Tool data ──────────────────────────────────────────────────────────────
 
-- For Compact-mode layout
local TOOLS = {
  { action = "colorPicker", label_key = "tools.colorpicker", glyph = "palette" },
  { action = "ocr", label_key = "tools.ocr", glyph = "scan" },
  { action = "qr", label_key = "tools.qr", glyph = "qrcode" },
  { action = "palette", label_key = "tools.palette", glyph = "color-swatch" },
  { action = "lens", label_key = "tools.lens", glyph = "search" },
  { action = "measure", label_key = "tools.measure", glyph = "ruler" },
}

local ANNOTATE_TOOLS = {
  { action = "annotate", label_key = "tools.annotate", glyph = "pencil" },
  { action = "annotateFullscreen", label_key = "tools.annotate_fullscreen", glyph = "maximize" },
  { action = "annotateWindow", label_key = "tools.annotate_window", glyph = "window" },
  { action = "timer", label_key = "tools.timer", glyph = "hourglass" },
}

local RECORD_TOOLS = {
  { action = "record", label_key = "tools.record_gif", glyph = "gif" },
  { action = "recordMp4", label_key = "tools.record_mp4", glyph = "video" },
  { action = "recordFullscreen", label_key = "tools.record_fullscreen_gif", glyph = "gif" },
  { action = "recordFullscreenMp4", label_key = "tools.record_fullscreen_mp4", glyph = "video" },
}

 -- For Legacy-mode layout
local TOOLS_LEGACY = {
  { id = "colorPicker", action = "colorPicker", label_key = "tools.colorpicker", glyph = "palette" },
  { id = "palette",  action = "palette", label_key = "tools.palette", glyph = "color-swatch" },
  { id = "ocr", action = "ocr", label_key = "tools.ocr", glyph = "scan" },
  { id = "qr", action = "qr", label_key = "tools.qr", glyph = "qrcode" },
  { id = "annotate", action = "view_annotate", label_key = "tools.annotate", glyph = "pencil" },
  { id = "record", action = "view_record", label_key = "tools.record", glyph = "video" },
  { id = "measure", action = "measure", label_key = "tools.measure", glyph = "ruler" },
  { id = "lens", action = "lens", label_key = "tools.lens", glyph = "search" },
  { id = "timer", action = "timer", label_key = "tools.timer", glyph = "hourglass" },
}

-- ── Keyboard Navigation State & Helpers ────────────────────────────────────

local function getActiveItems()
  local mode = getMode()
  if mode == "standard" then
    if activeView == "timer" then return timerActiveItems() end
    local list = {}
    for _, t in ipairs(TOOLS) do table.insert(list, { type = "tool", action = t.action }) end
    for _, t in ipairs(ANNOTATE_TOOLS) do table.insert(list, { type = "tool", action = t.action }) end
    for _, t in ipairs(RECORD_TOOLS) do table.insert(list, { type = "tool", action = t.action }) end
    return list
  else
    if activeView == "timer" then return timerActiveItems() end
    if activeView == "annotate" then
      local list = { { type = "back" } }
      for _, t in ipairs(ANNOTATE_TOOLS) do table.insert(list, { type = "tool", action = t.action }) end
      table.insert(list, { type = "preview_screenshot" })
      return list
    elseif activeView == "record" then
      local list = { { type = "back" } }
      for _, t in ipairs(RECORD_TOOLS) do table.insert(list, { type = "tool", action = t.action }) end
      table.insert(list, { type = "sysAudio" })
      table.insert(list, { type = "micAudio" })
      if recording then table.insert(list, { type = "stopBtn" }) end
      table.insert(list, { type = "preview_recording" })
      return list
    else
      local list = {}
      for _, t in ipairs(TOOLS_LEGACY) do table.insert(list, { type = "legacy_tile", item = t }) end
      return list
    end
  end
end

updateFocusedTool = function()
  local items = getActiveItems()
  if #items == 0 or focusedIndex == 0 or focusedIndex == nil then
    focusedTool = nil
    return
  end
  if focusedIndex > #items then focusedIndex = #items end
  if focusedIndex < 1 then focusedIndex = 1 end
  local cur = items[focusedIndex]
  if cur then
    if cur.type == "tool" then focusedTool = cur.action
    elseif cur.type == "legacy_tile" then focusedTool = cur.item.id
    else focusedTool = cur.type end
  else
    focusedTool = nil
  end
end

-- Delayed screenshot (timer view). The countdown itself is owned by the
-- service (timerEndsAt / timerDuration state, so it keeps running after
-- this panel closes); this just picks the delay and shows progress.
local function timerClamp(value, max)
  value = math.floor(tonumber(value) or 0)
  if value < 0 then value = 0 end
  if value > max then value = max end
  return value
end

timerRunning = function()
  return type(timerEndsAt) == "number" and type(timerDuration) == "number"
    and timerDuration > 0 and timerEndsAt > os.time()
end

local function timerTotal()
  return timerMinutes * 60 + timerSeconds
end

local function timerRemaining()
  if not timerRunning() then return 0 end
  local left = timerEndsAt - os.time()
  if left < 0 then left = 0 end
  return left
end

local function timerProgress()
  if not timerRunning() then return 0 end
  local p = timerRemaining() / timerDuration
  if p < 0 then p = 0 end
  if p > 1 then p = 1 end
  return p
end

local function timerFmtClock(total)
  total = math.floor(tonumber(total) or 0)
  if total < 0 then total = 0 end
  return string.format("%d:%02d", math.floor(total / 60), total % 60)
end

local function timerBump(field, delta)
  if field == "minutes" then
    timerMinutes = timerClamp(timerMinutes + delta, 99)
  else
    timerSeconds = timerClamp(timerSeconds + delta, 59)
  end
end

local function timerStart()
  local total = timerTotal()
  if total <= 0 then return end
  timerField = "cancel"
  focusedIndex = 1
  updateFocusedTool()
  send("timerStart", { seconds = total })
  -- Close immediately: the user sets the screen up and watches the bar
  -- countdown. Leaving this panel open would block the frame (and land
  -- in the screenshot — it must never be visible at zero).
  panel.close()
end

local function timerCancel()
  send("timerCancel")
  timerEndsAt, timerDuration = nil, nil
  timerField = "seconds"
  focusedIndex = 0
  updateFocusedTool()
  render()
end

timerActiveItems = function()
  local list = { { type = "back" } }
  if timerRunning() then
    table.insert(list, { type = "timerCancel" })
  else
    table.insert(list, { type = "timerMinutes" })
    table.insert(list, { type = "timerSeconds" })
    table.insert(list, { type = "timerStart" })
  end
  return list
end

local function timerPresetButton(secs)
  local active = timerTotal() == secs
  local hot = (timerHovered == "preset-" .. secs) or active
  return ui.button({
    key = "timer-preset-" .. secs,
    text = timerFmtClock(secs),
    variant = active and "primary" or (hot and "primary" or "ghost"),
    controlSize = "sm",
    width = 56,
    onClick = function()
      timerMinutes = math.floor(secs / 60)
      timerSeconds = secs % 60
      render()
    end,
    onHover = function(state)
      timerHovered = (state == "true") and ("preset-" .. secs) or nil
      if panelOpen then render() end
    end,
  })
end

local function timerStepperButton(keyName, glyph, onClickFn)
  local hot = (timerHovered == keyName) or (timerField == keyName)
  return ui.button({
    key = "timer-" .. keyName,
    glyph = glyph,
    controlSize = "sm",
    variant = hot and "primary" or "ghost",
    width = 44,
    height = 28,
    glyphSize = 14,
    onClick = onClickFn,
    onHover = function(state)
      if state == "true" then timerHovered = keyName elseif timerHovered == keyName then timerHovered = nil end
      if panelOpen then render() end
    end,
  })
end

local function timerFieldColumn(field, value, label)
  local isFocused = (timerField == field)
  return ui.column({ flexGrow = 1, gap = 2, align = "center" }, {
    timerStepperButton(field .. "-up", "chevron-up", function()
      timerBump(field, 1)
      timerField = field
      render()
    end),
    ui.column({
      key = "timer-field-" .. field,
      width = 64,
      height = 44,
      radius = 10,
      fill = isFocused and "primary/0.12" or "surface_container/0.25",
      border = isFocused and "primary" or "outline_variant",
      borderWidth = 1,
      align = "center",
      justify = "center",
      onClick = function()
        timerField = field
        render()
      end,
    }, {
      ui.label({ text = string.format("%02d", value), fontSize = 22, fontWeight = "bold", color = isFocused and "primary" or "on_surface" }),
    }),
    timerStepperButton(field .. "-down", "chevron-down", function()
      timerBump(field, -1)
      timerField = field
      render()
    end),
    ui.label({ text = label, fontSize = 11, color = "on_surface_variant" }),
  })
end

local function TimerSubpanel()
  local body
  if timerRunning() then
    local cancelHot = (timerHovered == "cancel") or (focusedTool == "timerCancel")
    body = ui.column({ gap = 10 }, {
      ui.row({ gap = 8, align = "center", justify = "center" }, {
        ui.glyph({ name = "hourglass", size = 20, color = "primary" }),
        ui.label({ text = timerFmtClock(timerRemaining()), fontSize = 28, fontWeight = "bold", color = "on_surface" }),
      }),
      ui.progress({ key = "timer-progress", progress = timerProgress(), height = 8, radius = 4, fill = "primary", track = "surface_container" }),
      ui.label({ text = tr("panel.timer_running_hint"), fontSize = 11, color = "on_surface_variant", textAlign = "center" }),
      ui.row({ gap = 8, align = "center", justify = "center" }, {
        ui.button({
          key = "timer-cancel",
          glyph = "x",
          text = tr("panel.timer_cancel"),
          variant = cancelHot and "destructive" or "ghost",
          controlSize = "md",
          onClick = timerCancel,
          onHover = function(state)
            timerHovered = (state == "true") and "cancel" or nil
            if panelOpen then render() end
          end,
        }),
      }),
    })
  else
    body = ui.column({ gap = 8 }, {
      ui.row({ gap = 6, align = "center", justify = "center" }, {
        timerPresetButton(3),
        timerPresetButton(5),
        timerPresetButton(10),
        timerPresetButton(30),
        timerPresetButton(60),
      }),
      ui.row({ gap = 10, align = "center" }, {
        timerFieldColumn("minutes", timerMinutes, tr("panel.timer_minutes")),
        ui.label({ text = ":", fontSize = 22, fontWeight = "bold", color = "on_surface_variant" }),
        timerFieldColumn("seconds", timerSeconds, tr("panel.timer_seconds")),
      }),
      ui.row({ gap = 8, align = "center", justify = "end" }, {
        ui.label({
          text = string.format("%s  %s", tr("panel.timer_total"), timerFmtClock(timerTotal())),
          fontSize = 12,
          color = "on_surface_variant",
        }),
        ui.button({
          key = "timer-start",
          glyph = "player-play",
          text = tr("panel.timer_start"),
          variant = "primary",
          controlSize = "md",
          enabled = timerTotal() > 0,
          onClick = timerStart,
          onHover = function(state)
            timerHovered = (state == "true") and "start" or nil
            if panelOpen then render() end
          end,
        }),
      }),
    })
  end
  return ui.column({ flexGrow = 1, gap = 10 }, {
    SubpanelHeader(tr("panel.timer_title")),
    ui.column({ gap = 10, paddingV = 15, paddingH = 20, radius = 18, fill = "surface_container" }, { body }),
  })
end

-- Preview handlers for record and annotate subpanels.
local function openScreenshotPreview()
  refreshPreview()
  local targetPath = lastCapturePath
  if not targetPath or targetPath == "" or (noctalia.fileExists and not noctalia.fileExists(targetPath)) then
    noctalia.notifyError(tr("panel.no_screenshot_preview"))
    return
  end
  noctalia.runAsync({ "noctalia", "msg", "annotate", targetPath })
end

local function openRecordingPreview()
  refreshPreview()
  local targetPath = lastRecordPath
  if not targetPath or targetPath == "" or (noctalia.fileExists and not noctalia.fileExists(targetPath)) then
    noctalia.notifyError(tr("panel.no_recording_preview"))
    return
  end
  noctalia.runAsync({ "xdg-open", targetPath })
end

local function headerActions(includeClose)
  local actions = {}
  if timerRunning() then
    table.insert(actions, ui.column({
      key = "header-timer-chip",
      paddingH = 8,
      paddingV = 3,
      radius = 8,
      fill = "primary/0.15",
      border = "primary",
      borderWidth = 1,
      align = "center",
      justify = "center",
      onClick = function()
        activeView = "timer"
        focusedIndex = 0
        updateFocusedTool()
        render()
      end,
    }, {
      ui.row({ gap = 4, align = "center" }, {
        ui.glyph({ name = "hourglass", size = 12, color = "primary" }),
        ui.label({ text = timerFmtClock(timerRemaining()), fontSize = 11, fontWeight = "bold", color = "primary" }),
      }),
    }))
  end
  if recording then
    table.insert(actions, ui.button({
      key = "header-stop-btn", glyph = "circle", variant = "destructive", controlSize = "sm", width = 24, height = 24, glyphSize = 12, tooltip = tr("panel.stop"),
      onClick = function() hoveredStop = false; send("recordStop") end,
    }))
  end
  if includeClose then
    table.insert(actions, ui.button({
      key = "header-close-btn", glyph = "close", width = 24, height = 24, glyphSize = 12, onClick = function() panel.close() end,
    }))
  end
  return ui.row({ gap = 4 }, actions)
end

-- ── Compact mode ───────────────────────────────────────────────────────────

local function standardHeader()
  return ui.row({ align = "center", gap = 6 }, {
    ui.glyph({ name = "crosshair", size = 16, color = "primary" }),
    ui.label({ text = tr("panel.title"), flexGrow = 1, fontSize = 16, fontWeight = "bold", color = "on_surface" }),
    headerActions(true),
  })
end

local function setHoveredTool(action)
  hoveredTool = action
  if action then
    for idx, item in ipairs(getActiveItems()) do
      local id = (item.type == "tool") and item.action or ((item.type == "legacy_tile") and item.item.id or item.type)
      if id == action then focusedIndex = idx; break end
    end
  else
    focusedIndex = 0
  end
  updateFocusedTool()
end

local function standardTile(t)
  local isFocused = (hoveredTool == t.action) or (focusedTool == t.action)
  local color = isFocused and "primary" or "on_surface"
  local hoverFn = function(state) setHoveredTool((state == "true") and t.action or nil); render() end
  local clickFn = function() runTool(t.action) end
  return ui.column({
    key = "tile-" .. t.action, flexGrow = 1, gap = 2, align = "center", paddingV = 4, radius = 8,
  }, {
    ui.column({ width = 30, height = 30, radius = 9, fill = isFocused and "primary/0.2" or "on_primary", border = isFocused and "primary" or "on_primary", borderWidth = 1, align = "center", justify = "center", onClick = clickFn, onHover = hoverFn }, {
      ui.glyph({ name = t.glyph, size = 16, color = color }),
    }),
    ui.label({ text = tr(t.label_key), maxWidth = 100, maxLines = 1, textAlign = "center", fontSize = 11, color = color, onClick = clickFn, onHover = hoverFn }),
  })
end

local function standardToolsRow(tools)
  local row = {}
  for _, t in ipairs(tools) do row[#row + 1] = standardTile(t) end
  return ui.row({ flexGrow = 1, gap = 2 }, row)
end

local function standardSection(tools)
  return ui.column({ gap = 4, paddingV = 4, paddingH = 6, radius = 12, fill = "surface_container" }, { standardToolsRow(tools) })
end

local function standardGrid()
  return ui.column({ gap = 6 }, { standardSection(TOOLS), standardSection(ANNOTATE_TOOLS), standardSection(RECORD_TOOLS) })
end

-- ── Legacy mode ────────────────────────────────────────────────────────────

local function legacyHeader()
  return ui.row({ align = "center", gap = 5 }, {
    ui.glyph({ name = "crosshair", size = 18, color = "primary" }),
    ui.label({ text = tr("panel.title"), flexGrow = 1, fontSize = 18, fontWeight = "bold", color = "on_surface" }),
    headerActions(false),
  })
end

SubpanelHeader = function(title)
  local isBackFocused = hoveredBack or (focusedTool == "back")
  return ui.row({ align = "center", gap = 5 }, {
    ui.glyph({ name = "crosshair", size = 18, color = "primary" }),
    ui.label({ text = title, flexGrow = 1, fontSize = 18, fontWeight = "bold", color = "on_surface" }),
    ui.column({
      key = "back-button", height = 30, width = 30, paddingH = 0, radius = 9,
      fill = isBackFocused and "primary/0.12" or "surface", border = isBackFocused and "primary" or "surface", borderWidth = 1,
      align = "center", justify = "center",
      onClick = function() activeView = "main"; focusedIndex = 0; updateFocusedTool(); render() end,
      onHover = function(state) setHoveredTool((state == "true") and "back" or nil); render() end,
    }, {
      ui.row({ align = "center", justify = "center", gap = 4 }, {
        ui.glyph({ name = "chevron-left", size = 16, color = isBackFocused and "primary" or "on_surface" }),
      }),
    }),
  })
end

local function legacyTile(t)
  local isFocused = (hoveredTool == t.id) or (focusedTool == t.id)
  local color = isFocused and "primary" or "on_surface"
  local onClick = function()
    if t.action == "view_annotate" then activeView = "annotate"; focusedIndex = 0; updateFocusedTool(); render()
    elseif t.action == "view_record" then activeView = "record"; focusedIndex = 0; updateFocusedTool(); render()
    else runTool(t.action) end
  end
  return ui.column({
    key = "tile-" .. t.id, flexGrow = 1, gap = 2, paddingV = 5, paddingH = 0, align = "center", justify = "center", onClick = onClick,
    onHover = function(state) setHoveredTool((state == "true") and t.id or nil); render() end,
  }, {
    ui.column({ width = 50, height = 50, radius = 15, fill = "on_primary", border = color == "primary" and "primary" or "outline_variant", borderWidth = isFocused and 2 or 0, align = "center", justify = "center" }, {
      ui.glyph({ name = t.glyph, size = 25, color = color }),
    }),
    ui.label({ text = tr(t.label_key), maxWidth = 80, maxLines = 1, textAlign = "center", fontSize = 11, color = color }),
  })
end

local function legacyGrid()
  local row1, row2, row3 = {}, {}, {}
  for i, t in ipairs(TOOLS_LEGACY) do
    if i <= 4 then table.insert(row1, legacyTile(t))
    elseif i <= 8 then table.insert(row2, legacyTile(t))
    else table.insert(row3, legacyTile(t)) end
  end
  local rows = { ui.row({ flexGrow = 1, gap = 0 }, row1), ui.row({ flexGrow = 1, gap = 0 }, row2) }
  if #row3 > 0 then table.insert(rows, ui.row({ flexGrow = 1, gap = 0 }, row3)) end
  return ui.column({ gap = 10, paddingV = 15, paddingH = 20, radius = 18, fill = "surface_container" }, rows)
end

-- Subpanels for legacy mode: annotate and record.

local function subpanelButton(t, paddingV)
  local isFocused = (hoveredTool == t.action) or (focusedTool == t.action)
  local color = isFocused and "primary" or "on_surface"
  return ui.column({
    key = "btn-" .. t.action, paddingV = paddingV, paddingH = 5, radius = 8,
    fill = isFocused and "primary/0.12" or "surface", border = isFocused and "primary" or "surface", borderWidth = 1,
    onClick = function() runTool(t.action) end,
    onHover = function(state) setHoveredTool((state == "true") and t.action or nil); render() end,
  }, {
    ui.row({ align = "center", gap = 6 }, {
      ui.glyph({ name = t.glyph, size = 15, color = color }),
      ui.label({ text = tr(t.label_key), fontSize = 12, fontWeight = "bold", color = color }),
    }),
  })
end

local function MarkupSubpanel()
  refreshPreview()
  local leftButtons = {}
  for _, t in ipairs(ANNOTATE_TOOLS) do table.insert(leftButtons, subpanelButton(t, 6)) end
  local fileExists = noctalia.fileExists
  local hasCaptureFile = lastCapturePath and lastCapturePath ~= "" and (not fileExists or fileExists(lastCapturePath))
  local isPreviewFocused = (focusedTool == "preview_screenshot")
  local rightPreview = ui.column({
    width = 200, height = 150, align = "center", justify = "center", padding = hasCaptureFile and 4 or 8, radius = 10, fill = "surface",
    border = isPreviewFocused and "primary" or "outline_variant", borderWidth = isPreviewFocused and 2 or 1, onClick = openScreenshotPreview,
  }, hasCaptureFile and {
    ui.image({ path = lastCapturePath, width = 200, height = 130, fit = "contain", radius = 6 }),
    ui.label({ text = tr("panel.click_to_annotate"), fontSize = 10, fontWeight = "bold", color = "primary" }),
  } or {
    ui.glyph({ name = "pencil", size = 28, color = "on_surface_variant" }),
    ui.label({ text = tr("panel.no_screenshot"), fontSize = 11, color = "on_surface_variant" }),
  })
  return ui.column({ flexGrow = 1, gap = 10 }, {
    SubpanelHeader(tr("panel.markup")),
    ui.column({ gap = 10, paddingV = 15, paddingH = 20, radius = 18, fill = "surface_container" }, {
      ui.row({ flexGrow = 1, gap = 10 }, { ui.column({ width = 100, gap = 6 }, leftButtons), rightPreview }),
    }),
  })
end

local function RecordSubpanel()
  refreshPreview()
  local leftButtons = {}
  for _, t in ipairs(RECORD_TOOLS) do table.insert(leftButtons, subpanelButton(t, 4)) end
  local stopFocused = hoveredStop or (focusedTool == "stopBtn")
  local stopBtn = ui.column({
    key = "btn-stop-record", width = 28, height = 28, radius = 6, fill = "error", border = stopFocused and "primary" or "error", borderWidth = stopFocused and 2 or 1, align = "center", justify = "center",
    onClick = function() send("recordStop") end,
    onHover = function(state) setHoveredTool((state == "true") and "stopBtn" or nil); render() end,
  }, { ui.glyph({ name = "circle", size = 16, color = "on_primary", align = "center", justify = "center" }) })

  local sysAudioFocused = hoveredAudioOut or (focusedTool == "sysAudio")
  local sysAudioBtn = ui.column({
    key = "toggle-sys-audio", width = 28, height = 28, radius = 6,
    fill = recordAudioOut and (sysAudioFocused and "primary/0.25" or "primary/0.15") or (sysAudioFocused and "surface_container" or "surface_container/0.5"),
    border = (recordAudioOut or sysAudioFocused) and "primary" or "outline_variant", borderWidth = 1, align = "center", justify = "center",
    onClick = function() recordAudioOut = not recordAudioOut; send("setAudioOut", recordAudioOut); render() end,
    onHover = function(state) setHoveredTool((state == "true") and "sysAudio" or nil); render() end,
  }, { ui.glyph({ name = recordAudioOut and "volume-2" or "volume-x", size = 16, color = (recordAudioOut or sysAudioFocused) and "primary" or "on_surface_variant" }) })

  local micAudioFocused = hoveredAudioIn or (focusedTool == "micAudio")
  local micAudioBtn = ui.column({
    key = "toggle-mic-audio", width = 28, height = 28, radius = 6,
    fill = recordAudioIn and (micAudioFocused and "primary/0.25" or "primary/0.15") or (micAudioFocused and "surface_container" or "surface_container/0.5"),
    border = (recordAudioIn or micAudioFocused) and "primary" or "outline_variant", borderWidth = 1, align = "center", justify = "center",
    onClick = function() recordAudioIn = not recordAudioIn; send("setAudioIn", recordAudioIn); render() end,
    onHover = function(state) setHoveredTool((state == "true") and "micAudio" or nil); render() end,
  }, { ui.glyph({ name = recordAudioIn and "microphone" or "microphone-off", size = 16, color = (recordAudioIn or micAudioFocused) and "primary" or "on_surface_variant" }) })

  local controlsList = { sysAudioBtn, micAudioBtn }
  if recording then table.insert(controlsList, 1, stopBtn) end
  local controlRow = ui.row({ gap = 6, align = "center", justify = "center" }, controlsList)
  local fileExists = noctalia.fileExists
  local hasRecordFile = lastRecordPath and lastRecordPath ~= "" and (not fileExists or fileExists(lastRecordPath))
  local hasRecordThumb = hasRecordFile and fileExists and fileExists(lastThumbPath or RECORD_THUMB)
  local isPreviewFocused = (focusedTool == "preview_recording")
  local rightPreview
  if hasRecordFile or hasRecordThumb then
    local thumbElement = hasRecordThumb and ui.image({ path = lastThumbPath or RECORD_THUMB, width = 240, height = 115, fit = "contain", radius = 6 }) or ui.glyph({ name = "movie", size = 28, color = "primary" })
    local filename = lastRecordPath and (lastRecordPath:match("([^/]+)$") or lastRecordPath) or tr("panel.saved_recording")
    rightPreview = ui.column({
      width = 200, height = 150, align = "center", justify = "center", padding = hasRecordFile and 4 or 8, radius = 10, fill = "surface",
      border = isPreviewFocused and "primary" or "outline_variant", borderWidth = isPreviewFocused and 2 or 1, onClick = openRecordingPreview,
    }, { thumbElement, ui.label({ text = filename, maxWidth = 160, maxLines = 1, fontSize = 9, color = "on_surface_variant" }), ui.label({ text = tr("panel.click_to_play"), fontSize = 10, fontWeight = "bold", color = "primary" }) })
  else
    rightPreview = ui.column({
      width = 200, height = 130, align = "center", justify = "center", padding = 8, radius = 10, fill = "surface",
      border = isPreviewFocused and "primary" or "outline_variant", borderWidth = isPreviewFocused and 2 or 1, onClick = openRecordingPreview,
    }, { ui.glyph({ name = "video", size = 28, color = "on_surface_variant" }), ui.label({ text = tr("panel.no_recording"), fontSize = 11, color = "on_surface_variant" }) })
  end
  local leftColumn = ui.column({ width = 100, gap = 6, align = "center" }, {
    ui.column({ width = 100, gap = 6 }, leftButtons),
    controlRow,
  })
  return ui.column({ flexGrow = 1, gap = 10 }, {
    SubpanelHeader(tr("panel.record")),
    ui.column({ gap = 10, paddingV = 15, paddingH = 20, radius = 18, fill = "surface_container" }, {
      ui.row({ flexGrow = 1, gap = 10 }, { leftColumn, rightPreview }),
    }),
  })
end

-- ── Keyboard Handler ───────────────────────────────────────────────────────

-- Standard mode rows: TOOLS (6), ANNOTATE_TOOLS (4), RECORD_TOOLS (4).
-- Up/Down moves within the same column, wrapping between rows.
local function standardNav(idx, dir)
  local rows = { { 1, #TOOLS }, { #TOOLS + 1, #TOOLS + #ANNOTATE_TOOLS }, { #TOOLS + #ANNOTATE_TOOLS + 1, #TOOLS + #ANNOTATE_TOOLS + #RECORD_TOOLS } }
  local r, c = 1, 1
  for i, row in ipairs(rows) do
    if idx >= row[1] and idx <= row[2] then r, c = i, idx - row[1] + 1 break end
  end
  r = ((r - 1 + dir) % #rows) + 1
  local row = rows[r]
  local col = math.min(c, row[2] - row[1] + 1)
  return row[1] + col - 1
end

function onKey(chord, pressed)
  if not pressed then return end
  local key = tostring(chord):lower()
  if chord == "Escape" then panel.close() return end
  if activeView == "timer" then
    if timerRunning() then
      if key == "return" or key == "enter" or key == "space" then
        if focusedTool == "timerCancel" then timerCancel() end
      end
      return
    end
    if key == "up" then timerBump(timerField, 1)
    elseif key == "down" then timerBump(timerField, -1)
    elseif key == "left" then timerField = "minutes"
    elseif key == "right" then timerField = "seconds"
    elseif key == "return" or key == "enter" or key == "space" then
      if focusedTool == "timerStart" then timerStart() return end
      if focusedTool == "timerMinutes" then timerField = "minutes"
      elseif focusedTool == "timerSeconds" then timerField = "seconds" end
    else return end
    render()
    return
  end
  local items = getActiveItems()
  if #items == 0 then return end
  local mode = getMode()
  if chord == "Escape" then panel.close() return end

  -- If nothing is focused yet (focusedIndex == 0), pressing arrow keys/tab takes focus directly to 1st square
  if focusedIndex == 0 or focusedIndex == nil then
    if key == "tab" or key == "right" or key == "left" or key == "backtab" or key == "shift+tab" or key == "down" or key == "up" then
      focusedIndex = 1
      updateFocusedTool()
      render()
      return
    end
  end

  if key == "tab" or key == "right" then
    focusedIndex = (focusedIndex % #items) + 1
  elseif key == "backtab" or key == "left" then
    focusedIndex = (focusedIndex - 2) % #items + 1
  elseif key == "down" then
    if mode == "legacy" and activeView == "main" then
      focusedIndex = focusedIndex <= 4 and (focusedIndex + 4) or (focusedIndex - 4)
    elseif mode == "standard" then
      focusedIndex = standardNav(focusedIndex, 1)
    else
      focusedIndex = (focusedIndex % #items) + 1
    end
  elseif key == "up" then
    if mode == "legacy" and activeView == "main" then
      focusedIndex = focusedIndex > 4 and (focusedIndex - 4) or (focusedIndex + 4)
    elseif mode == "standard" then
      focusedIndex = standardNav(focusedIndex, -1)
    else
      focusedIndex = (focusedIndex - 2) % #items + 1
    end
  elseif key == "return" or key == "enter" or key == "space" then
    local current = items[focusedIndex]
    if current then
      if current.type == "tool" then runTool(current.action)
      elseif current.type == "legacy_tile" then
        if current.item.action == "view_annotate" then activeView = "annotate"; focusedIndex = 0
        elseif current.item.action == "view_record" then activeView = "record"; focusedIndex = 0
        else runTool(current.item.action) end
      elseif current.type == "back" then activeView = "main"; focusedIndex = 0
      elseif current.type == "timerMinutes" then timerField = "minutes"
      elseif current.type == "timerSeconds" then timerField = "seconds"
      elseif current.type == "timerStart" then timerStart()
      elseif current.type == "timerCancel" then timerCancel()
      elseif current.type == "sysAudio" then recordAudioOut = not recordAudioOut; send("setAudioOut", recordAudioOut)
      elseif current.type == "micAudio" then recordAudioIn = not recordAudioIn; send("setAudioIn", recordAudioIn)
      elseif current.type == "stopBtn" then send("recordStop")
      elseif current.type == "preview_screenshot" then openScreenshotPreview()
      elseif current.type == "preview_recording" then openRecordingPreview() end
    end
  end
  updateFocusedTool()
  render()
end

-- ── Main render ────────────────────────────────────────────────────────────

render = function()
  updateFocusedTool()
  local mode = getMode()
  local body = (activeView == "timer" and TimerSubpanel())
    or (mode == "standard" and ui.column({ flexGrow = 1, gap = 6 }, { standardHeader(), standardGrid() }))
    or (activeView == "annotate" and MarkupSubpanel())
    or (activeView == "record" and RecordSubpanel())
    or ui.column({ flexGrow = 1, gap = 6 }, { legacyHeader(), legacyGrid() })
  panel.render(body)
end

-- ── Lifecycle ──────────────────────────────────────────────────────────────

function onOpen(_context)
  panelOpen, hoveredTool, focusedIndex, activeView = true, false, 0, "main"
  -- The panel VM can outlive a countdown, so re-read the published timer
  -- state on every open instead of trusting the load-time snapshot.
  timerEndsAt = noctalia.state.get("timerEndsAt")
  timerDuration = noctalia.state.get("timerDuration")
  recordAudioOut = (noctalia.getConfig("record-audio-out") == true)
  recordAudioIn = false
  send("setAudioOut", recordAudioOut)
  send("setAudioIn", false)
  refreshPreview()
  updateFocusedTool()
  render()
end

function onClose()
  panelOpen, hoveredBack = false, false
end

noctalia.state.watch("recording", function(v)
  recording = v == true
  if panelOpen then render() end
end)
noctalia.state.watch("timerEndsAt", function(v)
  timerEndsAt = v
  timerDuration = noctalia.state.get("timerDuration")
  if type(v) ~= "number" then
    -- Countdown finished or was cancelled: the service already captured
    -- (or nothing was scheduled), so always close this panel out of the
    -- frame — even if the user wandered back to the main grid.
    if panelOpen then panel.close() end
    return
  end
  if panelOpen then render() end
end)
noctalia.state.watch("timerDuration", function(v)
  timerDuration = v
  if panelOpen then render() end
end)

function update()
  -- The panel only needs a tick while the timer view is counting down;
  -- everything else renders on state changes and clicks. (yshxsp's idle-
  -- tick idea from PR #1816, kept at the panel's 250 ms cadence.)
  if panelOpen and activeView == "timer" and timerRunning() then
    noctalia.setUpdateInterval(250)
    render()
  else
    noctalia.setUpdateInterval(3600000)
  end
end
