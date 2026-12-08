function update()
  local glyph = noctalia.getConfig("glyph") or "layout-grid"
  local label = noctalia.getConfig("label") or ""
  barWidget.render(ui.row({ gap = 6, align = "center" }, {
    ui.glyph({ name = glyph, size = 14 }),
    ui.label({ text = label, visible = label ~= "" }),
  }))
end

function onClick()
  noctalia.togglePanel("dae/metro-launcher:mlauncher")
end
