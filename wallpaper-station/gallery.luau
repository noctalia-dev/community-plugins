--!nonstrict
local util = require("./lib/util.luau")
local modelLib = require("./lib/ui/model.luau")
local theme = require("./lib/ui/theme.luau")
local virtual = require("./lib/ui/virtual.luau")
local cardUi = require("./lib/ui/card.luau")
local toolbar = require("./lib/ui/toolbar.luau")
local preview = require("./lib/ui/preview.luau")
local dialogs = require("./lib/ui/dialogs.luau")
local common = require("./lib/ui/layer_common.luau")
local uiTree = require("./lib/ui/tree.luau")

local function show(tree)
  layer.render(uiTree.normalize(tree))
end

local tr = util.tr
local OUTPUT = common.outputName(layer)
local GAP = 12
local PAD = 24

local st = { selected = 1, scrollOffset = 0, viewport = 700, reveal = nil }
local model
local render

local followOpen
model = modelLib.new("gallery:" .. OUTPUT, function(key)
  if key == "open_request" and followOpen then
    followOpen()
  end
  if key == "reset" then
    st.selected, st.scrollOffset = 1, 0
  end
  render()
end, { ownText = true })
followOpen = common.openFollower(model, "gallery")

-- Room kept free at the grid's right edge for the scroll bar only, so the last column ends
-- one normal gap before the preview.
local GRID_MARGIN = 14

local function geometry()
  local W, H = common.screenSize(model, OUTPUT, 1920, 1080)
  -- The preview gets a fixed width first; the columns come from what is left, so the last
  -- column never runs under the preview.
  local previewW = util.clamp(math.floor((W - PAD * 3) / 3), 320, 520)
  local gridW = W - PAD * 3 - previewW - GRID_MARGIN
  local cols = virtual.columns(gridW, theme.cardWidth(), GAP, noctalia.getConfig("grid_columns"))
  local cardW = virtual.fitCardWidth(gridW, cols, GAP)
  return W, H, gridW, previewW, cols, cardW, cardUi.height(cardW) + GAP
end

local function selectedCard()
  return model.cardAt(st.selected)
end

local function select(i)
  if model.total == 0 then
    return
  end
  st.selected = util.clamp(i, 1, model.total)
  local _, _, _, _, cols, _, rowH = geometry()
  local row = math.floor((st.selected - 1) / cols) + 1
  local top = (row - 1) * rowH
  if top < st.scrollOffset or top + rowH > st.scrollOffset + st.viewport then
    st.scrollOffset = math.max(0, top - math.floor(st.viewport / 2))
  end
  st.reveal = "grow-" .. row
  render()
end

local function gridNode()
  local _, _, _, _, cols, cardW, rowH = geometry()
  local message = common.status(model)
  if model.total == 0 then
    model.request(0, cols * 6)
  end
  if message then
    return ui.column({ flexGrow = 1 }, { dialogs.emptyFor(model, model.empty or (model.loading and "loading" or "no_results")) })
  end
  local rows = virtual.rowCount(model.total, cols)
  local first, last = virtual.window(st.scrollOffset, st.viewport, rowH, rows, 1)
  model.request((first - 1) * cols, (last - first + 2) * cols)
  local above, below = virtual.spacers(first, last, rows, rowH)
  local children = { ui.spacer({ key = "sp-above", height = above }) }
  for r = first, last do
    local cells = {}
    for col = 1, cols do
      local index = (r - 1) * cols + col
      if index <= model.total then
        local c = model.cardAt(index)
        table.insert(cells, cardUi.card(c, {
          key = "g-" .. index, width = cardW, selected = index == st.selected,
          showGif = noctalia.getConfig("show_gif_badges"),
          onClick = function()
            if st.selected == index and c then
              model.apply(c)
            else
              select(index)
            end
          end,
        }))
      end
    end
    table.insert(children, ui.row({ key = "grow-" .. r, gap = GAP, height = rowH, align = "start" }, cells))
  end
  table.insert(children, ui.spacer({ key = "sp-below", height = below }))
  return ui.scroll({
    -- Fills whatever the fixed-width preview leaves; the column count is computed for
    -- gridW, which is never wider than that (see geometry()).
    key = "gallery-scroll", flexGrow = 1, gap = 0, revealKey = st.reveal,
    onScroll = function(offset, maxOffset)
      local off, max = tonumber(offset) or 0, tonumber(maxOffset) or 0
      local content = rows * rowH
      if max > 0 and content > max then
        st.viewport = content - max
      end
      local before = virtual.window(st.scrollOffset, st.viewport, rowH, rows, 1)
      st.scrollOffset = off
      if model.query.tab == "wallhaven" and model.hasMore and max > 0 and off >= max - rowH then
        model.request(model.total, cols * 2, true)
      end
      if virtual.window(off, st.viewport, rowH, rows, 1) ~= before then
        render()
      end
    end,
  }, children)
end

-- Results can arrive while a render is building its tree; finish the current pass, then
-- render again instead of nesting.
local rendering, renderAgain = false, false
local function guarded(fn)
  return function()
    if rendering then
      renderAgain = true
      return
    end
    rendering = true
    repeat
      renderAgain = false
      fn()
    until not renderAgain
    rendering = false
  end
end

render = guarded(function()
  local W, H, _, previewW = geometry()
  local filters
  if model.query.tab == "wallhaven" then
    filters = toolbar.wallhavenFilters(model, nil)
  elseif model.query.tab == "local" or model.query.tab == "favorites" then
    filters = toolbar.localFilters(model)
  end
  local header = {
    ui.row({ gap = 10, align = "center" }, {
      common.tabChips(model),
      ui.button({ key = "b-gallery-1", text = tr("tab.rotation"), glyph = "refresh", controlSize = "sm", variant = "outline", onClick = function()
        model.send("open", { layout = "grid", tab = "rotation" })
      end }),
      ui.button({ key = "b-gallery-2", text = tr("tab.status"), glyph = "info-circle", controlSize = "sm", variant = "outline", onClick = function()
        model.send("open", { layout = "grid", tab = "status" })
      end }),
      ui.button({ key = "b-gallery-settings", text = tr("tab.settings"), glyph = "settings", controlSize = "sm", variant = "outline", onClick = function()
        model.send("open", { layout = "grid", tab = "settings" })
      end }),
      ui.spacer({ flexGrow = 1 }),
      common.search(model, selectedCard, 360, function(dir)
        select(st.selected + dir)
      end),
      common.closeButton(model, "gallery"),
    }),
  }
  if filters then
    table.insert(header, filters)
  end
  if noctalia.getConfig("color_ribbon") ~= false and model.query.tab ~= "picks" and model.query.tab ~= "history" then
    table.insert(header, toolbar.ribbon(model))
  end
  -- Nothing to select (empty tab, no results): no preview column; the empty state spans.
  local body = { gridNode() }
  if model.total > 0 then
    table.insert(body, ui.column({ key = "gallery-preview", width = previewW, gap = 10, clip = true }, {
      preview.pane(model, selectedCard(), { width = previewW }),
      common.scrubber(model, st.selected, function(v)
        if v ~= st.selected then
          select(v)
        end
      end, previewW),
      common.hint(),
    }))
  end
  table.insert(header, ui.row({ key = "gallery-body", gap = PAD, flexGrow = 1 }, body))
  table.insert(header, toolbar.statusLine(model, function()
    model.send("open", { layout = "grid", tab = "status" })
  end))
  show(ui.column({ width = W, height = H, padding = PAD, gap = 12, fill = theme.colors.surface }, header))
end)

function onExit()
  model.send("ui-closed", { layout = "gallery" })
  -- No image paths left in a tree Noctalia may lay out again later (see grid onClose).
  pcall(show, ui.column({ key = "closed", flexGrow = 1 }, {}))
end

render()
