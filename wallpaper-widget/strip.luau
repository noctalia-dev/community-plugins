-- Drawing side of the carousel: a see-through layer that shows what panel.luau publishes
-- and sends clicks back.
local layouts = require("./layouts.luau")
local looks = require("./looks.luau")
local sorting = require("./sorting.luau")
local thumbnails = require("./thumbnails.luau")

local BAR_HEIGHT = 34
local BAR_FILL = "surface/0.92"
local HINT_HEIGHT = 30
local HINT_LINE_WIDTH = 1550 -- on narrower screens the shortcuts take two lines
local BAR_BUTTON_PADDING = 14
local BAR_BUTTON_GAP = 4
local TALLEST_ROW = 2 * BAR_HEIGHT + BAR_BUTTON_GAP -- the one for themes
local GROUP_GAP = 26
local BAR_NAME_HEIGHT = 24
local BAR_NAME_ROOM = 300 -- the widest a name can be
local SLIDE_TIME_MS = 80
local FADE_TIME_MS = 45
local TURN_TIME_MS = 70
local MIN_SCALE = 0.001 -- zero is not allowed
local MAX_SLIDE_CARDS = 4
local MAX_SLIDE_ROWS = 2
local ROW_GAP = 14
local MAX_CHOICE_BUTTONS = 7

-- The wheel is read from an invisible scroll area that starts far from both of its ends.
local WHEEL_ROOM = 100000
local WHEEL_PAUSE_MS = 250
local MIN_WHEEL_STEP = 56 -- what Noctalia scrolls per notch, at least

local screenWidth, screenHeight = 1920, 1080
for _, output in ipairs(noctalia.outputs()) do
  if output.name == layer.outputName() then
    screenWidth, screenHeight = output.width, output.height
  end
end
-- The layer's own sizes are multiplied by the interface scale.
local uiScale = tonumber(noctalia.getSetting("accessibility.ui_scale")) or 1
screenWidth, screenHeight = screenWidth / uiScale, screenHeight / uiScale
local SCROLL_INSET_X, SCROLL_INSET_Y = 4 / uiScale, 8 / uiScale -- built into scroll areas, not scaled

-- Reads a number from the settings.
local function setting(key, default, min, max)
  return math.clamp(tonumber(noctalia.getConfig(key)) or default, min, max)
end

local cardSize = setting("card_size", 100, 60, 125) / 100
local cardGap = setting("card_gap", 3, 0, 40)
local cornerRadius = setting("corner_radius", 12, 0, 40)
local slant = setting("slant", 7, 0, 20) / 100

local measures = layouts.measure("strip", screenWidth, screenHeight, cardSize, cardGap)
local wideWidth, cardHeight = measures.mainWidth, measures.mainHeight
-- The back needs room for its buttons, also with small cards.
local backWidth = math.min(screenWidth - 40, math.max(wideWidth, 600))

local SWATCH_WIDTH = 32
local PALETTE_WIDTH = 62
local PALETTE_NAME_WIDTH = 150
local SWATCHES = {
  red = "#e5484d",
  orange = "#f0883e",
  yellow = "#f2cc3d",
  green = "#46a758",
  teal = "#2ab7a9",
  blue = "#3b82f6",
  purple = "#8e5bd9",
  pink = "#e35cb0",
  gray = "#8b8d98",
}

local LAYOUT_GLYPHS = {
  strip = "columns-3",
  stack = "stack-2",
  fan = "cards",
  wall = "layout-grid",
}

local SORT_GLYPHS = {
  name = "sort-ascending-letters",
  newest = "clock",
  recent = "history",
  largest = "aspect-ratio",
  colorful = "palette",
  color = "rainbow",
  shuffle = "arrows-shuffle",
}

local showNames = noctalia.getConfig("show_names") ~= false
local sideOpacity = setting("side_opacity", 100, 20, 100) / 100
local dimAlpha = setting("background_dim", 35, 0, 90) / 100
local dimFill = ("#000000%02x"):format(math.round(dimAlpha * 255))

local view = nil
local paths = {}
local listRevision = -1
local jumpRevision = -1
local position = 1
local scroll = 0 -- first row of the wall
local fade = 0
local turn = 0 -- from 0, the front of the middle card, to 1, its back
local turnedPlace = nil -- the place of the card that `turn` belongs to
local back = nil -- what the back shows, kept until the card has turned
local ticking = false
local clickCount = 0
local hovered = nil -- key of the button under the pointer
local isHoveredShown = false -- whether the current drawing has that button
-- The buttons in the order of Tab, as { key, action, value }, and those of the parts while they are drawn.
local tabStops = {}
local firstTabStop = 1
local drawnStops = {}
local focused = nil -- key of the button that Tab went to
local tabSteps = 0 -- how many of the steps are done
local wheel = { offset = nil, base = nil, at = 0 }

local render

local function tr(key)
  return noctalia.tr(key)
end

local function send(action, value, isFromTab)
  clickCount = clickCount + 1
  noctalia.state.set("strip-click", { id = clickCount, listRevision = listRevision, action = action, value = value, isFromTab = isFromTab })
end

local function addTabStop(button)
  table.insert(drawnStops, { key = button.key, action = button.action, value = button.value })
end

local function takeDrawnStops()
  local stops = drawnStops
  drawnStops = {}
  return stops
end

local function stopIndex(stops, key)
  for i, stop in ipairs(stops) do
    if stop.key == key then return i end
  end
  return nil
end

-- What a button opened comes right after it.
local function setTabStops(barStops, rowStops, backStops)
  -- The search button would end the search.
  local stops, first = {}, view.searching and 2 or 1
  for _, stop in ipairs(barStops) do
    table.insert(stops, stop)
    local opened = stop.action == "row" and stop.value == view.row and rowStops or stop.key == "back" and view.back and backStops or {}
    if #opened > 0 then first = #stops + 1 end
    for _, inner in ipairs(opened) do
      table.insert(stops, inner)
    end
  end
  tabStops, firstTabStop = stops, first
end

-- Goes along with Tab. The first step leads into what is open.
local function followTab()
  if not view.tabSteps then
    focused, tabSteps = nil, 0
    return
  end
  -- Nothing was drawn yet, so `render` catches up.
  if #tabStops == 0 then return end
  local delta = view.tabSteps - tabSteps
  tabSteps = view.tabSteps
  if delta == 0 then return end
  local index = focused and stopIndex(tabStops, focused)
  if not index then
    index = delta > 0 and firstTabStop - 1 or #tabStops + 1
  end
  focused = tabStops[(index + delta - 1) % #tabStops + 1].key
end

local function setTicking(on)
  if ticking ~= on then
    ticking = on
    layer.setNeedsFrameTick(on)
  end
end

-- There is no skew property. A horizontal skew equals a rotation, an uneven scale and another
-- rotation, which two nested nodes can express.
local function skewProps(amount)
  local major = math.sqrt(1 + amount * amount / 4)
  local minor = math.abs(amount) / 2
  local sum = math.atan2(amount / 2, 0)
  local difference = math.atan2(-amount / 2, 1)
  return {
    outer = math.deg((difference + sum) / 2),
    inner = math.deg((difference - sum) / 2),
    scaleX = major + minor,
    scaleY = major - minor,
  }
end

-- Only the strip has slanted cards; without a slant the buttons are straight too.
local stripSkew, straight = skewProps(-slant), skewProps(0)
local cardSkew = stripSkew
local barSlant = slant > 0 and 0.3 or 0
local barSkew = skewProps(-barSlant)
local uprightSkew = skewProps(barSlant)

-- Only the inner node has the final shape, so that is where clicks and hovering go. The outer
-- one reaches above and below it and would block what is there: rows of these need `clip`.
local function skewed(skew, props, innerProps, children, rotation)
  props.rotation = skew.outer + (rotation or 0)
  props.scaleX = skew.scaleX
  props.scaleY = skew.scaleY
  innerProps.rotation = skew.inner
  return ui.column(props, { ui.column(innerProps, children) })
end

-- Puts nodes at their own places in one area, later ones on top. Every item is { x, y, height, node }
-- with node(translateX, translateY) making it.
local function layered(items)
  if measures.name == "strip" then
    -- Slanted cards placed on their own would take the clicks of the cards beside them.
    local nodes = {}
    for i, item in ipairs(items) do
      nodes[i] = item.node(0, 0)
    end
    return { ui.row({ key = "row", gap = cardGap, height = measures.height, translateX = items[1].x }, nodes) }
  end
  local nodes, above = {}, 0
  for i, item in ipairs(items) do
    -- They would lie below each other without this.
    nodes[i] = item.node(item.x, item.y - above)
    above = above + item.height
  end
  return nodes
end

local function radiusFor(slot)
  return math.min(cornerRadius, math.floor(slot.height / 6))
end

local function pictureOf(path, isMiddle)
  -- Cards that only pass by do not start thumbnail jobs.
  if isMiddle then return thumbnails.resolve(path, function() render() end) end
  local canWait = thumbnails.tool() and not view.failures[path]
  return thumbnails.find(path) or not canWait and path or nil
end

local function card(slot, translateX, translateY)
  local path = paths[(slot.place - 1) % #paths + 1]
  local isMiddle = slot.place == view.destination
  local isActive = path == view.current
  local radius = radiusFor(slot)
  local width, height, shade = slot.width, slot.height, slot.shade
  local picture = pictureOf(path, isMiddle)

  -- The wall shows the back of a card above everything else instead of turning a small tile.
  local faceScale = isMiddle and measures.name ~= "wall" and math.max(MIN_SCALE, 1 - 2 * turn) or 1

  local isBroken = picture ~= nil and view.failures[path] == true

  -- Black behind the picture shines through it and makes it darker.
  local borderWidth = (isMiddle or isActive) and 3 or 0
  local border = isMiddle and "primary" or isActive and "secondary" or nil
  local face
  if picture then
    face = ui.image({
      key = "image",
      path = picture,
      width = width,
      height = height,
      translateY = isBroken and -height or 0, -- leaving it out would keep the old value
      opacity = 1 - shade,
      scaleX = faceScale,
      fit = "cover",
      radius = radius,
      borderWidth = borderWidth,
      border = border,
    })
  else
    face = ui.box({
      key = "placeholder",
      width = width,
      height = height,
      opacity = 1 - shade,
      scaleX = faceScale,
      radius = radius,
      fill = "surface_container",
    })
  end

  local faces = { face }
  if isBroken then
    -- Noctalia may show it all the same, on top of this.
    table.insert(faces, 1, ui.row({
      key = "broken",
      width = width,
      height = height,
      align = "center",
      justify = "center",
      opacity = 1 - shade,
      scaleX = faceScale,
      radius = radius,
      borderWidth = borderWidth,
      border = border,
      fill = "surface_container",
    }, { ui.glyph({ key = "glyph", name = "photo-off", size = 28, color = "on_surface_variant" }) }))
  end

  local distance = measures.name == "wall" and (isMiddle and 0 or 1) or math.min(1, math.abs(slot.place - position))
  return skewed(cardSkew, {
    key = "card-" .. slot.place,
    width = width,
    height = height,
    translateX = translateX,
    translateY = translateY,
    opacity = (1 - (1 - sideOpacity) * distance) * (slot.opacity or 1),
  }, {
    width = width,
    height = height,
    radius = radius,
    fill = shade > 0 and "#000000" or nil,
  }, faces, slot.rotation)
end

-- Reports whole wheel notches. The base moves along, and starts afresh after every pause.
local function onWheel(offset)
  offset = tonumber(offset) or 0
  local now = noctalia.nowMs()
  if not wheel.base or now - wheel.at > WHEEL_PAUSE_MS then
    wheel.base = wheel.offset or offset
  end
  wheel.offset = offset
  wheel.at = now
  local notch = math.max(MIN_WHEEL_STEP, ((measures.height - 2 * SCROLL_INSET_Y) * uiScale) ^ (2 / 3))
  local steps = math.round((offset - wheel.base) / notch)
  if steps ~= 0 then
    wheel.base = wheel.base + steps * notch
    send(measures.name == "wall" and "step-row" or "step", steps)
  end
  render()
end

-- Lies over the cards and takes their clicks, because a wheel event only reaches the scroll
-- area around whatever is under the pointer. The click targets follow its scrolling.
local function inputArea(slots)
  local items = {}
  local function addArea(key, x, width, onClick)
    table.insert(items, { x = x, y = 0, height = measures.height, node = function(translateX, translateY)
      return ui.box({
        key = key,
        width = width,
        height = measures.height,
        translateX = translateX,
        translateY = translateY,
        onClick = onClick,
      })
    end })
  end
  -- The strip fills the whole width; the others leave room beside the cards.
  if measures.name ~= "strip" then addArea("beside", 0, screenWidth, function() send("close") end) end
  -- A click between two pictures of the wall does nothing.
  if measures.name == "wall" then addArea("between", measures.left, screenWidth - 2 * measures.left, function() end) end
  for _, slot in ipairs(slots) do
    table.insert(items, { x = slot.x, y = slot.y, height = slot.height, node = function(x, y)
      return skewed(cardSkew, {
        key = "target-" .. slot.place,
        width = slot.width,
        height = slot.height,
        translateX = x,
        translateY = y,
      }, {
        width = slot.width,
        height = slot.height,
        onClick = function() send("card", slot.place) end,
      }, {}, slot.rotation)
    end })
  end
  -- A scroll area has no size of its own; it fills this column.
  return ui.column({
    key = "input",
    -- Wider than the screen, which leaves its scroll bar outside.
    width = screenWidth + 60,
    height = measures.height,
    translateY = -measures.height,
  }, {
    ui.scroll({ key = "scroll", flexGrow = 1, onScroll = onWheel, revealKey = "targets" }, {
      ui.box({ key = "above", width = 1, height = WHEEL_ROOM }),
      ui.row({ key = "targets", height = measures.height - 2 * SCROLL_INSET_Y }, {
        ui.column({
          key = "area",
          align = "start",
          width = screenWidth,
          height = measures.height,
          translateX = -SCROLL_INSET_X,
          -- A single wallpaper leaves room beside it.
          onClick = #slots == 1 and function() send("close") end or nil,
          translateY = (wheel.offset and wheel.offset / uiScale - WHEEL_ROOM or 0) - SCROLL_INSET_Y,
        }, layered(items)),
      }),
      ui.box({ key = "below", width = 1, height = WHEEL_ROOM }),
    }),
  })
end

local function detailLabel(key)
  return ui.row({ key = "label", width = 90 }, {
    ui.label({ key = "text", text = tr("back." .. key), fontSize = 13, color = "on_surface_variant" }),
  })
end

local function detailLine(key, value)
  return ui.row({ key = key, gap = 12 }, {
    detailLabel(key),
    ui.label({ key = "value", text = value, fontSize = 13, color = "on_surface", maxWidth = backWidth - 160, maxLines = 1 }),
  })
end

local function backButton(button)
  local isEnabled = button.action ~= nil
  if isEnabled then addTabStop(button) end
  local isFocused = button.key == focused
  local color = button.isWarning and "on_error" or isFocused and "surface" or isEnabled and "on_surface" or "on_surface_variant"
  return ui.row({
    key = button.key,
    align = "center",
    gap = 6,
    paddingH = 12,
    height = 32,
    radius = 6,
    fill = button.isWarning and "error" or isFocused and "on_surface" or isEnabled and "on_surface/0.12" or nil,
    border = isFocused and "on_surface" or nil,
    borderWidth = isFocused and 2 or 0,
    onClick = function()
      if isEnabled then send(button.action, button.value) end
    end,
  }, {
    ui.glyph({ key = "glyph", name = button.glyph, size = 15, color = color }),
    ui.label({ key = "text", text = button.text, fontSize = 12, color = color }),
  })
end

-- Lies over the middle card, above the area that takes the clicks for the cards.
local function cardBack()
  local lines = {
    ui.label({ key = "filename", text = back.filename, fontSize = 16, fontWeight = "bold", color = "on_surface", maxWidth = backWidth - 60, maxLines = 1 }),
    ui.box({ key = "space", width = 1, height = 4 }),
  }
  if back.width then
    local resolution = back.width .. " × " .. back.height .. "  ·  " .. tr("filters." .. back.shape)
    table.insert(lines, detailLine("resolution", resolution))
  end
  if back.size then table.insert(lines, detailLine("file", back.size .. "  ·  " .. back.format)) end
  if back.modified then table.insert(lines, detailLine("modified", back.modified)) end
  table.insert(lines, detailLine("folder", back.folder))
  if #back.colors > 0 then
    local dots = {}
    for _, color in ipairs(back.colors) do
      table.insert(dots, ui.box({ key = color, width = 22, height = 14, radius = 4, fill = SWATCHES[color] }))
    end
    table.insert(lines, ui.row({ key = "colors", gap = 12, align = "center" }, {
      detailLabel("colors"),
      ui.row({ key = "dots", gap = 5 }, dots),
    }))
  end

  local buttons = {
    backButton({ key = "reveal", action = "reveal", glyph = "folder-open", text = tr("back.reveal") }),
    backButton({
      key = "copy-file",
      action = "copy",
      value = "file",
      glyph = back.copied == "file" and "check" or "copy",
      text = tr(back.copied == "file" and "back.copied" or "back.copy_file"),
    }),
    backButton({
      key = "copy-path",
      action = "copy",
      value = "path",
      glyph = back.copied == "path" and "check" or "link",
      text = tr(back.copied == "path" and "back.copied" or "back.copy_path"),
    }),
  }
  if back.canTrash then
    table.insert(buttons, backButton({
      key = "trash",
      action = not back.isInUse and "trash" or nil,
      glyph = "trash",
      text = tr(back.isInUse and "back.in_use" or back.isTrashArmed and "back.confirm_trash" or "back.trash"),
      isWarning = back.isTrashArmed,
    }))
  end

  local backHeight = math.min(cardHeight, measures.height)
  local slantedWidth = backWidth + 2 * math.ceil((measures.name == "strip" and slant or 0) * backHeight / 2)
  return ui.row({
    key = "back",
    -- No wider than its slanted face, to leave the clicks beside it to the other cards.
    width = slantedWidth,
    height = backHeight,
    justify = "center",
    clip = true,
    translateX = (screenWidth - slantedWidth) / 2,
    translateY = (measures.height - backHeight) / 2 - 2 * measures.height,
  }, {
    skewed(cardSkew, { width = backWidth, height = backHeight }, { width = backWidth, height = backHeight }, {
      ui.column({
        key = "face",
        width = backWidth,
        height = backHeight,
        scaleX = math.max(MIN_SCALE, 2 * turn - 1),
        justify = "space_between",
        paddingH = 30,
        paddingV = 24,
        radius = cornerRadius,
        border = "primary",
        borderWidth = 3,
        fill = "surface",
        onClick = function() end, -- otherwise it reaches the card below
      }, {
        ui.column({ key = "lines", gap = 9, align = "start" }, lines),
        ui.row({ key = "buttons", gap = 8 }, buttons),
      }),
    }),
  })
end

local function cardArea()
  local slots = layouts.slots(measures, position, scroll, view.destination, #paths)
  local cards = {}
  for i, slot in ipairs(slots) do
    cards[i] = { x = slot.x, y = slot.y, height = slot.height, node = function(x, y) return card(slot, x, y) end }
  end
  return ui.column({ key = "carousel", width = screenWidth, height = measures.height, align = "start", clip = true }, {
    ui.column({ key = "cards", width = screenWidth, height = measures.height, align = "start" }, layered(cards)),
    inputArea(slots),
    back and cardBack() or nil,
  })
end

local function barButtonContent(button)
  if button.palette then
    local dots = {}
    for _, role in ipairs({ "primary", "secondary", "tertiary" }) do
      table.insert(dots, ui.box({ key = role, width = 11, height = 11, radius = 6, fill = button.palette[role] }))
    end
    return ui.row({ key = "dots", align = "center", gap = 4 }, dots)
  end
  if button.swatch then
    return ui.glyph({ key = "check", name = "check", size = 16, color = button.selected and "#000000" or "#00000000" })
  end
  local color = button.selected and "on_primary" or button.isActive and "primary" or "on_surface"
  if button.isDimmed then color = "on_surface_variant" end
  if button.key == focused then color = "surface" end
  local content = {}
  if button.glyph then
    table.insert(content, ui.glyph({ key = "glyph", name = button.glyph, size = 16, color = color }))
  end
  if button.text then
    table.insert(content, ui.label({
      key = "text",
      text = button.text,
      fontSize = 13,
      color = color,
      maxWidth = 260,
      maxLines = 1,
    }))
  end
  if button.endGlyph then
    table.insert(content, ui.glyph({ key = "end-glyph", name = button.endGlyph, size = 14, color = color }))
  end
  return ui.row({ key = "content", align = "center", gap = 7 }, content)
end

-- Buttons without a text show their name above them while the pointer or Tab is on them.
local function barButton(button)
  if button.key == hovered then isHoveredShown = true end
  addTabStop(button)
  local isFocused = button.key == focused
  local swatch = button.swatch or button.palette and button.palette.surface
  local border = nil
  if isFocused and swatch then
    border = "on_surface"
  elseif button.swatch and focused then
    border = nil -- the check mark is enough, and the border shows where Tab is
  elseif button.selected and swatch then
    border = button.palette and "primary" or "on_surface"
  elseif isFocused and button.selected or button.isActive and not button.selected then
    border = "primary"
  elseif button.isShown then
    border = "on_surface/0.35"
  end
  return skewed(barSkew, {
    key = button.key,
    height = BAR_HEIGHT,
  }, {
    onClick = function() send(button.action, button.value) end,
    onHover = button.name and function(state)
      if state == "true" then
        hovered = button.key
      elseif hovered == button.key then
        hovered = nil
      end
      render()
    end or nil,
    height = BAR_HEIGHT,
    justify = "center",
    align = swatch and "center" or nil,
    width = swatch and (button.palette and PALETTE_WIDTH or SWATCH_WIDTH) or nil,
    paddingH = not swatch and BAR_BUTTON_PADDING or nil,
    radius = 6,
    border = border,
    borderWidth = border and ((button.palette or isFocused) and 3 or button.isShown and 1 or 2) or nil,
    fill = swatch or isFocused and "on_surface" or button.selected and "primary" or button.isShown and "surface_container" or BAR_FILL,
  }, {
    skewed(uprightSkew, {}, {}, { barButtonContent(button) }),
  })
end

-- Takes the clicks between its buttons, which would close the carousel otherwise.
local function buttonRow(key, buttons)
  return ui.row({ key = key, align = "center", justify = "center", height = BAR_HEIGHT }, {
    ui.row({
      key = "buttons",
      align = "center",
      gap = BAR_BUTTON_GAP,
      height = BAR_HEIGHT,
      paddingH = 8,
      clip = true,
      onClick = function() end,
    }, buttons),
  })
end

local function barGap(key, width)
  return ui.box({ key = key, width = width or 10, height = 1 })
end

-- The buttons of the main bar in three groups: finding wallpapers, the selected one, and the
-- carousel itself. Those with only a key are gaps.
local function mainButtons()
  local buttons = {}
  local function add(button) table.insert(buttons, button) end
  -- isActive tells that something is chosen in the row, which also shows while it is closed.
  local function addRowButton(row, glyph, name, isActive, text)
    add({
      key = row,
      action = "row",
      value = row,
      glyph = glyph,
      name = name,
      text = text,
      selected = view.row == row,
      isActive = isActive,
    })
  end

  if view.searching then
    local text = view.query ~= "" and view.query .. (focused and "" or "▏") or tr("panel.search_placeholder")
    add({ key = "search", action = "search", glyph = "search", text = text, endGlyph = "x", selected = true })
  elseif not view.isEmpty then
    add({ key = "search", action = "search", glyph = "search", name = tr("panel.search") })
    -- Search results are ordered by how well they match.
    addRowButton("sort", SORT_GLYPHS[view.sortMode], tr("panel.sort") .. ": " .. tr("sort." .. view.sortMode))
  end
  if #view.folders > 0 then addRowButton("folders", "folder", tr("panel.folders"), view.folder ~= nil) end
  if view.canFilter then addRowButton("filters", "filter", tr("panel.filters"), view.isFiltering) end

  if #paths > 0 then
    add({ key = "wallpaper-gap" })
    addRowButton("look", "palette", tr("panel.look"), next(view.look) ~= nil)
    add({ key = "back", action = "back", glyph = "info-circle", name = tr("panel.details"), selected = view.back ~= nil })
    add({ key = "preview", action = "preview", glyph = "eye", name = tr("panel.preview") })
  end

  if #buttons > 0 then add({ key = "carousel-gap" }) end
  if #view.outputs > 1 then
    local target = view.targetOutput
    addRowButton("monitor", "device-desktop", tr("panel.monitor"), target ~= nil, target or tr("panel.all"))
  end
  if not view.isEmpty then
    addRowButton("layout", LAYOUT_GLYPHS[view.layout], tr("panel.layout") .. ": " .. tr("layout." .. view.layout))
  end
  if view.canUndo then
    add({ key = "undo", action = "undo", glyph = "arrow-back-up", name = tr("panel.undo") })
  end
  add({ key = "hints", action = "hints", glyph = "keyboard", name = tr("panel.hints"), selected = view.showHints })
  add({ key = "settings", action = "settings", glyph = "settings", name = tr("panel.settings") })
  return buttons
end

local function bar(buttons)
  if #buttons == 0 then return ui.box({ key = "bar", width = 1, height = BAR_HEIGHT }) end
  local items = {}
  for _, button in ipairs(buttons) do
    table.insert(items, button.action and barButton(button) or barGap(button.key, GROUP_GAP))
  end
  return buttonRow("bar", items)
end

-- Nothing tells where a button ends up, so this repeats the bar invisibly to find the place.
local function buttonName(buttons)
  local hoveredButton = nil
  for _, button in ipairs(buttons) do
    if button.key == (focused or hovered) and button.name then hoveredButton = button end
  end
  local items = {}
  for _, button in ipairs(hoveredButton and buttons or {}) do
    if not button.action then
      table.insert(items, barGap(button.key, GROUP_GAP))
    else
      local cell = {
        ui.row({ key = "space", align = "center", height = BAR_NAME_HEIGHT, paddingH = BAR_BUTTON_PADDING, opacity = 0 }, {
          barButtonContent(button),
        }),
      }
      if button == hoveredButton then
        -- Takes one pixel in the row, the name reaches over the neighbors.
        cell[2] = ui.column({ key = "name", width = 1, height = BAR_NAME_HEIGHT, align = "start", translateY = -BAR_NAME_HEIGHT }, {
          ui.row({ width = BAR_NAME_ROOM, height = BAR_NAME_HEIGHT, justify = "center", translateX = -BAR_NAME_ROOM / 2 }, {
            ui.row({ key = "pill", align = "center", height = BAR_NAME_HEIGHT, paddingH = 12, radius = 12, fill = "surface/0.88" }, {
              ui.label({ key = "text", text = button.name, fontSize = 12, color = "on_surface", maxLines = 1 }),
            }),
          }),
        })
      end
      table.insert(items, ui.column({ key = button.key, align = "center", height = BAR_NAME_HEIGHT }, cell))
    end
  end
  return ui.row({
    key = "button-name",
    align = "start",
    justify = "center",
    gap = BAR_BUTTON_GAP,
    height = BAR_NAME_HEIGHT,
  }, items)
end

local function sortBar()
  local items = {}
  for _, mode in ipairs(sorting.MODES) do
    if view.canFilter or not sorting.needsAnalysis(mode) then
      table.insert(items, barButton({
        key = "sort-" .. mode,
        action = "sort",
        value = mode,
        glyph = SORT_GLYPHS[mode],
        text = tr("sort." .. mode),
        selected = view.sortMode == mode,
      }))
    end
  end
  return buttonRow("sort-bar", items)
end

local function layoutBar()
  local items = {}
  for _, name in ipairs(layouts.NAMES) do
    table.insert(items, barButton({
      key = "layout-" .. name,
      action = "layout",
      value = name,
      glyph = LAYOUT_GLYPHS[name],
      text = tr("layout." .. name),
      selected = view.layout == name,
    }))
  end
  return buttonRow("layout-bar", items)
end

local function monitorBar()
  local items = {
    barButton({ key = "output-", action = "output", value = "", text = tr("panel.all_monitors"), selected = view.targetOutput == nil }),
  }
  for _, name in ipairs(view.outputs) do
    table.insert(items, barButton({
      key = "output-" .. name,
      action = "output",
      value = name,
      text = name,
      selected = view.targetOutput == name,
    }))
  end
  return buttonRow("monitor-bar", items)
end

-- Dimmed instead of hidden without anything to clear, so that the others don't move under the pointer.
local function clearButton(row, isDimmed)
  return barButton({ key = "clear", action = "clear", value = row, glyph = "x", text = tr("panel.clear"), isDimmed = isDimmed })
end

-- One button for all, then the values around the selected one; arrows lead to those that do
-- not fit.
local function choiceButtons(action, values, selected)
  local at = selected and table.find(values, selected) or 0
  local first = math.clamp(at - MAX_CHOICE_BUTTONS // 2, 1, math.max(1, #values - MAX_CHOICE_BUTTONS + 1))
  local last = math.min(#values, first + MAX_CHOICE_BUTTONS - 1)
  local items = {
    barButton({ key = action .. "-", action = action, value = "", text = tr("panel.all"), selected = at == 0 }),
  }
  if first > 1 then
    table.insert(items, barButton({ key = "previous", action = action, value = values[at - 1], glyph = "chevron-left" }))
  end
  for i = first, last do
    table.insert(items, barButton({
      key = action .. "-" .. values[i],
      action = action,
      value = values[i],
      text = values[i],
      selected = i == at,
    }))
  end
  if last < #values then
    table.insert(items, barButton({
      key = "next",
      action = action,
      value = values[math.max(at, last - MAX_CHOICE_BUTTONS // 2) + 1],
      glyph = "chevron-right",
    }))
  end
  return items
end

local function folderBar()
  return buttonRow("folder-bar", choiceButtons("folder", view.folders, view.folder))
end

-- A slanted label that matches the buttons. Its row has to clip, see `skewed`.
local function slantedLabel(props, children)
  return skewed(barSkew, { key = props.key, height = props.height }, {
    height = props.height,
    justify = "center",
    paddingH = props.padding,
    radius = 6,
    fill = props.fill,
    onClick = function() end, -- otherwise it counts as a click beside the strip
  }, {
    skewed(uprightSkew, {}, {}, children),
  })
end

local function filterBar()
  local items = {}
  for _, kind in ipairs({ "color", "shape", "size" }) do
    local options = view.filterOptions[kind]
    if #options > 0 and #items > 0 then table.insert(items, barGap(kind .. "-gap")) end
    for _, value in ipairs(options) do
      table.insert(items, barButton({
        key = kind .. "-" .. value,
        action = kind,
        value = value,
        swatch = kind == "color" and SWATCHES[value] or nil,
        text = kind ~= "color" and tr("filters." .. value) or nil,
        selected = view.filters[kind] == value,
      }))
    end
  end
  if view.analyzed < view.toAnalyze or view.toAnalyze == 0 then
    if #items > 0 then table.insert(items, barGap("progress-gap")) end
    table.insert(items, slantedLabel({ key = "progress", height = BAR_HEIGHT, padding = BAR_BUTTON_PADDING, fill = BAR_FILL }, {
      ui.label({
        key = "text",
        text = noctalia.tr("filters.checking", { done = view.analyzed, total = view.toAnalyze }),
        fontSize = 12,
        color = "on_surface_variant",
      }),
    }))
  end
  table.insert(items, barGap("clear-gap"))
  table.insert(items, clearButton("filters", not view.isFiltering))
  return buttonRow("filter-bar", items)
end

-- Stands in for the colors of a style until they are known.
local UNKNOWN_PALETTE = { surface = BAR_FILL, primary = "on_surface/0.15", secondary = "on_surface/0.15", tertiary = "on_surface/0.15" }

-- The theme of the selected wallpaper: its mode and where its colors come from, then the colors.
local function lookBar()
  local look = view.look
  local isMade = view.paletteKind == "wallpaper"
  local isMadeChosen = look.palette and look.palette:match("^wallpaper ") ~= nil
  local choices = {}
  -- Choosing the same again takes it back.
  for _, mode in ipairs(looks.MODES) do
    table.insert(choices, barButton({
      key = "mode-" .. mode,
      action = "mode",
      value = look.mode ~= mode and mode or "",
      glyph = mode == "dark" and "moon" or "sun",
      text = tr("look." .. mode),
      selected = look.mode == mode,
    }))
  end
  table.insert(choices, barGap("kind-gap", GROUP_GAP))
  -- These only switch between the colors below, so they don't look like something chosen.
  for _, kind in ipairs({ "wallpaper", "themes" }) do
    local isShown = view.paletteKind == kind
    table.insert(choices, barButton({
      key = "kind-" .. kind,
      action = "palette-kind",
      value = kind,
      glyph = kind == "wallpaper" and "photo" or "color-swatch",
      text = tr("look.from_" .. kind),
      isShown = isShown,
      isDimmed = not isShown,
    }))
  end
  table.insert(choices, barGap("clear-gap", GROUP_GAP))
  table.insert(choices, clearButton("look", next(look) == nil))

  local options, hasMore = {}, false
  if isMade then
    for _, style in ipairs(looks.STYLES) do
      table.insert(options, { palette = "wallpaper " .. style, name = tr("look." .. style), colors = view.palettes and view.palettes[style] })
    end
  elseif view.themes then
    options, hasMore = view.themes.items, view.themes.hasMore
  end
  local items = {}
  if hasMore then
    table.insert(items, barButton({ key = "previous-themes", action = "theme-page", value = -1, glyph = "chevron-left" }))
  end
  local isFixed = look.mode == "dark" or look.mode == "light"
  local variant = isFixed and look.mode or (view.isDarkByDefault and "dark" or "light")
  local shownName = look.palette and look.palette:match("^%S+ (.+)$")
  if isMadeChosen then shownName = tr("look." .. shownName) end
  for _, option in ipairs(options) do
    local key = "palette-" .. option.palette
    if (focused or hovered) == key then shownName = option.name end
    table.insert(items, barButton({
      key = key,
      action = "palette",
      value = look.palette ~= option.palette and option.palette or "",
      name = option.name,
      palette = option.colors and option.colors[variant] or UNKNOWN_PALETTE,
      selected = look.palette == option.palette,
    }))
  end
  if hasMore then
    table.insert(items, barButton({ key = "more-themes", action = "theme-page", value = 1, glyph = "chevron-right" }))
  end
  -- Always as wide, so that the buttons stay under the pointer.
  table.insert(items, slantedLabel({ key = "palette-name", height = BAR_HEIGHT, padding = BAR_BUTTON_PADDING, fill = BAR_FILL }, {
    ui.row({ key = "text", width = PALETTE_NAME_WIDTH }, {
      ui.label({
        key = "name",
        text = shownName or tr(isMade and "look.pick_style" or "look.pick_theme"),
        fontSize = 13,
        color = shownName and "on_surface" or "on_surface_variant",
        maxWidth = PALETTE_NAME_WIDTH,
        maxLines = 1,
      }),
    }),
  }))
  return ui.column({ key = "look-bars", gap = BAR_BUTTON_GAP }, { buttonRow("mode-bar", choices), buttonRow("palette-bar", items) })
end

-- hints are pairs of a key and the name of what it does.
local function hintTag(hints)
  local items = {}
  for _, hint in ipairs(hints) do
    table.insert(items, ui.row({ key = hint[2], align = "center", gap = 6 }, {
      ui.row({ key = "key", align = "center", paddingH = 6, paddingV = 1, radius = 4, fill = "on_surface/0.12" }, {
        ui.label({ key = "text", text = hint[1], fontSize = 11, fontWeight = "bold", color = "on_surface" }),
      }),
      ui.label({ key = "text", text = tr("hints." .. hint[2]), fontSize = 12, color = "on_surface_variant" }),
    }))
  end
  return slantedLabel({ key = "tag", height = HINT_HEIGHT, padding = 18, fill = BAR_FILL }, {
    ui.row({ key = "hints", align = "center", gap = 16 }, items),
  })
end

local function hintBar()
  local hints = {}
  local function add(isShown, key, name)
    -- Without wallpapers there is only leaving.
    if isShown and (not view.isEmpty or name == "close") then table.insert(hints, { key, name }) end
  end
  add(true, "← →", "browse")
  add(true, tr("hints.enter"), "apply")
  add(true, tr("hints.space"), "random")
  add(true, tr("hints.tab"), "buttons")
  -- From here on like the buttons.
  add(true, "/", "search")
  add(true, "s", "sort")
  add(#view.folders > 0, "d", "folder")
  add(view.canFilter, "f", "filter")
  add(true, "t", "look")
  add(true, "i", "details")
  add(true, "p", "preview")
  add(#view.outputs > 1, "m", "monitor")
  add(true, "v", "layout")
  add(view.canUndo, "u", "undo")
  add(true, "h", view.showButtons and "hide_buttons" or "show_buttons")
  add(true, tr("hints.escape"), "close")

  local lineCount = screenWidth < HINT_LINE_WIDTH and #hints > 8 and 2 or 1
  local perLine = math.ceil(#hints / lineCount)
  local lines = {}
  for i = 1, lineCount do
    local line = table.move(hints, (i - 1) * perLine + 1, math.min(i * perLine, #hints), 1, {})
    lines[i] = ui.row({ key = "line-" .. i, align = "center", justify = "center", height = HINT_HEIGHT, clip = true }, { hintTag(line) })
  end
  return ui.column({ key = "hint-bar", gap = 4 }, lines)
end

local function footer()
  local index = (view.destination - 1) % #paths + 1
  local path = paths[index]
  local filename = path:match("([^/]+)$") or path
  local name = filename:gsub("%.%w+$", "")
  local content = {
    ui.label({ key = "name", text = name, fontSize = 14, fontWeight = "bold", color = "on_surface", maxWidth = 500, maxLines = 1 }),
    ui.label({ key = "count", text = index .. " / " .. #paths, fontSize = 12, color = "on_surface_variant" }),
  }
  if path == view.current then
    table.insert(content, 1, ui.glyph({ key = "active", name = "check", size = 15, color = "primary" }))
  end
  return ui.row({ key = "footer", align = "center", justify = "center" }, {
    ui.row({
      align = "center",
      gap = 10,
      paddingH = 16,
      paddingV = 7,
      radius = 16,
      fill = "surface/0.88",
      onClick = function() end, -- otherwise it counts as a click beside the strip
    }, content),
  })
end

-- Fills the middle card's place, which also keeps the keyboard panel behind it hidden.
local function message()
  local key = view.isScanning and "panel.loading" or view.isEmpty and "panel.empty"
    or "panel.no_matches"
  local lines = { ui.label({ key = "text", text = tr(key), fontSize = 15, color = "on_surface" }) }
  if key == "panel.empty" then
    table.insert(lines, ui.label({ key = "hint", text = tr("panel.empty_hint"), fontSize = 12, color = "on_surface_variant" }))
  end
  return ui.row({ key = "message", align = "center", justify = "center" }, {
    skewed(cardSkew, { width = wideWidth, height = cardHeight }, {
      width = wideWidth,
      height = cardHeight,
      align = "center",
      justify = "center",
      radius = cornerRadius,
      fill = "surface_container",
      gap = 6,
      onClick = function() end,
    }, lines),
  })
end

local ROWS = {
  sort = sortBar,
  folders = folderBar,
  filters = filterBar,
  look = lookBar,
  monitor = monitorBar,
  layout = layoutBar,
}
-- The selected wallpaper on the whole screen, with its thumbnail until it is loaded.
local function preview()
  local path = paths[(view.destination - 1) % #paths + 1]
  local layers = {}
  local sources = { path }
  local thumb = thumbnails.find(path)
  if thumb then table.insert(sources, 1, thumb) end
  for _, source in ipairs(sources) do
    table.insert(layers, ui.image({
      key = "image-" .. #layers .. source,
      path = source,
      width = screenWidth,
      height = screenHeight,
      translateY = -#layers * screenHeight,
      fit = "cover",
    }))
  end
  table.insert(layers, ui.row({
    key = "hints",
    width = screenWidth,
    height = HINT_HEIGHT,
    justify = "center",
    translateY = -(#sources - 1) * screenHeight - HINT_HEIGHT - 40,
  }, { hintTag({ { "← →", "browse" }, { tr("hints.enter"), "apply" }, { "p", "back" } }) }))
  return ui.column({
    key = "preview",
    width = screenWidth,
    height = screenHeight,
    clip = true,
    opacity = fade,
    onClick = function() send("preview") end,
  }, layers)
end

render = function()
  if not view then return end
  isHoveredShown = false
  drawnStops = {}
  local hasCards = #paths > 0 and not view.isScanning
  -- A new scroll area starts out at its own place.
  if view.isPreviewing or not hasCards then wheel = { at = 0 } end
  if view.isPreviewing and #paths > 0 then
    layer.render(preview())
    hovered = nil
    return
  end
  local buttons = mainButtons()
  -- Tab brings hidden buttons back for as long as it is used.
  local showButtons = view.showButtons or view.tabSteps ~= nil
  -- What is typed shows in the first one.
  if not showButtons then buttons = view.searching and { buttons[1] } or {} end
  local children = { buttonName(buttons), bar(buttons) }
  local barStops = takeDrawnStops()
  local row = (#paths > 0 or view.row ~= "look") and ROWS[view.row]
  if row then table.insert(children, row()) end
  local rowStops = takeDrawnStops()
  if not hasCards then
    table.insert(children, message())
  else
    table.insert(children, cardArea())
    if showNames then table.insert(children, footer()) end
  end
  if view.showHints then table.insert(children, hintBar()) end

  local oldStops = tabStops
  setTabStops(barStops, rowStops, takeDrawnStops())
  if not showButtons then tabStops = {} end
  if view.tabSteps and view.tabSteps ~= tabSteps then
    followTab()
    render()
    return
  end
  if focused and not stopIndex(tabStops, focused) then
    -- It disappeared, so the one before it takes over.
    local index = stopIndex(oldStops, focused) or 1
    repeat
      index = index - 1
    until index < 1 or stopIndex(tabStops, oldStops[index].key)
    focused = index < 1 and tabStops[1].key or oldStops[index].key
    render()
    return
  end
  -- Makes up for the row, so that the buttons at the top stay where they are when one opens.
  if not row then
    table.insert(children, ui.box({ key = "row-room", width = 1, height = TALLEST_ROW }))
  elseif view.row ~= "look" then
    table.insert(children, ui.box({ key = "row-room", width = 1, height = TALLEST_ROW - BAR_HEIGHT - ROW_GAP }))
  end
  layer.render(ui.column({
    key = "screen",
    width = screenWidth,
    height = screenHeight,
    justify = "center",
    gap = ROW_GAP,
    opacity = fade,
    fill = dimFill,
    onClick = function() send("close") end,
  }, children))
  -- The pointer does not report leaving a button that disappears.
  if not isHoveredShown then hovered = nil end
end

-- The row that the wall should start with.
local function targetScroll()
  if measures.name ~= "wall" or #paths == 0 then return 0 end
  return layouts.firstRow(measures, (view.destination - 1) % #paths + 1, #paths)
end

local function useLayout(name)
  if measures.name == name then return end
  measures = layouts.measure(name, screenWidth, screenHeight, cardSize, cardGap)
  cardSkew = name == "strip" and stripSkew or straight
  wheel.base = nil
  position = view.destination
  scroll = targetScroll()
  -- The arrow keys need it to move by a row.
  noctalia.state.set("strip-columns", measures.columns)
end

local function animationsEnabled()
  return noctalia.getSetting("shell.animation.enabled") ~= false
end

local function showView(newView)
  if not newView then return end
  view = newView
  if view.listRevision ~= listRevision then
    local list = noctalia.state.get("strip-list")
    if list and list.revision == view.listRevision then
      listRevision = list.revision
      paths = list.paths
    end
  end

  useLayout(view.layout)
  followTab()

  local target = view.open and 1 or 0
  if view.destination ~= turnedPlace then turn = 0 end
  turnedPlace = view.destination
  back = view.back or turn > 0 and back or nil
  if view.jumpRevision ~= jumpRevision or not animationsEnabled() then
    jumpRevision = view.jumpRevision
    position = view.destination
    scroll = targetScroll()
  end
  if not animationsEnabled() then fade, turn = target, view.back and 1 or 0 end
  position = math.clamp(position, view.destination - MAX_SLIDE_CARDS, view.destination + MAX_SLIDE_CARDS)
  local row = targetScroll()
  scroll = math.clamp(scroll, row - MAX_SLIDE_ROWS, row + MAX_SLIDE_ROWS)
  setTicking(position ~= view.destination or scroll ~= row or fade ~= target or turn ~= (view.back and 1 or 0))
  render()
end

local function approach(value, target, deltaMs, timeMs, tolerance)
  local nextValue = target + (value - target) * math.exp(-deltaMs / timeMs)
  return math.abs(target - nextValue) < tolerance and target or nextValue
end

function onFrameTick(deltaMs)
  if not view then return end
  local delta = math.min(tonumber(deltaMs) or 16, 50)
  local target = view.open and 1 or 0
  position = approach(position, view.destination, delta, SLIDE_TIME_MS, 0.003)
  local row = targetScroll()
  scroll = approach(scroll, row, delta, SLIDE_TIME_MS, 0.003)
  fade = approach(fade, target, delta, FADE_TIME_MS, 0.01)
  local turnTarget = view.back and 1 or 0
  turn = approach(turn, turnTarget, delta, TURN_TIME_MS, 0.01)
  if turn == 0 then back = nil end
  if position == view.destination and scroll == row and fade == target and turn == turnTarget then setTicking(false) end
  render()
end

noctalia.state.watch("strip-view", showView)
noctalia.state.watch("strip-press", function()
  local stop = focused and tabStops[stopIndex(tabStops, focused)]
  if stop then send(stop.action, stop.value, true) end
end)
showView(noctalia.state.get("strip-view"))
