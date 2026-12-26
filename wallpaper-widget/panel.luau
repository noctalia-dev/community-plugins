local library = require("./library.luau")
local sorting = require("./sorting.luau")
local switcher = require("./switcher.luau")
local thumbnails = require("./thumbnails.luau")

-- Every card is laid out at the center card's size; its place and size in the carousel are
-- paint-only transforms, so sliding never changes the layout.
-- Panel width without the padding of the panel surface (14) and of our own content (24).
local STAGE_WIDTH = 1084
local CARD_WIDTH, CARD_HEIGHT = 460, 259
local SIDE_SCALE = 280 / 460
local SIDE_OPACITY = 0.55
local CARD_GAP = 20
local SLIDE_TIME_MS = 70
-- Longer jumps start this many cards away from their destination.
local MAX_SLIDE_CARDS = 3

local allWallpapers = {}
local ordered = {} -- all wallpapers in the chosen sort order
local wallpapers = {} -- what the carousel shows: all wallpapers, or the search matches
local currentWallpaper = ""
local isScanning = false
local isOpen = false

-- Carousel places count on past the ends of the list, so wrapping around slides like any
-- other step. `position` follows `destination` while sliding.
local destination = 1
local position = 1

local targetOutput = nil -- connector name, or nil for every output
local searching = false
local query = ""
local searchKey = 0

local render

math.randomseed(math.floor((os.clock() * 1000000) % 2147483647) + os.time())

local function tr(key, args)
  return noctalia.tr(key, args)
end

local function renderIfOpen()
  if isOpen then render() end
end

local function indexAt(place)
  return (place - 1) % #wallpapers + 1
end

local function indexOf(path)
  for i, wp in ipairs(wallpapers) do
    if wp.path == path then return i end
  end
  return nil
end

local function showImmediately(index)
  destination = index
  position = index
  panel.setNeedsFrameTick(false)
end

local function slideTo(place)
  destination = place
  if noctalia.getSetting("shell.animation.enabled") == false then
    position = destination
  else
    position = math.clamp(position, destination - MAX_SLIDE_CARDS, destination + MAX_SLIDE_CARDS)
    panel.setNeedsFrameTick(position ~= destination)
  end
  render()
end

local function slideToIndex(index)
  local total = #wallpapers
  local delta = (index - indexAt(destination)) % total
  if delta > total / 2 then delta = delta - total end
  slideTo(destination + delta)
end

local function outputNames()
  local names = {}
  for _, output in ipairs(noctalia.outputs()) do
    if output.name then table.insert(names, output.name) end
  end
  table.sort(names)
  return names
end

local function refreshCurrentWallpaper()
  local path = targetOutput and noctalia.wallpaperPath(targetOutput) or library.currentWallpaper()
  currentWallpaper = path or ""
end

local function setTargetOutput(name)
  targetOutput = name
  refreshCurrentWallpaper()
  render()
end

local function cycleTargetOutput()
  local names = outputNames()
  if #names < 2 then return end
  local at = targetOutput and table.find(names, targetOutput) or 0
  setTargetOutput(names[at + 1])
end

-- Shows the matches for the search text, best first, or everything without one.
local function applyFilter(preferredPath)
  if query == "" then
    wallpapers = ordered
  else
    local matches = {}
    for order, wp in ipairs(ordered) do
      local score = noctalia.fuzzyScore(query, wp.name)
      if score then
        table.insert(matches, { wallpaper = wp, score = score, order = order })
      end
    end
    table.sort(matches, function(a, b)
      if a.score ~= b.score then return a.score > b.score end
      return a.order < b.order
    end)
    wallpapers = {}
    for i, match in ipairs(matches) do
      wallpapers[i] = match.wallpaper
    end
  end
  showImmediately(preferredPath and indexOf(preferredPath) or 1)
end

local function selectedWallpaper()
  if #wallpapers == 0 then return nil end
  return wallpapers[indexAt(destination)]
end

local function setSortMode(mode)
  local selected = selectedWallpaper()
  sorting.setMode(mode)
  sorting.reshuffle()
  ordered = sorting.sorted(allWallpapers)
  -- Newest first is for finding recent additions, so it starts at the first one.
  applyFilter(mode ~= "newest" and selected and selected.path or nil)
  render()
end

local function cycleSortMode()
  if #allWallpapers == 0 or searching then return end
  local at = table.find(sorting.MODES, sorting.mode())
  setSortMode(sorting.MODES[at % #sorting.MODES + 1])
end

local function openSearch()
  if searching or #allWallpapers == 0 then return end
  searching = true
  searchKey = searchKey + 1
  render()
end

local function closeSearch()
  local selected = selectedWallpaper()
  searching = false
  query = ""
  applyFilter(selected and selected.path or currentWallpaper)
  render()
end

local function loadWallpapers()
  isScanning = true
  library.load(function(list)
    isScanning = false
    allWallpapers = list
    ordered = sorting.sorted(allWallpapers)
    refreshCurrentWallpaper()
    applyFilter(currentWallpaper)
    thumbnails.generateAll(allWallpapers, renderIfOpen)
    renderIfOpen()
  end)
  if isScanning then renderIfOpen() end
end

local function applyWallpaper(path)
  local undoId = switcher.remember(switcher.snapshot())
  currentWallpaper = path
  render()
  switcher.apply(path, targetOutput)
  switcher.announce(path, undoId)
  if noctalia.getConfig("close_on_apply") == true then
    panel.close()
  end
end

local function applySelected()
  local selected = selectedWallpaper()
  if selected then applyWallpaper(selected.path) end
end

local function applyRandom()
  local total = #wallpapers
  if total == 0 then return end
  local index = 1
  if total > 1 then
    local from = indexOf(currentWallpaper) or indexAt(destination)
    index = (from - 1 + math.random(1, total - 1)) % total + 1
  end
  slideToIndex(index)
  applyWallpaper(wallpapers[index].path)
end

-- The restored wallpaper is only reported once the callback that undid the change returned.
local function showRestoredWallpaper()
  noctalia.runAsync({ "sleep", "0.1" }, function()
    if not isOpen then return end
    refreshCurrentWallpaper()
    local index = indexOf(currentWallpaper)
    if index then
      slideToIndex(index)
    else
      render()
    end
  end)
end

local function undo()
  if switcher.undoLast() then showRestoredWallpaper() end
end

local function step(delta)
  if #wallpapers > 1 then slideTo(destination + delta) end
end

-- Placement of a card `offset` cards away from the middle of the carousel.
local function cardTransform(offset)
  local distance = math.abs(offset)
  local near = math.min(distance, 1)
  local scale = 1 + (SIDE_SCALE - 1) * near
  local sideStep = CARD_WIDTH * SIDE_SCALE + CARD_GAP
  local firstStep = CARD_WIDTH * (1 + SIDE_SCALE) / 2 + CARD_GAP
  local x = near * firstStep + math.max(distance - 1, 0) * sideStep
  local opacity = 1 + (SIDE_OPACITY - 1) * near
  if distance > 1 then
    opacity = SIDE_OPACITY * math.max(0, 2 - distance)
  end
  return offset < 0 and -x or x, scale, opacity
end

local function carouselCard(place, slot)
  local wp = wallpapers[indexAt(place)]
  local x, scale, opacity = cardTransform(place - position)
  local isActive = wp.path == currentWallpaper
  local isDestination = place == destination

  -- Cards that only pass by do not start thumbnail jobs.
  local path
  if math.abs(place - destination) <= 1 then
    path = thumbnails.resolve(wp.path, renderIfOpen)
  else
    path = thumbnails.find(wp.path)
  end

  local image
  if path then
    image = ui.image({
      key = "image",
      path = path,
      width = CARD_WIDTH,
      height = CARD_HEIGHT,
      fit = "cover",
      radius = 16,
      borderWidth = isActive and 3 or 1,
      border = isActive and "primary" or "outline_variant",
    })
  else
    image = ui.box({
      key = "placeholder",
      width = CARD_WIDTH,
      height = CARD_HEIGHT,
      radius = 16,
      fill = "surface_container",
    })
  end

  return ui.column({
    key = "card-" .. place,
    width = CARD_WIDTH,
    height = CARD_HEIGHT,
    opacity = opacity,
    scale = scale,
    translateX = STAGE_WIDTH / 2 + x - (slot - 0.5) * CARD_WIDTH,
    onClick = function()
      if isDestination then
        applyWallpaper(wp.path)
      else
        slideTo(place)
      end
    end,
  }, { image })
end

local function carousel()
  local cards = {}
  if #wallpapers == 1 then
    cards[1] = carouselCard(destination, 1)
  else
    for place = math.ceil(position - 2), math.floor(position + 2) do
      if math.abs(place - position) < 2 then
        table.insert(cards, carouselCard(place, #cards + 1))
      end
    end
  end
  return ui.row({
    key = "carousel",
    align = "center",
    justify = "start",
    width = STAGE_WIDTH,
    height = CARD_HEIGHT + 4,
    clip = true,
  }, cards)
end

local function header()
  local items = {}
  if searching then
    table.insert(items, ui.input({
      key = "search-" .. searchKey,
      width = 280,
      controlSize = "sm",
      placeholder = tr("panel.search_placeholder"),
      focus = true,
      onChange = function(value)
        query = value
        applyFilter()
        render()
      end,
    }))
    table.insert(items, ui.button({
      key = "search-close",
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("panel.search_close"),
      onClick = closeSearch,
    }))
  else
    table.insert(items, ui.button({
      key = "search-open",
      glyph = "search",
      text = tr("panel.search"),
      variant = "ghost",
      controlSize = "sm",
      onClick = openSearch,
    }))
    local options = {}
    for i, mode in ipairs(sorting.MODES) do
      options[i] = { value = mode, label = tr("panel.sort_" .. mode) }
    end
    table.insert(items, ui.segmented({
      key = "sort",
      options = options,
      selectedIndex = table.find(sorting.MODES, sorting.mode()) - 1,
      onChange = function(_index, mode) setSortMode(mode) end,
    }))
  end
  if switcher.canUndo() then
    table.insert(items, ui.button({
      key = "undo",
      glyph = "arrow-back-up",
      text = tr("panel.undo"),
      variant = "ghost",
      controlSize = "sm",
      onClick = undo,
    }))
  end
  table.insert(items, ui.spacer({ key = "spacer", flexGrow = 1 }))

  local names = outputNames()
  if #names > 1 then
    table.insert(items, ui.button({
      key = "output-all",
      text = tr("panel.all_monitors"),
      variant = "ghost",
      controlSize = "sm",
      selected = targetOutput == nil,
      onClick = function() setTargetOutput(nil) end,
    }))
    for _, name in ipairs(names) do
      table.insert(items, ui.button({
        key = "output-" .. name,
        text = name,
        variant = "ghost",
        controlSize = "sm",
        selected = targetOutput == name,
        onClick = function() setTargetOutput(name) end,
      }))
    end
  end
  return ui.row({ key = "header", align = "center", gap = 6, height = 38 }, items)
end

local function info()
  local selected = selectedWallpaper()
  local isActive = selected.path == currentWallpaper
  return ui.column({ key = "info", align = "center", gap = 4 }, {
    ui.row({ align = "center", justify = "center", height = 22, gap = 8 }, {
      ui.label({
        text = selected.name,
        fontSize = 14,
        fontWeight = "bold",
        color = "on_surface",
        maxWidth = 600,
        maxLines = 1,
      }),
      isActive and ui.row({
        key = "active",
        align = "center",
        gap = 4,
        paddingH = 8,
        paddingV = 2,
        radius = 10,
        fill = "primary/0.2",
      }, {
        ui.glyph({ name = "check", size = 13, color = "primary" }),
        ui.label({ text = tr("panel.active"), fontSize = 10, fontWeight = "bold", color = "primary" }),
      }) or nil,
    }),
    ui.label({
      text = indexAt(destination) .. " / " .. #wallpapers,
      fontSize = 12,
      color = "on_surface_variant",
    }),
    ui.label({
      text = tr(searching and "panel.hint_search" or "panel.hint"),
      fontSize = 11,
      color = "on_surface_variant",
    }),
  })
end

local function message(glyph, lines)
  local children = { ui.glyph({ name = glyph, size = 44, color = "on_surface_variant" }) }
  for i, text in ipairs(lines) do
    table.insert(children, ui.label({
      text = text,
      fontSize = i == 1 and 15 or 12,
      fontWeight = i == 1 and "bold" or nil,
      color = i == 1 and "on_surface" or "on_surface_variant",
    }))
  end
  return ui.column({ key = "message", align = "center", justify = "center", flexGrow = 1, gap = 12 }, children)
end

render = function()
  local children
  if isScanning then
    children = { message("loader-2", { tr("panel.loading") }) }
  elseif #allWallpapers == 0 then
    children = { message("photo-off", { tr("panel.empty"), tr("panel.empty_hint"), library.directory() }) }
  elseif #wallpapers == 0 then
    children = { header(), message("search-off", { tr("panel.no_matches") }) }
  else
    children = { header(), carousel(), info() }
  end
  panel.render(ui.column({ padding = 24, gap = 14, align = "stretch", flexGrow = 1 }, children))
end

function onFrameTick(deltaMs)
  local remaining = destination - position
  local moved = remaining * (1 - math.exp(-math.min(tonumber(deltaMs) or 16, 50) / SLIDE_TIME_MS))
  if math.abs(remaining - moved) < 0.003 then
    position = destination
    panel.setNeedsFrameTick(false)
  else
    position = position + moved
  end
  render()
end

function onKey(chord, pressed, repeated)
  if not pressed then return end

  if chord == "Left" or chord == "Up" then
    step(-1)
  elseif chord == "Right" or chord == "Down" then
    step(1)
  elseif repeated then
    return
  elseif chord == "Return" then
    applySelected()
  elseif chord == "Space" then
    applyRandom()
  elseif chord == "slash" then
    openSearch()
  elseif chord == "m" then
    cycleTargetOutput()
  elseif chord == "s" then
    cycleSortMode()
  elseif chord == "u" then
    undo()
  end
end

function onNotificationAction(id, context)
  if switcher.handleAction(id, context) then showRestoredWallpaper() end
end

function onOpen(_context)
  isOpen = true
  searching = false
  query = ""
  thumbnails.refresh()
  if targetOutput and not table.find(outputNames(), targetOutput) then
    targetOutput = nil
  end

  if #allWallpapers > 0 and not library.isStale() then
    local selected = selectedWallpaper()
    refreshCurrentWallpaper()
    sorting.reshuffle()
    ordered = sorting.sorted(allWallpapers)
    applyFilter(currentWallpaper)
    if not indexOf(currentWallpaper) and selected then
      showImmediately(indexOf(selected.path) or 1)
    end
    render()
  else
    loadWallpapers()
  end
end

function onClose()
  isOpen = false
  position = destination
end

loadWallpapers()
