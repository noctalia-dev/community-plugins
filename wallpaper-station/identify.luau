--!nonstrict
-- Identify monitors: each instance draws on one monitor and shows that monitor's name, model
-- and connector in large type while the core keeps the layer up (about two seconds).
local theme = require("./lib/ui/theme.luau")
local util = require("./lib/util.luau")

local OUTPUT = (layer and layer.outputName()) or "output"

local function render()
  local info = noctalia.state.get("identify")
  local entry = type(info) == "table" and type(info.outputs) == "table" and info.outputs[OUTPUT] or nil
  local label = entry and entry.label or OUTPUT
  local detail = entry and entry.detail or OUTPUT
  layer.render(ui.column({ flexGrow = 1, align = "center", justify = "center", opacity = 1 }, {
    ui.column({ padding = 32, gap = 8, radius = theme.radius(24), fill = theme.colors.surface .. "/0.92", align = "center", border = theme.accent(), borderWidth = 3, flexGrow = 0, opacity = 1 }, {
      ui.label({ text = label, fontSize = 72, fontWeight = "bold", color = theme.accent(), flexGrow = 0, opacity = 1 }),
      ui.label({ text = detail, fontSize = theme.font.title, color = theme.colors.text, flexGrow = 0, opacity = 1 }),
      -- Position names change when a monitor is added or moved; a fixed name is one setting away.
      ui.label({ text = util.tr("identify.hint"), fontSize = theme.font.body, color = theme.colors.muted, flexGrow = 0, opacity = 1 }),
    }),
  }))
end

noctalia.state.watch("identify", render)
render()
