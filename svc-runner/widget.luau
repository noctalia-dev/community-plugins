--!nonstrict
-- Bar widget: an icon coloured by overall state, with the number of running
-- services next to it. It only reads the state the service entry publishes.

local PANEL_ID = "hb-hello/svc-runner:panel"
local STATE_KEY = "svc_runner.state"

local state = noctalia.state.get(STATE_KEY) or {}

local function isFailed(s)
  return type(s.state) == "string" and s.state:sub(1, 6) == "failed"
end

local function render()
  local services = type(state.services) == "table" and state.services or {}
  local running, failed = 0, 0
  local rows = {}
  for _, s in ipairs(services) do
    if s.running then
      running += 1
      table.insert(rows, { key = s.name, value = s.state })
    elseif isFailed(s) then
      failed += 1
      table.insert(rows, { key = s.name, value = s.state })
    end
  end

  local color = "on_surface"
  if state.available == false or state.error then
    color = "on_surface_variant"
  elseif failed > 0 then
    color = "error"
  elseif running > 0 then
    color = "primary"
  end

  local children = { ui.glyph({ name = "server", size = 16, color = color }) }
  if noctalia.getConfig("show_count") ~= false and running > 0 then
    table.insert(children, ui.label({ text = tostring(running), fontWeight = "bold", color = color }))
  end
  local container = barWidget.isVertical() and ui.column or ui.row
  barWidget.render(container({ gap = 4, align = "center" }, children))

  if state.available == false then
    barWidget.setTooltip(noctalia.tr("widget.tooltip_missing"))
  elseif state.error then
    barWidget.setTooltip(noctalia.tr("widget.tooltip_error"))
  elseif #rows == 0 then
    barWidget.setTooltip(noctalia.tr("widget.tooltip_idle"))
  else
    barWidget.setTooltip(rows)
  end
end

noctalia.state.watch(STATE_KEY, function(value)
  if type(value) == "table" then
    state = value
    render()
  end
end)

render()

function update()
  render() -- picks up a changed show_count setting
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
  noctalia.togglePanel(PANEL_ID)
end
