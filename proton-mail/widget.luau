--!nonstrict
-- Proton Mail — bar widget: icon, unread badge, and status indicator.

local PLUGIN_ID = "modernbyte/proton-mail"
local snapshot = {
  status = "missing",
  unreadCount = 0,
  messages = {},
}
local command_seq = 0

local function send_command(op)
  command_seq += 1
  noctalia.state.set("proton-mail:command", {
    op = op,
    seq = tostring(os.time()) .. "-widget-" .. tostring(command_seq),
  })
end

local function unread_count()
  return math.max(0, math.floor(tonumber(snapshot.unreadCount) or 0))
end

local function tooltip_text()
  local status = snapshot.status
  local unread = unread_count()
  if status == "online" or status == "stale" then
    if unread > 0 then
      return noctalia.tr("widget.unread", { count = unread })
    end
    return noctalia.tr("widget.no_unread")
  end
  if status == "auth_required" then
    return noctalia.tr("widget.auth_required")
  end
  if status == "service_unavailable" then
    return noctalia.tr("widget.service_unavailable")
  end
  if status == "missing" then
    return noctalia.tr("widget.missing")
  end
  return noctalia.tr("widget.offline")
end

local function render()
  local unread = unread_count()
  local status = snapshot.status
  local live = status == "online" or status == "stale"
  local glyph_color = live and "on_surface" or "on_surface_variant"
  local children = {
    ui.glyph({
      name = noctalia.getConfig("glyph") or "mail",
      size = 15,
      color = glyph_color,
    }),
  }

  if unread > 0 then
    table.insert(children, ui.row({
      fill = live and "primary" or "warning",
      radius = 8,
      paddingH = 5,
      paddingV = 1,
      align = "center",
      justify = "center",
    }, {
      ui.label({
        text = unread > 99 and "99+" or tostring(unread),
        fontSize = 10,
        fontWeight = "bold",
        color = "on_primary",
      }),
    }))
  elseif status ~= "online" then
    local dot_color = "outline_variant"
    if status == "stale" or status == "auth_required" then
      dot_color = "warning"
    elseif status == "missing" or status == "service_unavailable" then
      dot_color = "error"
    end
    table.insert(children, ui.box({
      width = 6,
      height = 6,
      radius = 3,
      fill = dot_color,
    }))
  end

  local container = barWidget.isVertical() and ui.column or ui.row
  barWidget.render(container({ gap = 4, align = "center" }, children))
  barWidget.setTooltip(tooltip_text())
end

noctalia.state.watch("proton-mail:snapshot", function(value)
  if type(value) == "table" then
    snapshot = value
    render()
  end
end)

function update()
  noctalia.setUpdateInterval(5000)
end

function onConfigChanged()
  render()
end

function onClick()
  noctalia.togglePanel(PLUGIN_ID .. ":inbox")
end

function onRightClick()
  send_command("compose")
end

local current = noctalia.state.get("proton-mail:snapshot")
if type(current) == "table" then
  snapshot = current
end
render()
