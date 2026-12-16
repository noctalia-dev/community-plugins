--!nonstrict
-- Capture Center - bar indicator.
--
-- One glyph per sensor in use (camera, microphone, screen sharing), tinted like the macOS
-- recording indicators. Hidden while nothing captures unless `hide_when_idle` is off.
-- Click opens the panel; the tooltip names the apps.

local PANEL_ID = "voltcrash/capture-center:panel"

local SENSORS = {
  { kind = "camera", glyph = "video", colorKey = "camera_color" },
  { kind = "mic", glyph = "microphone", colorKey = "mic_color" },
  { kind = "screen", glyph = "screen-share", colorKey = "screen_color" },
}

local snapshot = noctalia.state.get("snapshot")

local function appNames(apps)
  local names = {}
  for _, app in apps do
    table.insert(names, app.name)
  end
  return table.concat(names, ", ")
end

local function render()
  local hideIdle = noctalia.getConfig("hide_when_idle") ~= false
  local glyphs, rows = {}, {}
  for _, sensor in SENSORS do
    local apps = snapshot and snapshot[sensor.kind] and snapshot[sensor.kind].apps or {}
    local active = #apps > 0
    if active or not hideIdle then
      table.insert(glyphs, ui.glyph({
        key = sensor.kind,
        name = sensor.glyph,
        size = 15,
        color = if active then noctalia.getConfig(sensor.colorKey) else "on_surface_variant/0.5",
      }))
    end
    if active then
      table.insert(rows, { key = noctalia.tr(`sensors.{sensor.kind}`), value = appNames(apps) })
    end
  end

  barWidget.setVisible(#glyphs > 0)
  if #rows > 0 then
    barWidget.setTooltip(rows)
  else
    barWidget.setTooltip(noctalia.tr("widget.idle"))
  end
  local container = if barWidget.isVertical() then ui.column else ui.row
  barWidget.render(container({ gap = 6, align = "center" }, glyphs))
end

noctalia.state.watch("snapshot", function(value)
  snapshot = value
  render()
end)

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

render()
