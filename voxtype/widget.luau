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
local meetings = require("./meeting.luau")

local SHOW_FOR = noctalia.getConfig("show_for") or "both"
local SHOW_DICTATION = SHOW_FOR ~= "meetings"
local SHOW_MEETINGS = SHOW_FOR ~= "dictation"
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

local MEETING_STATES = {
  recording = {
    glyph = noctalia.getConfig("meeting_glyph") or "users",
    color = noctalia.getConfig("meeting_color") or "error",
  },
  paused = {
    glyph = noctalia.getConfig("meeting_paused_glyph") or "player-pause",
    color = noctalia.getConfig("meeting_paused_color") or "on_surface",
  },
  finalizing = STATES.transcribing,
}

local dictation = nil
local meeting = nil

local function renderDictation(status)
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

local function renderMeeting()
  local state = MEETING_STATES[meeting.status]
  barWidget.setGlyph(state.glyph)
  barWidget.setGlyphColor(state.color)
  local minutes = math.max(0, os.time() - meeting.startedAt) // 60
  barWidget.setText(barWidget.isVertical() and tostring(minutes)
    or noctalia.tr("widget.minutes", { value = tostring(minutes) }))
  barWidget.setTooltip(noctalia.tr("widget.meeting_" .. meeting.status))
end

local function meetingShown()
  return meetings.shown(meeting, dictation and dictation.class or "idle", SHOW_DICTATION)
end

local function render()
  if meetingShown() then
    renderMeeting()
  elseif SHOW_DICTATION and dictation then
    renderDictation(dictation)
  end
  barWidget.setVisible(SHOW_DICTATION or meetingShown())
end

function onClick()
  if meetingShown() then
    noctalia.runAsync({ "voxtype", "meeting", "view" })
  elseif SHOW_DICTATION then
    noctalia.runAsync({ "voxtype", "record", "toggle" })
  end
end

function update()
  if meetingShown() then renderMeeting() end
end

-- Use the configured idle appearance while waiting for the command's initial
-- status line.
barWidget.setGlyph(STATES.idle.glyph)
barWidget.setGlyphColor(STATES.idle.color)
barWidget.setText("")
barWidget.setTooltip(noctalia.tr("widget.waiting"))

if not noctalia.commandExists("voxtype") then
  barWidget.setGlyph("microphone-off")
  barWidget.setGlyphColor("error")
  barWidget.setTooltip(noctalia.tr("widget.unavailable"))
else
  local command = "voxtype status --follow --format json"
  if SHOW_EXTENDED then
    command = command .. " --extended"
  end

  local following = stream.follow(command, function(status)
    if STATES[status.class] == nil then
      noctalia.log("voxtype: ignored unknown status class " .. tostring(status.class))
      return
    end
    dictation = status
    if status.class == "stopped" then meeting = nil end
    render()
  end)
  if SHOW_MEETINGS then
    barWidget.setVisible(SHOW_DICTATION)
    noctalia.setUpdateInterval(5000)
    following = meetings.follow(function(current)
      meeting = current
      render()
    end) and following
  end
  if not following then
    barWidget.setVisible(true)
    barWidget.setGlyph("microphone-off")
    barWidget.setGlyphColor("error")
    barWidget.setTooltip(noctalia.tr("widget.stream_error"))
  end
end
