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
local SHOW_ALT = noctalia.getConfig("show_alt") == true
local SHOW_EXTENDED = noctalia.getConfig("show_extended") == true
local EXTENDED_FIELDS = {
  { name = "model", visible = noctalia.getConfig("show_model") ~= false },
  { name = "device", visible = noctalia.getConfig("show_device") ~= false },
  { name = "backend", visible = noctalia.getConfig("show_backend") ~= false },
}

local STATES = {
  idle = {
    glyph = noctalia.getConfig("idle_glyph") or "microphone-2-off",
    color = noctalia.getConfig("idle_color") or "on_surface",
  },
  streaming = {
    glyph = noctalia.getConfig("streaming_glyph") or "microphone-2",
    color = noctalia.getConfig("streaming_color") or "error",
  },
  recording = {
    glyph = noctalia.getConfig("recording_glyph") or "microphone-2",
    color = noctalia.getConfig("recording_color") or "error",
  },
  transcribing = {
    glyph = noctalia.getConfig("transcribing_glyph") or "loader",
    color = noctalia.getConfig("transcribing_color") or "primary",
  },
  stopped = {
    glyph = noctalia.getConfig("stopped_glyph") or "microphone-2-off",
    color = noctalia.getConfig("stopped_color") or "error",
  },
}

local function render(status)
  local state = STATES[status.class]
  barWidget.setGlyph(state.glyph)
  barWidget.setGlyphColor(state.color)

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
  barWidget.setText(table.concat(text, " · "))

  if type(status.tooltip) == "string" then
    barWidget.setTooltip(status.tooltip)
  else
    barWidget.clearTooltip()
  end
end

local function fallback(state, tooltip)
  barWidget.setGlyph(state.glyph)
  barWidget.setGlyphColor(state.color)
  barWidget.setText("")
  barWidget.setTooltip(noctalia.tr("widget." .. tooltip))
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
