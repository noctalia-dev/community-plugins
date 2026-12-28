--!nonstrict
local TransferView = {}

local TEXT_WIDTH = 972 -- panel width minus its padding; labels wrap only with a maxWidth

local function tr(key)
  return noctalia.tr(key)
end

function TransferView.render(state, actions, closeButton)
  local header = {
    ui.label({ text = tr("transfer.title"), fontSize = 16, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
    ui.button({ glyph = "layout-kanban", variant = "ghost", tooltip = tr("list.show_board"), onClick = actions.showBoard }),
  }
  if closeButton then
    header[#header + 1] = ui.button({ glyph = "close", variant = "ghost", onClick = actions.close })
  end

  local rows = {
    ui.row({ align = "center", gap = 8 }, header),
    ui.label({ text = tr("transfer.hint"), color = "on_surface_variant", maxWidth = TEXT_WIDTH }),
    ui.row({ align = "center", gap = 8 }, {
      -- Uncontrolled: the stable key keeps the typed path across renders.
      ui.input({
        key = "transfer-path",
        value = state.transferPath,
        placeholder = tr("transfer.path_placeholder"),
        flexGrow = 1,
        onChange = actions.setTransferPath,
      }),
      ui.button({ glyph = "file-export", text = tr("transfer.export"), variant = "primary", onClick = actions.exportData }),
      ui.button({ glyph = "file-import", text = tr("transfer.import"), variant = "outline", onClick = actions.importData }),
    }),
  }
  if state.exportWarning ~= nil then
    rows[#rows + 1] = ui.label({ text = state.exportWarning, color = "error", maxWidth = TEXT_WIDTH })
    rows[#rows + 1] = ui.row({ key = "export-confirm", align = "center", gap = 8 }, {
      ui.button({ glyph = "file-export", text = tr("transfer.export_anyway"), variant = "destructive", onClick = actions.confirmExport }),
      ui.button({ text = tr("board.cancel"), variant = "ghost", onClick = actions.cancelExport }),
    })
  end
  if state.transferStatus ~= nil then
    rows[#rows + 1] = ui.label({
      text = state.transferStatus.text,
      maxWidth = TEXT_WIDTH,
      color = state.transferStatus.failed and "error" or "primary",
    })
  end

  local confirmed = state.wipeConfirmed
  local wipeWord = tr("transfer.wipe_word")
  local wipeHint = noctalia.tr("transfer.wipe_hint", { workspace = tr("board.default_workspace"), word = wipeWord })
  rows[#rows + 1] = ui.separator()
  rows[#rows + 1] = ui.label({ text = tr("transfer.wipe_title"), fontWeight = "bold", color = "on_surface" })
  rows[#rows + 1] = ui.label({ text = wipeHint, color = "on_surface_variant", maxWidth = TEXT_WIDTH })
  rows[#rows + 1] = ui.row({ align = "center", gap = 8 }, {
    -- A fresh key after a wipe remounts the uncontrolled input, which clears it.
    ui.input({
      key = "wipe-confirm-" .. state.inputRev,
      placeholder = noctalia.tr("transfer.wipe_placeholder", { word = wipeWord }),
      flexGrow = 1,
      onChange = actions.setWipeConfirm,
    }),
    ui.button({
      key = "wipe" .. (confirmed and "" or "-locked"),
      glyph = "trash",
      text = tr("transfer.wipe"),
      variant = "destructive",
      enabled = confirmed,
      onClick = actions.wipeAll,
    }),
  })

  return ui.column({ key = "transfer-root", flexGrow = 1, gap = 12 }, rows)
end

return TransferView
