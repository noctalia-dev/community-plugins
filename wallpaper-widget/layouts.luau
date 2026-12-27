-- The ways to arrange the wallpapers. The choice is remembered.
local layouts = {}

layouts.NAMES = { "strip", "stack", "fan", "wall" }

local STACK_REACH, FAN_REACH = 5, 6 -- how many cards show on each side
local WALL_COLUMNS = 5
local WALL_SHARE = 0.8 -- of the screen width
local MIN_WALL_ROWS = 2
local OTHER_ROWS_HEIGHT = 300 -- the buttons, names and shortcuts around the cards
local MIN_MAIN_WIDTH = 480 -- its back has to hold the details
local FAN_HEIGHT = 1.3 -- room for the turned cards, as a share of the main one

local current = nil

local function stateFile()
  local dir = noctalia.pluginDataDir()
  return dir and (dir .. "/layout") or nil
end

function layouts.current()
  if not current then
    local file = stateFile()
    local saved = file and noctalia.fileExists(file) and noctalia.readFile(file) or ""
    saved = (saved or ""):gsub("%s+$", "")
    current = table.find(layouts.NAMES, saved) and saved or "strip"
  end
  return current
end

function layouts.set(name)
  if not table.find(layouts.NAMES, name) then return end
  current = name
  local file = stateFile()
  if file then noctalia.writeFile(file, name .. "\n") end
end

-- The sizes a layout works with. `height` is the room all of its cards take.
function layouts.measure(name, screenWidth, screenHeight, size, gap)
  -- The main card is 16:9 and leaves room for others on narrow screens too.
  local mainWidth = math.floor(math.min(screenWidth * 0.463, screenHeight * 0.48 * 16 / 9) * size)
  mainWidth = math.min(mainWidth, math.floor((screenHeight - OTHER_ROWS_HEIGHT) * 16 / 9))
  mainWidth = math.max(mainWidth, math.min(MIN_MAIN_WIDTH, screenWidth))
  if name == "fan" then
    mainWidth = math.min(mainWidth, math.floor((screenHeight - OTHER_ROWS_HEIGHT) / FAN_HEIGHT * 16 / 9))
  end
  local mainHeight = math.floor(mainWidth * 9 / 16)
  local measures = {
    name = name,
    screenWidth = screenWidth,
    mainWidth = mainWidth,
    mainHeight = mainHeight,
    height = mainHeight,
    gap = gap,
    columns = 1,
  }
  if name == "strip" then
    measures.sliceWidth = math.max(48, math.floor(mainWidth * 0.113))
  elseif name == "fan" then
    measures.height = math.floor(mainHeight * FAN_HEIGHT)
  elseif name == "wall" then
    local room = screenWidth * WALL_SHARE
    local columns = math.max(2, math.round(WALL_COLUMNS / size))
    local width = math.floor((room - (columns - 1) * gap) / columns)
    local height = math.floor(width * 9 / 16)
    local rows = math.max(MIN_WALL_ROWS, (screenHeight - OTHER_ROWS_HEIGHT + gap) // (height + gap))
    measures.columns, measures.rows = columns, rows
    measures.tileWidth, measures.tileHeight = width, height
    measures.height = rows * (height + gap) - gap
    measures.left = (screenWidth - columns * (width + gap) + gap) / 2
  end
  return measures
end

-- The first row of the wall to show, which keeps the selected one in the middle where possible.
function layouts.firstRow(measures, index, count)
  local rowCount = math.ceil(count / measures.columns)
  local row = (index - 1) // measures.columns
  return math.clamp(row - (measures.rows - 1) // 2, 0, math.max(0, rowCount - measures.rows))
end

local function mix(from, to, share)
  return from + (to - from) * share
end

local function stripSlots(measures, position, destination, count)
  local pitch = measures.sliceWidth + measures.gap
  local base = math.floor(position)
  local side = math.ceil((measures.screenWidth - measures.mainWidth) / 2 / pitch) + 1
  local first, last = base - side, base + side + 1
  if count == 1 then first, last = destination, destination end

  local slots = {}
  local x = (measures.screenWidth - measures.mainWidth) / 2 - (position - first) * pitch
  for place = first, last do
    local distance = math.abs(place - position)
    local width = mix(measures.sliceWidth, measures.mainWidth, math.max(0, 1 - distance))
    table.insert(slots, {
      place = place,
      x = x,
      y = 0,
      width = width,
      height = measures.mainHeight,
      shade = math.min(1, distance) * 0.18 + math.clamp(distance - 1, 0, 6) * 0.06,
    })
    x = x + width + measures.gap
  end
  return slots
end

-- Cards around the main one, given by a function of their distance from it. The nearest one
-- comes last, so that it lies on top.
local function sideSlots(measures, position, destination, count, reach, slotAt)
  local first, last = math.ceil(position - reach), math.floor(position + reach)
  if count == 1 then first, last = destination, destination end
  local slots = {}
  for place = first, last do
    local offset = place - position
    local distance = math.abs(offset)
    local slot = slotAt(distance, offset < 0 and -1 or 1)
    slot.place = place
    slot.distance = distance
    slot.x = measures.screenWidth / 2 + slot.x - slot.width / 2
    slot.opacity = math.clamp(reach - distance, 0, 1)
    table.insert(slots, slot)
  end
  table.sort(slots, function(a, b)
    if a.distance ~= b.distance then return a.distance > b.distance end
    return a.place < b.place
  end)
  return slots
end

local function stackSlots(measures, position, destination, count)
  local spread = 1 + measures.gap / 100
  return sideSlots(measures, position, destination, count, STACK_REACH, function(distance, side)
    local scale = 0.8 ^ distance
    return {
      x = side * measures.mainWidth * 0.62 * spread * (1 - 0.72 ^ distance) / 0.28,
      y = measures.mainHeight * (1 - scale) / 2,
      width = measures.mainWidth * scale,
      height = measures.mainHeight * scale,
      shade = math.min(0.75, distance * 0.17),
    }
  end)
end

local function fanSlots(measures, position, destination, count)
  local radius = measures.mainHeight * 2.7
  local step = 6.5 + measures.gap / 8
  return sideSlots(measures, position, destination, count, FAN_REACH, function(distance, side)
    local near = math.min(1, distance)
    local angle = near * 17 + math.max(0, distance - 1) * step
    local height = mix(measures.mainHeight * 1.06, measures.mainHeight * 0.8, near)
    return {
      x = side * radius * math.sin(math.rad(angle)),
      y = near * measures.mainHeight * 0.1 + radius * (1 - math.cos(math.rad(angle))) * 0.4,
      width = height * mix(1.4, 0.72, near),
      height = height,
      rotation = side * angle * 0.8,
      shade = near * 0.12 + math.clamp(distance - 1, 0, 6) * 0.07,
    }
  end)
end

local function wallSlots(measures, scroll, destination, count)
  local selected = (destination - 1) % count + 1
  local columns = measures.columns
  local rowCount = math.ceil(count / columns)
  local pitch = measures.tileHeight + measures.gap
  -- A wall with few rows sits in the middle.
  local top = math.max(0, measures.height - rowCount * pitch + measures.gap) / 2
  local slots = {}
  local first = math.max(1, math.floor(scroll) * columns + 1)
  local last = math.min(count, (math.ceil(scroll) + measures.rows) * columns)
  for index = first, last do
    table.insert(slots, {
      -- Places count on past the ends of the list, but the wall shows every wallpaper once.
      place = destination - selected + index,
      x = measures.left + (index - 1) % columns * (measures.tileWidth + measures.gap),
      y = top + ((index - 1) // columns - scroll) * pitch,
      width = measures.tileWidth,
      height = measures.tileHeight,
      shade = index == selected and 0 or 0.3,
    })
  end
  return slots
end

-- Where the cards are, from back to front: { place, x, y, width, height, shade, rotation, opacity }.
-- position is the place in the middle; scroll is the first row that the wall shows.
function layouts.slots(measures, position, scroll, destination, count)
  if measures.name == "stack" then return stackSlots(measures, position, destination, count) end
  if measures.name == "fan" then return fanSlots(measures, position, destination, count) end
  if measures.name == "wall" then return wallSlots(measures, scroll, destination, count) end
  return stripSlots(measures, position, destination, count)
end

return layouts
