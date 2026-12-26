-- What the carousel shows and does. Drawing is left to the entry that uses it.
local analysis = require("./analysis.luau")
local filters = require("./filters.luau")
local history = require("./history.luau")
local library = require("./library.luau")
local sorting = require("./sorting.luau")
local switcher = require("./switcher.luau")
local thumbnails = require("./thumbnails.luau")

local carousel = {
  all = {},
  wallpapers = {}, -- what is shown: the wallpapers that pass the filters and the search
  current = "",
  -- Places count on past the ends of the list, so wrapping around slides like any other step.
  destination = 1,
  targetOutput = nil, -- connector name, or nil for every output
  folders = {}, -- names of the folders that hold wallpapers
  folder = nil, -- the one shown, or nil for all wallpapers
  filterOptions = { color = {}, shape = {}, size = {} }, -- the filters worth offering
  row = nil, -- the open row of buttons: "sort", "folders" or "filters"
  searching = false,
  query = "",
  inputKey = 0, -- changes whenever typing starts over, so that it does so with a fresh input
  isScanning = false,
  isOpen = false,
}

local ordered = {} -- all wallpapers in the chosen sort order

-- render: draw the current state; jump: show `destination` at once; slide: move towards it.
local hooks = { render = function() end, jump = function() end, slide = function() end }

math.randomseed(math.floor((os.clock() * 1000000) % 2147483647) + os.time())

local function renderIfOpen()
  if carousel.isOpen then hooks.render() end
end

function carousel.indexAt(place)
  return (place - 1) % #carousel.wallpapers + 1
end

local function indexOf(path)
  for i, wp in ipairs(carousel.wallpapers) do
    if wp.path == path then return i end
  end
  return nil
end

local function showImmediately(index)
  carousel.destination = index
  hooks.jump()
end

function carousel.slideTo(place)
  carousel.destination = place
  hooks.slide()
  hooks.render()
end

local function slideToIndex(index)
  local total = #carousel.wallpapers
  local delta = (index - carousel.indexAt(carousel.destination)) % total
  if delta > total / 2 then delta = delta - total end
  carousel.slideTo(carousel.destination + delta)
end

function carousel.outputNames()
  local names = {}
  for _, output in ipairs(noctalia.outputs()) do
    if output.name then table.insert(names, output.name) end
  end
  table.sort(names)
  return names
end

local function refreshCurrentWallpaper()
  local path = carousel.targetOutput and noctalia.wallpaperPath(carousel.targetOutput) or library.currentWallpaper()
  carousel.current = path or ""
end

function carousel.setTargetOutput(name)
  carousel.targetOutput = name
  refreshCurrentWallpaper()
  hooks.render()
end

local function cycleTargetOutput()
  local names = carousel.outputNames()
  if #names < 2 then return end
  local at = carousel.targetOutput and table.find(names, carousel.targetOutput) or 0
  carousel.setTargetOutput(names[at + 1])
end

local function passesFilters(wp)
  if carousel.folder and wp.folder ~= carousel.folder then return false end
  return filters.passes(wp.path)
end

-- Shows what passes the filters. With a search text only its matches, best first.
local function applyFilter(preferredPath)
  local filtered = {}
  for _, wp in ipairs(ordered) do
    if passesFilters(wp) then table.insert(filtered, wp) end
  end
  if carousel.query == "" then
    carousel.wallpapers = filtered
  else
    local matches = {}
    for order, wp in ipairs(filtered) do
      local score = noctalia.fuzzyScore(carousel.query, wp.name)
      if score then
        table.insert(matches, { wallpaper = wp, score = score, order = order })
      end
    end
    table.sort(matches, function(a, b)
      if a.score ~= b.score then return a.score > b.score end
      return a.order < b.order
    end)
    carousel.wallpapers = {}
    for i, match in ipairs(matches) do
      carousel.wallpapers[i] = match.wallpaper
    end
  end
  showImmediately(preferredPath and indexOf(preferredPath) or 1)
end

function carousel.selectedWallpaper()
  if #carousel.wallpapers == 0 then return nil end
  return carousel.wallpapers[carousel.indexAt(carousel.destination)]
end

function carousel.setSortMode(mode)
  local selected = carousel.selectedWallpaper()
  sorting.setMode(mode)
  sorting.reshuffle()
  ordered = sorting.sorted(carousel.all)
  applyFilter(not sorting.startsAtFirst(mode) and selected and selected.path or nil)
  hooks.render()
end

local function cycleSortMode()
  if #carousel.all == 0 or carousel.searching then return end
  carousel.row = "sort"
  local at = table.find(sorting.MODES, sorting.mode())
  carousel.setSortMode(sorting.MODES[at % #sorting.MODES + 1])
end

local function refilter()
  local selected = carousel.selectedWallpaper()
  applyFilter(selected and selected.path or carousel.current)
  hooks.render()
end

local function clearRowFilter(row)
  if row == "folders" then
    carousel.folder = nil
  elseif row == "filters" then
    filters.clear()
  end
end

local function canOpenRow(row)
  if #carousel.all == 0 then return false end
  if row == "folders" then return #carousel.folders > 0 end
  if row == "filters" then return carousel.canFilter() end
  return true
end

-- Opens a row of buttons in place of the one that is open. Closing it drops what it filters.
function carousel.toggleRow(row)
  if not canOpenRow(row) then return end
  if carousel.row == row then
    carousel.row = nil
    clearRowFilter(row)
  else
    carousel.row = row
  end
  refilter()
end

function carousel.setFolder(name)
  carousel.folder = name
  refilter()
end

local function cycleFolder()
  if #carousel.folders == 0 then return end
  carousel.row = "folders"
  local at = carousel.folder and table.find(carousel.folders, carousel.folder) or 0
  carousel.setFolder(carousel.folders[at + 1])
end

-- Without an image tool nothing is known about the wallpapers.
function carousel.canFilter()
  return #carousel.all > 0 and thumbnails.tool() ~= nil
end

function carousel.toggleFilter(kind, value)
  filters.toggle(kind, value)
  refilter()
end

local function cycleColor()
  if not carousel.canFilter() then return end
  carousel.row = "filters"
  local colors = carousel.filterOptions.color
  local color = filters.choice.color
  local at = color and table.find(colors, color) or 0
  filters.choice.color = colors[at + 1]
  refilter()
end

local function onAnalyzed()
  carousel.filterOptions = filters.options(carousel.all)
  if not carousel.isOpen then return end
  if sorting.needsAnalysis(sorting.mode()) then
    ordered = sorting.sorted(carousel.all)
    refilter()
  elseif filters.active() then
    refilter()
  elseif carousel.row == "filters" then
    hooks.render()
  end
end

local function collectFolders()
  local seen = {}
  carousel.folders = {}
  for _, wp in ipairs(carousel.all) do
    if wp.folder and not seen[wp.folder] then
      seen[wp.folder] = true
      table.insert(carousel.folders, wp.folder)
    end
  end
  table.sort(carousel.folders, function(a, b) return a:lower() < b:lower() end)
end

function carousel.openSearch()
  if carousel.searching or #carousel.all == 0 then return end
  carousel.searching = true
  carousel.inputKey = carousel.inputKey + 1
  hooks.render()
end

function carousel.closeSearch()
  local selected = carousel.selectedWallpaper()
  carousel.searching = false
  carousel.query = ""
  applyFilter(selected and selected.path or carousel.current)
  hooks.render()
end

function carousel.load()
  carousel.isScanning = true
  library.load(function(list)
    carousel.isScanning = false
    carousel.all = list
    collectFolders()
    ordered = sorting.sorted(carousel.all)
    refreshCurrentWallpaper()
    applyFilter(carousel.current)
    analysis.start(carousel.all, onAnalyzed)
    thumbnails.generateAll(carousel.all, renderIfOpen, analysis.continueTo)
    renderIfOpen()
  end)
  if carousel.isScanning then renderIfOpen() end
end

function carousel.applyWallpaper(path)
  local undoId = switcher.remember(switcher.snapshot())
  carousel.current = path
  hooks.render()
  switcher.apply(path, carousel.targetOutput)
  switcher.announce(path, undoId)
  if noctalia.getConfig("close_on_apply") == true then
    panel.close()
  end
end

local function applySelected()
  local selected = carousel.selectedWallpaper()
  if selected then carousel.applyWallpaper(selected.path) end
end

local function applyRandom()
  local total = #carousel.wallpapers
  if total == 0 then return end
  local index = 1
  if total > 1 then
    local from = indexOf(carousel.current) or carousel.indexAt(carousel.destination)
    index = (from - 1 + math.random(1, total - 1)) % total + 1
  end
  slideToIndex(index)
  carousel.applyWallpaper(carousel.wallpapers[index].path)
end

-- The restored wallpaper is only reported once the callback that undid the change returned.
local function showRestoredWallpaper()
  noctalia.runAsync({ "sleep", "0.1" }, function()
    if not carousel.isOpen then return end
    refreshCurrentWallpaper()
    local index = indexOf(carousel.current)
    if index then
      slideToIndex(index)
    else
      hooks.render()
    end
  end)
end

function carousel.undo()
  if switcher.undoLast() then showRestoredWallpaper() end
end

function carousel.step(delta)
  if #carousel.wallpapers > 1 then carousel.slideTo(carousel.destination + delta) end
end

function carousel.setQuery(text)
  carousel.query = text
  applyFilter()
  hooks.render()
end

function carousel.setHooks(newHooks)
  hooks = newHooks
end

function carousel.handleKey(chord, repeated)
  if chord == "Left" or chord == "Up" then
    carousel.step(-1)
  elseif chord == "Right" or chord == "Down" then
    carousel.step(1)
  elseif repeated then
    return
  elseif chord == "Return" then
    applySelected()
  elseif carousel.searching then
    return -- typed before the search field was ready
  elseif chord == "Space" then
    applyRandom()
  elseif chord == "slash" or chord == "shift+slash" then
    carousel.openSearch()
  elseif chord == "m" then
    cycleTargetOutput()
  elseif chord == "d" then
    cycleFolder()
  elseif chord == "f" then
    carousel.toggleRow("filters")
  elseif chord == "c" then
    cycleColor()
  elseif chord == "s" then
    cycleSortMode()
  elseif chord == "u" then
    carousel.undo()
  end
end

function carousel.handleNotificationAction(id, context)
  if switcher.handleAction(id, context) then showRestoredWallpaper() end
end

function carousel.open()
  carousel.isOpen = true
  carousel.searching = false
  carousel.query = ""
  carousel.folder = nil
  carousel.row = nil
  filters.clear()
  thumbnails.refresh()
  if carousel.targetOutput and not table.find(carousel.outputNames(), carousel.targetOutput) then
    carousel.targetOutput = nil
  end

  refreshCurrentWallpaper()
  -- It may have been chosen somewhere else.
  history.record(carousel.current)

  if #carousel.all > 0 and not library.isStale() then
    local selected = carousel.selectedWallpaper()
    sorting.reshuffle()
    ordered = sorting.sorted(carousel.all)
    applyFilter(carousel.current)
    if not indexOf(carousel.current) and selected then
      showImmediately(indexOf(selected.path) or 1)
    end
    hooks.render()
  else
    hooks.render()
    -- On its own, because scanning a large folder takes much of the script time budget.
    noctalia.runAsync({ "true" }, carousel.load)
  end
end

function carousel.close()
  carousel.isOpen = false
end

return carousel
