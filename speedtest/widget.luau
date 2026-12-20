--!nonstrict
-- Speed Test — bar [[widget]] with a 700 ms breathing pulse during tests and a live speed tooltip.

local PANEL_ID = "archguima/speedtest:panel"
local DOWN_COLOR = "#22d3ee"
local UP_COLOR = "#a78bfa"

local testStatus = "idle"
local downloadMbps = 0
local uploadMbps = 0
local pulseDim = false
local cmdSeq = 0

local function isRunning(): boolean
  return testStatus == "connecting" or testStatus == "ping"
    or testStatus == "download" or testStatus == "upload"
end

local function isTransferring(): boolean
  return testStatus == "download" or testStatus == "upload"
end

local function liveMbps(): number
  if testStatus == "download" then return downloadMbps end
  if testStatus == "upload" then return uploadMbps end
  return 0
end

local function fmtNumber(v: number): string
  if v < 10 then
    return string.format("%.1f", v)
  end
  return string.format("%.0f", v)
end

local function render()
  local running = isRunning()
  local glyphColor = "on_surface"
  if testStatus == "download" then
    glyphColor = DOWN_COLOR
  elseif testStatus == "upload" then
    glyphColor = UP_COLOR
  elseif running then
    glyphColor = "primary"
  end

  local container = barWidget.isVertical() and ui.column or ui.row
  barWidget.render(container({ align = "center", justify = "center" }, {
    ui.glyph({
      key = "gauge-icon",
      name = "gauge",
      size = 15,
      color = glyphColor,
      opacity = (running and pulseDim) and 0.35 or 1.0,
    }),
  }))

  if running and isTransferring() then
    barWidget.setTooltip(noctalia.tr("tooltip.running", { speed = fmtNumber(liveMbps()) .. " Mbps" }))
  elseif running then
    barWidget.setTooltip(noctalia.tr("tooltip.measuring"))
  else
    barWidget.setTooltip(noctalia.tr("tooltip.idle"))
  end
end

local function applySnapshot(snap: any)
  if type(snap) ~= "table" then return end
  testStatus = tostring(snap.testStatus or "idle")
  downloadMbps = tonumber(snap.downloadMbps) or 0
  uploadMbps = tonumber(snap.uploadMbps) or 0
  if isRunning() then
    noctalia.setUpdateInterval(700)
  else
    pulseDim = false
    noctalia.setUpdateInterval(5000)
  end
  render()
end

function update()
  if isRunning() then
    pulseDim = not pulseDim
    render()
  elseif pulseDim then
    pulseDim = false
    render()
  end
end

noctalia.state.watch("snapshot", function(snap)
  applySnapshot(snap)
end)

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onMiddleClick()
  cmdSeq += 1
  noctalia.state.set("command", { action = "toggle", _seq = cmdSeq })
end

applySnapshot(noctalia.state.get("snapshot"))
render()
