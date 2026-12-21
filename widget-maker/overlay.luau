--!nonstrict
-- Full-screen desktop overlay layer for Widget Maker (click-through, bottom layer over wallpaper).

local Presets = require("./lib/presets.luau")
local Tokens = require("./lib/tokens.luau")
local Renderer = require("./lib/renderer.luau")

local function renderOverlay()
  local opts = noctalia.state.get("wm.opts") or {}
  local showSeconds = opts.showSeconds == true
  noctalia.setUpdateInterval(showSeconds and 1000 or 2000)

  local enabled = noctalia.state.get("wm.overlayEnabled")
  local visible = noctalia.state.get("wm.overlayVisible")
  local respectDw = noctalia.state.get("wm.respectDesktopWidgets")
  local dwEnabled = true
  if respectDw ~= false and type(noctalia.getSetting) == "function" then
    local ok, val = pcall(function() return noctalia.getSetting("desktop_widgets.enabled") end)
    if ok and val == false then
      dwEnabled = false
    end
  end
  if enabled == false or visible == false or not dwEnabled then
    layer.render(ui.box({ key = "wm-hidden", fill = "#00000000", width = 1, height = 1 }))
    return
  end

  local customPresets = noctalia.state.get("wm.customPresets") or {}
  local activeId = noctalia.state.get("wm.activePreset") or "swiss-lab"
  local draftPreview = noctalia.state.get("wm.draftPreview")
  local preset
  if type(draftPreview) == "table" and type(draftPreview.elements) == "table" then
    preset = draftPreview
  else
    preset = Presets.findPreset(activeId, customPresets) or Presets.getBuiltinById("swiss-lab")
  end

  local snapshot = noctalia.state.get("wm.snapshot") or {}
  local outputName = ""
  if type(layer.outputName) == "function" then
    local ok, name = pcall(function() return layer.outputName() end)
    if ok and type(name) == "string" then
      outputName = name
    end
  end

  local ctx = Tokens.buildContext(snapshot, outputName, opts)
  local customFontFamily = noctalia.state.get("wm.customFontFamily") or ""

  layer.render(Renderer.renderOverlay(preset, ctx, {
    scale = 1,
    customFontFamily = customFontFamily,
    elementGap = 6,
  }))
end

function update()
  renderOverlay()
end

if noctalia.state and type(noctalia.state.watch) == "function" then
  noctalia.state.watch("wm.activePreset", renderOverlay)
  noctalia.state.watch("wm.customPresets", renderOverlay)
  noctalia.state.watch("wm.draftPreview", renderOverlay)
  noctalia.state.watch("wm.overlayEnabled", renderOverlay)
  noctalia.state.watch("wm.overlayVisible", renderOverlay)
  noctalia.state.watch("wm.customFontFamily", renderOverlay)
end
