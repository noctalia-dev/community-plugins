--!nonstrict
local M = {}
local tr = noctalia.tr

-- Native inputs use a 6 px radius, a surface_container fill and an outline_variant
-- border. Those roles need plugin API 43, so translucent on_surface stands in.
local FIELD_RADIUS = 6
local FIELD_FILL = "on_surface/0.07"
local FIELD_BORDER = "on_surface/0.2"
-- Category and subcategory sit side by side; flex growth does not reach
-- the controls inside a field, so each half gets a fixed width.
local HALF_WIDTH = 242

local function errorLabel(message)
  return ui.label({ text = message or "", visible = message ~= nil, color = "error", fontSize = 12 })
end

local function field(label, control, message, width)
  return ui.column({ gap = 6, width = width }, {
    ui.label({ text = label, fontSize = 12, color = "on_surface_variant" }),
    control,
    errorLabel(message),
  })
end

local function indexOf(names, value)
  for index, name in ipairs(names) do
    if name == value then return index end
  end
  return nil
end

-- A dropdown of existing names with "None" first and "New…" last. Choosing
-- "New…" swaps it for a text field until the user returns to the list.
local function picker(spec)
  if spec.creating then
    return ui.row({ key = spec.key .. "-new", gap = 4, align = "center", width = spec.width }, {
      ui.input({ key = spec.key .. "-input-" .. spec.session, value = spec.value, focus = true, width = spec.width - 36,
        placeholder = spec.placeholder, onChange = spec.onType }),
      ui.button({ glyph = "x", tooltip = tr("editor.use_existing"), variant = "ghost", width = 32, controlSize = "sm",
        onClick = spec.onCancelNew }),
    })
  end
  local options = { tr("editor.none") }
  for _, name in ipairs(spec.names) do table.insert(options, name) end
  table.insert(options, tr("editor.new_option"))
  return ui.select({ key = spec.key .. "-select", options = options, enabled = spec.enabled, width = spec.width,
    selectedIndex = spec.value ~= "" and (indexOf(spec.names, spec.value) or 0) or 0,
    onChange = function(value)
      local index = tonumber(value) or 0
      if index == 0 then
        spec.onSelect("")
      elseif index > #spec.names then
        spec.onNew()
      else
        spec.onSelect(spec.names[index])
      end
    end })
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
  local subcategoryNames = (not form.newCategory and form.subcategories[form.category]) or {}

  local function setCategory(name)
    form.category, form.newCategory = name, false
    if form.newSubcategory or not indexOf(form.subcategories[name] or {}, form.subcategory) then
      form.subcategory, form.newSubcategory = "", false
    end
    clearError("subcategory")
    callbacks.changed()
  end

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
      ui.label({ text = form.existing and tr("editor.edit") or tr("editor.new"), fontSize = 17,
        fontWeight = "medium", flexGrow = 1 }),
      ui.button({ key = "pin", glyph = "pin", tooltip = tr(form.pinned and "editor.unpin" or "editor.pin"),
        variant = "ghost", width = 32, controlSize = "sm", selected = form.pinned,
        onClick = function() form.pinned = not form.pinned; callbacks.changed() end }),
      ui.button({ key = "close", glyph = "x", tooltip = tr("close"), variant = "ghost", width = 32, controlSize = "sm",
        onClick = callbacks.cancel }),
    }),
    ui.scroll({ flexGrow = 1 }, { ui.column({ gap = 14, paddingH = 16, paddingV = 4 }, {
      field(tr("editor.title"), ui.input({ key = "title-" .. session, value = form.title, focus = true,
        placeholder = tr("editor.title_hint"), onChange = function(value) form.title = value; clearError("title") end }),
        errors.title),
      ui.row({ gap = 8 }, {
        field(tr("editor.category"), picker({
          key = "category", session = session, width = HALF_WIDTH, names = form.categories, value = form.category,
          creating = form.newCategory, enabled = true, placeholder = tr("editor.new_category"),
          onSelect = setCategory,
          onNew = function() form.category, form.newCategory = "", true; form.subcategory, form.newSubcategory = "", false; callbacks.changed() end,
          onCancelNew = function() setCategory("") end,
          onType = function(value) form.category = value; clearError("subcategory") end,
        }), nil, HALF_WIDTH),
        field(tr("editor.subcategory"), picker({
          key = "subcategory", session = session, width = HALF_WIDTH, names = subcategoryNames, value = form.subcategory,
          creating = form.newSubcategory, enabled = form.newCategory or form.category ~= "",
          placeholder = tr("editor.new_subcategory"),
          onSelect = function(name) form.subcategory, form.newSubcategory = name, false; clearError("subcategory"); callbacks.changed() end,
          onNew = function() form.subcategory, form.newSubcategory = "", true; callbacks.changed() end,
          onCancelNew = function() form.subcategory, form.newSubcategory = "", false; callbacks.changed() end,
          onType = function(value) form.subcategory = value; clearError("subcategory") end,
        }), errors.subcategory, HALF_WIDTH),
      }),
      field(tr("editor.text"), ui.column({ radius = FIELD_RADIUS, borderWidth = 1, fill = FIELD_FILL,
        border = errors.text and "error" or FIELD_BORDER }, {
        ui.input({ key = "text-" .. session, value = form.text, multiline = true, height = 260, frameVisible = false,
          placeholder = tr("editor.text_hint"), onChange = function(value) form.text = value; clearError("text") end }),
      }), errors.text),
      errorLabel(form.error),
    }) }),
    ui.separator({}),
    ui.row({ gap = 8, paddingH = 16, paddingV = 12, align = "center" }, footer),
  })
end

return M
