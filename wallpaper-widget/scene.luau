-- What all parts of the drawing share: the size of the screen, the look settings, what is shown
-- right now, and slanting.
local layouts = require("./layouts.luau")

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

local scene = {
  screenWidth = screenWidth,
  screenHeight = screenHeight,
  uiScale = uiScale,
  scrollInsetX = SCROLL_INSET_X,
  scrollInsetY = SCROLL_INSET_Y,
  cardGap = cardGap,
  cornerRadius = cornerRadius,
  slant = slant,
  wideWidth = wideWidth,
  cardHeight = cardHeight,
  backWidth = backWidth,
  sideOpacity = setting("side_opacity", 100, 20, 100) / 100,
  dimAlpha = setting("background_dim", 35, 0, 90) / 100,

  BAR_HEIGHT = 34,
  BAR_FILL = "surface/0.92",
  ROW_GAP = 14,
  SWATCHES = {
    red = "#e5484d",
    orange = "#f0883e",
    yellow = "#f2cc3d",
    green = "#46a758",
    teal = "#2ab7a9",
    blue = "#3b82f6",
    purple = "#8e5bd9",
    pink = "#e35cb0",
    gray = "#8b8d98",
  },

  view = nil, -- what panel.luau published last
  paths = {},
  listRevision = -1,
  measures = measures, -- of the layout in use
  position = 1,
  scroll = 0, -- first row of the wall
  fade = 0,
  turn = 0, -- from 0, the front of the middle card, to 1, its back
  back = nil, -- what the back shows, kept until the card has turned
  hovered = nil, -- key of the button under the pointer
  isHoveredShown = false, -- whether the current drawing has that button
  wheel = { offset = nil, base = nil, at = 0 },
  render = function() end,
}

local clickCount = 0

function scene.tr(key)
  return noctalia.tr(key)
end

function scene.send(action, value, isFromTab)
  clickCount = clickCount + 1
  noctalia.state.set("strip-click", { id = clickCount, listRevision = scene.listRevision, action = action, value = value, isFromTab = isFromTab })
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
local barSlant = slant > 0 and 0.3 or 0
scene.cardSkew = stripSkew
scene.barSkew = skewProps(-barSlant)
scene.uprightSkew = skewProps(barSlant)

-- Only the inner node has the final shape, so that is where clicks and hovering go. The outer
-- one reaches above and below it and would block what is there: rows of these need `clip`.
function scene.skewed(skew, props, innerProps, children, rotation)
  props.rotation = skew.outer + (rotation or 0)
  props.scaleX = skew.scaleX
  props.scaleY = skew.scaleY
  innerProps.rotation = skew.inner
  return ui.column(props, { ui.column(innerProps, children) })
end

function scene.useLayout(name)
  scene.measures = layouts.measure(name, screenWidth, screenHeight, cardSize, cardGap)
  scene.cardSkew = name == "strip" and stripSkew or straight
end

return scene
