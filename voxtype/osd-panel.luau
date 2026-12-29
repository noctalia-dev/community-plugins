--!nonstrict
-- Native, non-focusable panel. Semantic colors resolve against the live theme.
local COUNT = 13
local GLYPHS = {
  recording = "microphone-2",
  streaming = "microphone-2",
  transcribing = "hourglass",
  meeting = "users",
  meeting_paused = "player-pause",
}
local history = table.create(COUNT + 1, 0)
local phase = "idle"
local level = 0
local levelAt = 0
local elapsed = 0
local historyBudget = 0
local opened = false

-- A meeting can last hours: redraw it less often, and not at all while paused.
local MEETING_REDRAW_MS = 50
local sinceRedraw = 0

local function render()
  local processing = phase == "transcribing"
  local bars = {}
  local fraction = historyBudget / 120
  local color = phase == "meeting_paused" and "on_surface" or "primary"
  for i = 1, COUNT do
    local height
    if processing then
      -- A travelling wave distinguishes processing from the real audio envelope.
      height = 3 + 11 * (0.5 + 0.5 * math.sin(elapsed * 5 - i * 0.65)) ^ 3
    else
      -- Interpolate neighboring samples instead of jumping one column at a time.
      local amplitude = history[i] + (history[i + 1] - history[i]) * fraction
      height = 2 + 14 * amplitude
    end
    table.insert(bars, ui.box({
      key = "bar-" .. i, width = 4, height = height, radius = 2,
      fill = color,
    }))
  end
  panel.render(ui.row({ align = "center", justify = "center", gap = 8, flexGrow = 1 }, {
    ui.glyph({ name = GLYPHS[phase], size = 16, width = 12, height = 16, color = color }),
    ui.row({ align = "center", justify = "center", gap = 3, width = 88, height = 18 }, bars),
  }))
end

local function showPhase()
  if GLYPHS[phase] then
    panel.setNeedsFrameTick(phase ~= "meeting_paused")
    if phase == "meeting_paused" then history = table.create(COUNT + 1, 0) end
    render()
  else
    opened = false
    panel.close()
  end
end

noctalia.state.watch("osd_phase", function(value)
  if type(value) ~= "string" then return end
  phase = value
  if opened then showPhase() end
end)
noctalia.state.watch("osd_level", function(value)
  if type(value) ~= "table" then return end
  level = tonumber(value.value) or 0
  levelAt = tonumber(value.at) or 0
end)

function onOpen(_context)
  phase = noctalia.state.get("osd_phase") or "idle"
  opened = true
  elapsed, historyBudget = 0, 0
  history = table.create(COUNT + 1, 0)
  showPhase()
end

function onFrameTick(deltaMs)
  if not opened then return end
  sinceRedraw += math.min(tonumber(deltaMs) or 16, 100)
  if phase == "meeting" and sinceRedraw < MEETING_REDRAW_MS then return end
  local dt = sinceRedraw
  sinceRedraw = 0
  elapsed += dt / 1000
  historyBudget += dt
  if historyBudget >= 120 then
    historyBudget %= 120
    table.remove(history, 1)
    local fresh = noctalia.nowMs() - levelAt < 200
    table.insert(history, fresh and level or 0)
  end
  render()
end

function onClose()
  opened = false
  panel.setNeedsFrameTick(false)
end
