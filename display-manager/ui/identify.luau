local labels = {}

local function render()
  local name = layer.outputName()
  local number = name and labels[name]
  if not number then
    layer.render(ui.column({}, {}))
    return
  end
  layer.render(ui.column({ width = 184, height = 120, align = "center", justify = "center",
    gap = 4, radius = 18, fill = "primary_container", border = "primary", borderWidth = 2 }, {
    ui.label({ text = tostring(number), fontSize = 56, fontWeight = "bold", color = "on_primary_container" }),
    ui.label({ text = name, fontSize = 14, color = "on_primary_container" }),
  }))
end

labels = noctalia.state.get("identifyDisplays") or {}
render()

noctalia.state.watch("identifyDisplays", function(value)
  labels = value or {}
  render()
end)
