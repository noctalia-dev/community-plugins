local history = require("./history.luau")
local library = require("./library.luau")
local looks = require("./looks.luau")
local switcher = require("./switcher.luau")

local wallpapers = {}

local function tr(key, args)
  return noctalia.tr(key, args)
end

local function updateTooltip(activePath)
  local current = ""
  local active = activePath or library.currentWallpaper()
  if active and active ~= "" then
    current = active:match("([^/]+)$") or active
  end
  barWidget.setTooltip({
    { key = tr("panel.title"), value = current ~= "" and current or tr("widget.open") },
    { key = tr("widget.click"), value = tr("widget.toggle_panel") },
    { key = tr("widget.scroll"), value = tr("widget.scroll_hint") },
    { key = tr("widget.right_click"), value = tr("widget.random_hint") },
  })
end

local shownPaths = nil -- output name -> wallpaper

-- Notices wallpapers that were changed anywhere, also by Noctalia itself.
local function followChanges()
  local paths, changed = {}, nil
  for _, output in ipairs(noctalia.outputs()) do
    local path = output.name and noctalia.wallpaperPath(output.name)
    if path and path ~= "" then
      paths[output.name] = path
      if shownPaths and shownPaths[output.name] and shownPaths[output.name] ~= path then changed = path end
    end
  end
  shownPaths = paths
  if changed then
    history.record(changed)
    looks.follow(changed)
  end
end

-- Without this the script would start over whenever the theme changes.
function onConfigChanged() end

function update()
  followChanges()
  barWidget.setGlyph("image")
  updateTooltip()
end

function onClick()
  noctalia.togglePanel("ashur-d/wallpaper-widget:hub")
end

local function withWallpapers(callback)
  if #wallpapers > 0 and not library.isStale() then
    callback()
    return
  end
  library.load(function(list)
    wallpapers = list
    callback()
  end)
end

local function currentIndex()
  local active = library.currentWallpaper()
  for i, wp in ipairs(wallpapers) do
    if wp.path == active then return i end
  end
  return nil
end

local function applyIndex(index)
  local path = wallpapers[index].path
  switcher.apply(path)
  updateTooltip(path)
  return path
end

-- Noctalia's own commands only know its configured folder, so a folder chosen in this
-- plugin's settings is stepped through here.
local function stepCustom(delta)
  withWallpapers(function()
    local total = #wallpapers
    if total == 0 then return end
    local index = currentIndex() or (delta > 0 and 0 or 1)
    switcher.showOsd(applyIndex((index - 1 + delta) % total + 1))
  end)
end

local function randomCustom()
  withWallpapers(function()
    local total = #wallpapers
    if total == 0 then return end
    local current = currentIndex()
    local index
    if current and total > 1 then
      index = (current - 1 + math.random(1, total - 1)) % total + 1
    else
      index = math.random(1, total)
    end
    local undoId = switcher.remember(switcher.snapshot())
    switcher.announce(applyIndex(index), undoId)
  end)
end

function onRightClick()
  if library.customDirectory() then
    randomCustom()
    return
  end
  local undoId = switcher.remember(switcher.snapshot())
  noctalia.runAsync("noctalia msg wallpaper-random", function(result)
    if result and result.exitCode == 0 then switcher.announce(library.currentWallpaper(), undoId) end
    updateTooltip()
  end)
end

function onNotificationAction(id, context)
  switcher.handleAction(id, context)
end

local lastScrollTime = 0

function onScroll(axis, steps, _startsGesture)
  if axis ~= "vertical" then return end
  local now = os.clock()
  if now - lastScrollTime < 0.12 then
    return
  end
  lastScrollTime = now

  if library.customDirectory() then
    stepCustom((steps or 0) > 0 and 1 or -1)
  elseif (steps or 0) > 0 then
    noctalia.runAsync("noctalia msg wallpaper-next", function()
      switcher.showOsd(library.currentWallpaper())
      updateTooltip()
    end)
  else
    noctalia.runAsync("noctalia msg wallpaper-previous", function()
      switcher.showOsd(library.currentWallpaper())
      updateTooltip()
    end)
  end
end

barWidget.setGlyph("image")
updateTooltip()
