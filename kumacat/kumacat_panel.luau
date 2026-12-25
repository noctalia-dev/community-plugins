--!nonstrict
-- KumaCat HUD panel: minimal companion header with favorite toggle and shuffle,
-- clickable telemetry strip, and searchable/filterable 67-runner gallery.

local runnersData = require("./runners_data.luau")
local runnerFont = noctalia.loadFont("fonts/kumacat-v6.ttf")
local colorRunnerFont = noctalia.loadFont("fonts/kumacat-color-v1.ttf")
local ZWSP = "\u{200B}"
local ZZZ_FRAMES = runnersData.zzzFrames or {}
local SLEEP_ZZZ_TICK_MS = 340
local RAINBOW_PALETTE = { "#FF5E7E", "#FFAA5A", "#FFEE55", "#55EE88", "#55AAFF", "#AA66FF" }

local function hasTag(runner, tag)
  if type(runner.tags) ~= "table" then
    return false
  end
  for _, t in ipairs(runner.tags) do
    if t == tag then
      return true
    end
  end
  return false
end

local ANIMAL_COUNT = 0
local FUN_COUNT = 0
for _, runner in ipairs(runnersData.list) do
  local isAnimal = hasTag(runner, "animal")
  if isAnimal then
    ANIMAL_COUNT += 1
  end
  if runner.kind == "color" or not isAnimal then
    FUN_COUNT += 1
  end
end

local function dataFilePath(name)
  if noctalia.pluginDataDir == nil then
    return nil
  end
  local dir = noctalia.pluginDataDir()
  if type(dir) ~= "string" or dir == "" then
    return nil
  end
  return dir .. "/" .. name
end

local function loadFavorites()
  local favs = {}
  local path = dataFilePath("favorites.txt")
  if not path or noctalia.readFile == nil then
    return favs
  end
  local ok, raw = pcall(noctalia.readFile, path)
  if not ok or type(raw) ~= "string" then
    return favs
  end
  for line in raw:gmatch("[^\r\n]+") do
    local id = line:gsub("^%s+", ""):gsub("%s+$", "")
    if id ~= "" and runnersData.byId[id] ~= nil then
      favs[id] = true
    end
  end
  return favs
end

local favorites = loadFavorites()

local function favoriteCount()
  local count = 0
  for id, isFav in pairs(favorites) do
    if isFav and runnersData.byId[id] ~= nil then
      count += 1
    end
  end
  return count
end

local function saveFavorites()
  local path = dataFilePath("favorites.txt")
  if not path or noctalia.writeFile == nil then
    return
  end
  local ids = {}
  for id, isFav in pairs(favorites) do
    if isFav and runnersData.byId[id] ~= nil then
      table.insert(ids, id)
    end
  end
  table.sort(ids)
  pcall(noctalia.writeFile, path, table.concat(ids, "\n"))
end

local METRIC_LABELS = {
  cpu = "CPU",
  temp = "Temp",
  memory = "RAM",
  gpu = "GPU",
}

local snapshot = nil
local panelOpen = false
local searchQuery = ""
local activeFilter = "all" -- "all" | "favorites" | "animals" | "fun"
local searchResetKey = 0
local revealRunnerKey = nil

local previewRunnerId = nil
local previewFrameIndex = 1
local previewSleepZIndex = 1
local previewRainbowIndex = 1
local previewElapsedMs = 0

local render

local function toggleFavorite(runnerId)
  if runnersData.byId[runnerId] == nil then
    return
  end
  if favorites[runnerId] then
    favorites[runnerId] = nil
  else
    favorites[runnerId] = true
  end
  saveFavorites()
  render()
end

local function selectRunner(runnerId)
  if runnersData.byId[runnerId] == nil then
    return
  end
  noctalia.state.set("kumacat_selected_runner", runnerId)
end

local function selectMetric(metricKey)
  noctalia.state.set("kumacat_selected_metric", metricKey)
end

local function matchesFilter(runner)
  local isAnimal = hasTag(runner, "animal")
  local isFunOrColor = runner.kind == "color" or not isAnimal
  if activeFilter == "favorites" and not favorites[runner.id] then
    return false
  elseif activeFilter == "animals" and not isAnimal then
    return false
  elseif activeFilter == "fun" and not isFunOrColor then
    return false
  end

  local q = searchQuery:gsub("^%s+", ""):gsub("%s+$", ""):lower()
  if q == "" then
    return true
  end
  if runner.name:lower():find(q, 1, true) ~= nil or runner.id:lower():find(q, 1, true) ~= nil then
    return true
  end
  if runner.kind == "color" and ("color"):find(q, 1, true) ~= nil then
    return true
  end
  if type(runner.tags) == "table" then
    for _, tag in ipairs(runner.tags) do
      if tag:lower():find(q, 1, true) ~= nil then
        return true
      end
    end
  end
  return false
end

local function shuffleRunner()
  local pool = {}
  for _, runner in ipairs(runnersData.list) do
    if matchesFilter(runner) then
      table.insert(pool, runner)
    end
  end
  if #pool <= 1 then
    pool = runnersData.list
  end
  if #pool <= 1 then
    return
  end
  local currentId = snapshot and snapshot.runnerStyle or "classic-cat"
  local idx = math.random(1, #pool)
  if pool[idx].id == currentId then
    idx = (idx % #pool) + 1
  end
  local pickedId = pool[idx].id
  revealRunnerKey = "runner-" .. pickedId
  selectRunner(pickedId)
end

local function statCell(label, value, sub, isDriving, accentColor, metricKey, tooltip, onCellClick)
  return ui.column({
    key = "stat-" .. metricKey,
    flexGrow = 1,
    gap = 2,
    paddingV = 6,
    paddingH = 4,
    radius = 8,
    align = "center",
    fill = isDriving and "surface_container" or nil,
    border = isDriving and "outline_variant" or nil,
    borderWidth = isDriving and 1 or 0,
    tooltip = tooltip or `Click to drive runner with {label}`,
    onClick = onCellClick or function()
      selectMetric(metricKey)
    end,
  }, {
    ui.label({
      text = label,
      fontSize = 10,
      fontWeight = "medium",
      color = isDriving and accentColor or "on_surface_variant",
    }),
    ui.label({
      text = value,
      fontSize = 13,
      fontWeight = "bold",
      color = isDriving and accentColor or "on_surface",
    }),
    sub and ui.label({
      text = sub,
      fontSize = 10,
      color = "on_surface_variant",
    }) or nil,
  })
end

local function runnerTile(runner, isActive, accentColor)
  local isColor = runner.kind == "color"
  local tileFontSize = isColor and math.min(24, math.max(14, math.floor(72 / math.max(runner.aspect or 1, 1) + 0.5))) or 22
  local preview = ui.label({
    text = runner.frames[1] .. ZWSP,
    fontFamily = isColor and colorRunnerFont or runnerFont,
    baseline = "textFixedHeight",
    fontSize = tileFontSize,
    color = isColor and "#FFFFFF" or (isActive and "on_primary_container" or accentColor),
  })

  local labelRowChildren = {}
  if favorites[runner.id] then
    table.insert(
      labelRowChildren,
      ui.glyph({
        name = "star-filled",
        size = 9,
        color = isActive and "on_primary_container" or accentColor,
      })
    )
  end
  table.insert(
    labelRowChildren,
    ui.label({
      text = runner.name,
      fontSize = 10,
      fontWeight = isActive and "bold" or "medium",
      color = isActive and "on_primary_container" or "on_surface",
      maxLines = 1,
    })
  )

  return ui.column({
    key = "runner-" .. runner.id,
    flexGrow = 1,
    gap = 4,
    paddingV = 8,
    paddingH = 4,
    radius = 10,
    align = "center",
    fill = isActive and "primary_container" or "surface_container_low",
    border = isActive and "primary" or nil,
    borderWidth = isActive and 1.5 or 0,
    tooltip = runner.name,
    onClick = function()
      selectRunner(runner.id)
    end,
  }, {
    ui.row({ height = 28, align = "center", justify = "center" }, { preview }),
    ui.row({ gap = 3, align = "center", justify = "center" }, labelRowChildren),
  })
end

local function filterTab(id, label)
  local selected = activeFilter == id
  return ui.button({
    text = label,
    variant = selected and "primary" or "ghost",
    controlSize = "sm",
    flexGrow = 1,
    onClick = function()
      if activeFilter ~= id then
        activeFilter = id
        render()
      end
    end,
  })
end

local function buildGallery(activeId, accentColor)
  local filtered = {}
  local trimmedQuery = searchQuery:gsub("^%s+", ""):gsub("%s+$", "")
  for _, runner in ipairs(runnersData.list) do
    if matchesFilter(runner) then
      table.insert(filtered, runner)
    end
  end

  if activeFilter == "all" and trimmedQuery == "" then
    local favRows = {}
    local otherRows = {}
    for _, runner in ipairs(filtered) do
      if favorites[runner.id] then
        table.insert(favRows, runner)
      else
        table.insert(otherRows, runner)
      end
    end
    for _, runner in ipairs(otherRows) do
      table.insert(favRows, runner)
    end
    filtered = favRows
  end

  local gridBody
  if #filtered == 0 then
    if activeFilter == "favorites" and trimmedQuery == "" then
      gridBody = ui.column({ flexGrow = 1, gap = 8, padding = 16, align = "center", justify = "center" }, {
        ui.label({
          text = "No favorites pinned yet",
          fontSize = 12,
          color = "on_surface_variant",
        }),
        ui.button({
          text = "Show all",
          variant = "outline",
          controlSize = "sm",
          onClick = function()
            activeFilter = "all"
            render()
          end,
        }),
      })
    else
      gridBody = ui.column({ flexGrow = 1, gap = 8, padding = 16, align = "center", justify = "center" }, {
        ui.label({
          text = `No runners match "{searchQuery}"`,
          fontSize = 12,
          color = "on_surface_variant",
        }),
        ui.button({
          text = "Clear search",
          variant = "outline",
          controlSize = "sm",
          onClick = function()
            searchQuery = ""
            activeFilter = "all"
            searchResetKey += 1
            render()
          end,
        }),
      })
    end
  else
    local rows = {}
    local cols = 3
    local i = 1
    while i <= #filtered do
      local rowItems = {}
      for c = 0, cols - 1 do
        local runner = filtered[i + c]
        if runner then
          table.insert(rowItems, runnerTile(runner, runner.id == activeId, accentColor))
        else
          table.insert(rowItems, ui.spacer({ flexGrow = 1 }))
        end
      end
      table.insert(rows, ui.row({ gap = 6, align = "stretch" }, rowItems))
      i += cols
    end
    gridBody = ui.scroll({
      key = "kumacat-gallery-" .. activeFilter,
      revealKey = revealRunnerKey,
      flexGrow = 1,
      gap = 6,
      align = "stretch",
    }, rows)
  end

  local searchRowChildren = {
    ui.input({
      key = "runner-search-" .. tostring(searchResetKey),
      value = searchQuery,
      placeholder = `Search {#runnersData.list} runners...`,
      flexGrow = 1,
      controlSize = "sm",
      onChange = function(text)
        searchQuery = text or ""
        render()
      end,
    }),
  }
  if searchQuery ~= "" then
    table.insert(
      searchRowChildren,
      ui.button({
        glyph = "x",
        variant = "ghost",
        controlSize = "sm",
        tooltip = "Clear search",
        onClick = function()
          searchQuery = ""
          searchResetKey += 1
          render()
        end,
      })
    )
  end

  local favCount = favoriteCount()
  local favFilterSelected = activeFilter == "favorites"
  return ui.column({ gap = 8, align = "stretch", flexGrow = 1 }, {
    ui.row({ gap = 6, align = "center" }, searchRowChildren),
    -- Solid strip behind the tabs keeps unselected labels readable over glass panels and light wallpapers.
    ui.row({ gap = 4, padding = 4, radius = 10, fill = "surface_container_low", align = "center" }, {
      ui.button({
        glyph = favFilterSelected and "star-filled" or "star",
        text = favCount > 0 and tostring(favCount) or nil,
        variant = favFilterSelected and "primary" or "ghost",
        controlSize = "sm",
        tooltip = "Favorites",
        onClick = function()
          if activeFilter ~= "favorites" then
            activeFilter = "favorites"
            render()
          end
        end,
      }),
      filterTab("all", "All"),
      filterTab("animals", "Animals"),
      filterTab("fun", "Fun"),
    }),
    gridBody,
  })
end

render = function()
  if not panelOpen then
    return
  end

  local runnerStyle = snapshot and snapshot.runnerStyle or "classic-cat"
  local runner = runnersData.byId[runnerStyle] or runnersData.list[1]
  local isColor = snapshot and snapshot.isColor
  if isColor == nil then
    isColor = runner.kind == "color"
  end
  local imageAspect = snapshot and snapshot.imageAspect or (runner.aspect or 1)
  local color = snapshot and snapshot.color or "secondary"
  local colorMode = snapshot and snapshot.colorMode or "theme"
  local pace = snapshot and snapshot.pace or "sleep"
  local driveMetric = snapshot and snapshot.driveMetric or "cpu"
  local cpu = snapshot and snapshot.cpuPercent or 0
  local cpuTemp = snapshot and snapshot.cpuTemp
  local ramPct = snapshot and snapshot.ramPercent or 0
  local ramUsed = snapshot and snapshot.ramUsedGiB or 0
  local ramTotal = snapshot and snapshot.ramTotalGiB or 0
  local gpu = snapshot and snapshot.gpuPercent
  local gpuTemp = snapshot and snapshot.gpuTemp
  local sleepIndicator = snapshot and snapshot.sleepIndicator or "zzz"

  if runner.id ~= previewRunnerId then
    previewRunnerId = runner.id
    previewFrameIndex = 1
    previewSleepZIndex = 1
    previewElapsedMs = 0
  end

  local frameIdx = pace == "sleep" and 1 or (((previewFrameIndex - 1) % #runner.frames) + 1)
  local glyph = runner.frames[frameIdx]
  local sleepGlyph = (pace == "sleep" and sleepIndicator == "zzz" and #ZZZ_FRAMES > 0) and ZZZ_FRAMES[previewSleepZIndex] or nil
  local previewColor = colorMode == "rainbow" and RAINBOW_PALETTE[previewRainbowIndex] or color

  local paceWord = "Sleeping"
  if pace == "walk" then
    paceWord = "Walking"
  elseif pace == "sprint" then
    paceWord = "Sprinting"
  end
  local metricTag = METRIC_LABELS[driveMetric] or "CPU"
  local statusSubtitle = `{paceWord} · {metricTag}`

  local previewSize = math.min(30, math.max(16, math.floor(68 / math.max(imageAspect, 1) + 0.5)))
  local previewNode = ui.label({
    text = glyph .. ZWSP,
    fontFamily = isColor and colorRunnerFont or runnerFont,
    baseline = "textFixedHeight",
    fontSize = previewSize,
    color = isColor and "#FFFFFF" or previewColor,
  })

  local cpuDriving = driveMetric == "cpu" or driveMetric == "temp"
  local cpuLabel = driveMetric == "temp" and "CPU Temp" or "CPU"
  local cpuTooltip = driveMetric == "temp"
      and "Driving with CPU Temp (click for CPU usage)"
    or (cpuTemp ~= nil and "Click to drive with CPU (click again for Temp)" or "Click to drive runner with CPU")

  local statCells = {
    statCell(
      cpuLabel,
      `{cpu}%`,
      cpuTemp and `{math.floor(cpuTemp)}°C` or nil,
      cpuDriving,
      color,
      "cpu",
      cpuTooltip,
      function()
        if driveMetric == "cpu" and cpuTemp ~= nil then
          selectMetric("temp")
        else
          selectMetric("cpu")
        end
      end
    ),
    statCell(
      "RAM",
      `{ramPct}%`,
      ramTotal > 0 and string.format("%.1f/%.0fG", ramUsed, ramTotal) or nil,
      driveMetric == "memory",
      color,
      "memory"
    ),
  }
  if gpu ~= nil or gpuTemp ~= nil or driveMetric == "gpu" then
    table.insert(
      statCells,
      statCell(
        "GPU",
        gpu ~= nil and `{gpu}%` or "--",
        gpuTemp and `{math.floor(gpuTemp)}°C` or nil,
        driveMetric == "gpu",
        color,
        "gpu"
      )
    )
  end

  local previewGroup = { previewNode }
  if sleepGlyph ~= nil then
    table.insert(
      previewGroup,
      ui.label({
        text = sleepGlyph .. ZWSP,
        fontFamily = runnerFont,
        baseline = "textFixedHeight",
        fontSize = 26,
        color = "on_surface_variant",
      })
    )
  end

  local isFav = favorites[runnerStyle] == true
  local titleText = (snapshot and snapshot.runnerName) or runner.name or "KumaCat"
  local children = {
    ui.row({ align = "center", gap = 8 }, {
      ui.row({ align = "center", gap = 2 }, previewGroup),
      ui.column({ gap = 2, flexGrow = 1 }, {
        ui.label({ text = titleText, fontSize = 15, fontWeight = "bold", maxLines = 1 }),
        ui.label({
          text = statusSubtitle,
          fontSize = 11,
          maxLines = 1,
          color = pace == "sleep" and "on_surface_variant" or previewColor,
        }),
      }),
      ui.row({ gap = 2, align = "center" }, {
        ui.button({
          glyph = isFav and "star-filled" or "star",
          variant = "ghost",
          controlSize = "sm",
          tooltip = isFav and "Remove from favorites" or "Pin to favorites",
          onClick = function()
            toggleFavorite(runnerStyle)
          end,
        }),
        ui.button({
          glyph = "arrows-shuffle",
          variant = "ghost",
          controlSize = "sm",
          tooltip = "Random runner",
          onClick = shuffleRunner,
        }),
        ui.button({
          glyph = "settings",
          variant = "ghost",
          controlSize = "sm",
          tooltip = "Settings",
          onClick = function()
            noctalia.openSettings()
          end,
        }),
      }),
    }),

    ui.row({ gap = 4, padding = 4, radius = 10, fill = "surface_container_low", align = "center" }, statCells),

    buildGallery(runnerStyle, color),
  }

  panel.render(ui.column({ gap = 10, padding = 14, align = "stretch", flexGrow = 1 }, children))
end

noctalia.state.watch("kumacat", function(value)
  snapshot = value
  if panelOpen then
    render()
  end
end)

function onFrameTick(deltaMs)
  if not panelOpen then
    return
  end
  local dt = math.clamp(tonumber(deltaMs) or 16, 0, 250)
  local runnerStyle = snapshot and snapshot.runnerStyle or "classic-cat"
  local runner = runnersData.byId[runnerStyle] or runnersData.list[1]
  if runner.id ~= previewRunnerId then
    previewRunnerId = runner.id
    previewFrameIndex = 1
    previewSleepZIndex = 1
    previewElapsedMs = 0
    render()
    return
  end

  local pace = snapshot and snapshot.pace or "sleep"
  local sleepIndicator = snapshot and snapshot.sleepIndicator or "zzz"
  local colorMode = snapshot and snapshot.colorMode or "theme"

  if pace == "sleep" then
    if sleepIndicator == "zzz" and #ZZZ_FRAMES > 0 then
      previewElapsedMs += dt
      if previewElapsedMs >= SLEEP_ZZZ_TICK_MS then
        previewElapsedMs = previewElapsedMs % SLEEP_ZZZ_TICK_MS
        previewSleepZIndex = (previewSleepZIndex % #ZZZ_FRAMES) + 1
        render()
      end
    end
    return
  end

  local stepMs = math.max(16, tonumber(snapshot and snapshot.frameMs) or 200)
  previewElapsedMs += dt
  if previewElapsedMs >= stepMs then
    previewElapsedMs = previewElapsedMs % stepMs
    previewFrameIndex = (previewFrameIndex % #runner.frames) + 1
    if colorMode == "rainbow" and (previewFrameIndex % 2 == 1) then
      previewRainbowIndex = (previewRainbowIndex % #RAINBOW_PALETTE) + 1
    end
    render()
  end
end

function onOpen()
  panelOpen = true
  previewElapsedMs = 0
  previewFrameIndex = 1
  previewSleepZIndex = 1
  if noctalia.setGpuMonitoring ~= nil then
    noctalia.setGpuMonitoring(true)
  end
  snapshot = noctalia.state.get("kumacat")
  local activeId = snapshot and snapshot.runnerStyle or "classic-cat"
  previewRunnerId = activeId
  revealRunnerKey = "runner-" .. activeId
  noctalia.state.set("kumacat_panel_open", true)
  -- onFrameTick only fires after opting in (API 18); without this the header preview stays frozen.
  if panel.setNeedsFrameTick ~= nil then
    panel.setNeedsFrameTick(true)
  end
  render()
end

function onClose()
  panelOpen = false
  if panel.setNeedsFrameTick ~= nil then
    panel.setNeedsFrameTick(false)
  end
  noctalia.state.set("kumacat_panel_open", false)
  if noctalia.setGpuMonitoring ~= nil then
    noctalia.setGpuMonitoring(false)
  end
end
