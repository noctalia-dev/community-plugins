--!nonstrict
-- OpenWrt DHCP Monitor - bar widget.
--
-- A thin indicator over the service's published "status":
--   muted   - not configured or no poll has completed yet
--   accent  - new devices were seen and have not been reviewed
--   red     - the last SSH poll failed
-- Left click opens the device panel; right click refreshes the router now.

local configuredGlyph = noctalia.getConfig("glyph")
if type(configuredGlyph) ~= "string" or configuredGlyph == "" then
  configuredGlyph = "router"
end

local status = nil

local function checkedTime(epoch)
  if type(epoch) ~= "number" then
    return ""
  end
  return noctalia.formatTime("%H:%M", epoch)
end

local function render()
  barWidget.setGlyph(configuredGlyph)

  if status == nil then
    barWidget.setText("")
    barWidget.setGlyphColor("on_surface_variant")
    barWidget.setTooltip(noctalia.tr("widget.tooltip.waiting"))
    return
  end

  if not status.configured then
    barWidget.setText("")
    barWidget.setGlyphColor("on_surface_variant")
    barWidget.setTooltip(noctalia.tr("widget.tooltip.unconfigured"))
    return
  end

  if not status.connected then
    barWidget.setText("")
    if type(status.error) == "string" and status.error ~= "" then
      barWidget.setGlyphColor("error")
      barWidget.setColor("error")
      barWidget.setTooltip(noctalia.tr("widget.tooltip.error", { error = status.error }))
    else
      barWidget.setGlyphColor("on_surface_variant")
      barWidget.setColor("on_surface")
      barWidget.setTooltip(noctalia.tr("widget.tooltip.checking"))
    end
    return
  end

  local unread = tonumber(status.unread) or 0
  if unread > 0 then
    barWidget.setText(tostring(unread))
    barWidget.setGlyphColor("primary")
    barWidget.setColor("primary")
    barWidget.setTooltip(noctalia.trp("widget.tooltip.new", unread))
    return
  end

  barWidget.setText("")
  barWidget.setGlyphColor("on_surface")
  barWidget.setColor("on_surface")
  barWidget.setTooltip(noctalia.trp("widget.tooltip.clients", tonumber(status.activeCount) or 0, {
    time = checkedTime(status.lastChecked),
  }))
end

function onClick()
  noctalia.togglePanel("kallisti5/openwrt-dhcp:devices")
end

function onRightClick()
  if status == nil or not status.configured then
    noctalia.openSettings()
    return
  end
  noctalia.state.set("command", { action = "refresh", nonce = noctalia.nowMs() })
end

status = noctalia.state.get("status")
noctalia.state.watch("status", function(value)
  status = value
  render()
end)
render()
