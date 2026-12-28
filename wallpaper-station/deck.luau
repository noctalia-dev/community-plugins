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
local SIDE = 3

local st = { selected = 1, position = 1, animating = false, peek = false }
local model
local render

local followOpen
model = modelLib.new("deck:" .. OUTPUT, function(key)
  if key == "open_request" and followOpen then
    followOpen()
  end
  if key == "reset" then
    st.selected, st.position = 1, 1
  end
  render()
end, { ownText = true })
followOpen = common.openFollower(model, "deck")

local function geometry()
  local W, H = common.screenSize(model, OUTPUT, 1920, 1080)
  local centerW = math.floor(math.min(W * 0.42, (H * 0.55) * 16 / 9))
  local sideW = math.floor(math.max(60, (W * 0.92 - centerW) / (SIDE * 2)))
  return W, H, centerW, sideW
end

local function selectedCard()
  return model.cardAt(st.selected)
end

local function requestAround()
  local first = math.max(0, st.selected - 1 - SIDE * 3)
  model.request(first, SIDE * 6 + 1)
end

local function select(i)
  if model.total == 0 then
    return
  end
  st.selected = util.clamp(i, 1, model.total)
  if not st.animating and theme.animationSpeed() > 0 then
    st.animating = true
    layer.setNeedsFrameTick(true)
  elseif theme.animationSpeed() <= 0 then
    st.position = st.selected
  end
  requestAround()
  render()
end

function onFrameTick(deltaMs)
  local settled
  st.position, settled = virtual.ease(st.position, st.selected, tonumber(deltaMs) or 16, theme.animationSpeed())
  if settled then
    st.animating = false
    layer.setNeedsFrameTick(false)
  end
  render()
end

-- Children are ordered far-to-near so the selected card paints last (on top). Each child's
-- natural centre comes from that order; translateX moves it to its coverflow position and
-- scale makes its painted width centerW * coverflow scale.
local function cardsRow(centerW, sideW)
  local nearest = math.floor(st.position + 0.5)
  local slots = {}
  for i = nearest - SIDE, nearest + SIDE do
    if i >= 1 and i <= model.total then
      table.insert(slots, { index = i, d = i - st.position })
    end
  end
  table.sort(slots, function(a, b)
    return math.abs(a.d) > math.abs(b.d)
  end)
  local widths, total = {}, 0
  for k, s in ipairs(slots) do
    widths[k] = (s.index == nearest) and centerW or sideW
    total = total + widths[k]
  end
  local children = {}
  local x = -total / 2
  local spacing = centerW * 0.62
  for k, s in ipairs(slots) do
    local w = widths[k]
    local natural = x + w / 2
    x = x + w
    local tx, scale, rot, opacity = virtual.coverflow(s.d, spacing)
    local c = model.cardAt(s.index)
    local h = cardUi.imageHeight(w)
    local index = s.index
    local isCenter = index == st.selected
    table.insert(children, ui.column({
      key = "deck-" .. (c and c.id or tostring(index)),
      width = w, height = h,
      translateX = tx - natural,
      scale = scale * centerW / w,
      rotation = rot,
      opacity = opacity,
      radius = theme.radius(14),
      border = isCenter and theme.accent() or nil,
      borderWidth = isCenter and 3 or 0,
    }, {
      cardUi.picture(c, w, h, theme.radius(14), function()
        if isCenter then
          if c then
            model.apply(c)
          end
        else
          select(index)
        end
      end, c and c.name or nil),
    }))
  end
  return ui.row({ key = "deck-row", height = cardUi.imageHeight(centerW), justify = "center", align = "center" }, children)
end

local function detailsLine()
  local c = selectedCard()
  if c == nil then
    return ui.label({ text = "", fontSize = theme.font.body })
  end
  local parts = { c.name or "" }
  if c.width and c.height then
    table.insert(parts, string.format("%dx%d", c.width, c.height))
  end
  table.insert(parts, c.kind == "wallhaven" and "Wallhaven" or util.basename(util.dirname(c.path or "")))
  if c.gif then
    table.insert(parts, "GIF")
  end
  return ui.label({ text = table.concat(parts, "  ·  "), fontSize = theme.font.title, color = "on_surface", shadow = true, textAlign = "center" })
end

local function actionsRow()
  local c = selectedCard()
  return ui.row({ gap = 8, justify = "center", align = "center" }, {
    ui.button({ key = "b-deck-1", glyph = "chevron-left", variant = "ghost", tooltip = tr("layer.prev_card"), onClick = function()
      select(st.selected - 1)
    end }),
    ui.button({ key = "b-deck-2", text = tr("action.apply"), glyph = "check", variant = "primary", enabled = c ~= nil, onClick = function()
      model.apply(c)
    end }),
    ui.button({ key = "b-deck-3", glyph = c and c.fav and "heart-filled" or "heart", variant = c and c.fav and "secondary" or "ghost",
      tooltip = (c and c.fav) and tr("action.unfavorite") or tr("action.favorite"), enabled = c ~= nil, onClick = function()
      model.favorite(c)
      render()
    end }),
    ui.button({ key = "b-deck-4", glyph = "pin", variant = c and c.pick and "secondary" or "ghost",
      tooltip = (c and c.pick) and tr("action.unpick") or tr("action.pick"), enabled = c ~= nil, onClick = function()
      model.pick(c)
      render()
    end }),
    ui.button({ key = "b-deck-5", glyph = "maximize", variant = "ghost", tooltip = tr("action.peek"), enabled = c ~= nil, onClick = function()
      st.peek = true
      render()
    end }),
    ui.button({ key = "b-deck-6", glyph = "chevron-right", variant = "ghost", tooltip = tr("layer.next_card"), onClick = function()
      select(st.selected + 1)
    end }),
  })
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
  local W, H, centerW, sideW = geometry()
  local c = selectedCard()
  local backdropPath = c and (cardUi.thumbOf(c) or cardUi.ready(c.path))
  if st.peek and c then
    show(ui.column({ width = W, height = H, fill = "#000000", align = "center", justify = "center",
      onClick = function()
        st.peek = false
        render()
      end }, {
      (cardUi.ready(c.path) or cardUi.thumbOf(c)) and ui.image({ key = "peek", path = cardUi.ready(c.path) or cardUi.thumbOf(c), width = W, height = H - 48, fit = "contain" })
        or ui.box({ key = "peek", width = W, height = H - 48, fill = "scrim" }),
      -- Layers get no key events: this focused field is the keyboard way out of the preview.
      ui.input({ key = "peek-close", value = "", placeholder = tr("layer.peek_close"), focus = true, width = 360, controlSize = "sm",
        onChange = function()
          st.peek = false
          render()
        end,
        onSubmit = function()
          st.peek = false
          render()
        end }),
    }))
    return
  end
  local message = common.status(model)
  local content = {
    ui.row({ gap = 10, align = "center", padding = 16 }, {
      common.tabChips(model),
      ui.spacer({ flexGrow = 1 }),
      common.search(model, selectedCard, 320, function(dir)
        select(st.selected + dir)
      end),
      common.closeButton(model, "deck"),
    }),
    ui.spacer({ flexGrow = 1 }),
  }
  if message then
    table.insert(content, ui.label({ text = message, color = "on_surface", textAlign = "center", fontSize = theme.font.title }))
  else
    table.insert(content, cardsRow(centerW, sideW))
    table.insert(content, detailsLine())
    table.insert(content, actionsRow())
  end
  table.insert(content, ui.spacer({ flexGrow = 1 }))
  table.insert(content, ui.row({ gap = 12, align = "center", justify = "center", paddingV = 16 }, {
    common.scrubber(model, st.selected, function(v)
      if v ~= st.selected then
        select(v)
      end
    end, math.floor(W * 0.4)),
    common.hint(),
  }))
  -- The backdrop takes the first screen-height; the content is painted over it by shifting
  -- it up one screen-height (translate is paint-only and hit-tests where it paints).
  local backdrop = backdropPath and ui.image({ key = "backdrop", path = backdropPath, width = W, height = H, fit = "cover", opacity = 0.32, scale = 1.12 })
    or ui.box({ key = "backdrop", width = W, height = H, fill = "scrim" })
  -- Opaque base: the dimmed wallpaper on top is the only thing that shows through.
  show(ui.column({ width = W, height = H, fill = theme.colors.surface, clip = true }, {
    backdrop,
    ui.column({ key = "deck-content", width = W, height = H, translateY = -H, gap = 14 }, content),
  }))
end)

function onIpc(event, _payload)
  if event == "next" then
    select(st.selected + 1)
  elseif event == "prev" then
    select(st.selected - 1)
  end
end

function onExit()
  model.send("ui-closed", { layout = "deck" })
  -- No image paths left in a tree Noctalia may lay out again later (see grid onClose).
  pcall(show, ui.column({ key = "closed", flexGrow = 1 }, {}))
end

requestAround()
render()
