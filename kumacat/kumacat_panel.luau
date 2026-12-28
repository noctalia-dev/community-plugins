--!nonstrict
-- KumaCat HUD panel: minimal companion header with shuffle, clickable
-- telemetry strip, and searchable/filterable 53-runner gallery.

local runnersData = require("./runners_data.luau")
local runnerFont = noctalia.loadFont("fonts/kumacat-v5.ttf")
local ZWSP = "\u{200B}"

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
  if runner.kind == "sprite" or not isAnimal then
    FUN_COUNT += 1
  end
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
local activeFilter = "all" -- "all" | "animals" | "fun"
local searchResetKey = 0
local revealRunnerKey = nil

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
  local isFunOrColor = runner.kind == "sprite" or not isAnimal
  if activeFilter == "animals" and not isAnimal then
    return false
  elseif activeFilter == "fun" and not isFunOrColor then
    return false
  end

  local q = searchQuery:gsub("^%s+", ""):gsub("%s+$", ""):lower()
  if q == "" then
    return true
  end
  return runner.name:lower():find(q, 1, true) ~= nil or runner.id:lower():find(q, 1, true) ~= nil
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
  local preview
  if runner.kind == "sprite" then
    local h = 24
    preview = ui.image({
      path = runner.frames[1],
      width = math.min(72, math.max(24, math.floor(h * (runner.aspect or 1) + 0.5))),
      height = h,
      fit = "contain",
    })
  else
    preview = ui.label({
      text = runner.frames[1] .. ZWSP,
      fontFamily = runnerFont,
      baseline = "textFixedHeight",
      fontSize = 22,
      color = isActive and "on_primary_container" or accentColor,
    })
  end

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
    ui.label({
      text = runner.name,
      fontSize = 10,
      fontWeight = isActive and "bold" or "medium",
      color = isActive and "on_primary_container" or "on_surface",
      maxLines = 1,
      ellipsize = true,
    }),
  })
end

local render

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
  for _, runner in ipairs(runnersData.list) do
    if matchesFilter(runner) then
      table.insert(filtered, runner)
    end
  end

  local gridBody
  if #filtered == 0 then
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
      placeholder = "Search runners...",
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

  return ui.column({ gap = 8, align = "stretch", flexGrow = 1 }, {
    ui.row({ gap = 6, align = "center" }, searchRowChildren),
    ui.row({ gap = 4, align = "center" }, {
      filterTab("all", `All ({#runnersData.list})`),
      filterTab("animals", `Animals ({ANIMAL_COUNT})`),
      filterTab("fun", `Fun & Color ({FUN_COUNT})`),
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
  local glyph = snapshot and snapshot.glyph or (runner.kind == "font" and runner.frames[1] or nil)
  local imagePath = snapshot and snapshot.imagePath or (runner.kind == "sprite" and runner.frames[1] or nil)
  local imageAspect = snapshot and snapshot.imageAspect or (runner.aspect or 1)
  local color = snapshot and snapshot.color or "secondary"
  local pace = snapshot and snapshot.pace or "sleep"
  local driveMetric = snapshot and snapshot.driveMetric or "cpu"
  local cpu = snapshot and snapshot.cpuPercent or 0
  local cpuTemp = snapshot and snapshot.cpuTemp
  local ramPct = snapshot and snapshot.ramPercent or 0
  local ramUsed = snapshot and snapshot.ramUsedGiB or 0
  local ramTotal = snapshot and snapshot.ramTotalGiB or 0
  local gpu = snapshot and snapshot.gpuPercent
  local gpuTemp = snapshot and snapshot.gpuTemp

  local sleepGlyph = snapshot and snapshot.sleepGlyph
  local paceWord = "Sleeping"
  if pace == "walk" then
    paceWord = "Walking"
  elseif pace == "sprint" then
    paceWord = "Sprinting"
  end
  local metricTag = METRIC_LABELS[driveMetric] or "CPU"
  local statusSubtitle = `{paceWord} · {metricTag}`

  local previewNode
  if imagePath then
    local h = 34
    previewNode = ui.image({
      path = imagePath,
      width = math.min(84, math.max(34, math.floor(h * imageAspect + 0.5))),
      height = h,
      fit = "contain",
    })
  else
    previewNode = ui.label({
      text = glyph .. ZWSP,
      fontFamily = runnerFont,
      baseline = "textFixedHeight",
      fontSize = 32,
      color = color,
    })
  end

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

  local titleText = (snapshot and snapshot.runnerName) or runner.name or "KumaCat"
  local children = {
    ui.row({ align = "center", gap = 12 }, {
      ui.row({ align = "center", gap = 2 }, previewGroup),
      ui.column({ gap = 2, flexGrow = 1 }, {
        ui.label({ text = titleText, fontSize = 15, fontWeight = "bold", maxLines = 1, ellipsize = true }),
        ui.label({
          text = statusSubtitle,
          fontSize = 11,
          color = pace == "sleep" and "on_surface_variant" or color,
        }),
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

function onOpen()
  panelOpen = true
  if noctalia.setGpuMonitoring ~= nil then
    noctalia.setGpuMonitoring(true)
  end
  snapshot = noctalia.state.get("kumacat")
  local activeId = snapshot and snapshot.runnerStyle or "classic-cat"
  revealRunnerKey = "runner-" .. activeId
  noctalia.state.set("kumacat_panel_open", true)
  render()
end

function onClose()
  panelOpen = false
  noctalia.state.set("kumacat_panel_open", false)
  if noctalia.setGpuMonitoring ~= nil then
    noctalia.setGpuMonitoring(false)
  end
end
