--!nonstrict
-- Pangolin bar widget: horizontal and vertical pill with peer count, status dot, and rich tooltip.

local PANEL_ID = "bovf/pangolin:panel"
local STATE_KEY = "pangolin.snapshot"
local COMMAND_KEY = "pangolin.cmd"

local snapshot = noctalia.state.get(STATE_KEY) or {
  installed = false,
  available = false,
  loading = true,
  connected = false,
  loggedIn = false,
  isDesktopAgent = false,
  orgId = "",
  ipv4 = "",
  onlineCount = 0,
  peerCount = 0,
  aliasCount = 0,
  error = "",
}

local requestId = 0

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function buildTooltipRows()
  if not snapshot.installed then
    return {
      { key = tr("tooltip.status"), value = tr("tooltip.missing") },
    }
  end

  local statusText
  if snapshot.loading and not snapshot.available then
    statusText = tr("tooltip.loading")
  elseif snapshot.connected then
    statusText = tr("tooltip.connected")
    if snapshot.isDesktopAgent then
      statusText = `{statusText} · {tr("tooltip.agent_desktop")}`
    end
  elseif not snapshot.loggedIn then
    statusText = tr("tooltip.logged_out")
  else
    statusText = tr("tooltip.disconnected")
  end

  local rows = {
    { key = tr("tooltip.status"), value = statusText },
  }

  local orgId = tostring(snapshot.orgId or "")
  if orgId ~= "" then
    table.insert(rows, { key = tr("tooltip.organization"), value = orgId })
  end

  local ipv4 = tostring(snapshot.ipv4 or "")
  if ipv4 ~= "" then
    table.insert(rows, { key = tr("tooltip.tunnel_ip"), value = ipv4 })
  end

  local online = tonumber(snapshot.onlineCount) or 0
  local total = tonumber(snapshot.peerCount) or 0
  if snapshot.connected or total > 0 then
    table.insert(rows, { key = tr("tooltip.peers"), value = `{online}/{total}` })
  end

  local aliasCount = tonumber(snapshot.aliasCount) or 0
  if snapshot.loggedIn or aliasCount > 0 then
    table.insert(rows, { key = tr("tooltip.resources"), value = tostring(aliasCount) })
  end

  return rows
end

local function render()
  local installed = snapshot.installed == true
  local available = snapshot.available == true
  local connected = snapshot.connected == true
  local hasError = type(snapshot.error) == "string" and snapshot.error ~= ""
  local online = tonumber(snapshot.onlineCount) or 0
  local total = tonumber(snapshot.peerCount) or 0

  local showCounts = noctalia.getConfig("show_counts") ~= false
  local hideWhenHealthy = noctalia.getConfig("hide_when_healthy") == true
  local flagProblem = noctalia.getConfig("flag_problem") == true

  local healthy = installed and connected and not hasError
  if hideWhenHealthy and healthy then
    barWidget.setVisible(false)
    return
  end
  barWidget.setVisible(true)

  local isProblem = flagProblem and (not installed or not connected or hasError)
  local dotColor
  if connected and not isProblem then
    dotColor = "primary"
  elseif isProblem then
    dotColor = "error"
  else
    dotColor = "on_surface_variant"
  end

  local children = {
    ui.image({
      path = noctalia.isDarkMode() and "icons/pangolin-dark.svg" or "icons/pangolin-light.svg",
      width = 16,
      height = 16,
      fit = "contain",
      opacity = connected and 1 or 0.7,
    }),
  }

  if showCounts and available then
    table.insert(children, ui.label({
      text = `{online}/{total}`,
      fontWeight = "bold",
      color = connected and "on_surface" or "on_surface_variant",
    }))
  end

  table.insert(children, ui.box({
    width = 7,
    height = 7,
    radius = 4,
    fill = dotColor,
  }))

  local container = barWidget.isVertical() and ui.column or ui.row
  barWidget.render(container({ gap = 5, align = "center" }, children))
  barWidget.setTooltip(buildTooltipRows())
end

noctalia.state.watch(STATE_KEY, function(value)
  if type(value) == "table" then
    snapshot = value
    render()
  end
end)

noctalia.setUpdateInterval(8000)
render()

function update()
  render()
end

function onConfigChanged()
  render()
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
  requestId += 1
  noctalia.state.set(COMMAND_KEY, { action = "refresh", requestId = `widget-{requestId}` })
  noctalia.notify(tr("title"), tr("widget.refresh_requested"))
end
