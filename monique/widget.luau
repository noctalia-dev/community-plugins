--!nonstrict
-- Bar widget: icon plus (optionally) the active profile name.
-- Left click toggles the panel, right click opens the Monique GUI.

local PANEL_ID = "torvaldz/monique:panel"

local installed = noctalia.state.get("monique.installed") == true
local active = noctalia.state.get("monique.active") or ""
local binPath = noctalia.state.get("monique.path") or ""

local function render()
  local showLabel = noctalia.getConfig("show_profile_label") == true
  barWidget.setGlyph("device-desktop")

  if not installed then
    barWidget.setText("")
    barWidget.setGlyphColor("error")
    barWidget.setTooltip(noctalia.tr("panel.not-installed"))
    return
  end

  barWidget.setGlyphColor("on_surface")
  barWidget.setText(showLabel and active or "")
  if active ~= "" then
    barWidget.setTooltip(active)
  else
    barWidget.setTooltip(noctalia.tr("panel.no-profile"))
  end
end

noctalia.state.watch("monique.installed", function(value)
  installed = value == true
  render()
end)

noctalia.state.watch("monique.path", function(value)
  binPath = value or ""
end)

noctalia.state.watch("monique.active", function(value)
  active = value or ""
  render()
end)

function update()
  -- Everything is driven by the service state: tick slowly
  noctalia.setUpdateInterval(60000)
  render()
end

function onConfigChanged()
  render()
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
  if binPath ~= "" then
    noctalia.runAsync({ binPath })
  end
end

render()
