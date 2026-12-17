--!nonstrict
-- Hyprlaunch bar widget: shows default workflow or live run progress.
-- Left-click opens the workflow manager panel; right-click runs or cancels.

local Store = require("./lib/store.luau")

local PANEL_ID = "lehkost16/hyprlaunch:manager"
local cachedConfig, configError = Store.loadConfig()
local lastStatus: any = noctalia.state.get("run_status")

local function render()
  local isVertical = barWidget.isVertical()
  local showLabel = noctalia.getConfig("show_label") ~= false
  if configError ~= nil or not cachedConfig then
    local children = {
      ui.glyph({
        name = "alert-triangle",
        size = 15,
        color = "error",
      }),
    }
    if not isVertical and showLabel then
      table.insert(
        children,
        ui.label({
          text = noctalia.tr("bar.config_error"),
          fontSize = 12,
          fontWeight = "medium",
          color = "error",
          maxWidth = 140,
        })
      )
    end
    local container = isVertical and ui.column or ui.row
    barWidget.render(container({
      gap = 6,
      align = "center",
      paddingH = isVertical and 0 or 4,
    }, children))
    barWidget.setTooltip({
      { key = noctalia.tr("bar.tooltip_status"), value = configError or noctalia.tr("bar.config_error") },
      { key = "", value = noctalia.tr("bar.tooltip_hint") },
    })
    return
  end

  local activeName = cachedConfig.active_workflow or "default"
  local activeWf = cachedConfig.workflows and cachedConfig.workflows[activeName]
  local stepCount = activeWf and activeWf.steps and #activeWf.steps or 0

  local isRunning = lastStatus and lastStatus.run_state == "running"
  local hasErrors = lastStatus and lastStatus.run_state == "completed_with_errors"
  local isDone = lastStatus and lastStatus.run_state == "completed"

  local glyphName = "rocket"
  local glyphColor = "primary"
  local labelText = activeName
  local statusText = noctalia.tr("bar.idle")

  if isRunning then
    glyphName = "player-play"
    glyphColor = "primary"
    labelText = string.format("%d/%d %s", lastStatus.current_step or 0, lastStatus.total_steps or 0, lastStatus.workflow_name or activeName)
    statusText = noctalia.tr("bar.running") .. " (" .. tostring(lastStatus.step_description or "") .. ")"
  elseif hasErrors then
    glyphName = "alert-triangle"
    glyphColor = "error"
    statusText = noctalia.tr("bar.errors")
  elseif isDone then
    statusText = noctalia.tr("bar.done")
  end

  local children = {
    ui.glyph({
      name = glyphName,
      size = 15,
      color = glyphColor,
    }),
  }

  if not isVertical and showLabel then
    table.insert(
      children,
      ui.label({
        text = labelText,
        fontSize = 12,
        fontWeight = isRunning and "bold" or "medium",
        color = isRunning and "primary" or "on_surface",
        maxWidth = 140,
      })
    )
  end

  local container = isVertical and ui.column or ui.row
  barWidget.render(container({
    gap = 6,
    align = "center",
    paddingH = isVertical and 0 or 4,
  }, children))

  barWidget.setTooltip({
    { key = noctalia.tr("bar.tooltip_active"), value = activeName },
    { key = noctalia.tr("bar.tooltip_steps"), value = tostring(stepCount) },
    { key = noctalia.tr("bar.tooltip_status"), value = statusText },
    { key = "", value = noctalia.tr("bar.tooltip_hint") },
  })
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
  if lastStatus and lastStatus.run_state == "running" then
    noctalia.state.set("run_request", { action = "cancel", ts = noctalia.nowMs() })
  elseif configError ~= nil or not cachedConfig then
    noctalia.notifyError("Hyprlaunch", configError or "Failed to load Hyprlaunch config")
  else
    noctalia.state.set("run_request", { action = "run", workflow = cachedConfig.active_workflow, ts = noctalia.nowMs() })
  end
end

noctalia.state.watch("run_status", function(status)
  lastStatus = status
  render()
end)

noctalia.state.watch("config_rev", function(_)
  cachedConfig, configError = Store.loadConfig()
  render()
end)

function update()
  render()
end

noctalia.setUpdateInterval(15000)
render()
