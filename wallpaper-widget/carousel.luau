-- What the carousel shows and does. Drawing is left to the entry that uses it.
local actions = require("./actions.luau")
local analysis = require("./analysis.luau")
local filters = require("./filters.luau")
local history = require("./history.luau")
local layouts = require("./layouts.luau")
local library = require("./library.luau")
local looks = require("./looks.luau")
local palettes = require("./palettes.luau")
local sorting = require("./sorting.luau")
local switcher = require("./switcher.luau")
local themes = require("./themes.luau")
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
  row = nil, -- the open row of buttons: "sort", "folders", "filters", "look",
  -- "monitor" or "layout"
  -- What the row for the theme offers: "wallpaper", colors made from the wallpaper, or "themes".
  paletteKind = "wallpaper",
  filterKind = nil, -- whose choices the row for filters shows: "shape" or "size"
  themePage = 1,
  backOf = nil, -- path of the wallpaper whose card shows its back
  copied = nil, -- what was copied from the back: "file" or "path"
  isTrashArmed = false, -- whether the next request moves the wallpaper to the trash
  isPreviewing = false, -- whether the selected wallpaper fills the screen
  searching = false,
  query = "",
  inputKey = 0, -- changes whenever typing starts over, so that it does so with a fresh input
  isScanning = false,
  isOpen = false,
}

local THEMES_PER_PAGE = 10

local ordered = {} -- all wallpapers in the chosen sort order

-- render: draw the current state; jump: show `destination` at once.
local hooks = { render = function() end, jump = function() end }

local function renderIfOpen()
  if carousel.isOpen then hooks.render() end
end

local function indexAt(place)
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

local function turnToFront()
  carousel.backOf = nil
  carousel.copied = nil
  carousel.isTrashArmed = false
end

function carousel.slideTo(place)
  turnToFront()
  carousel.destination = place
  hooks.render()
end

local function slideToIndex(index)
  local total = #carousel.wallpapers
  local delta = (index - indexAt(carousel.destination)) % total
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
  carousel.row = "monitor"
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
  return carousel.wallpapers[indexAt(carousel.destination)]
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
  repeat
    at = at % #sorting.MODES + 1
  until carousel.canFilter() or not sorting.needsAnalysis(sorting.MODES[at])
  carousel.setSortMode(sorting.MODES[at])
end

local function refilter()
  local selected = carousel.selectedWallpaper()
  applyFilter(selected and selected.path or carousel.current)
  hooks.render()
end

-- Turns off everything that was chosen in a row.
function carousel.clearRow(row)
  if row == "look" then
    for key in pairs(carousel.look()) do
      carousel.setLook(key, nil)
    end
    return
  end
  if row == "filters" then
    filters.clear()
  end
  refilter()
end

local function canOpenRow(row)
  if row == "monitor" then return #carousel.outputNames() > 1 end
  if #carousel.all == 0 then return false end
  if row == "folders" then return #carousel.folders > 0 end
  if row == "filters" then return carousel.canFilter() end
  return true
end

function carousel.look()
  local selected = carousel.selectedWallpaper()
  return selected and looks.of(selected.path) or {}
end

local function openThemePage()
  local palette = carousel.look().palette
  if not palette then return end
  carousel.paletteKind = "themes"
  if palette:match("^wallpaper ") then carousel.paletteKind = "wallpaper" end
  for i, theme in ipairs(themes.all()) do
    if theme.palette == palette then carousel.themePage = math.ceil(i / THEMES_PER_PAGE) end
  end
end

-- Opens a row of buttons in place of the one that is open, or closes it. What was chosen in it stays.
function carousel.toggleRow(row)
  if not canOpenRow(row) then return end
  carousel.row = if carousel.row == row then nil else row
  if carousel.row == "look" then openThemePage() end
  hooks.render()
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

function carousel.toggleFilterKind(kind)
  carousel.filterKind = if carousel.filterKind == kind then nil else kind
  hooks.render()
end

function carousel.toggleFilter(kind, value)
  filters.toggle(kind, value)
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

-- Leaves what is no longer there.
local function onListChanged()
  collectFolders()
  if carousel.folder and not table.find(carousel.folders, carousel.folder) then carousel.folder = nil end
  if carousel.row == "folders" and #carousel.folders == 0 then carousel.row = nil end
  if #carousel.all == 0 then
    carousel.row = nil
    carousel.searching = false
    carousel.query = ""
  end
end

function carousel.openSearch()
  if carousel.searching or #carousel.all == 0 then return end
  carousel.searching = true
  -- Search results have their own order.
  if carousel.row == "sort" then carousel.row = nil end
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

local function readImages()
  -- A copy, because moving a wallpaper to the trash changes the list while they run.
  local toRead = table.clone(carousel.all)
  analysis.start(toRead, onAnalyzed)
  thumbnails.generateAll(toRead, renderIfOpen, analysis.continueTo)
end

-- Thumbnails can be missing although the folder is the same, for example after connecting a larger
-- monitor or replacing an image.
local function checkImages()
  if thumbnails.isGenerating() then return end
  if analysis.isStuck() then
    readImages()
    return
  end
  local toRead = table.clone(carousel.all)
  local isChanged = false
  thumbnails.generateAll(toRead, function()
    isChanged = true
    renderIfOpen()
  end, function(count)
    if not isChanged or count < #toRead then return end
    analysis.start(toRead, onAnalyzed)
    analysis.continueTo(count)
  end)
end

function carousel.load()
  carousel.isScanning = true
  library.load(function(list)
    carousel.isScanning = false
    carousel.all = list
    onListChanged()
    ordered = sorting.sorted(carousel.all)
    refreshCurrentWallpaper()
    applyFilter(carousel.current)
    if #carousel.wallpapers == 0 then carousel.isPreviewing = false end
    readImages()
    renderIfOpen()
  end)
  if carousel.isScanning then renderIfOpen() end
end

-- A monitor can be unplugged while it is the chosen one.
local function forgetMissingOutput()
  local names = carousel.outputNames()
  if carousel.targetOutput and not table.find(names, carousel.targetOutput) then carousel.targetOutput = nil end
  if carousel.row == "monitor" and #names < 2 then carousel.row = nil end
end

-- On its own, because scanning a large folder takes much of the script time budget.
local function loadSoon()
  if not noctalia.runAsync({ "true" }, carousel.load) then carousel.load() end
end

local function applyWallpaper(path)
  if not noctalia.fileExists(path) then
    loadSoon()
    return
  end
  forgetMissingOutput()
  local undoId = switcher.remember(switcher.snapshot())
  carousel.current = path
  hooks.render()
  switcher.apply(path, carousel.targetOutput)
  switcher.announce(path, undoId)
  -- The back tells whether it is in use, which Noctalia reports a little later.
  if carousel.backOf then noctalia.runAsync({ "sleep", "0.1" }, renderIfOpen) end
  if noctalia.getConfig("close_on_apply") == true then
    panel.close()
  end
end

function carousel.applySelected()
  local selected = carousel.selectedWallpaper()
  if selected then applyWallpaper(selected.path) end
end

local function applyRandom()
  local total = #carousel.wallpapers
  if total == 0 then return end
  local index = 1
  if total > 1 then
    local from = indexOf(carousel.current) or indexAt(carousel.destination)
    index = (from - 1 + math.random(1, total - 1)) % total + 1
  end
  slideToIndex(index)
  applyWallpaper(carousel.wallpapers[index].path)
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

-- What the back of the selected card shows, or nil while its front is up.
function carousel.back()
  local selected = carousel.selectedWallpaper()
  if not selected or selected.path ~= carousel.backOf then return nil end
  local back = actions.details(selected)
  back.copied = carousel.copied
  back.isTrashArmed = carousel.isTrashArmed
  back.isInUse = actions.isInUse(selected.path)
  back.canTrash = actions.canTrash()
  return back
end

-- key is "mode" or "palette"; a value of nil goes back to the general theme.
function carousel.setLook(key, value)
  local selected = carousel.selectedWallpaper()
  if not selected then return end
  looks.set(selected.path, key, value, renderIfOpen)
  hooks.render()
end

function carousel.setPaletteKind(kind)
  carousel.paletteKind = kind
  hooks.render()
end

function carousel.stepThemePage(delta)
  carousel.themePage = carousel.themePage + delta
  hooks.render()
end

-- The shown page of named themes as { items = { { palette, name, colors } }, hasMore }, or nil while
-- not shown.
function carousel.themes()
  if carousel.row ~= "look" or carousel.paletteKind ~= "themes" then return nil end
  local all = themes.all()
  local pageCount = math.ceil(#all / THEMES_PER_PAGE)
  carousel.themePage = (carousel.themePage - 1) % pageCount + 1
  local items = {}
  local first = (carousel.themePage - 1) * THEMES_PER_PAGE + 1
  for i = first, math.min(#all, first + THEMES_PER_PAGE - 1) do
    table.insert(items, { palette = all[i].palette, name = all[i].name, colors = themes.colors(all[i]) })
  end
  return { items = items, hasMore = pageCount > 1 }
end

-- The colors of every style for the selected wallpaper, or nil while unknown or not shown.
function carousel.palettes()
  local selected = carousel.selectedWallpaper()
  if carousel.row ~= "look" or carousel.paletteKind ~= "wallpaper" or not selected then return nil end
  return palettes.get(selected.path, renderIfOpen)
end

function carousel.turnCard()
  local selected = carousel.selectedWallpaper()
  if not selected then return end
  local isBackUp = carousel.backOf == selected.path
  turnToFront()
  if not isBackUp then
    carousel.backOf = selected.path
    analysis.request(selected.path, renderIfOpen)
  end
  hooks.render()
end

function carousel.togglePreview()
  if not carousel.selectedWallpaper() then return end
  carousel.isPreviewing = not carousel.isPreviewing
  hooks.render()
end

function carousel.reveal()
  local selected = carousel.selectedWallpaper()
  if not selected then return end
  noctalia.revealPath(selected.path)
  panel.close()
end

function carousel.copy(what)
  local selected = carousel.selectedWallpaper()
  if not selected then return end
  local copy = what == "file" and actions.copyFile or actions.copyPath
  carousel.copied = copy(selected.path) and what or nil
  carousel.isTrashArmed = false
  hooks.render()
end

local function forget(path)
  local selected = carousel.selectedWallpaper()
  local index = selected and indexAt(carousel.destination) or 1
  -- Sorted by name, both are the same list.
  for _, list in ipairs(ordered == carousel.all and { ordered } or { carousel.all, ordered }) do
    for i, wp in ipairs(list) do
      if wp.path == path then
        table.remove(list, i)
        break
      end
    end
  end
  onListChanged()
  carousel.filterOptions = filters.options(carousel.all)
  applyFilter()
  if #carousel.wallpapers == 0 then carousel.isPreviewing = false end
  -- The next one takes its place, unless another one was selected in the meantime.
  local moved = selected and indexOf(selected.path)
  showImmediately(moved or math.clamp(index, 1, math.max(#carousel.wallpapers, 1)))
end

-- The first request shows the back of the card and asks, the second one does it.
function carousel.requestTrash()
  local selected = carousel.selectedWallpaper()
  if not selected or not actions.canTrash() then return end
  local path = selected.path
  if carousel.backOf ~= path then
    turnToFront()
    carousel.backOf = path
    analysis.request(path, renderIfOpen)
  end
  if actions.isInUse(path) or not carousel.isTrashArmed then
    carousel.isTrashArmed = not actions.isInUse(path)
    hooks.render()
    return
  end
  turnToFront()
  actions.trash(path, function(success)
    if success then
      forget(path)
    else
      noctalia.notifyError(noctalia.tr("panel.title"), noctalia.tr("back.trash_failed"))
    end
    renderIfOpen()
  end)
  hooks.render()
end

function carousel.undo()
  if switcher.undoLast() then showRestoredWallpaper() end
end

function carousel.step(delta)
  if #carousel.wallpapers > 1 then carousel.slideTo(carousel.destination + delta) end
end

-- Moves up or down by rows, which only the wall has; the other layouts move by one.
function carousel.stepRow(delta)
  local columns = layouts.current() == "wall" and noctalia.state.get("strip-columns") or 1
  local total = #carousel.wallpapers
  if columns == 1 or total == 0 then
    carousel.step(delta)
    return
  end
  local index = indexAt(carousel.destination)
  local column = (index - 1) % columns
  local rowCount = math.ceil(total / columns)
  local row = ((index - 1) // columns + delta) % rowCount
  -- The last row may be shorter.
  carousel.slideTo(math.min(row * columns + column + 1, total))
end

function carousel.setLayout(name)
  layouts.set(name)
  turnToFront()
  hooks.jump()
  hooks.render()
end

local function cycleLayout()
  if #carousel.all == 0 then return end
  carousel.row = "layout"
  local at = table.find(layouts.NAMES, layouts.current())
  carousel.setLayout(layouts.NAMES[at % #layouts.NAMES + 1])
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
  if chord == "Left" then
    carousel.step(-1)
  elseif chord == "Right" then
    carousel.step(1)
  elseif chord == "Up" then
    carousel.stepRow(-1)
  elseif chord == "Down" then
    carousel.stepRow(1)
  elseif repeated then
    return
  elseif carousel.isPreviewing then
    carousel.isPreviewing = false
    if chord == "Return" then carousel.applySelected() else hooks.render() end
  elseif chord == "Return" then
    carousel.applySelected()
  elseif chord == "Space" then
    applyRandom()
  elseif chord == "slash" or chord == "shift+slash" then
    carousel.openSearch()
  elseif chord == "m" then
    cycleTargetOutput()
  elseif chord == "d" then
    cycleFolder()
  elseif chord == "i" then
    carousel.turnCard()
  elseif chord == "p" then
    carousel.togglePreview()
  elseif chord == "Delete" then
    -- While searching, it is easily pressed for the text.
    if not carousel.searching then carousel.requestTrash() end
  elseif chord == "v" then
    cycleLayout()
  elseif chord == "t" or chord == "l" then
    carousel.toggleRow("look")
  elseif chord == "f" then
    carousel.toggleRow("filters")
  elseif chord == "s" then
    cycleSortMode()
  elseif chord == "u" then
    carousel.undo()
  end
end

function carousel.handleNotificationAction(id, context)
  if switcher.handleAction(id, context) then showRestoredWallpaper() end
end

-- The wallpaper may have been chosen somewhere else. When the last one recorded still shows on a
-- monitor, there is nothing new.
local function recordChange()
  history.refresh()
  for _, name in ipairs(carousel.outputNames()) do
    if history.isNewest(noctalia.wallpaperPath(name) or "") then return end
  end
  history.record(carousel.current)
end

function carousel.open()
  carousel.isOpen = true
  carousel.searching = false
  carousel.query = ""
  carousel.folder = nil
  carousel.row = nil
  carousel.filterKind = nil
  carousel.isPreviewing = false
  turnToFront()
  filters.clear()
  thumbnails.refresh()
  palettes.refresh()
  themes.refresh()
  looks.refresh(renderIfOpen)
  forgetMissingOutput()

  refreshCurrentWallpaper()
  recordChange()

  if #carousel.all > 0 and not library.isStale() then
    local selected = carousel.selectedWallpaper()
    sorting.reshuffle()
    ordered = sorting.sorted(carousel.all)
    applyFilter(carousel.current)
    if not indexOf(carousel.current) and selected then
      showImmediately(indexOf(selected.path) or 1)
    end
    hooks.render()
    checkImages()
  else
    if #carousel.all == 0 then carousel.isScanning = true end
    hooks.render()
    loadSoon()
  end
end

function carousel.close()
  carousel.isOpen = false
end

return carousel
