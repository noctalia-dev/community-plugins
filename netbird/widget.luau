--!nonstrict
-- NetBird in the bar: the official logo shows the daemon state, next to the connected/total peers and a globe
-- while an exit node is in use. All data comes from service.luau through the shared state.

local common = require("./common.luau")

local tr = noctalia.tr
local send = common.sender("widget")
local snapshot = common.snapshot()

local function tooltip(state)
  local lines = { tr("title") .. ": " .. tr("status." .. state) }
  local function add(key, value)
    if (value or "") ~= "" then
      table.insert(lines, tr("tooltip." .. key) .. ": " .. value)
    end
  end
  if state == "error" then
    table.insert(lines, tostring(snapshot.error or "?"))
  elseif common.isUp(snapshot) then
    add("ip", snapshot.ip)
    add("name", snapshot.fqdn)
    add("peers", `{snapshot.connectedCount or 0}/{snapshot.totalCount or 0}`)
    add("exit", snapshot.exitNode)
  end
  for _, problem in ipairs(snapshot.health or {}) do
    table.insert(lines, "⚠ " .. problem)
  end
  table.insert(lines, tr(noctalia.getConfig("left_click") == "toggle" and "tooltip.hint_toggle" or "tooltip.hint_panel"))
  return table.concat(lines, "\n")
end

local function render()
  local state = snapshot.state or "disconnected"
  local connected = state == "connected"

  -- Opt-in: collapse the widget while everything is fine; it comes back when the VPN is down or needs attention.
  local hidden = connected and noctalia.getConfig("hide_when_healthy") == true
  barWidget.setVisible(not hidden)
  if hidden then
    return
  end

  local container = barWidget.isVertical() and ui.column or ui.row
  barWidget.render(container({ gap = 5, align = "center" }, {
    ui.image({ path = common.icon(state), width = 18, height = 18, fit = "contain" }),
    ui.label({
      text = `{snapshot.connectedCount or 0}/{snapshot.totalCount or 0}`,
      fontWeight = "bold",
      color = "on_surface",
      visible = connected and noctalia.getConfig("show_peers") ~= false,
    }),
    ui.glyph({ name = "world", size = 12, color = common.COLOR_OK, visible = connected and (snapshot.exitNode or "") ~= "" }),
    ui.glyph({ name = "lock", size = 12, color = "error", visible = state == "login" }),
    -- "connecting" is not a problem: lazy connections and reconnects pass through it
    ui.box({
      width = 7,
      height = 7,
      radius = 4,
      fill = "error",
      visible = noctalia.getConfig("flag_problem") == true and not common.isUp(snapshot),
    }),
  }))
  barWidget.setTooltip(tooltip(state))
end

noctalia.state.watch(common.STATE_KEY, function(value)
  if type(value) == "table" then
    snapshot = value
    render()
  end
end)

render()

function update()
  render()
end

-- Left click opens the panel (or toggles the VPN, see the `left_click` setting); right click does the other one.
local function primary(toggleFirst)
  if toggleFirst then
    send("toggle")
  else
    noctalia.togglePanel(common.PANEL_ID)
  end
end

function onClick()
  primary(noctalia.getConfig("left_click") == "toggle")
end

function onRightClick()
  primary(noctalia.getConfig("left_click") ~= "toggle")
end
