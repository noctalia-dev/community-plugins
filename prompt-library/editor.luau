--!nonstrict
local M = {}
local tr = noctalia.tr

local function errorLabel(message)
  return ui.label({ text = message or "", visible = message ~= nil, color = "error", fontSize = 12 })
end

local function field(label, control, message)
  return ui.column({ gap = 6 }, {
    ui.label({ text = label, fontSize = 12, color = "on_surface_variant" }),
    control,
    errorLabel(message),
  })
end

function M.render(form, callbacks)
  local errors = form.errors or {}
  local function clearError(key)
    if errors[key] or form.error then
      errors[key], form.error = nil, nil
      callbacks.changed()
    end
  end
  local session = form.session
  local categories = form.categories or {}
  local categoryHint = #categories > 0 and tr("editor.category_existing", { names = table.concat(categories, ", ") })
    or tr("editor.category_hint")

  local footer
  if form.confirmDelete then
    footer = {
      ui.label({ key = "confirm-label", text = tr("editor.delete_confirm"), flexGrow = 1, color = "error", fontSize = 12 }),
      ui.button({ key = "confirm-cancel", text = tr("cancel"), variant = "ghost", onClick = callbacks.cancelDelete }),
      ui.button({ key = "confirm-delete", text = tr("delete"), variant = "destructive", onClick = callbacks.confirmDelete }),
    }
  else
    footer = {
      ui.button({ key = "delete", glyph = "trash", tooltip = tr("delete"), variant = "ghost", width = 32, controlSize = "sm",
        visible = form.existing, onClick = callbacks.delete }),
      ui.spacer({ key = "footer-spacer", flexGrow = 1 }),
      ui.button({ key = "cancel", text = tr("cancel"), variant = "ghost", onClick = callbacks.cancel }),
      ui.button({ key = "save", text = tr("editor.save"), variant = "default", onClick = callbacks.save }),
    }
  end

  return ui.column({ key = "editor-" .. session, flexGrow = 1, gap = 0 }, {
    ui.row({ gap = 8, align = "center", paddingH = 16, paddingV = 12 }, {
      ui.button({ glyph = "arrow-left", tooltip = tr("back"), variant = "ghost", width = 32, controlSize = "sm",
        onClick = callbacks.cancel }),
      ui.label({ text = form.existing and tr("editor.edit") or tr("editor.new"), fontSize = 17,
        fontWeight = "medium", flexGrow = 1 }),
    }),
    ui.scroll({ flexGrow = 1 }, { ui.column({ gap = 14, paddingH = 16, paddingV = 4 }, {
      field(tr("editor.title"), ui.input({ key = "title-" .. session, value = form.title, focus = true,
        placeholder = tr("editor.title_hint"), onChange = function(value) form.title = value; clearError("title") end }),
        errors.title),
      ui.row({ gap = 8 }, {
        ui.column({ flexGrow = 1 }, { field(tr("editor.category"), ui.input({ key = "category-" .. session,
          value = form.category, placeholder = tr("editor.optional"),
          onChange = function(value) form.category = value; clearError("subcategory") end }), nil) }),
        ui.column({ flexGrow = 1 }, { field(tr("editor.subcategory"), ui.input({ key = "subcategory-" .. session,
          value = form.subcategory, placeholder = tr("editor.optional"),
          onChange = function(value) form.subcategory = value; clearError("subcategory") end }), errors.subcategory) }),
      }),
      ui.label({ text = categoryHint, fontSize = 12, color = "on_surface_variant", maxLines = 2 }),
      field(tr("editor.text"), ui.input({ key = "text-" .. session, value = form.text, multiline = true, height = 200,
        placeholder = tr("editor.text_hint"), onChange = function(value) form.text = value; clearError("text") end }),
        errors.text),
      ui.row({ gap = 10, align = "center" }, {
        ui.toggle({ checked = form.pinned, onChange = function(value) form.pinned = value == "true"; callbacks.changed() end }),
        ui.label({ text = tr("editor.pinned"), flexGrow = 1 }),
      }),
      errorLabel(form.error),
    }) }),
    ui.separator({}),
    ui.row({ gap = 8, paddingH = 16, paddingV = 12, align = "center" }, footer),
  })
end

return M
