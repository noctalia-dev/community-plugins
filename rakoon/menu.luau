--!nonstrict

local function item(glyph, label, action)
  return ui.button({
    glyph = glyph,
    text = label,
    variant = "ghost",
    contentAlign = "start",
    onClick = function()
      panel.close()
      action()
    end,
  })
end

function onOpen()
  local detached = noctalia.state.get("detached") == true
  panel.render(ui.column({ flexGrow = 1, gap = 2, align = "stretch" }, {
    item(
      detached and "arrow-back-up" or "device-desktop",
      noctalia.tr(detached and "menu.recall" or "menu.detach"),
      function()
        noctalia.state.set("detached", not detached)
      end
    ),
    item("arrows-move", noctalia.tr("menu.place"), function()
      noctalia.state.set("place", true)
    end),
    item("settings", noctalia.tr("menu.settings"), function()
      noctalia.openSettings()
    end),
  }))
end
