--!nonstrict
local theme = require("./theme.luau")
local card = require("./card.luau")
local util = require("../util.luau")
local uiTree = require("./tree.luau")
local outputsLib = require("../outputs.luau")

local M = {}

M.SCROLLBAR_W = 12
local tr = util.tr

local function row(label, value)
  return ui.row({ gap = 8 }, {
    uiTree.cell(90, { text = label, fontSize = theme.font.small, color = theme.colors.muted }),
    ui.label({ text = value, fontSize = theme.font.small, color = theme.colors.text, maxLines = 2, flexGrow = 1 }),
  })
end

-- Per-output fit: ratio within 5 percent and at least the output's pixel size.
function M.fitLabel(c, output)
  local score = outputsLib.fitScore({ width = c.width, height = c.height }, output)
  if c.width == nil then
    return tr("fit.unknown")
  elseif score == 2 then
    return tr("fit.perfect")
  elseif score == 1 then
    return tr("fit.upscaled")
  end
  return tr("fit.cropped")
end

function M.actionList(model, c)
  local nsfwBlocked = c.purity == "nsfw" and not model.feature("nsfw").ok
  local cropFeature = model.feature("crop")
  local list = {
    { id = "apply", glyph = "check", label = tr("action.apply"), primary = true },
    { id = "favorite", glyph = c.fav and "heart-filled" or "heart", label = c.fav and tr("action.unfavorite") or tr("action.favorite") },
    { id = "pick", glyph = "pin", label = c.pick and tr("action.unpick") or tr("action.pick") },
  }
  if c.kind == "wallhaven" then
    if c.savedPath then
      table.insert(list, { id = "show-saved", glyph = "folder", label = tr("action.saved_show") })
    else
      table.insert(list, { id = "keep", glyph = "download", label = tr("action.download") })
    end
    table.insert(list, { id = "open-source", glyph = "external-link", label = tr("action.open_wallhaven") })
    table.insert(list, { id = "similar", glyph = "sparkles", label = tr("action.similar") })
  else
    table.insert(list, { id = "reveal", glyph = "folder", label = tr("action.reveal") })
  end
  table.insert(list, {
    id = "crop", glyph = "crop", label = tr("action.crop"),
    enabled = cropFeature.ok and not c.gif, reason = (not cropFeature.ok) and tr(cropFeature.reason or "") or (c.gif and tr("reason.crop_gif") or nil),
    short = (not cropFeature.ok) and tr("reason_short.unavailable") or (c.gif and tr("reason_short.crop_gif") or nil),
  })
  if nsfwBlocked then
    list[1].enabled = false
    list[1].reason = tr("reason.no_key")
    list[1].short = tr("reason_short.no_key")
  end
  if c.never then
    -- On a hidden picture Show again is what matters: first, above the fold (report 11, S13).
    list[1].primary = nil
    table.insert(list, 1, { id = "unhide", glyph = "eye", label = tr("action.unhide"), primary = true })
  else
    table.insert(list, { id = "never", glyph = "eye-off", label = tr("action.never") })
  end
  -- Only where something can ask first (the grid sets trashHere); the layers have no dialog.
  if c.kind == "local" and M.trashHere then
    local trash = model.feature("trash")
    table.insert(list, { id = "trash", glyph = "trash", label = tr("action.trash"), enabled = trash.ok == true,
      reason = (not trash.ok) and tr(trash.reason or "reason.no_gio") or nil, short = (not trash.ok) and tr("reason_short.unavailable") or nil })
  end
  return list
end

-- Set by the grid: Move to Trash asks first, in a dialog the grid shows.
M.trashHere = false
M.onTrash = function(_c) end

function M.runAction(model, c, id, output)
  if id == "apply" then
    model.apply(c, output)
  elseif id == "favorite" then
    model.favorite(c)
  elseif id == "pick" then
    model.pick(c)
  elseif id == "keep" then
    model.keep(c)
  elseif id == "open-source" then
    model.openSource(c)
  elseif id == "similar" then
    model.findSimilar(c)
  elseif id == "reveal" then
    model.reveal(c)
  elseif id == "crop" then
    model.crop(c, output)
  elseif id == "never" then
    model.never(c)
  elseif id == "show-saved" then
    model.reveal({ id = c.savedPath, kind = "local", path = c.savedPath })
  elseif id == "unhide" then
    model.unhide(c)
  elseif id == "trash" then
    M.onTrash(c)
  end
end

-- Native context menu items for a card (panels only).
function M.menuItems(model, c)
  local items = { { kind = "header", label = c.name or "" } }
  for _, a in ipairs(M.actionList(model, c)) do
    -- A disabled entry says why in its label (menus have no tooltips), in a few words so
    -- the entry is never cut off (report 14, V1); the pane's tooltip has the full reason.
    local label = a.label
    local why = a.short or a.reason
    if a.enabled == false and why then
      label = label .. " (" .. why .. ")"
    end
    table.insert(items, { id = a.id, label = label, enabled = a.enabled ~= false })
    if a.id == "apply" then
      -- With one monitor, Apply already means that monitor.
      if #model.outputs() > 1 then
        for _, o in ipairs(model.outputs()) do
          table.insert(items, { id = "apply@" .. o.name, label = tr("action.apply_to", { output = o.label or o.name }), enabled = a.enabled ~= false })
        end
      end
    end
  end
  return items
end

-- The pane while several cards are selected: what is selected and what can be done to all
-- of them. opts: width, count, actions (selection.actions), cards (known selected cards),
-- onAction(id), onClear(), onSelectAll() (nil when everything is selected), result =
-- { text, error }.
function M.selectionPane(model, opts)
  local width = opts.width
  local inner = width - 24 - M.SCROLLBAR_W
  local children = {
    ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = util.trn("bulk.selected", opts.count, { count = util.formatCount(opts.count) }), fontSize = theme.font.title, fontWeight = "bold", flexGrow = 1 }),
      ui.button({ key = "sel-clear", text = tr("bulk.clear"), controlSize = "sm", variant = "ghost", onClick = opts.onClear }),
    }),
  }
  -- The result of the last bulk action sits under the title, where it is always in view.
  if opts.result then
    table.insert(children, ui.label({ key = "bulk-result", text = opts.result.text, fontSize = theme.font.small,
      color = opts.result.error and theme.colors.error or theme.colors.muted, maxLines = 3 }))
  end
  -- Up to six thumbnails, three to a row.
  local thumbs, rowCells = {}, {}
  local tw = math.floor((inner - 8) / 3)
  local th = math.floor(tw * 9 / 16)
  for i, c in ipairs(opts.cards or {}) do
    if i > 6 then
      break
    end
    table.insert(rowCells, card.picture(c, tw, th, theme.radius(6)))
    if #rowCells == 3 then
      table.insert(thumbs, ui.row({ gap = 4 }, rowCells))
      rowCells = {}
    end
  end
  if #rowCells > 0 then
    table.insert(thumbs, ui.row({ gap = 4 }, rowCells))
  end
  for _, r in ipairs(thumbs) do
    table.insert(children, r)
  end
  if opts.count > 6 and #(opts.cards or {}) > 0 then
    table.insert(children, ui.label({ text = tr("bulk.and_more", { count = util.formatCount(opts.count - math.min(6, #opts.cards)) }), fontSize = theme.font.small, color = theme.colors.muted }))
  end
  table.insert(children, ui.separator({}))
  local buttons = {}
  for _, a in ipairs(opts.actions or {}) do
    table.insert(buttons, ui.button(uiTree.blocked({
      key = "bulk-" .. a.id, text = tr("bulk.action." .. a.id), glyph = a.glyph, controlSize = "sm", contentAlign = "start",
      variant = "ghost", onClick = function()
        opts.onAction(a.id)
      end,
    }, a.enabled == false and tr(a.reason or "reason_short.unavailable") or nil)))
  end
  table.insert(children, ui.column({ gap = 2 }, buttons))
  if opts.onSelectAll then
    table.insert(children, ui.separator({}))
    table.insert(children, ui.button({ key = "sel-all", text = util.trn("bulk.select_all", model.total, { count = util.formatCount(model.total) }), glyph = "select-all",
      controlSize = "sm", variant = "ghost", contentAlign = "start", onClick = opts.onSelectAll }))
  end
  table.insert(children, ui.label({ text = tr("bulk.hint"), fontSize = theme.font.small, color = theme.colors.muted, maxLines = 4 }))
  return ui.column({ key = "preview-pane", width = width }, {
    ui.scroll({ flexGrow = 1, padding = 12, gap = 8, fill = theme.colors.panel, radius = theme.radius(12) }, uiTree.fitText(children, inner)),
  })
end

-- width: pane width; onAction(id, output) optional override.
-- The preview loads the full image when it is on disk instead of the grid's thumbnail, under
-- its own key, so it does not share a texture with a grid card that scrolls out of the
-- window (the preview turned black after scrolling). The fill shows while it loads.
function M.picture(c, width, height)
  local path = card.thumbOf(c)
  if c.path and not c.gif and card.ready(c.path) then
    path = c.path
  end
  if path == nil then
    return card.picture(c, width, height, theme.radius(8))
  end
  return ui.column({ key = "pv-frame", width = width, height = height, radius = theme.radius(8), fill = c.color or theme.colors.raised, clip = true }, {
    ui.image({ key = "pv-img-" .. c.id, path = path, width = width, height = height, radius = theme.radius(8), fit = "cover" }),
  })
end

-- "Apply to" and one button per monitor, two per row so three or four monitors wrap
-- instead of truncating; set apart from Apply so the buttons do not read as one block.
-- Up to three monitors: one row of equal-width buttons. Four or more would push the actions
-- out of view, so they become a monitor dropdown with one Apply button on a single row.
M.APPLY_ROW_MAX = 3
-- A rough width per character of a small button label, and the button's own padding.
M.CHAR_W, M.BUTTON_PAD = 7, 24
M.applyTarget = nil

function M.applyTo(model, c, a, innerWidth)
  local outs = model.outputs()
  local n = #outs
  local function tipFor(o)
    local desc = o.model or o.description
    return (desc and desc ~= "") and (desc .. " · " .. o.name) or o.name
  end
  local row
  local bw = math.floor(((innerWidth or 236) - 6 * (n - 1)) / n)
  -- Equal buttons only while every name fits its button; a long one ("Desk (WSBELOW-1…")
  -- would be cut off, so the dropdown takes over (final check, F6).
  local fits = true
  for _, o in ipairs(outs) do
    -- The built-in names (Left, Middle, Monitor 2) are short; a name with its connector
    -- added is the one that can be cut off.
    local withConnector = o.baseLabel ~= nil and o.label ~= o.baseLabel
    if withConnector and (utf8.len(o.label or o.name) or 0) * M.CHAR_W + M.BUTTON_PAD > bw then
      fits = false
    end
  end
  if n <= M.APPLY_ROW_MAX and fits then
    local buttons = {}
    for _, o in ipairs(outs) do
      table.insert(buttons, ui.button({
        key = "pa-apply-" .. o.name, text = o.label or o.name, controlSize = "sm", variant = "outline", width = bw,
        enabled = a.enabled ~= false, tooltip = a.enabled == false and a.reason or tipFor(o),
        onClick = function()
          M.runAction(model, c, "apply", o.name)
        end,
      }))
    end
    row = ui.row({ key = "pa-apply-row", gap = 6 }, buttons)
  else
    local names, labels, chosen = {}, {}, 1
    for i, o in ipairs(outs) do
      names[i] = o.name
      labels[i] = o.label or o.name
      if o.name == M.applyTarget then
        chosen = i
      end
    end
    M.applyTarget = names[chosen]
    row = ui.row({ key = "pa-apply-row", gap = 6, align = "center" }, {
      ui.select({ key = "pa-apply-select", options = labels, selectedIndex = chosen - 1, controlSize = "sm", flexGrow = 1,
        onChange = function(i)
          M.applyTarget = names[(tonumber(i) or 0) + 1]
        end }),
      -- Not a second "Apply": the one above means every monitor.
      ui.button({ key = "pa-apply-chosen", text = tr("preview.apply_here"), glyph = "check", controlSize = "sm", variant = "outline",
        enabled = a.enabled ~= false, tooltip = a.enabled == false and a.reason or tr("preview.apply_here_tip"),
        onClick = function()
          M.runAction(model, c, "apply", M.applyTarget or names[1])
        end }),
    })
  end
  return ui.column({ key = "pa-apply-to", gap = 6, paddingV = 6 }, {
    ui.row({ gap = 6, align = "center" }, {
      ui.label({ text = tr("preview.apply_to"), fontSize = theme.font.small, color = theme.colors.muted, flexGrow = 1 }),
      ui.button({ key = "pa-identify", glyph = "device-desktop", controlSize = "sm", variant = "ghost", tooltip = tr("action.identify_tip"),
        onClick = function()
          model.send("identify", {})
        end }),
    }),
    row,
  })
end

function M.pane(model, c, opts)
  local width = opts.width
  -- The pane is a scroll: 12 px padding on each side plus room for its scroll bar.
  local imgW = width - 24 - M.SCROLLBAR_W
  local imgH = math.floor(imgW * 9 / 16)
  if c == nil then
    return ui.column({ width = width, padding = 12, gap = 8, fill = theme.colors.panel, radius = theme.radius(12), align = "center", justify = "center" }, {
      ui.glyph({ name = "photo", size = 28, color = theme.colors.muted }),
      ui.label({ text = tr("preview.empty"), color = theme.colors.muted, fontSize = theme.font.small }),
    })
  end
  model.loadDetails(c)
  local details = model.details[c.id]
  local children = {
    M.picture(c, imgW, imgH),
    ui.label({ text = c.name or "", fontSize = theme.font.title, fontWeight = "bold", maxLines = 2 }),
  }
  -- The result of an action on several pictures, or of Move to Trash, first so the pane's
  -- scroll never hides it.
  if opts.notice then
    table.insert(children, 1, ui.label({ key = "bulk-result", text = opts.notice.text, fontSize = theme.font.small,
      color = opts.notice.error and theme.colors.error or theme.colors.text, maxLines = 3, maxWidth = imgW }))
  end
  if c.width and c.height then
    table.insert(children, row(tr("preview.resolution"), string.format("%dx%d", c.width, c.height)))
  end
  if c.size then
    table.insert(children, row(tr("preview.size"), util.humanBytes(c.size)))
  end
  table.insert(children, row(tr("preview.source"), c.kind == "wallhaven" and ("Wallhaven · " .. tostring(c.category or "")) or util.dirname(c.path or "")))
  if c.tags and #c.tags > 0 then
    table.insert(children, row(tr("preview.tags"), table.concat(c.tags, ", ")))
  end
  if details and details.tags and #details.tags > 0 then
    local shown = {}
    for i = 1, math.min(10, #details.tags) do
      shown[i] = details.tags[i]
    end
    table.insert(children, row(tr("preview.tags"), table.concat(shown, ", ")))
    if details.uploader then
      table.insert(children, row(tr("preview.uploader"), details.uploader))
    end
  end
  if c.gif then
    local gifs = model.feature("gifs")
    if not gifs.ok then
      table.insert(children, ui.label({ text = tr("reason.gif_first_frame"), fontSize = theme.font.small, color = theme.colors.error, maxLines = 3 }))
    end
  end
  local buttons = {}
  for _, a in ipairs(M.actionList(model, c)) do
    table.insert(buttons, ui.button(uiTree.blocked({
      key = "pa-" .. a.id, text = a.label, glyph = a.glyph, controlSize = "sm", contentAlign = "start",
      variant = a.primary and "primary" or "ghost", enabled = a.enabled ~= false,
      onClick = function()
        if opts.onAction then
          opts.onAction(a.id, nil)
        else
          M.runAction(model, c, a.id, nil)
        end
      end,
    }, a.enabled == false and a.reason or nil)))
    if a.id == "apply" and #model.outputs() > 1 then
      table.insert(buttons, M.applyTo(model, c, a, imgW))
    end
  end
  table.insert(children, ui.separator({}))
  table.insert(children, ui.column({ gap = 2 }, buttons))
  -- Per-monitor fit after the actions, so more monitors never push the actions down.
  table.insert(children, ui.separator({}))
  local outs = model.outputs()
  if #outs == 1 then
    table.insert(children, row(tr("preview.fit"), M.fitLabel(c, outs[1])))
  else
    for _, o in ipairs(outs) do
      table.insert(children, row(o.label or o.name, M.fitLabel(c, o)))
    end
  end
  -- The fixed width goes on a column: a scroll's own width prop is ignored unless its
  -- parent stretches it, and the column does.
  return ui.column({ key = "preview-pane", width = width }, {
    ui.scroll({ flexGrow = 1, padding = 12, gap = 8, fill = theme.colors.panel, radius = theme.radius(12) }, children),
  })
end

return M
