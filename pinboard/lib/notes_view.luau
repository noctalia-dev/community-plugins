--!nonstrict
-- The node trees of the Notes tab: the notes board (header, grid of NoteCards,
-- empty and error states) and the edit view. Pure: it builds tables from a
-- model and handlers and touches no host state; `kit` carries the host's `ui`
-- constructors, the translators and the pure libs.
--
-- Colours map the approved mockup onto the host's theme roles. A card colour
-- is a layer: the preset hex with alpha over a surface_container node, because
-- the host paints one fill per node and a "/alpha" suffix only works on roles.
-- ui.button has no fill, radius or border props, so the header buttons are rows
-- (as the Pinned tab's pin button is); only the card's dots and X are real
-- ui.buttons. The card's menu is drawn inside the card: three rows replace its
-- title and preview.
local M = {}

M.DRAG_TYPE = "pinboard-note"
M.GRID_GAP = 8
M.CARD_HEIGHT = 104
M.ROW_HEIGHT = M.CARD_HEIGHT + M.GRID_GAP
local CARD_PAD_H = 12
local CARD_PAD_V = 10
local SWATCH = 26
local SWATCH_CELL = 34
local DIM = "on_surface_variant/0.6"

-- A 34 px button made of a row. kind: "outline" | "primary" | "ghost".
-- A disabled one has no onClick and is dimmed. `tail` (optional) is extra room
-- on the right: a row's paddingH is the same on both sides.
local function headerButton(kit, spec)
  local ui = kit.ui
  local props = {
    key = spec.key,
    height = 34,
    radius = 9,
    paddingH = spec.paddingH,
    gap = spec.gap,
    align = "center",
    justify = "center",
  }
  local color
  if spec.kind == "outline" then
    props.border = "outline_variant"
    props.borderWidth = 1
    color = spec.enabled and "on_surface/0.85" or DIM
  elseif spec.kind == "primary" then
    props.fill = spec.enabled and "primary_container" or "surface_container"
    color = spec.enabled and "on_primary_container" or DIM
  else
    color = "on_surface"
  end
  props.onClick = spec.enabled and spec.onClick or nil
  local glyph = ui.glyph({ name = spec.glyph, size = 16, color = color })
  local label = ui.label({ text = spec.text, fontSize = 13, fontWeight = spec.weight, color = color })
  if spec.tail == nil then
    return ui.row(props, { glyph, label })
  end
  -- boxes instead of the row's gap, which would also widen the tail
  props.gap = 0
  return ui.row(props, {
    glyph,
    ui.box({ width = spec.gap, height = 1 }),
    label,
    ui.box({ width = spec.tail, height = 1 }),
  })
end

local function exportAllButton(kit, enabled, onClick)
  return headerButton(kit, {
    key = "note-export-all",
    kind = "outline",
    glyph = "arrow-bar-to-down",
    text = kit.tr("panel.export_all"),
    weight = "medium",
    paddingH = 12,
    gap = 6,
    enabled = enabled,
    onClick = onClick,
  })
end

local function newButton(kit, enabled, onClick)
  return headerButton(kit, {
    key = "note-new",
    kind = "primary",
    glyph = "plus",
    text = kit.tr("panel.new_note"),
    weight = "semibold",
    paddingH = 14,
    gap = 6,
    enabled = enabled,
    onClick = onClick,
  })
end

-- The left text of the header: the count, with the reason when "New" is
-- unavailable. Empty with no cards, as in the approved empty state.
local function headerText(kit, model)
  if model.blocked then
    return kit.tr("panel.notes_read_only")
  elseif model.count == 0 then
    return ""
  elseif model.limited then
    return kit.tr("panel.note_count_limited", { count = model.count, limit = kit.notes.MAX_CARDS })
  end
  return kit.trp("panel.note_count", model.count)
end

-- model: { count, blocked, limited, canNew, refusal }, h: { new, exportAll }.
function M.header(kit, model, h)
  local ui = kit.ui
  local text = model.refusal or headerText(kit, model)
  return ui.row({ key = "notes-header", height = 36, gap = 8, align = "center" }, {
    ui.row({ flexGrow = 1, paddingH = 4, align = "center" }, {
      ui.label({
        key = "notes-count",
        text = text,
        fontSize = 12,
        color = model.refusal and "error" or "on_surface_variant",
        maxLines = 1,
        flexGrow = 1,
      }),
    }),
    exportAllButton(kit, model.count > 0 and not model.blocked, h.exportAll),
    newButton(kit, model.canNew, h.new),
  })
end

-- The three rows of a card's menu, in order: action, glyph, label key, colour.
local MENU_ROWS = {
  { action = "open", glyph = "pencil", text = "panel.open", color = "on_surface" },
  { action = "export", glyph = "arrow-bar-to-down", text = "panel.export_txt", color = "on_surface" },
  { action = "delete", glyph = "trash", text = "panel.delete", color = "error" },
}
local MENU_ROW_HEIGHT = 28
local MENU_HOVER_FILL = "on_surface/0.12"
-- The menu's own surface: it leaves MENU_INSET px of the card's colour around
-- it, and its padding puts the rows and the X where the content and the dots are.
local MENU_INSET = 4

-- The menu drawn in place of the title and the preview: three rows of 28 px.
-- A row has a fill only while the pointer is on it (a dropped fill goes back to
-- none, declarative-ui.mdx). h: { action(name, id), hover(id, name, state) }.
local function menuColumn(kit, id, hovered, h)
  local ui = kit.ui
  local rows = {}
  for i, spec in ipairs(MENU_ROWS) do
    rows[i] = ui.row({
      key = "menu-" .. spec.action .. ":" .. id,
      height = MENU_ROW_HEIGHT,
      radius = 7,
      paddingH = 8,
      gap = 8,
      align = "center",
      fill = hovered == spec.action and MENU_HOVER_FILL or nil,
      onClick = function()
        h.action(spec.action, id)
      end,
      onHover = function(state)
        h.hover(id, spec.action, state)
      end,
    }, {
      ui.glyph({ name = spec.glyph, size = 15, color = spec.color }),
      ui.label({ text = kit.tr(spec.text), fontSize = 13, color = spec.color, maxLines = 1 }),
    })
  end
  return ui.column({ flexGrow = 1, align = "stretch" }, rows)
end

-- The title and the preview, in a drag source that covers them with its input.
local function summaryColumn(kit, note, h)
  local ui = kit.ui
  local id = note.id
  local titled = note.title ~= ""
  local titleLabel = ui.label({
    text = titled and note.title or kit.tr("panel.untitled"),
    fontSize = 13,
    fontWeight = titled and "semibold" or "medium",
    color = titled and "on_surface" or "on_surface_variant",
    maxLines = 1,
    height = 18,
  })
  local previewLabel = ui.label({
    text = kit.view.flatPreview(note.preview),
    fontSize = 12,
    color = "on_surface/0.85",
    maxLines = 3,
  })
  return ui.dragSource({
    key = "card:" .. id,
    flexGrow = 1,
    height = M.CARD_HEIGHT - 2 * CARD_PAD_V,
    dragType = M.DRAG_TYPE,
    payload = id,
    grabCursor = false,
    previewAncestor = 2,
    onClick = function()
      h.open(id)
    end,
  }, {
    ui.column({ flexGrow = 1, gap = 4 }, { titleLabel, previewLabel }),
  })
end

-- The button at the right of the card: dots that open the menu (left or right
-- click), or an X that closes it. The two have their own keys: a button keeps
-- its callbacks while its key stays (ui_tree_reconciler.cpp:2142-2155). No
-- tooltip: the host's tooltip covered the menu.
local function menuButton(kit, id, isOpen, h)
  if isOpen then
    return kit.ui.button({
      key = "close:" .. id,
      glyph = "x",
      glyphSize = 14,
      variant = "ghost",
      width = 22,
      height = 18,
      onClick = h.menuClose,
    })
  end
  return kit.ui.button({
    key = "menu:" .. id,
    glyph = "dots-vertical",
    glyphSize = 14,
    variant = "ghost",
    width = 22,
    height = 18,
    onClick = function()
      h.menuOpen(id)
    end,
    onRightClick = function()
      h.menuOpen(id)
    end,
  })
end

-- The open menu: the rows and the X on an opaque, outlined surface, so it reads
-- as a popup and not as part of the card.
local function menuSurface(kit, id, hovered, h)
  return kit.ui.row({
    key = "menu-surface:" .. id,
    flexGrow = 1,
    height = M.CARD_HEIGHT - 2 * MENU_INSET,
    radius = 8,
    fill = "surface_container_high",
    border = "outline_variant",
    borderWidth = 1,
    paddingH = CARD_PAD_H - MENU_INSET,
    paddingV = CARD_PAD_V - MENU_INSET,
    gap = 4,
    align = "start",
  }, { menuColumn(kit, id, hovered, h), menuButton(kit, id, true, h) })
end

-- One NoteCard: a drop zone (the surface), the colour layer, the content and the
-- dots button. The content is the drag source with the title and the preview.
-- While the card's menu is open the menu's surface replaces both (and the face
-- is no longer a click target, so the padding does not open the card). The drag
-- source covers its whole area with its own input, so the button is its
-- sibling, as in the Pinned tab row. The drop zone stays either way.
-- h: { open(id), menuOpen(id), menuClose(), action(name, id),
--      hover(id, name, state), drop(payload, id) }; menu: { id, hover } or nil.
local function card(kit, note, h, menu)
  local ui = kit.ui
  local id = note.id
  local isOpen = menu ~= nil and menu.id == id
  local fill = kit.notes.colorHex(note.color) .. kit.notes.FILL_ALPHA
  local children = isOpen and { menuSurface(kit, id, menu.hover, h) }
    or { summaryColumn(kit, note, h), menuButton(kit, id, false, h) }
  return ui.dropZone({
    key = "drop:" .. id,
    flexGrow = 1,
    height = M.CARD_HEIGHT,
    radius = 10,
    fill = "surface_container",
    accepts = { M.DRAG_TYPE },
    value = id,
    onDrop = function(payload, value)
      h.drop(payload, value)
    end,
  }, {
    ui.row({
      key = "face:" .. id,
      height = M.CARD_HEIGHT,
      radius = 10,
      fill = fill,
      paddingH = isOpen and MENU_INSET or CARD_PAD_H,
      paddingV = isOpen and MENU_INSET or CARD_PAD_V,
      gap = 4,
      align = "start",
      onClick = (not isOpen) and function()
        h.open(id)
      end or nil,
    }, children),
  })
end

-- One grid row of `columns` cells. The row carries the spacing under it (the
-- same on every row, so the groups of a long grid need no gap), and a short
-- row is filled with empty cells of the same share.
local function gridRow(kit, cells, columns, index)
  local ui = kit.ui
  local children = {}
  for i, cell in ipairs(cells) do
    children[i] = cell
  end
  for i = #cells + 1, columns do
    children[i] = ui.box({ key = "fill:" .. index .. ":" .. i, flexGrow = 1, height = M.CARD_HEIGHT })
  end
  return ui.row({ key = "nrow:" .. index, height = M.ROW_HEIGHT, gap = M.GRID_GAP, align = "start" }, children)
end

-- notes: the published list in order. h and menu as for card.
function M.grid(kit, notes, columns, h, menu)
  local cards = {}
  for i, note in ipairs(notes) do
    cards[i] = card(kit, note, h, menu)
  end
  local rows = {}
  for index, cells in ipairs(kit.view.gridRows(cards, columns)) do
    rows[index] = gridRow(kit, cells, columns, index)
  end
  return kit.ui.scroll({ key = "notes-list", flexGrow = 1 }, kit.view.capChildren(kit.ui, rows, "ngrp"))
end

-- The Back button of the edit view.
local function backButton(kit, onClick)
  return headerButton(kit, {
    key = "note-back",
    kind = "ghost",
    glyph = "chevron-left",
    text = kit.tr("panel.back"),
    weight = "medium",
    paddingH = 8,
    tail = 4,
    gap = 4,
    enabled = true,
    onClick = onClick,
  })
end

-- The status: the "too long" message, "Saved", or nothing.
local function status(kit, edit)
  local ui = kit.ui
  local children = {}
  if edit ~= nil and edit.message ~= nil then
    children[1] = ui.label({ key = "note-message", text = edit.message, fontSize = 12, color = "error", maxLines = 2 })
  elseif edit ~= nil and edit.saved then
    children[1] = ui.glyph({ name = "check", size = 14, color = "on_surface_variant" })
    children[2] = ui.label({ key = "note-saved", text = kit.tr("panel.saved"), fontSize = 12, color = "on_surface_variant" })
  end
  return ui.row({ key = "note-status", flexGrow = 1, gap = 5, paddingH = 4, align = "center", justify = "end" }, children)
end

-- The six round swatches. Each sits in a 34 px cell so that the selected one
-- can draw its gap ring and its outer ring inside the cell.
local function swatches(kit, current, onPick)
  local ui = kit.ui
  local cells = {}
  for i, key in ipairs(kit.notes.COLOR_KEYS) do
    local selected = key == current
    local disc = ui.row({ width = SWATCH, height = SWATCH, radius = SWATCH / 2, fill = "surface_container" }, {
      ui.box({
        width = SWATCH,
        height = SWATCH,
        radius = SWATCH / 2,
        fill = kit.notes.colorHex(key) .. kit.notes.SWATCH_ALPHA,
        border = (not selected) and "on_surface/0.12" or nil,
        borderWidth = (not selected) and 1 or nil,
      }),
    })
    cells[i] = ui.row({
      key = "swatch:" .. key,
      width = SWATCH_CELL,
      height = SWATCH_CELL,
      radius = SWATCH_CELL / 2,
      fill = selected and "surface" or nil,
      border = selected and "on_surface" or nil,
      borderWidth = selected and 2 or nil,
      align = "center",
      justify = "center",
      onClick = function()
        onPick(key)
      end,
    }, { disc })
  end
  return ui.row({ key = "swatches", height = SWATCH_CELL, paddingH = 12, gap = 2, align = "center" }, cells)
end

local function spacer(kit, height)
  return kit.ui.box({ height = height })
end

-- model: { id, seed, gens, draft, focus }, h: { text(field, seed, gen, value), color(key) }.
local function editCard(kit, edit, h)
  local ui = kit.ui
  local draft, gens, seed = edit.state.draft, edit.state.gens, edit.seed
  local title = ui.column({ paddingH = 14 }, {
    ui.input({
      key = "note-title:" .. seed .. ":" .. gens.title,
      height = 36,
      value = draft.title,
      placeholder = kit.tr("panel.note_title"),
      fontSize = 16,
      frameVisible = false,
      focus = edit.focus == "title",
      onChange = function(value)
        h.text("title", seed, gens.title, value)
      end,
    }),
    ui.separator({ thickness = 1, color = "on_surface/0.12" }),
  })
  local content = ui.column({ flexGrow = 1, paddingH = 14 }, {
    ui.input({
      key = "note-body:" .. seed .. ":" .. gens.body,
      flexGrow = 1,
      value = draft.body,
      placeholder = kit.tr("panel.note_body"),
      fontSize = 13,
      multiline = true,
      frameVisible = false,
      focus = edit.focus == "body",
      onChange = function(value)
        h.text("body", seed, gens.body, value)
      end,
    }),
  })
  local layer = ui.column({
    key = "note-card-fill",
    flexGrow = 1,
    radius = 12,
    fill = kit.notes.colorHex(draft.color) .. kit.notes.FILL_ALPHA,
  }, {
    spacer(kit, 10),
    swatches(kit, draft.color, h.color),
    spacer(kit, 8),
    title,
    spacer(kit, 10),
    content,
    spacer(kit, 14),
  })
  return ui.column({ key = "note-card", flexGrow = 1, radius = 12, fill = "surface_container" }, { layer })
end

-- The edit view under the tab bar: Back and the status, then the card, or
-- the loading state until the answer arrives (edit == nil).
function M.edit(kit, edit, h)
  local ui = kit.ui
  local header = ui.row({ key = "note-edit-header", height = 36, gap = 8, align = "center" }, {
    backButton(kit, h.back),
    status(kit, edit),
  })
  if edit == nil then
    return header, kit.stateBlock("loader-2", 28, "primary", kit.tr("panel.note_loading"), nil)
  end
  return header, editCard(kit, edit, h)
end

-- Under the header when there is nothing to list.
function M.emptyBody(kit)
  return kit.stateBlock(
    "layout-grid-add",
    40,
    "on_surface_variant/0.6",
    kit.tr("panel.notes_empty_title"),
    kit.tr("panel.notes_empty_hint"),
    300
  )
end

function M.loadingBody(kit)
  return kit.stateBlock("loader-2", 28, "primary", kit.tr("panel.notes_loading"), nil)
end

function M.blockedBody(kit)
  return kit.stateBlock(
    "alert-triangle",
    40,
    "on_surface_variant/0.6",
    kit.tr("panel.notes_blocked_title"),
    kit.tr("panel.notes_blocked_hint")
  )
end

return M
