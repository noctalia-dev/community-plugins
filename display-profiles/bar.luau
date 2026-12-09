--!nonstrict
-- Bar widget for Display Profiles: shows this monitor's refresh rate and scale.
--   left click   open the popup to edit monitors
--   right click  re-apply profiles to every monitor
--   tooltip      every connected monitor

local outputs = {}

local function load(value)
  local list = type(value) == "string" and noctalia.json.decode(value) or nil
  outputs = type(list) == "table" and list or {}
end

local function fmtScale(s)
  local text = string.format("%.2f", s):gsub("0+$", ""):gsub("%.$", "")
  return text
end

local function myConnector()
  return barWidget.outputName() or noctalia.focusedOutputName()
end

local function render()
  barWidget.setGlyph(noctalia.getConfig("glyph") or "device-desktop")

  local mine = nil
  local rows = {}
  local connector = myConnector()
  for _, o in ipairs(outputs) do
    if o.connector == connector then
      mine = o
    end
    if o.enabled == false then
      table.insert(rows, string.format("%s  %s\n%s", o.connector, o.name, noctalia.tr("panel.off")))
    else
      table.insert(rows, string.format("%s  %s\n%dx%d @ %dHz  ·  ×%s", o.connector, o.name, o.width, o.height, o.hz, fmtScale(o.scale)))
    end
  end

  if mine and noctalia.getConfig("show_text") ~= false and not barWidget.isVertical() then
    barWidget.setText(string.format("%dHz ×%s", mine.hz, fmtScale(mine.scale)))
  else
    barWidget.setText("")
  end

  table.insert(rows, noctalia.tr("widget.hint"))
  barWidget.setTooltip(table.concat(rows, "\n\n"))
end

noctalia.state.watch("snapshot", function(value)
  load(value)
  render()
end)

function update()
  noctalia.setUpdateInterval(60000)
  render()
end

function onClick()
  noctalia.togglePanel("tiehung23/display-profiles:panel")
end

function onRightClick()
  noctalia.state.set("apply_request", os.clock())
end


load(noctalia.state.get("snapshot"))
render()
