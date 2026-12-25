--!nonstrict
-- Voxtype bar widget.
--
-- `voxtype status --follow --format json` emits one JSON object immediately,
-- then another whenever the dictation state changes. The command's emoji
-- `text` value is intentionally ignored so Noctalia can render a themeable
-- glyph instead. Voxtype's `--extended` output always expands the tooltip with
-- all three fields; the nested settings choose which fields also appear on the
-- bar.

local stream = require("./stream.luau")
local ICON_STYLE = noctalia.getConfig("icon_style")
local STUDIO_COMPACT = ICON_STYLE == "studio_compact"
local SHOW_RIBBON = noctalia.getConfig("bar_visualizer") == true
local COMPACT_RIBBON = SHOW_RIBBON and (STUDIO_COMPACT or noctalia.getConfig("compact_ribbon") == true)
local ANIMATE_PROCESSING = COMPACT_RIBBON and noctalia.getSetting("shell.animation.enabled") ~= false
local COMPACT_SIZE = 20
local HIDE_IDLE_GLYPH = noctalia.getConfig("hide_idle_glyph") == true
local ADAPT_LAYOUT = not COMPACT_RIBBON and (SHOW_RIBBON or HIDE_IDLE_GLYPH)
local vertical = ADAPT_LAYOUT and barWidget.isVertical()
local SHOW_ALT = noctalia.getConfig("show_alt") == true
local SHOW_EXTENDED = noctalia.getConfig("show_extended") == true
local EXTENDED_FIELDS = {
  { name = "model", visible = noctalia.getConfig("show_model") ~= false },
  { name = "device", visible = noctalia.getConfig("show_device") ~= false },
  { name = "backend", visible = noctalia.getConfig("show_backend") ~= false },
}

local ICON_PRESETS = {
  studio = {
    idle = "microphone",
    streaming = "broadcast",
    recording = "circle-filled",
    transcribing = "hourglass",
    stopped = "player-stop",
  },
  minimal = {
    idle = "circle",
    streaming = "triangle",
    recording = "circle-filled",
    transcribing = "diamond",
    stopped = "square",
  },
}
local preset = ICON_PRESETS[STUDIO_COMPACT and "studio" or ICON_STYLE] or {}

local STATES = {
  idle = {
    glyph = preset.idle or noctalia.getConfig("idle_glyph") or "microphone-2-off",
    color = noctalia.getConfig("idle_color") or "on_surface",
  },
  streaming = {
    glyph = preset.streaming or noctalia.getConfig("streaming_glyph") or "microphone-2",
    color = noctalia.getConfig("streaming_color") or "error",
  },
  recording = {
    glyph = preset.recording or noctalia.getConfig("recording_glyph") or "microphone-2",
    color = noctalia.getConfig("recording_color") or "error",
  },
  transcribing = {
    glyph = preset.transcribing or noctalia.getConfig("transcribing_glyph") or "loader",
    color = noctalia.getConfig("transcribing_color") or "primary",
  },
  stopped = {
    glyph = preset.stopped or noctalia.getConfig("stopped_glyph") or "microphone-2-off",
    color = noctalia.getConfig("stopped_color") or "error",
  },
}

local appearance, caption, statusTooltip, capturing, hideGlyph
local shownTooltip, shownVisible
local processing, processingSince = false, 0
local unavailableTooltip = SHOW_RIBBON and noctalia.tr("widget.levels_unavailable") or nil

local function ribbonWidget(container, vertical, levels)
  local strokes = {}
  if levels then
    for i, level in ipairs(levels) do
      local size = 2 + math.floor(14 * level + 0.5)
      strokes[i] = ui.box({
        key = "voice-" .. i,
        width = vertical and size or 2,
        height = vertical and 2 or size,
        radius = 1,
        fill = appearance.color,
      })
    end
  else
    strokes[1] = ui.box({ width = 4, height = 4, radius = 2, fill = appearance.color })
  end
  return container({
    key = "voice-ribbon", gap = 2, align = "center", justify = "center",
    width = vertical and 16 or 26,
    height = vertical and 26 or 16,
  }, strokes)
end

local function compactStroke(height)
  return ui.box({ width = 2, height = height, radius = 1, fill = appearance.color })
end

local function compactWidget(levels)
  local children = {}
  if processing then
    local offset = 0
    if ANIMATE_PROCESSING then
      offset = ((noctalia.nowMs() - processingSince) % 720) * (2 * math.pi / 720)
    end
    for i = 1, 4 do
      local pulse = (1 + math.sin(offset - i * 1.4)) * 0.5
      children[i] = compactStroke(4 + math.floor(10 * pulse ^ 2 + 0.5))
    end
  elseif not hideGlyph then
    if levels then
      children[1] = ui.glyph({ name = appearance.glyph, color = appearance.color, size = 8 })
      for i = 1, 3 do
        local level = levels[#levels - 6 + 2 * i]
        children[i + 1] = compactStroke(2 + math.floor(12 * level + 0.5))
      end
    else
      children[1] = ui.glyph({ name = appearance.glyph, color = appearance.color })
    end
  end
  return ui.row({
    width = COMPACT_SIZE, height = COMPACT_SIZE,
    gap = 2, align = "center", justify = "center",
  }, children)
end

local function draw()
  local tooltip = statusTooltip
  local visible = COMPACT_RIBBON or not hideGlyph or caption ~= ""
  if HIDE_IDLE_GLYPH and visible ~= shownVisible then
    shownVisible = visible
    barWidget.setVisible(visible)
  end

  local levels
  if SHOW_RIBBON and capturing then
    local snapshot = noctalia.state.get("osd_level")
    levels = snapshot and snapshot.ribbon
    if not levels then
      tooltip = tooltip and (tooltip .. "\n" .. unavailableTooltip) or unavailableTooltip
    end
  end

  if COMPACT_RIBBON then
    barWidget.render(compactWidget(levels))
  elseif ADAPT_LAYOUT then
    local container = vertical and ui.column or ui.row
    local children = {}
    if not hideGlyph then children[1] = ui.glyph({ name = appearance.glyph, color = appearance.color }) end
    if SHOW_RIBBON and capturing then
      children[#children + 1] = ribbonWidget(container, vertical, levels)
    end
    if caption ~= "" then children[#children + 1] = ui.label({ text = caption }) end
    barWidget.render(container({ gap = 5, align = "center" }, children))
  else
    barWidget.setGlyph(appearance.glyph)
    barWidget.setGlyphColor(appearance.color)
    barWidget.setText(caption)
  end

  if tooltip ~= shownTooltip then
    shownTooltip = tooltip
    if tooltip then barWidget.setTooltip(tooltip) else barWidget.clearTooltip() end
  end
end

if SHOW_RIBBON then
  noctalia.state.watch("osd_level", function()
    if capturing then draw() end
  end)
end

local function barCaption(status)
  if COMPACT_RIBBON then return "" end
  local text = {}
  if SHOW_ALT and type(status.alt) == "string" then
    table.insert(text, status.alt)
  end
  if SHOW_EXTENDED then
    for _, field in ipairs(EXTENDED_FIELDS) do
      local value = status[field.name]
      if field.visible and type(value) == "string" and value ~= "" then
        table.insert(text, noctalia.tr("widget." .. field.name, { value = value }))
      end
    end
  end
  return table.concat(text, " · ")
end

local function setProcessing(active)
  if processing == active then return end
  processing = active
  if ANIMATE_PROCESSING then
    if active then processingSince = noctalia.nowMs() end
    noctalia.setUpdateInterval(active and 80 or 1000)
  end
end

local function render(status)
  appearance = STATES[status.class]
  caption = barCaption(status)
  statusTooltip = type(status.tooltip) == "string" and status.tooltip or nil
  capturing = stream.isCapturing(status.class)
  hideGlyph = HIDE_IDLE_GLYPH and status.class == "idle"
  if COMPACT_RIBBON then setProcessing(status.class == "transcribing") end
  draw()
end

local function fallback(state, tooltip)
  appearance, caption, capturing, hideGlyph = state, "", false, false
  setProcessing(false)
  statusTooltip = noctalia.tr("widget." .. tooltip)
  draw()
end

local ERROR_STATE = { glyph = "microphone-off", color = "error" }
local retryStatus
if not noctalia.commandExists("voxtype") then
  fallback(ERROR_STATE, "unavailable")
else
  fallback(STATES.idle, "waiting")
  local lastFailureAt = 0
  retryStatus = stream.status(SHOW_EXTENDED, render, function(reason)
    local now = noctalia.nowMs()
    if reason == "rejected" then
      fallback(ERROR_STATE, "stream_rejected")
    elseif lastFailureAt ~= 0 and now - lastFailureAt <= 10000 then
      fallback(ERROR_STATE, "stream_error")
    else
      fallback(STATES.stopped, "reconnecting")
    end
    lastFailureAt = now
  end)
end

function update()
  if retryStatus then retryStatus() end
  if ADAPT_LAYOUT then
    local isVertical = barWidget.isVertical()
    if isVertical ~= vertical then
      vertical = isVertical
      draw()
    end
  elseif ANIMATE_PROCESSING and processing then
    draw()
  end
end
