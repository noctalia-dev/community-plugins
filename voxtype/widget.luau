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
local SHOW_RIBBON = noctalia.getConfig("bar_visualizer") == true
local HIDE_IDLE_GLYPH = noctalia.getConfig("hide_idle_glyph") == true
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
local preset = ICON_PRESETS[noctalia.getConfig("icon_style")] or {}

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

local function draw()
  local tooltip = statusTooltip
  local visible = not hideGlyph or caption ~= ""
  if HIDE_IDLE_GLYPH and visible ~= shownVisible then
    shownVisible = visible
    barWidget.setVisible(visible)
  end

  if SHOW_RIBBON or HIDE_IDLE_GLYPH then
    local vertical = barWidget.isVertical()
    local container = vertical and ui.column or ui.row
    local children = {}
    if not hideGlyph then children[1] = ui.glyph({ name = appearance.glyph, color = appearance.color }) end
    if SHOW_RIBBON and capturing then
      local snapshot = noctalia.state.get("osd_level")
      local levels = snapshot and snapshot.ribbon
      children[#children + 1] = ribbonWidget(container, vertical, levels)
      if not levels then
        tooltip = tooltip and (tooltip .. "\n" .. unavailableTooltip) or unavailableTooltip
      end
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

local function render(status)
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
  appearance = STATES[status.class]
  caption = table.concat(text, " · ")
  statusTooltip = type(status.tooltip) == "string" and status.tooltip or nil
  capturing = stream.isCapturing(status.class)
  hideGlyph = HIDE_IDLE_GLYPH and status.class == "idle"
  draw()
end

local function fallback(state, tooltip)
  appearance, caption, capturing, hideGlyph = state, "", false, false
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
end
