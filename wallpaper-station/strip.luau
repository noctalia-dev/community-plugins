--!nonstrict
local util = require("./lib/util.luau")
local modelLib = require("./lib/ui/model.luau")
local theme = require("./lib/ui/theme.luau")
local virtual = require("./lib/ui/virtual.luau")
local cardUi = require("./lib/ui/card.luau")
local common = require("./lib/ui/layer_common.luau")
local uiTree = require("./lib/ui/tree.luau")

local function show(tree)
  layer.render(uiTree.normalize(tree))
end

local tr = util.tr
local OUTPUT = common.outputName(layer)
local HEIGHT = 220
local PAD = 12
local GAP = 10
local SIDE_W = 260

local st = { selected = 1, start = 1 }
local model
local render

local followOpen
model = modelLib.new("strip:" .. OUTPUT, function(key)
  if key == "open_request" and followOpen then
    followOpen()
  end
  if key == "reset" then
    st.selected, st.start = 1, 1
  end
  render()
end, { ownText = true })
followOpen = common.openFollower(model, "strip")

-- Cards fill the row beside the side column exactly: as many as fit at 16:9, then widened
-- to share the leftover space, so none is clipped and no gap is left at the end.
local FRAME = 4

local function geometry()
  local W = common.screenSize(model, OUTPUT, 1920, 1080)
  local imgH = HEIGHT - PAD * 2 - 8
  local rowW = W - PAD * 3 - SIDE_W
  local minW = math.floor(imgH * 16 / 9)
  local visible = math.max(1, math.floor((rowW + GAP) / (minW + GAP)))
  local cardW = math.floor((rowW - GAP * (visible - 1)) / visible)
  return W, cardW, imgH, visible, rowW
end

local function selectedCard()
  return model.cardAt(st.selected)
end

-- Keeps the selection in the middle of the visible run, except near either end of the list.
local function follow(visible)
  st.start = st.selected - math.floor((visible - 1) / 2)
  st.start = util.clamp(st.start, 1, math.max(1, model.total - visible + 1))
end

local function select(i)
  if model.total == 0 then
    return
  end
  st.selected = util.clamp(i, 1, model.total)
  render()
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
  local W, cardW, imgH, visible, rowW = geometry()
  -- Checked on every render, so the selection stays in view whatever moved it.
  follow(visible)
  local first, last = virtual.stripWindow(st.start - 1, visible, model.total, 0)
  model.request(math.max(0, first - 1 - visible), visible * 3)
  local cells = {}
  local message = common.status(model)
  if message then
    table.insert(cells, ui.label({ text = message, color = theme.colors.muted, flexGrow = 1, textAlign = "center" }))
  else
    for i = first, last do
      local c = model.cardAt(i)
      local index = i
      local sel = index == st.selected
      -- The highlight is a frame around the image, not a border under it: an image the size
      -- of its box covers the box's border.
      table.insert(cells, ui.column({
        key = "s-" .. (c and c.id or tostring(i)), width = cardW, height = imgH, radius = theme.radius(12),
        padding = FRAME, fill = sel and theme.accent() or nil,
      }, {
        cardUi.picture(c, cardW - FRAME * 2, imgH - FRAME * 2, theme.radius(9), function()
          if sel and c then
            model.apply(c)
          else
            select(index)
          end
        end, c and c.name or nil),
      }))
    end
  end
  local c = selectedCard()
  -- Four rows that fit the strip's height: search, buttons with the tab name, the card
  -- name, the scrubber. The browse-key hint is the search placeholder.
  local side = ui.column({ width = SIDE_W, gap = 6, clip = true, justify = "center" }, {
    ui.row({ gap = 6, align = "center" }, {
      common.search(model, selectedCard, SIDE_W - 40, function(dir)
        select(st.selected + dir)
      end),
      common.closeButton(model, "strip"),
    }),
    ui.row({ gap = 4, align = "center" }, {
      ui.button({ key = "b-strip-1", glyph = "chevron-left", variant = "ghost", controlSize = "sm", tooltip = tr("layer.prev_card"), onClick = function()
        select(st.selected - 1)
      end }),
      ui.button({ key = "b-strip-2", glyph = "check", variant = "primary", controlSize = "sm", tooltip = tr("action.apply"), enabled = c ~= nil, onClick = function()
        model.apply(c)
      end }),
      ui.button({ key = "b-strip-3", glyph = "chevron-right", variant = "ghost", controlSize = "sm", tooltip = tr("layer.next_card"), onClick = function()
        select(st.selected + 1)
      end }),
      ui.button({ key = "b-strip-4", glyph = "layout-grid", variant = "ghost", controlSize = "sm", tooltip = tr("layer.next_tab"), onClick = function()
        model.cycleTab(1)
      end }),
      -- Which tab the strip shows (the button above cycles it).
      ui.label({ key = "strip-tab", text = tr("tab." .. tostring(model.query.tab)), fontSize = theme.font.small, color = theme.colors.muted }),
    }),
    ui.label({ text = c and c.name or "", fontSize = theme.font.small, maxLines = 1, maxWidth = SIDE_W }),
    common.scrubber(model, st.selected, function(v)
      if v ~= st.selected then
        select(v)
      end
    end, SIDE_W),
  })
  show(ui.row({ width = W, height = HEIGHT, padding = PAD, gap = PAD, align = "center", fill = theme.colors.surface .. "/0.94" }, {
    side,
    ui.row({ width = rowW, gap = GAP, align = "center", clip = true }, cells),
  }))
end)

function onExit()
  model.send("ui-closed", { layout = "strip" })
  -- No image paths left in a tree Noctalia may lay out again later (see grid onClose).
  pcall(show, ui.column({ key = "closed", flexGrow = 1 }, {}))
end

render()
