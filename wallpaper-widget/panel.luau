local library = require("./library.luau")
local thumbnails = require("./thumbnails.luau")

local selectedIndex = 1
local displayedIndex = 1
local allWallpapers = {}
local currentWallpaper = ""
local isScanning = false
local navToken = 0
local isOpen = false

math.randomseed(math.floor((os.clock() * 1000000) % 2147483647) + os.time())

local function tr(key, args)
  return noctalia.tr(key, args)
end

local function shellQuote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

local render

local function renderIfOpen()
  if isOpen and render then render() end
end

local function resolveDisplayPath(originalPath)
  return thumbnails.resolve(originalPath, renderIfOpen)
end

local function getDisplayedWallpaperAt(offset)
  local total = #allWallpapers
  if total == 0 then return nil, 1 end
  local idx = ((displayedIndex - 1 + offset) % total) + 1
  return allWallpapers[idx], idx
end

local function clampIndices()
  local total = #allWallpapers
  if total == 0 then return end
  selectedIndex = math.max(1, math.min(selectedIndex, total))
  displayedIndex = math.max(1, math.min(displayedIndex, total))
end

local function syncSelectedIndexToActive()
  if currentWallpaper == "" or #allWallpapers == 0 then return end
  for i, wp in ipairs(allWallpapers) do
    if wp.path == currentWallpaper then
      selectedIndex = i
      displayedIndex = i
      return
    end
  end
end

local function refreshActiveWallpaper(callback)
  local active = library.currentWallpaper()
  if active and active ~= "" then
    currentWallpaper = active
    if callback then callback() end
    return
  end

  noctalia.runAsync("noctalia msg wallpaper-get", function(result)
    if result and result.exitCode == 0 and result.stdout then
      currentWallpaper = result.stdout:gsub("%s+$", "")
    end
    if callback then callback() end
  end, 1500)
end

local function loadWallpapers()
  isScanning = true
  library.load(function(list)
    isScanning = false
    allWallpapers = list
    clampIndices()
    thumbnails.generateAll(allWallpapers, renderIfOpen)
    refreshActiveWallpaper(function()
      syncSelectedIndexToActive()
      renderIfOpen()
    end)
  end)
  if isScanning then renderIfOpen() end
end

local function applyWallpaper(path)
  currentWallpaper = path
  render()

  if noctalia.setWallpaper then
    noctalia.setWallpaper(path)
  else
    noctalia.runAsync("noctalia msg wallpaper-set " .. shellQuote(path))
  end

  if noctalia.getConfig("notify_on_change") ~= false then
    local fname = path:match("([^/]+)$") or path
    noctalia.notify(tr("panel.title"), tr("notify.switched") .. ": " .. fname)
  end

  if noctalia.getConfig("close_on_apply") == true then
    panel.close()
  end
end

local function applyRandom()
  if #allWallpapers == 0 then return end
  if #allWallpapers == 1 then
    selectedIndex = 1
    displayedIndex = 1
    applyWallpaper(allWallpapers[1].path)
    return
  end

  local curIdx = selectedIndex
  if currentWallpaper ~= "" then
    for i, wp in ipairs(allWallpapers) do
      if wp.path == currentWallpaper then
        curIdx = i
        break
      end
    end
  end

  local offset = math.random(1, #allWallpapers - 1)
  local randIdx = ((curIdx - 1 + offset) % #allWallpapers) + 1

  selectedIndex = randIdx
  displayedIndex = randIdx
  applyWallpaper(allWallpapers[randIdx].path)
end

local function cardsCached(centerIdx)
  local total = #allWallpapers
  if total == 0 then return true end
  local leftIdx = ((centerIdx - 2 + total) % total) + 1
  local rightIdx = (centerIdx % total) + 1
  return thumbnails.isCached(allWallpapers[centerIdx].path)
     and thumbnails.isCached(allWallpapers[leftIdx].path)
     and thumbnails.isCached(allWallpapers[rightIdx].path)
end

local function scheduleDisplay()
  navToken = navToken + 1
  local currentToken = navToken

  render()

  noctalia.runAsync({"sleep", "0.040"}, function()
    if isOpen and navToken == currentToken then
      displayedIndex = selectedIndex
      render()
    end
  end)
end

local function stepSelection(delta)
  local total = #allWallpapers
  if total == 0 then return end
  selectedIndex = ((selectedIndex - 1 + delta) % total) + 1

  if cardsCached(selectedIndex) then
    displayedIndex = selectedIndex
    render()
  else
    scheduleDisplay()
  end
end

render = function()
  if isScanning then
    panel.render(ui.column({
      align = "center",
      justify = "center",
      flexGrow = 1,
      gap = 12,
      padding = 40,
    }, {
      ui.glyph({ name = "loader-2", size = 36, color = "primary" }),
      ui.label({ text = tr("panel.loading"), fontSize = 14, color = "on_surface_variant" }),
    }))
    return
  end

  if #allWallpapers == 0 then
    local dir = library.directory()
    panel.render(ui.column({
      align = "center",
      justify = "center",
      flexGrow = 1,
      gap = 12,
      padding = 40,
    }, {
      ui.glyph({ name = "photo-off", size = 48, color = "on_surface_variant" }),
      ui.label({ text = tr("panel.empty"), fontSize = 15, fontWeight = "bold", color = "on_surface" }),
      ui.label({ text = tr("panel.empty_hint"), fontSize = 13, color = "on_surface_variant" }),
      ui.label({ text = dir, fontSize = 11, color = "outline_variant" }),
    }))
    return
  end

  local wpLeft, idxLeft = getDisplayedWallpaperAt(-1)
  local wpCenter = getDisplayedWallpaperAt(0)
  local wpRight, idxRight = getDisplayedWallpaperAt(1)

  local isSelectedActive = (allWallpapers[selectedIndex].path == currentWallpaper)

  local carouselRow = ui.row({
    align = "center",
    justify = "center",
    gap = 20,
    flexGrow = 1,
  }, {
    ui.column({
      key = "card-left",
      align = "center",
      width = 280,
      opacity = 0.55,
      onClick = function()
        selectedIndex = idxLeft
        displayedIndex = idxLeft
        render()
      end,
    }, {
      ui.image({
        key = "img-left",
        path = resolveDisplayPath(wpLeft.path),
        width = 280,
        height = 158,
        fit = "cover",
        radius = 12,
        borderWidth = (wpLeft.path == currentWallpaper) and 2 or 0,
        border = (wpLeft.path == currentWallpaper) and "primary" or nil,
      }),
    }),

    ui.column({
      key = "card-center",
      align = "center",
      width = 460,
      onClick = function()
        applyWallpaper(wpCenter.path)
      end,
    }, {
      ui.image({
        key = "img-center",
        path = resolveDisplayPath(wpCenter.path),
        width = 460,
        height = 259,
        fit = "cover",
        radius = 16,
        borderWidth = (wpCenter.path == currentWallpaper) and 3 or 1,
        border = (wpCenter.path == currentWallpaper) and "primary" or "outline_variant",
      }),
    }),

    ui.column({
      key = "card-right",
      align = "center",
      width = 280,
      opacity = 0.55,
      onClick = function()
        selectedIndex = idxRight
        displayedIndex = idxRight
        render()
      end,
    }, {
      ui.image({
        key = "img-right",
        path = resolveDisplayPath(wpRight.path),
        width = 280,
        height = 158,
        fit = "cover",
        radius = 12,
        borderWidth = (wpRight.path == currentWallpaper) and 2 or 0,
        border = (wpRight.path == currentWallpaper) and "primary" or nil,
      }),
    }),
  })

  local infoSection = ui.column({
    align = "center",
    gap = 4,
  }, {
    ui.row({
      align = "center",
      justify = "center",
      height = 22,
    }, {
      isSelectedActive and ui.row({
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
      text = tostring(selectedIndex) .. " / " .. tostring(#allWallpapers),
      fontSize = 12,
      color = "on_surface_variant",
    }),

    ui.label({
      text = tr("panel.hint"),
      fontSize = 11,
      color = "on_surface_variant",
    }),
  })

  panel.render(ui.column({
    padding = 24,
    gap = 14,
    align = "stretch",
    flexGrow = 1,
  }, {
    carouselRow,
    infoSection,
  }))
end

function onKey(chord, pressed)
  if not pressed then return end

  if chord == "Left" or chord == "Up" then
    stepSelection(-1)
  elseif chord == "Right" or chord == "Down" then
    stepSelection(1)
  elseif chord == "Return" then
    if #allWallpapers > 0 and selectedIndex >= 1 and selectedIndex <= #allWallpapers then
      displayedIndex = selectedIndex
      applyWallpaper(allWallpapers[selectedIndex].path)
    end
  elseif chord == "Space" then
    applyRandom()
  elseif chord == "Escape" then
    panel.close()
  end
end

function onOpen(_context)
  isOpen = true
  thumbnails.refresh()
  local active = library.currentWallpaper()
  if active and active ~= "" then
    currentWallpaper = active
    syncSelectedIndexToActive()
  end

  if #allWallpapers > 0 and not library.isStale() then
    displayedIndex = selectedIndex
    render()
  else
    loadWallpapers()
  end
end

function onClose()
  isOpen = false
end

loadWallpapers()
