--!nonstrict
-- Standalone [[desktop_widget]] entry for placing any Widget Maker preset in Noctalia's widget editor.

local Presets = require("./lib/presets.luau")
local Tokens = require("./lib/tokens.luau")
local Renderer = require("./lib/renderer.luau")

local function cfg(key, fallback)
  local v = noctalia.getConfig(key)
  if v == nil then
    return fallback
  end
  return v
end

function update()
  local opts = noctalia.state.get("wm.opts") or {}
  if type(desktopWidget.setWantsSecondTicks) == "function" then
    desktopWidget.setWantsSecondTicks(opts.showSeconds == true)
  end

  local customPresets = noctalia.state.get("wm.customPresets") or {}
  local presetId = cfg("preset_id", "compact-dashboard")
  local preset = Presets.findPreset(presetId, customPresets) or Presets.getBuiltinById("compact-dashboard")

  local snapshot = noctalia.state.get("wm.snapshot") or {}
  local ctx = Tokens.buildContext(snapshot, snapshot.focusedOutput or "", opts)
  local customFontFamily = noctalia.state.get("wm.customFontFamily") or ""

  desktopWidget.render(Renderer.renderCompact(preset, ctx, {
    scale = 1,
    customFontFamily = customFontFamily,
    showBackground = cfg("show_background", true) == true,
    backgroundColor = cfg("background_color", "surface_container/0.86"),
    cornerRadius = tonumber(cfg("corner_radius", 12)) or 12,
    padding = tonumber(cfg("padding", 16)) or 16,
  }))
end
