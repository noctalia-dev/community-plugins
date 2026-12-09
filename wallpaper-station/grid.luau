--!nonstrict
local util = require("./lib/util.luau")
local modelLib = require("./lib/ui/model.luau")
local theme = require("./lib/ui/theme.luau")
local virtual = require("./lib/ui/virtual.luau")
local cardUi = require("./lib/ui/card.luau")
local toolbar = require("./lib/ui/toolbar.luau")
local preview = require("./lib/ui/preview.luau")
local rotationView = require("./lib/ui/rotation_view.luau")
local statusView = require("./lib/ui/status_view.luau")
local dialogs = require("./lib/ui/dialogs.luau")
local mediaView = require("./lib/ui/media_view.luau")
local uiTree = require("./lib/ui/tree.luau")
local settingsView = require("./lib/ui/settings_view.luau")
local nav = require("./lib/ui/nav.luau")
local selection = require("./lib/ui/selection.luau")

local function show(tree)
  panel.render(uiTree.normalize(tree))
end

local tr = util.tr

-- Manifest size is 1000x680; the host pads the content, so the usable box is a bit smaller.
local PANEL_W, PANEL_H = 968, 648
local PREVIEW_W = 300
local GAP = 10
-- The grid never gets taller than the panel, so rendering rows for the full panel height
-- always fills the visible area whatever the header takes. Page keys use the grid's
-- usual share of it.
local VIEWPORT = PANEL_H
local PAGE_VIEWPORT = PANEL_H - 200
-- Up to this many items every row is built, so nothing depends on knowing the scroll offset
-- (Wallhaven pages, favorites, history and most libraries). Larger lists are virtualized.
local FULL_RENDER_MAX = 240
-- Requests from `convert` and `open` older than this are leftovers, not something to act on.
local CONVERT_REQUEST_MAX_AGE_MS = 10000
local CONVERT_CLOSING_MS = 1500

local ui_ = {
  screen = "browse",
  selected = 1,
  scrollOffset = 0,
  -- Bumped whenever the scroll container must start again at the top, so its key changes.
  scrollSeq = 0,
  lastScreen = "",
  reveal = nil,
  revealSeq = 0,
  showPreview = true,
  peek = false,
  menu = false,
  dialog = nil,
  searchFocusKey = 0,
  -- One-shot: only the render right after `/` creates a focused search field. Focus on
  -- open would swallow the letter shortcuts (hjkl, f, p, x, c, space, .).
  focusSearch = false,
  -- True while the search field is in use (after `/` or typing): Return is a captured key,
  -- so the panel sees it before the field, and must submit the search instead of applying.
  searchActive = false,
  view = {},
  open = false,
  -- Action menu: bumped on each key press there (fresh entry keys), and when it happened.
  menuGen = 0,
  menuKeyAt = 0,
  -- The last bulk result shown (state key bulk_result).
  bulkSeq = 0,
}

local model

local function render() end

-- Multi-select: the selected cards, apart from the focused one (ui_.selected).
ui_.sel = selection.new()
-- The card under the pointer shows its select circle; leaving clears it a moment later, so
-- moving onto the circle itself does not make it flicker away.
ui_.hoverId = nil
ui_.hoverClearAt = nil
local HOVER_CLEAR_MS = 400
local BULK_RESULT_MS = 4000

-- The last request of each kind handled, by time and number: the core's numbers start
-- again at 0 when its service restarts while this panel lives on.
local handledOpen = { seq = 0, at = 0 }
local handledConvert = { seq = 0, at = 0 }

local function isNew(req, last)
  local at = type(req.at) == "number" and req.at or 0
  local seq = req.seq or 0
  if at > last.at or (at == last.at and seq > last.seq) then
    last.at, last.seq = at, seq
    return true
  end
  return false
end

local function closeDialog()
  if ui_.dialog == "crop" then
    model.send("crop-cancel", {})
  end
  ui_.dialog = nil
end

-- The welcome card covers the grid; keys must not act on the hidden cards behind it.
local function firstRunShowing()
  return model ~= nil and model.status().firstRunDone == false and not ui_.view.skipFirstRun and ui_.screen ~= "settings"
end

local function resetScroll()
  ui_.scrollOffset = 0
  ui_.scrollSeq = ui_.scrollSeq + 1
  ui_.reveal = nil
end

-- A request can arrive before the grid exists (the `convert` verb opens it), so this also
-- runs on open; the age check keeps an old request from reopening the dialog later.
local function handleConvertRequest()
  local req = model and model.data.convert_request
  if type(req) ~= "table" or not isNew(req, handledConvert) then
    return
  end
  -- A request without a time comes from an older version and is always stale.
  local fresh = type(req.at) == "number" and noctalia.nowMs() - req.at <= CONVERT_REQUEST_MAX_AGE_MS
  model.send("convert-request-done", { seq = req.seq })
  if fresh then
    -- The core clears the request right away, so the dialog gets its own copy. It is kept
    -- until the dialog is shown in an open panel: a request that arrives while the panel is
    -- closing would otherwise be wiped by onClose (report 13, U3).
    ui_.view.convertRequest = { seq = req.seq, path = req.path }
    ui_.pendingConvert = { at = noctalia.nowMs() }
    ui_.dialog = "convert"
  end
end

-- On open: a converter request that the closing panel dropped is shown now.
local function resumeConvertRequest()
  local p = ui_.pendingConvert
  if p ~= nil and ui_.dialog == nil and noctalia.nowMs() - p.at <= CONVERT_REQUEST_MAX_AGE_MS then
    ui_.dialog = "convert"
  end
end
-- `open` from IPC or a layer can name a tab or the rotation/status screen.
local function handleOpenRequest()
  local req = model and model.data.open_request
  if type(req) ~= "table" or req.layout ~= "grid" or not isNew(req, handledOpen) then
    return
  end
  -- Host state outlives a plugin reload, so an old request would otherwise switch the tab
  -- of the next open (a fresh install opening on Wallhaven).
  if type(req.at) ~= "number" or noctalia.nowMs() - req.at > CONVERT_REQUEST_MAX_AGE_MS then
    return
  end
  ui_.openRequested = true
  if req.tab == "rotation" or req.tab == "status" or req.tab == "settings" then
    ui_.screen = req.tab
    if req.settings then
      settingsView.restore(ui_.view, req.settings)
    end
  elseif req.tab then
    ui_.screen = "browse"
    model.setTab(req.tab)
  end
end

model = modelLib.new("grid", function(key)
  if key == "cache_epoch" and not ui_.open then
    -- Closed: replace the tree Noctalia keeps, which may still name the files going away.
    pcall(show, ui.column({ key = "closed", flexGrow = 1 }, {}))
  end
  if key == "open_request" then
    handleOpenRequest()
  elseif key == "convert_request" then
    handleConvertRequest()
  elseif key == "settings_save" then
    local r = model.data.settings_save
    settingsView.onSaveResult(settingsView.state(ui_.view), r)
    -- A failed write from the Rotation screen: its controls go back to what is saved.
    if type(r) == "table" and r.ok == false then
      rotationView.pending = {}
    end
  elseif key == "crop" then
    local c = model.data.crop
    if type(c) == "table" and c.active then
      ui_.dialog = "crop"
    elseif ui_.dialog == "crop" then
      ui_.dialog = nil
    end
  end
  if key == "reset" then
    resetScroll()
    ui_.searchActive = false
    -- Another tab, search or filter: the selected cards are gone from view.
    selection.clear(ui_.sel)
  end
  if key == "bulk_result" then
    local r = model.data.bulk_result
    if type(r) == "table" and (r.seq or 0) > (ui_.bulkSeq or 0) then
      ui_.bulkSeq = r.seq
      local text
      if r.error == "trash_failed" then
        local total = (r.count or 0) + (r.skipped or 0)
        text = tr(r.reason and "bulk.error.trash_failed_reason" or "bulk.error.trash_failed",
          { failed = r.skipped or 0, total = total, reason = r.reason })
      elseif r.error == "download_failed" then
        text = tr("bulk.error.download_failed", { count = r.count or 0, failed = r.skipped or 0 })
      elseif r.error then
        text = tr("bulk.error." .. tostring(r.error))
      elseif (r.skipped or 0) > 0 and r.action == "pick-add" then
        text = tr("bulk.picks_full", { added = r.count or 0, total = (r.count or 0) + r.skipped })
      else
        text = util.trn("bulk.done." .. tostring(r.action), r.count or 0, { count = r.count or 0 })
      end
      ui_.view.bulkResult = { text = text, error = r.error ~= nil, at = noctalia.nowMs() }
      -- Cards that leave the view take the selection with them: hidden or trashed ones, and
      -- removals on the Favorites or Picks tab.
      local tab = model.query.tab
      local leaves = r.action == "hide" or r.action == "unhide" or r.action == "trash"
        or (r.action == "favorite-remove" and tab == "favorites") or (r.action == "pick-remove" and tab == "picks")
      if (r.count or 0) > 0 and leaves then
        selection.clear(ui_.sel)
      end
    end
  end
  if key == "result" or key == "reset" then
    ui_.selected = math.max(1, math.min(ui_.selected, math.max(1, model.total)))
  end
  if ui_.open then
    render()
  end
end)
ui_.view.rerender = function()
  render()
end

-- With nothing to select (an empty tab, no results) the preview pane is left out and the
-- empty state takes the full width.
local function previewShown()
  return ui_.showPreview and ui_.screen == "browse" and model ~= nil and model.total > 0
end

local function gridWidth()
  local w = PANEL_W
  if previewShown() then
    w = w - PREVIEW_W - GAP
  end
  return w
end

local function layout()
  local w = gridWidth()
  local cols = virtual.columns(w - 12, theme.cardWidth(), GAP, noctalia.getConfig("grid_columns"))
  local cardW = virtual.fitCardWidth(w - 12, cols, GAP)
  local rowH = cardUi.height(cardW) + GAP
  return cols, cardW, rowH
end

local function selectedCard()
  return model.cardAt(ui_.selected)
end

local function requestVisible()
  local cols, _, rowH = layout()
  local rows = virtual.rowCount(math.max(model.total, 1), cols)
  local first, last = virtual.window(ui_.scrollOffset, VIEWPORT, rowH, math.max(rows, 1), 1)
  local a = (first - 1) * cols
  local count = (last - first + 2) * cols
  model.request(a, count)
  return first, last, cols, rows
end

local function reveal()
  local cols = layout()
  ui_.revealSeq = ui_.revealSeq + 1
  ui_.reveal = "row-" .. tostring(math.floor((ui_.selected - 1) / cols) + 1)
end

-- The selected row is always built (see gridNode), so revealKey can scroll the real view
-- onto it; the scroll offset itself only ever comes from onScroll.
local function select(i, viaKeyboard)
  ui_.selected = math.max(1, math.min(i, math.max(1, model.total)))
  if viaKeyboard then
    reveal()
  end
  local c = selectedCard()
  if c then
    model.loadDetails(c)
  end
  render()
end

-- Apply honours the same rule as the Apply button (NSFW needs an API key).
local function applySelected(output)
  local c = selectedCard()
  if c and preview.actionList(model, c)[1].enabled ~= false then
    model.apply(c, output)
  end
end

local function selActive()
  return model ~= nil and selection.active(ui_.sel, model.total)
end

local function toggleAt(index)
  local c = model.cardAt(index)
  if c == nil then
    return
  end
  selection.toggle(ui_.sel, c, index)
  ui_.selected = index
  render()
end

-- Move to Trash asks first: cards = the cards to trash, or nil for the selection.
local function askTrash(cards)
  ui_.view.trashCards = cards
  ui_.dialog = "trash-confirm"
  render()
end
preview.trashHere = true
preview.onTrash = function(c)
  askTrash({ c })
end

local function bulk(action)
  if action == "trash" then
    askTrash(nil)
    return
  end
  model.send("bulk", selection.payload(ui_.sel, model.query, action))
end

local function bulkActions()
  return selection.actions(ui_.sel, model.cards, model.total, model.query.tab, (model.data.deps or {}).features)
end

-- f, p and x on a selection: add when any selected card lacks it, otherwise remove.
local function bulkToggle(addId, removeId)
  local ids = {}
  for _, a in ipairs(bulkActions()) do
    ids[a.id] = true
  end
  if ids[addId] then
    bulk(addId)
  elseif ids[removeId] then
    bulk(removeId)
  end
end

-- The action menu while cards are selected: the bulk actions, then selection commands.
local function selectionMenuItems(index)
  local n = selection.count(ui_.sel, model.total)
  local items = { { kind = "header", label = util.trn("bulk.selected", n, { count = util.formatCount(n) }) } }
  for _, a in ipairs(bulkActions()) do
    local label = tr("bulk.action." .. a.id)
    if a.enabled == false then
      label = label .. " (" .. tr("reason_short.unavailable") .. ")"
    end
    table.insert(items, { id = "bulk:" .. a.id, label = label, enabled = a.enabled ~= false })
  end
  if ui_.sel.anchor ~= nil and index ~= nil and index ~= ui_.sel.anchor then
    table.insert(items, { id = "sel:range", label = tr("bulk.select_range") })
  end
  if not ui_.sel.all then
    table.insert(items, { id = "sel:all", label = util.trn("bulk.select_all", model.total, { count = util.formatCount(model.total) }) })
  end
  table.insert(items, { id = "sel:clear", label = tr("bulk.clear_selection") })
  return items
end

local function menuItemsFor(c)
  if selActive() then
    return selectionMenuItems(ui_.selected)
  end
  return preview.menuItems(model, c)
end

local function onMenuAction(id, _ctx)
  local bulkId = string.match(id, "^bulk:(.+)$")
  if bulkId then
    bulk(bulkId)
    render()
    return
  elseif id == "sel:range" then
    selection.addRange(ui_.sel, model.cardAt, ui_.sel.anchor, ui_.selected)
    ui_.sel.anchor = ui_.selected
    render()
    return
  elseif id == "sel:all" then
    selection.toggleAll(ui_.sel)
    render()
    return
  elseif id == "sel:clear" then
    selection.clear(ui_.sel)
    render()
    return
  end
  local c = selectedCard()
  if c == nil then
    return
  end
  local action, output = string.match(id, "^([%w%-]+)@(.+)$")
  preview.runAction(model, c, action or id, output)
  render()
end

function onGridMenuAction(id, ctx)
  onMenuAction(id, ctx)
end

local function openMenu(index)
  select(index, false)
  local c = selectedCard()
  if c == nil then
    return
  end
  local ok = panel.openContextMenu({ items = menuItemsFor(c), onActivate = "onGridMenuAction", maxVisible = 14 })
  if not ok then
    ui_.menu = true
    ui_.menuIndex = 1
    render()
  end
end

local function hover(id, state)
  if state == "true" then
    ui_.hoverClearAt = nil
    if ui_.hoverId ~= id then
      ui_.hoverId = id
      render()
    end
  elseif ui_.hoverId == id then
    ui_.hoverClearAt = noctalia.nowMs() + HOVER_CLEAR_MS
  end
end

local function cardNode(index, cardW)
  local c = model.cardAt(index)
  local active = selActive()
  local onHover = c and function(state)
    hover(c.id, state)
  end or nil
  return cardUi.card(c, {
    key = "c-" .. index,
    width = cardW,
    selected = index == ui_.selected,
    marked = c ~= nil and selection.has(ui_.sel, c),
    showGif = noctalia.getConfig("show_gif_badges"),
    -- Pictures take no right-click (only buttons do), so the tooltip says where actions are.
    tooltip = c and (active and tr("card.tooltip_selecting", { name = c.name or "" }) or tr("card.tooltip", { name = c.name or "" })) or nil,
    onHover = onHover,
    check = c and {
      checked = selection.has(ui_.sel, c),
      show = active or ui_.hoverId == c.id,
      onHover = onHover,
      onToggle = function()
        toggleAt(index)
      end,
    } or nil,
    onClick = function()
      ui_.searchActive = false
      -- While selecting, a click adds or removes the card; it never applies.
      if selActive() then
        toggleAt(index)
      elseif ui_.selected == index then
        applySelected(nil)
      else
        select(index, false)
      end
    end,
    onMenu = function()
      openMenu(index)
    end,
  })
end

local function gridNode()
  if model.total == 0 then
    if model.loading or model.scanning then
      return ui.column({ key = "grid-loading", flexGrow = 1, align = "center", justify = "center" }, {
        ui.label({ text = tr("status.loading"), color = theme.colors.muted }),
      })
    end
    return ui.column({ key = "grid-empty", flexGrow = 1 }, { dialogs.emptyFor(model, model.empty or "no_results") })
  end
  local first, last, cols, rows = requestVisible()
  local _, cardW, rowH = layout()
  local ranges
  if model.total <= FULL_RENDER_MAX then
    ranges = { { 1, rows } }
  else
    local selRow = math.floor((ui_.selected - 1) / cols) + 1
    ranges = virtual.ranges(first, last, selRow, rows, 1)
    -- Data for the selected row too, when it lies outside the scroll window.
    -- Only when missing: the model remembers one request window, so asking every render
    -- would alternate with the scroll window forever.
    if (selRow < first or selRow > last) and model.cardAt(ui_.selected) == nil then
      model.request(math.max(0, (selRow - 2) * cols), cols * 3)
    end
  end
  local children = { ui.spacer({ key = "sp-above", height = (ranges[1][1] - 1) * rowH }) }
  for i, range in ipairs(ranges) do
    if i > 1 then
      table.insert(children, ui.spacer({ key = "sp-gap-" .. i, height = (range[1] - ranges[i - 1][2] - 1) * rowH }))
    end
    for r = range[1], range[2] do
      local cells = {}
      for col = 1, cols do
        local index = (r - 1) * cols + col
        if index <= model.total then
          table.insert(cells, cardNode(index, cardW))
        end
      end
      table.insert(children, ui.row({ key = "row-" .. r, gap = GAP, height = rowH, align = "start" }, cells))
    end
  end
  table.insert(children, ui.spacer({ key = "sp-below", height = math.max(0, rows - ranges[#ranges][2]) * rowH }))
  if model.hasMore and model.query.tab == "wallhaven" then
    table.insert(children, ui.row({ key = "more", justify = "center", height = 40 }, {
      ui.label({ text = model.loading and tr("status.loading") or tr("status.scroll_more"), color = theme.colors.muted, fontSize = theme.font.small }),
    }))
  end
  -- A scroll ignores its own width prop when its parent does not stretch it (the host
  -- measures it at a default 260 px), so the grid grows into the room the fixed-width
  -- preview column leaves.
  return ui.scroll({
    key = "grid-scroll-" .. ui_.scrollSeq,
    flexGrow = 1,
    gap = 0,
    revealKey = ui_.reveal,
    onScroll = function(offset, maxOffset)
      local off = tonumber(offset) or 0
      local max = tonumber(maxOffset) or 0
      local oldFirst, oldLast = virtual.window(ui_.scrollOffset, VIEWPORT, rowH, rows, 1)
      ui_.scrollOffset = off
      local newFirst, newLast = virtual.window(off, VIEWPORT, rowH, rows, 1)
      if model.query.tab == "wallhaven" and model.hasMore and max > 0 and off >= max - rowH then
        model.request(model.total, cols * 2, true)
      end
      if model.total > FULL_RENDER_MAX and (newFirst ~= oldFirst or newLast ~= oldLast) then
        render()
      elseif newFirst ~= oldFirst or newLast ~= oldLast then
        -- Every row is built; only fetch the cards that came into view.
        requestVisible()
      end
    end,
  }, children)
end

-- Search and its buttons sit in the tabs row (see render), like Noctalia's own panels.
local function searchControls()
  local nodes = {
    toolbar.search(model, { focusKey = tostring(ui_.searchFocusKey), focus = ui_.focusSearch, onTyping = function()
      ui_.searchActive = true
    end }),
  }
  if model.query.tab == "wallhaven" then
    table.insert(nodes, ui.button({ key = "search-go", glyph = "search", controlSize = "sm", variant = "outline", tooltip = tr("action.search"),
      onClick = function()
        ui_.searchActive = false
        model.submitSearch()
      end }))
  end
  table.insert(nodes, ui.button({ key = "toggle-preview", glyph = ui_.showPreview and "layout-sidebar-right-collapse" or "layout-sidebar-right-expand", variant = "ghost", controlSize = "sm",
    tooltip = tr("action.toggle_preview"), onClick = function()
      ui_.showPreview = not ui_.showPreview
      render()
    end }))
  local conv = model.feature("converter")
  table.insert(nodes, ui.button(uiTree.blocked({ key = "open-converter", glyph = "movie", variant = "ghost", controlSize = "sm",
    tooltip = tr("action.convert"), onClick = function()
      ui_.dialog = "convert"
      render()
    end }, (not conv.ok) and tr(conv.reason or "reason.no_ffmpeg") or nil, tr("action.convert"))))
  return nodes
end

local function browseNode()
  local header = {}
  if model.query.tab == "wallhaven" then
    table.insert(header, toolbar.wallhavenFilters(model, function()
      ui_.dialog = "save-search"
      ui_.view.saveSearch = {}
      render()
    end))
  elseif model.query.tab == "local" or model.query.tab == "favorites" then
    table.insert(header, toolbar.localFilters(model))
  end
  if noctalia.getConfig("color_ribbon") ~= false and (model.query.tab == "local" or model.query.tab == "wallhaven") then
    table.insert(header, toolbar.ribbon(model))
  end
  local body = { gridNode() }
  if previewShown() then
    if selActive() then
      local r = ui_.view.bulkResult
      if r and noctalia.nowMs() - r.at > BULK_RESULT_MS then
        r = nil
      end
      table.insert(body, preview.selectionPane(model, {
        width = PREVIEW_W,
        count = selection.count(ui_.sel, model.total),
        actions = bulkActions(),
        cards = selection.knownCards(ui_.sel, model.cards, model.total),
        result = r,
        onAction = function(id)
          bulk(id)
        end,
        onClear = function()
          selection.clear(ui_.sel)
          render()
        end,
        onSelectAll = (not ui_.sel.all) and function()
          selection.toggleAll(ui_.sel)
          render()
        end or nil,
      }))
    else
      local r = ui_.view.bulkResult
      if r and noctalia.nowMs() - r.at > BULK_RESULT_MS then
        r = nil
      end
      table.insert(body, preview.pane(model, selectedCard(), { width = PREVIEW_W, notice = r }))
    end
  end
  table.insert(header, ui.row({ gap = GAP, flexGrow = 1 }, body))
  return ui.column({ gap = 8, flexGrow = 1 }, header)
end

local function peekNode()
  local c = selectedCard()
  local path = c and (cardUi.ready(c.path) or cardUi.thumbOf(c))
  return ui.column({ flexGrow = 1, fill = theme.colors.scrim .. "/0.85", radius = theme.radius(12), align = "center", justify = "center", padding = 12, gap = 8,
    onClick = function()
      ui_.peek = false
      render()
    end }, {
    path and ui.image({ key = "peek", path = path, width = PANEL_W - 40, height = PANEL_H - 140, fit = "contain", radius = theme.radius(8) }) or ui.spacer({}),
    ui.label({ text = c and c.name or "", color = "on_surface" }),
    -- Escape always closes the whole panel (the host keeps it), so say how to close just this.
    ui.label({ key = "peek-hint", text = tr("hint.peek_close"), color = "on_surface", fontSize = theme.font.small, opacity = 0.7 }),
  })
end

-- The menu entries the keyboard can land on.
local function menuActions(c)
  local out = {}
  for _, item in ipairs(menuItemsFor(c)) do
    if item.kind ~= "header" and item.enabled ~= false then
      table.insert(out, item)
    end
  end
  return out
end

-- After a key press in the menu, hover reports are ignored this long (see menuNode).
local MENU_HOVER_QUIET_MS = 400

local function menuNode()
  local c = selectedCard()
  if c == nil then
    ui_.menu = false
    return nil
  end
  local buttons = {}
  local actions = menuActions(c)
  ui_.menuIndex = math.max(1, math.min(ui_.menuIndex or 1, #actions))
  for _, item in ipairs(menuItemsFor(c)) do
    if item.kind == "header" then
      table.insert(buttons, ui.label({ text = item.label, fontWeight = "bold" }))
    else
      local hot = actions[ui_.menuIndex] ~= nil and actions[ui_.menuIndex].id == item.id
      local actionIndex = nil
      for ai, a in ipairs(actions) do
        if a.id == item.id then
          actionIndex = ai
        end
      end
      local enabled = item.enabled ~= false
      -- Entries are rows the plugin paints, not buttons: Noctalia paints its own hover colour
      -- on a button under a resting pointer and a plugin cannot turn that off, which gave two
      -- highlights. A row has no hover style, so the one filled row is the only highlight.
      -- Hovering moves it; keys move it, and a hover report right after a key (the pointer
      -- did not move) does not take it back.
      local key = "m-" .. item.id .. ((ui_.menuGen or 0) > 0 and ("#" .. ui_.menuGen) or "")
      table.insert(buttons, ui.row({ key = key, height = 32, paddingH = 10, align = "center", radius = theme.radius(8),
        fill = (hot and enabled) and theme.accent() or nil,
        onHover = enabled and function(state)
          if noctalia.nowMs() - (ui_.menuKeyAt or 0) < MENU_HOVER_QUIET_MS then
            return
          end
          if state == "true" and actionIndex and ui_.menuIndex ~= actionIndex then
            ui_.menuIndex = actionIndex
            render()
          end
        end or nil,
        onClick = enabled and function()
          ui_.menu = false
          onMenuAction(item.id)
        end or nil }, {
        ui.label({ text = item.label, flexGrow = 1, maxLines = 1,
          color = not enabled and theme.colors.muted or ((hot and ("on_" .. theme.accent())) or theme.colors.text) }),
      }))
    end
  end
  table.insert(buttons, ui.button({ key = "b-grid-1", text = tr("action.cancel"), variant = "outline", onClick = function()
    ui_.menu = false
    render()
  end }))
  table.insert(buttons, ui.label({ key = "menu-hint", text = tr("hint.menu_close"), fontSize = theme.font.small, color = theme.colors.muted }))
  return ui.column({ width = 320, gap = 2, padding = 12, radius = theme.radius(12), fill = theme.colors.raised, border = theme.colors.line, borderWidth = 1 },
    uiTree.fitText(buttons, 320 - 24))
end

-- The browse view with something painted over it on a scrim (the action menu, the large
-- preview), like Noctalia's own menus over a dimmed panel. Same pattern as the deck: both
-- take the body's height, the overlay is shifted up over the view (translate is paint-only
-- and hit-tests where it paints), and a click on the scrim runs onScrim.
local BODY_H = PANEL_H - toolbar.HEADER_H - 24 - 20

-- backdrop: the screen under the overlay (browse by default). opts.fill: the node fills the
-- overlay and centres itself (the dialogs), instead of being centred at its own size.
local function overlaid(node, onScrim, backdrop, opts)
  local body = backdrop or browseNode()
  body.props.height = BODY_H
  body.props.flexGrow = 0
  local fill = opts and opts.fill
  -- The same wrapper (key "body") as a screen without an overlay, so the screen behind keeps
  -- its place in the tree and the host keeps its scroll container and offset: a different
  -- wrapper made a new scroll at offset 0, and the rows built for the old offset left the
  -- grid blank (second full check, H1).
  return ui.column({ key = "body", height = BODY_H, clip = true }, {
    body,
    -- The scrim takes every click, so nothing behind a dialog can be clicked through it.
    ui.column({ key = "overlay", height = BODY_H, translateY = -BODY_H, fill = theme.colors.scrim .. "/0.55",
      align = fill and "stretch" or "center", justify = "center", radius = theme.radius(12),
      onClick = onScrim or function() end }, { node }),
  })
end

local function settingsState()
  return settingsView.state(ui_.view)
end

-- Every screen change goes through here: leaving Settings with staged changes asks first.
local function goScreen(screen, tab)
  if ui_.screen == "settings" and screen ~= "settings" and settingsView.dirtyCount(settingsState()) > 0 then
    ui_.dialog = "settings-leave"
    ui_.view.leaveTarget = { screen = screen, tab = tab }
    render()
    return
  end
  -- A tab or screen click leaves any open dialog (a crop in progress is cancelled).
  closeDialog()
  -- Pending confirmations (cache Clear, source Remove) do not survive leaving a screen.
  ui_.view.confirmClear = nil
  rotationView.confirmRemove = false
  ui_.screen = screen
  if screen == "browse" and tab then
    model.setTab(tab)
  end
  render()
end

-- Save: one write for every staged value. Noctalia then closes the panel and the core opens
-- it again on `target` (the Settings screen by default).
local function saveSettings(target)
  local st = settingsState()
  if settingsView.dirtyCount(st) == 0 then
    return
  end
  local payload = settingsView.savePayload(st, target and target.screen or "settings")
  payload.reopen.browseTab = target and target.tab or nil
  st.saving = true
  model.send("settings-save", payload)
  render()
end

nav.openSettings = function(tab, key)
  settingsView.focus(ui_.view, tab, key)
  goScreen("settings")
end

-- The Rotation screen's switch, interval and scope write at once; staged settings go along,
-- so nothing staged is lost when the panel closes.
nav.saveSettings = function(values, screen)
  local st = settingsState()
  local all = util.deepCopy(st.draft)
  for k, v in pairs(values) do
    all[k] = v
  end
  st.saving = settingsView.dirtyCount(st) > 0
  local where = screen or ui_.screen
  model.send("settings-save", { values = all, reopen = { screen = where, tab = st.tab, browseTab = where == "browse" and model.query.tab or nil } })
end

local function settingsNode()
  return settingsView.render(model, ui_.view, {
    rerender = function()
      render()
    end,
    onSave = function()
      saveSettings(nil)
    end,
  })
end

local function leaveDialog()
  local st = settingsState()
  local n = settingsView.dirtyCount(st)
  local target = ui_.view.leaveTarget or { screen = "browse" }
  return dialogs.message(tr("settings_ui.leave_title"), util.trn("settings_ui.leave_body", n, { count = n }), {
    { key = "leave-keep", text = tr("settings_ui.keep_editing"), variant = "ghost", onClick = function()
      ui_.dialog = nil
      render()
    end },
    { key = "leave-discard", text = tr("settings_ui.discard"), variant = "outline", onClick = function()
      settingsView.discard(st)
      ui_.dialog = nil
      goScreen(target.screen, target.tab)
    end },
    { key = "leave-save", text = tr("settings_ui.save"), variant = "primary", onClick = function()
      ui_.dialog = nil
      saveSettings(target)
    end },
  })
end

-- The screen a dialog was opened from, drawn dimmed behind it.
local screenNode

screenNode = function()
  if ui_.screen == "rotation" then
    return rotationView.render(model, ui_.view)
  elseif ui_.screen == "status" then
    return statusView.render(model, ui_.view)
  elseif ui_.screen == "settings" then
    return settingsNode()
  end
  return browseNode()
end

render = function()
  if not ui_.open then
    return
  end
  local content
  local dialog = nil
  if ui_.dialog == "settings-leave" then
    dialog = leaveDialog()
  elseif ui_.dialog == "trash-confirm" then
    local cards = ui_.view.trashCards
    local n
    if cards then
      n = #cards
    elseif ui_.sel.all then
      n = selection.count(ui_.sel, model.total)
    else
      n = 0
      for _, c in ipairs(selection.knownCards(ui_.sel, model.cards, model.total)) do
        if c.kind == "local" then
          n = n + 1
        end
      end
    end
    local function close()
      ui_.dialog = nil
      ui_.view.trashCards = nil
      render()
    end
    dialog = dialogs.message(util.trn("bulk.trash_title", n, { count = util.formatCount(n) }), tr("bulk.trash_body"), {
      { key = "trash-cancel", text = tr("action.cancel"), variant = "ghost", onClick = close },
      { key = "trash-yes", text = tr("bulk.action.trash"), glyph = "trash", variant = "destructive", onClick = function()
        if cards then
          model.send("bulk", { action = "trash", cards = cards })
        else
          model.send("bulk", selection.payload(ui_.sel, model.query, "trash"))
        end
        close()
      end },
    })
  elseif ui_.dialog == "save-search" then
    dialog = dialogs.saveSearch(model, ui_.view.saveSearch or {}, function()
      ui_.dialog = nil
      render()
    end)
  elseif ui_.dialog == "convert" then
    dialog = mediaView.converter(model, ui_.view, function()
      ui_.dialog = nil
      ui_.pendingConvert = nil
      render()
    end)
  elseif ui_.dialog == "crop" then
    dialog = mediaView.crop(model, ui_.view, function()
      ui_.dialog = nil
      render()
    end)
    if dialog == nil then
      ui_.dialog = nil
    end
  end
  if dialog ~= nil then
    -- Every dialog sits over the dimmed screen it came from, like the action menu.
    content = overlaid(dialog, nil, screenNode(), { fill = true })
  elseif firstRunShowing() then
    content = dialogs.firstRun(model, ui_.view)
  elseif ui_.peek then
    content = peekNode()
  elseif ui_.menu then
    local menu = menuNode()
    content = menu and overlaid(menu, function()
      ui_.menu = false
      render()
    end) or browseNode()
  elseif ui_.screen == "rotation" then
    content = rotationView.render(model, ui_.view)
  elseif ui_.screen == "settings" then
    content = settingsNode()
  elseif ui_.screen == "status" then
    if ui_.lastScreen ~= "status" then
      model.send("selftest-refresh", {})
      model.send("cache-refresh", {})
      ui_.cacheRefreshAt = noctalia.nowMs()
    end
    ui_.view.showHidden = function()
      goScreen("browse", "hidden")
    end
    ui_.view.openConverter = function()
      ui_.dialog = "convert"
      render()
    end
    content = statusView.render(model, ui_.view)
  else
    content = browseNode()
  end
  local middle = ui_.screen == "browse" and searchControls() or nil
  ui_.lastScreen = ui_.screen
  ui_.focusSearch = false
  -- Every screen gets the body height an overlay gets, so opening a menu or dialog never
  -- moves the footer.
  if content ~= nil and content.props and content.props.key ~= "body" then
    content = ui.column({ key = "body", height = BODY_H, clip = true }, { content })
  end
  local header = toolbar.tabs(model, ui_.screen, goScreen, middle, { unsaved = settingsView.dirtyCount(settingsState()) })
  -- Under a dialog the whole header is dimmed like the screen behind it, none of it removed
  -- (report 11, S15).
  if dialog ~= nil then
    header.props.opacity = 0.45
  end
  show(ui.column({ gap = 10, flexGrow = 1 }, {
    header,
    content,
    toolbar.statusLine(model, function()
      ui_.screen = "status"
      render()
    end),
  }))
end

-- The panel snapshot can carry an empty focused output name; "focused" lets the core pick.
local function focusedOutput()
  local name = noctalia.focusedOutputName()
  if type(name) ~= "string" or name == "" then
    return "focused"
  end
  return name
end

local SHIFT_KEYMAP = {
  ["shift+Left"] = "left", ["shift+Right"] = "right", ["shift+Up"] = "up", ["shift+Down"] = "down",
  ["shift+Prior"] = "pageup", ["shift+Next"] = "pagedown", ["shift+Home"] = "home", ["shift+End"] = "end",
}

local KEYMAP = {
  Left = "left", h = "left", Right = "right", l = "right", Up = "up", k = "up", Down = "down", j = "down",
  Prior = "pageup", Next = "pagedown", Home = "home", End = "end",
}

function onKey(chord, pressed)
  if not pressed then
    return
  end
  if chord == "Tab" or chord == "shift+ISO_Left_Tab" then
    -- Inside a dialog or the welcome card, Tab does not switch what is behind it.
    if ui_.dialog or firstRunShowing() then
      return
    end
    if ui_.screen == "settings" then
      settingsView.cycleTab(ui_.view, chord == "Tab" and 1 or -1)
      render()
      return
    end
    if ui_.screen ~= "browse" then
      ui_.screen = "browse"
      render()
      return
    end
    model.cycleTab(chord == "Tab" and 1 or -1)
    return
  end
  -- Return in a dialog runs its main action, as if the field got Enter.
  if chord == "Return" and ui_.dialog == "convert" then
    mediaView.submitPath(model, ui_.view)
    return
  end
  if chord == "Return" and ui_.dialog == "save-search" then
    dialogs.saveSearchSubmit(model, ui_.view.saveSearch or {}, function()
      ui_.dialog = nil
      render()
    end)
    return
  end
  if ui_.screen == "settings" and not ui_.dialog then
    if chord == "slash" then
      settingsState().focusSearch = true
      settingsState().searchGen = settingsState().searchGen + 1
      render()
    elseif chord == "Return" and settingsView.onReturn(ui_.view) then
      render()
    end
    return
  end
  if ui_.screen == "rotation" and not ui_.dialog and chord == "Return" then
    if rotationView.onReturn(model, ui_.view) then
      render()
    end
    return
  end
  if ui_.screen ~= "browse" or ui_.dialog or firstRunShowing() then
    return
  end
  if ui_.menu then
    local dir = KEYMAP[chord]
    local actions = menuActions(selectedCard())
    if dir == "up" or dir == "down" then
      local n = math.max(1, #actions)
      ui_.menuIndex = ((ui_.menuIndex or 1) - 1 + (dir == "down" and 1 or -1)) % n + 1
      ui_.menuGen = (ui_.menuGen or 0) + 1
      ui_.menuKeyAt = noctalia.nowMs()
      render()
    elseif chord == "Return" and actions[ui_.menuIndex or 1] then
      ui_.menu = false
      onMenuAction(actions[ui_.menuIndex or 1].id)
    elseif chord == "period" then
      ui_.menu = false
      render()
    end
    return
  end
  local dir = KEYMAP[chord]
  if dir then
    local cols, _, rowH = layout()
    local pageRows = math.max(1, math.floor(PAGE_VIEWPORT / rowH))
    select(virtual.move(ui_.selected, dir, cols, model.total, pageRows), true)
    return
  end
  -- Shift with a move key selects from the anchor to where the focus lands.
  local shiftDir = SHIFT_KEYMAP[chord]
  if shiftDir and not ui_.searchActive then
    local cols, _, rowH = layout()
    local pageRows = math.max(1, math.floor(PAGE_VIEWPORT / rowH))
    local from = ui_.selected
    if ui_.sel.anchor == nil then
      ui_.sel.anchor = from
    end
    local to = virtual.move(from, shiftDir, cols, model.total, pageRows)
    selection.addRange(ui_.sel, model.cardAt, ui_.sel.anchor, to)
    select(to, true)
    return
  end
  -- A plain key, not Ctrl+A: a captured chord is taken from a focused text field, and Ctrl+A
  -- there must select the text.
  if chord == "a" then
    if not ui_.searchActive then
      selection.toggleAll(ui_.sel)
      render()
    end
    return
  elseif (chord == "s" or chord == "Insert") and not ui_.searchActive then
    -- Not Ctrl+Space: compositors and input methods often bind it globally.
    toggleAt(ui_.selected)
    return
  end
  -- With a selection, f, p and x act on all of it.
  if selActive() and (chord == "f" or chord == "p" or chord == "x") then
    if chord == "f" then
      bulkToggle("favorite-add", "favorite-remove")
    elseif chord == "p" then
      bulkToggle("pick-add", "pick-remove")
    else
      bulk(model.query.tab == "hidden" and "unhide" or "hide")
    end
    render()
    return
  end
  local c = selectedCard()
  if chord == "Return" and ui_.searchActive then
    -- Return in the search field: run the search (Wallhaven searches only run on submit).
    ui_.searchActive = false
    if model.query.tab == "wallhaven" then
      model.submitSearch()
    end
  elseif chord == "Return" then
    applySelected(nil)
  elseif chord == "shift+Return" then
    -- Noctalia gives a panel no focused monitor (focusedOutputName() is nil there), so the
    -- core resolves "focused" (outputs.resolve).
    applySelected(focusedOutput())
  elseif chord == "space" then
    ui_.peek = not ui_.peek
    render()
  elseif chord == "f" then
    model.favorite(c)
    render()
  elseif chord == "p" then
    model.pick(c)
    render()
  elseif chord == "ctrl+k" then
    model.keep(c)
  elseif chord == "x" then
    -- x toggles: on a hidden item (Hidden tab) it shows it again.
    if c and c.never then
      model.unhide(c)
    else
      model.never(c)
    end
  elseif chord == "c" then
    -- Said here, at once: a GIF never reaches the crop (report 16, X2).
    if c and c.gif then
      noctalia.notify(tr("action.crop"), tr("reason_short.gifs_cant_crop"))
      return
    end
    model.crop(c, focusedOutput())
  elseif chord == "slash" then
    ui_.searchFocusKey = ui_.searchFocusKey + 1
    ui_.focusSearch = true
    ui_.searchActive = true
    render()
  elseif chord == "period" then
    ui_.menu = true
    ui_.peek = false
    ui_.menuIndex = 1
    render()
  end
end

local function currentView()
  return ui_.screen == "browse" and model.query.tab or ui_.screen
end

-- Cache sizes on the Status screen are re-measured while it is showing.
local CACHE_REFRESH_MS = 10000

function update()
  model.tick()
  if ui_.hoverClearAt and noctalia.nowMs() >= ui_.hoverClearAt then
    ui_.hoverClearAt = nil
    ui_.hoverId = nil
  end
  if ui_.open then
    model.send("ui-alive", { layout = "grid", view = currentView() })
    if ui_.screen == "status" and noctalia.nowMs() - (ui_.cacheRefreshAt or 0) > CACHE_REFRESH_MS then
      ui_.cacheRefreshAt = noctalia.nowMs()
      model.send("cache-refresh", {})
    end
  end
  render()
end

function onOpen(context)
  ui_.open = true
  ui_.peek = false
  ui_.menu = false
  -- The host builds a new scroll container at offset 0 on every open.
  resetScroll()
  handleOpenRequest()
  handleConvertRequest()
  resumeConvertRequest()
  if type(context) == "string" then
    if util.contains(modelLib.TABS, context) then
      ui_.screen = "browse"
      model.setTab(context)
    elseif context == "rotation" or context == "status" or context == "settings" then
      ui_.screen = context
    end
  end
  -- Closed with unsaved settings (Escape cannot be stopped): straight back to them, unless
  -- this open asked for a screen or tab.
  if settingsView.dirtyCount(settingsState()) > 0 and context == nil and not ui_.openRequested then
    ui_.screen = "settings"
  end
  -- A request that arrives while the panel is closed is for this open; it is used up now.
  ui_.openRequested = false
  panel.setWantsSecondTicks(true)
  model.send("ui-opened", { layout = "grid", view = currentView() })
  model.refresh()
  render()
end

function onClose()
  ui_.open = false
  ui_.lastScreen = ""
  if ui_.dialog == "crop" then
    model.send("crop-cancel", {})
  end
  ui_.dialog = nil
  panel.setWantsSecondTicks(false)
  model.send("ui-closed", { layout = "grid" })
  model.persist()
  -- A converter request that arrived just now was for the next open, not this closing
  -- panel; one older than that was seen and closed with the panel.
  if ui_.pendingConvert and noctalia.nowMs() - ui_.pendingConvert.at > CONVERT_CLOSING_MS then
    ui_.pendingConvert = nil
  end
  -- Noctalia keeps a closed panel's last tree and can lay it out again later (an output
  -- added, the plugin list changed), asking for its images again; by then a Clear or a
  -- removed cache may have deleted them, and a failed path stays failed for the shell's
  -- life. Leave an empty tree behind instead.
  pcall(show, ui.column({ key = "closed", flexGrow = 1 }, {}))
end
