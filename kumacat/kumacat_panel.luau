--!nonstrict
-- KumaCat HUD panel: minimal companion header, compact telemetry strip, and
-- visual 43-runner gallery picker.

local runnersData = require("./runners_data.luau")
local runnerFont = noctalia.loadFont("fonts/kumacat-v2.ttf")

local snapshot = nil

local function selectRunner(runnerId)
  if runnersData.byId[runnerId] == nil then
    return
  end
  noctalia.state.set("kumacat_selected_runner", runnerId)
end

local function statCell(label, value, sub, isDriving, accentColor)
  return ui.column({ flexGrow = 1, gap = 2, align = "center" }, {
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
      width = math.min(60, math.max(24, math.floor(h * (runner.aspect or 1) + 0.5))),
      height = h,
      fit = "contain",
    })
  else
    preview = ui.label({
      text = runner.frames[1],
      fontFamily = runnerFont,
      baseline = "inkCentered",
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

local function buildGallery(activeId, accentColor)
  local rows = {}
  local cols = 3
  local list = runnersData.list
  local i = 1
  while i <= #list do
    local rowItems = {}
    for c = 0, cols - 1 do
      local runner = list[i + c]
      if runner then
        table.insert(rowItems, runnerTile(runner, runner.id == activeId, accentColor))
      else
        table.insert(rowItems, ui.spacer({ flexGrow = 1 }))
      end
    end
    table.insert(rows, ui.row({ gap = 6, align = "stretch" }, rowItems))
    i += cols
  end

  return ui.column({ gap = 8, align = "stretch", flexGrow = 1 }, {
    ui.row({ align = "center" }, {
      ui.label({ text = "Runners", fontSize = 12, fontWeight = "bold" }),
      ui.spacer({ flexGrow = 1 }),
      ui.label({ text = `{#list} available`, fontSize = 11, color = "on_surface_variant" }),
    }),
    ui.scroll({ key = "kumacat-gallery", flexGrow = 1, gap = 6, align = "stretch" }, rows),
  })
end

local function render()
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
  local gpu = snapshot and snapshot.gpuPercent or 0
  local gpuTemp = snapshot and snapshot.gpuTemp

  local paceWord = "Sleeping"
  if pace == "walk" then
    paceWord = "Walking"
  elseif pace == "sprint" then
    paceWord = "Sprinting"
  end

  local statusLine = paceWord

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
      text = glyph,
      fontFamily = runnerFont,
      baseline = "inkCentered",
      fontSize = 32,
      color = color,
    })
  end

  local statCells = {
    statCell("CPU", `{cpu}%`, cpuTemp and `{math.floor(cpuTemp)}°C` or nil, driveMetric == "cpu" or driveMetric == "temp", color),
    statCell(
      "RAM",
      `{ramPct}%`,
      ramTotal > 0 and string.format("%.1f/%.0fG", ramUsed, ramTotal) or nil,
      driveMetric == "memory",
      color
    ),
  }
  if gpu > 0 or gpuTemp ~= nil then
    table.insert(
      statCells,
      statCell("GPU", `{gpu}%`, gpuTemp and `{math.floor(gpuTemp)}°C` or nil, driveMetric == "gpu", color)
    )
  end

  local titleText = (snapshot and snapshot.runnerName) or runner.name or "KumaCat"
  local children = {
    ui.row({ align = "center", gap = 12 }, {
      previewNode,
      ui.column({ gap = 2, flexGrow = 1 }, {
        ui.label({ text = titleText, fontSize = 15, fontWeight = "bold", maxLines = 1, ellipsize = true }),
        ui.label({
          text = statusLine,
          fontSize = 11,
          color = pace == "sleep" and "on_surface_variant" or color,
        }),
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

    ui.row({ gap = 6, paddingV = 8, paddingH = 6, radius = 10, fill = "surface_container_low", align = "center" }, statCells),

    buildGallery(runnerStyle, color),
  }

  panel.render(ui.column({ gap = 12, padding = 14, align = "stretch", flexGrow = 1 }, children))
end

noctalia.state.watch("kumacat", function(value)
  snapshot = value
  render()
end)

function onOpen()
  if noctalia.setGpuMonitoring ~= nil then
    noctalia.setGpuMonitoring(true)
  end
  snapshot = noctalia.state.get("kumacat")
  render()
end

function onClose()
  if noctalia.setGpuMonitoring ~= nil then
    noctalia.setGpuMonitoring(false)
  end
end
