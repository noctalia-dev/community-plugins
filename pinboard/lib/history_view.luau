--!nonstrict
-- The node tree of the history column (the left pane of the wide panel): a
-- header and the list of entries, or the empty state. Pure: it builds tables
-- from row models (lib/history.luau) and handlers and touches no host state;
-- `kit` carries the host's `ui` constructors, the translators and `view`.
--
-- Colours map the approved mockup onto the host's theme roles, as the Pinned tab
-- rows do. Widgets are picked for what the host lets them carry:
--   * a label and a glyph take no tooltip, so the lock glyph sits in a row that
--     has one, and the image hint is the tooltip of the image row;
--   * ui.button has no colour prop, so the pinned state (a primary check on no
--     fill) is a row with a glyph, not a button;
--   * a row's padding is the same on both sides, so the text body pads 6 and
--     the row 6, which gives the mockup's 12 on the left and 6 before the pin.
-- A handler holds only the id of its entry, never the row model: the host keeps
-- the handlers of the last render after the panel closes, and the model has the
-- preview, which can be a password.
-- Every key starts with "h" so the Pinned tab specs that count "row:" or "gap:"
-- keys never see these.
local M = {}

local ROW_GAP = 4
local ACTION_SIZE = 32

local function header(kit)
  local ui = kit.ui
  return ui.row({ key = "h-header", height = 40, paddingH = 4, gap = 8, align = "center" }, {
    ui.glyph({ name = "history", size = 16, color = "on_surface_variant" }),
    ui.label({ text = kit.tr("panel.history_title"), fontSize = 13, fontWeight = "semibold" }),
  })
end

-- The time line of a row; a locked entry has a lock first, with its tooltip.
-- On a text row the lock's row takes the click too, so a click on the glyph
-- still copies; an image row has no handlers and nothing to click.
local function timeLine(kit, row, handlers)
  local ui = kit.ui
  local id = row.id
  local children = {}
  if row.locked then
    children[1] = ui.row({
      key = "hlock:" .. row.id,
      tooltip = kit.tr("panel.history_locked"),
      align = "center",
      onClick = handlers ~= nil and function()
        handlers.copy(id)
      end or nil,
    }, { ui.glyph({ name = "lock", size = 12, color = "on_surface_variant" }) })
  end
  children[#children + 1] = ui.label({ text = row.time, fontSize = 11, color = "on_surface_variant" })
  return ui.row({ key = "htime:" .. row.id, gap = 4, align = "center" }, children)
end

-- Not pinned yet: the ghost button, which has the host's hover and press look.
-- Pinned (checked): a primary check on no fill, in the same 32 px box.
local function pinAction(kit, row, checked, handlers)
  local ui = kit.ui
  local id = row.id
  if checked then
    return ui.row({
      key = "hpin:" .. row.id,
      width = ACTION_SIZE,
      height = ACTION_SIZE,
      radius = 8,
      align = "center",
      justify = "center",
    }, { ui.glyph({ name = "check", size = 16, color = "primary" }) })
  end
  return ui.button({
    key = "hpin:" .. row.id,
    glyph = "pin",
    glyphSize = 16,
    variant = "ghost",
    width = ACTION_SIZE,
    height = ACTION_SIZE,
    tooltip = kit.tr("panel.history_pin"),
    onClick = function()
      handlers.pin(id)
    end,
  })
end

local function textRow(kit, row, checked, handlers)
  local ui = kit.ui
  local id = row.id
  return ui.row({
    key = "hrow:" .. row.id,
    fill = "surface_container",
    radius = 10,
    paddingH = 6,
    paddingV = 8,
    align = "center",
  }, {
    ui.column({
      key = "hbody:" .. row.id,
      flexGrow = 1,
      paddingH = 6,
      gap = 2,
      onClick = function()
        handlers.copy(id)
      end,
    }, {
      ui.label({ text = row.text, fontSize = 13, maxLines = 2 }),
      timeLine(kit, row, handlers),
    }),
    pinAction(kit, row, checked, handlers),
  })
end

-- Grey and inert: no click, no button. The hint is the tooltip of the row.
local function imageRow(kit, row)
  local ui = kit.ui
  return ui.row({
    key = "himage:" .. row.id,
    fill = "surface_container/0.5",
    radius = 10,
    paddingH = 12,
    paddingV = 8,
    gap = 10,
    align = "center",
    tooltip = kit.tr("panel.history_image_hint"),
  }, {
    ui.glyph({ name = "photo", size = 18, color = "on_surface_variant" }),
    ui.column({ flexGrow = 1, gap = 2 }, {
      ui.label({ text = kit.tr("panel.history_image", { size = row.size }), fontSize = 13, color = "on_surface_variant" }),
      timeLine(kit, row, nil),
    }),
  })
end

local function emptyState(kit)
  local ui = kit.ui
  return ui.column({ key = "h-empty", flexGrow = 1, align = "center", justify = "center", gap = 8, paddingH = 24 }, {
    ui.glyph({ name = "clipboard-off", size = 32, color = "on_surface_variant" }),
    ui.label({
      text = kit.tr("panel.history_empty_title"),
      fontSize = 14,
      fontWeight = "semibold",
      maxLines = 2,
      textAlign = "center",
    }),
    ui.label({
      text = kit.tr("panel.history_empty_hint"),
      fontSize = 12,
      color = "on_surface_variant",
      textAlign = "center",
    }),
    -- the mockup's 48 px of room below the text, less the gap before it
    ui.box({ height = 40 }),
  })
end

-- What the entries beyond the cap say: how many, or that locked entries fill
-- the whole list and no recent copy is shown.
local function footer(kit, model)
  local text
  if model.recentHidden then
    text = kit.tr("panel.history_locked_full")
  else
    text = kit.trp("panel.history_more", model.hidden)
  end
  return kit.ui.row({ key = "h-footer", paddingH = 12, paddingV = 8 }, {
    kit.ui.label({ text = text, fontSize = 12, color = "on_surface_variant", textAlign = "center", flexGrow = 1 }),
  })
end

local function list(kit, model, handlers)
  local ui = kit.ui
  local children = {}
  for i, row in ipairs(model.rows) do
    if i > 1 then
      children[#children + 1] = ui.box({ key = "hspace:" .. i, height = ROW_GAP })
    end
    if row.isImage then
      children[#children + 1] = imageRow(kit, row)
    else
      children[#children + 1] = textRow(kit, row, row.id == model.checkedId, handlers)
    end
  end
  if model.hidden > 0 then
    children[#children + 1] = ui.box({ key = "hspace:more", height = ROW_GAP })
    children[#children + 1] = footer(kit, model)
  end
  -- the host drops children past 256 per node: group a long list (never reached
  -- with 50 rows, kept so the rule holds if the cap changes)
  return ui.scroll({ key = "h-list", flexGrow = 1 }, kit.view.capChildren(ui, children, "hgrp"))
end

-- model: { rows = row models, hidden, recentHidden, checkedId }
-- handlers: { copy(id), pin(id) }. The column is one node, built once per
-- change and reused by every render until the next one.
function M.column(kit, model, handlers)
  local body = #model.rows == 0 and emptyState(kit) or list(kit, model, handlers)
  return kit.ui.column({ key = "history", flexGrow = 1, gap = 8 }, { header(kit), body })
end

return M
