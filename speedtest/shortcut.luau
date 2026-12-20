--!nonstrict
-- Speed Test — control-center [[shortcut]] tile.

local PANEL_ID = "archguima/speedtest:panel"
local testStatus = "idle"
local downloadMbps = 0
local uploadMbps = 0

local function isRunning(): boolean
  return testStatus == "connecting" or testStatus == "ping"
    or testStatus == "download" or testStatus == "upload"
end

local function fmtNumber(v: number): string
  if v < 10 then
    return string.format("%.1f", v)
  end
  return string.format("%.0f", v)
end

local function apply()
  local running = isRunning()
  if testStatus == "download" and downloadMbps > 0 then
    shortcut.setLabel("↓ " .. fmtNumber(downloadMbps) .. " Mbps")
  elseif testStatus == "upload" and uploadMbps > 0 then
    shortcut.setLabel("↑ " .. fmtNumber(uploadMbps) .. " Mbps")
  elseif running then
    shortcut.setLabel(noctalia.tr("shortcut.measuring"))
  else
    shortcut.setLabel(noctalia.tr("shortcut.label"))
  end
  shortcut.setIcon("gauge", "gauge")
  shortcut.setActive(running)
end

local function applySnapshot(snap: any)
  if type(snap) ~= "table" then return end
  testStatus = tostring(snap.testStatus or "idle")
  downloadMbps = tonumber(snap.downloadMbps) or 0
  uploadMbps = tonumber(snap.uploadMbps) or 0
  apply()
end

noctalia.state.watch("snapshot", function(snap)
  applySnapshot(snap)
end)

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

applySnapshot(noctalia.state.get("snapshot"))
apply()
