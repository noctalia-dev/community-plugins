--!nonstrict
-- Native, non-focusable panel. Semantic colors resolve against the live theme.
local enabled = noctalia.getConfig("osd_enabled") == true
local COUNT = 13
local history = table.create(COUNT + 1, 0)
local phase = "idle"
local level = 0
local levelAt = 0
local levelEpoch
local elapsed = 0
local historyBudget = 0
local opened = false

local function render()
  local processing = phase == "transcribing"
  local bars = {}
  local fraction = historyBudget / 120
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
      fill = "primary",
    }))
  end
  panel.render(ui.row({ align = "center", justify = "center", gap = 8, flexGrow = 1 }, {
    ui.glyph({ name = processing and "hourglass" or "microphone-2", size = 16, width = 12, height = 16, color = "primary" }),
    ui.row({ align = "center", justify = "center", gap = 3, width = 88, height = 18 }, bars),
  }))
end

local function active()
  return phase == "recording" or phase == "streaming" or phase == "transcribing"
end

local function clearHistory()
  level, levelAt, historyBudget = 0, 0, 0
  for i = 1, COUNT + 1 do history[i] = 0 end
end

local function fresh(at)
  local age = noctalia.nowMs() - at
  return at > 0 and age >= 0 and age < 200
end

local function readLevel()
  local snapshot = noctalia.state.get("osd_level")
  if type(snapshot) ~= "table" then return end
  if snapshot.epoch ~= levelEpoch then
    clearHistory()
    levelEpoch = snapshot.epoch
  end
  local at = snapshot.at or 0
  if fresh(at) then
    if levelAt ~= 0 and (at < levelAt or at - levelAt >= 200) then clearHistory() end
    level, levelAt = snapshot.value, at
  elseif levelAt ~= 0 then
    clearHistory()
  end
end

noctalia.state.watch("osd_phase", function()
  if not opened then return end
  local previous = phase
  phase = noctalia.state.get("osd_phase") or "idle"
  if not active() then
    noctalia.state.set("osd_panel_self_closing", true)
    panel.close()
  elseif phase == "transcribing" and previous ~= phase then
    elapsed = 0
  end
end)
noctalia.state.watch("osd_level", function()
  if opened then readLevel() end
end)

function onOpen(_context)
  phase = noctalia.state.get("osd_phase") or "idle"
  if not enabled or not active() then
    panel.close()
    return
  end
  opened = true
  elapsed = 0
  clearHistory()
  readLevel()
  history[COUNT], history[COUNT + 1] = level, level
  panel.setNeedsFrameTick(true)
  render()
  noctalia.state.set("osd_panel_self_closing", false)
  noctalia.state.set("osd_panel_open", true)
end

function onFrameTick(deltaMs)
  if not opened then return end
  local dt = math.min(tonumber(deltaMs) or 16, 100)
  if phase == "transcribing" then
    elapsed += dt / 1000
  elseif levelAt ~= 0 then
    if not fresh(levelAt) then
      clearHistory()
    else
      historyBudget += dt
      if historyBudget >= 120 then
        historyBudget %= 120
        table.remove(history, 1)
        table.insert(history, level)
      end
    end
  end
  render()
end

function onClose()
  opened = false
  panel.setNeedsFrameTick(false)
  noctalia.state.set("osd_panel_open", false)
end

function onExit()
  if opened then
    noctalia.state.set("osd_panel_self_closing", true)
    noctalia.state.set("osd_panel_open", false)
  end
end
