-- Drawing side of the carousel: a see-through layer that shows what panel.luau publishes
-- and sends clicks back.
local sorting = require("./sorting.luau")
local thumbnails = require("./thumbnails.luau")

local CARD_GAP = 3
local CARD_SKEW = -0.066
local BAR_SKEW = -0.3
local BAR_HEIGHT = 34
local SLIDE_TIME_MS = 80
local FADE_TIME_MS = 45
local MAX_SLIDE_CARDS = 4

local screenWidth, screenHeight = 1920, 1080
for _, output in ipairs(noctalia.outputs()) do
  if output.name == layer.outputName() then
    screenWidth, screenHeight = output.width, output.height
  end
end
-- The middle card is 16:9 and leaves room for slices on narrow screens too.
local wideWidth = math.floor(math.min(screenWidth * 0.463, screenHeight * 0.48 * 16 / 9))
local cardHeight = math.floor(wideWidth * 9 / 16)
local sliceWidth = math.max(48, math.floor(wideWidth * 0.113))

local view = nil
local paths = {}
local listRevision = -1
local jumpRevision = -1
local position = 1
local fade = 0
local ticking = false
local clickCount = 0

local render

local function tr(key)
  return noctalia.tr(key)
end

local function send(action, value)
  clickCount = clickCount + 1
  noctalia.state.set("strip-click", { id = clickCount, at = noctalia.nowMs(), action = action, value = value })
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

local cardSkew = skewProps(CARD_SKEW)
local barSkew = skewProps(BAR_SKEW)
local uprightSkew = skewProps(-BAR_SKEW)

local function skewed(skew, props, innerProps, children)
  props.rotation = skew.outer
  props.scaleX = skew.scaleX
  props.scaleY = skew.scaleY
  innerProps.rotation = skew.inner
  return ui.column(props, { ui.column(innerProps, children) })
end

local function card(place)
  local path = paths[(place - 1) % #paths + 1]
  local distance = math.abs(place - position)
  local openness = math.max(0, 1 - distance)
  local width = sliceWidth + (wideWidth - sliceWidth) * openness
  local isMiddle = place == view.destination
  local isActive = path == view.current

  -- Cards that only pass by do not start thumbnail jobs.
  local thumb
  if math.abs(place - view.destination) <= 1 then
    thumb = thumbnails.resolve(path, function() render() end)
  else
    thumb = thumbnails.find(path)
  end

  local face
  if thumb then
    face = ui.image({
      key = "image",
      path = thumb,
      width = width,
      height = cardHeight,
      fit = "cover",
      radius = 12,
      borderWidth = (isMiddle or isActive) and 3 or 0,
      border = isMiddle and "primary" or isActive and "secondary" or nil,
    })
  else
    face = ui.box({ key = "placeholder", width = width, height = cardHeight, radius = 12, fill = "surface_container" })
  end

  return skewed(cardSkew, {
    key = "card-" .. place,
    width = width,
    height = cardHeight,
    opacity = math.max(0.3, 1 - math.max(0, distance - 1) * 0.09),
    onClick = function() send("card", place) end,
  }, { width = width, height = cardHeight }, { face })
end

local function cardRow()
  local pitch = sliceWidth + CARD_GAP
  local base = math.floor(position)
  local side = math.ceil((screenWidth - wideWidth) / 2 / pitch) + 1
  local first, last = base - side, base + side + 1
  if #paths == 1 then first, last = view.destination, view.destination end

  local cards = {}
  for place = first, last do
    table.insert(cards, card(place))
  end
  local left = (screenWidth - wideWidth) / 2 - (position - first) * pitch
  return ui.row({
    key = "cards",
    align = "center",
    justify = "start",
    gap = CARD_GAP,
    height = cardHeight,
    translateX = left,
  }, cards)
end

local function barButton(key, text, glyph, selected, action, value)
  local color = selected and "on_primary" or "on_surface"
  local content = {}
  if glyph then table.insert(content, ui.glyph({ key = "glyph", name = glyph, size = 15, color = color })) end
  if text then
    table.insert(content, ui.label({ key = "text", text = text, fontSize = 13, color = color, maxWidth = 260, maxLines = 1 }))
  end
  return skewed(barSkew, {
    key = key,
    height = BAR_HEIGHT,
    onClick = function() send(action, value) end,
  }, {
    height = BAR_HEIGHT,
    justify = "center",
    paddingH = 16,
    radius = 6,
    fill = selected and "primary" or "surface/0.88",
  }, {
    skewed(uprightSkew, {}, {}, { ui.row({ align = "center", gap = 7 }, content) }),
  })
end

local function bar()
  local items = {}
  if view.searching then
    local text = view.query ~= "" and view.query .. "▏" or tr("panel.search_placeholder")
    table.insert(items, barButton("search", text, "search", true, "search"))
  elseif not view.isEmpty then
    table.insert(items, barButton("search", tr("panel.search"), "search", false, "search"))
    for _, mode in ipairs(sorting.MODES) do
      table.insert(items, barButton("sort-" .. mode, tr("panel.sort_" .. mode), nil, view.sortMode == mode, "sort", mode))
    end
  end
  if view.canUndo then
    table.insert(items, barButton("undo", tr("panel.undo"), "arrow-back-up", false, "undo"))
  end
  if #view.outputs > 1 then
    table.insert(items, ui.box({ key = "output-gap", width = 14, height = 1 }))
    table.insert(items, barButton("output-all", tr("panel.all_monitors"), nil, view.targetOutput == nil, "output", ""))
    for _, name in ipairs(view.outputs) do
      table.insert(items, barButton("output-" .. name, name, nil, view.targetOutput == name, "output", name))
    end
  end
  return ui.row({ key = "bar", align = "center", justify = "center", gap = 4, height = BAR_HEIGHT }, items)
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
    ui.row({ align = "center", gap = 10, paddingH = 16, paddingV = 7, radius = 16, fill = "surface/0.88" }, content),
  })
end

-- Fills the middle card's place, which also keeps the keyboard panel behind it hidden.
local function message()
  local key = view.isScanning and "panel.loading" or view.isEmpty and "panel.empty" or "panel.no_matches"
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
      radius = 12,
      fill = "surface_container",
      gap = 6,
    }, lines),
  })
end

render = function()
  if not view then return end
  local children = { bar() }
  if #paths == 0 or view.isScanning then
    table.insert(children, message())
  else
    table.insert(children, cardRow())
    table.insert(children, footer())
  end
  layer.render(ui.column({
    key = "screen",
    width = screenWidth,
    height = screenHeight,
    justify = "center",
    gap = 18,
    opacity = fade,
    onClick = function() send("close") end,
  }, children))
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

  local target = view.open and 1 or 0
  if view.jumpRevision ~= jumpRevision or not animationsEnabled() then
    jumpRevision = view.jumpRevision
    position = view.destination
  end
  if not animationsEnabled() then fade = target end
  position = math.clamp(position, view.destination - MAX_SLIDE_CARDS, view.destination + MAX_SLIDE_CARDS)
  setTicking(position ~= view.destination or fade ~= target)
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
  fade = approach(fade, target, delta, FADE_TIME_MS, 0.01)
  if position == view.destination and fade == target then setTicking(false) end
  render()
end

noctalia.state.watch("strip-view", showView)
showView(noctalia.state.get("strip-view"))
