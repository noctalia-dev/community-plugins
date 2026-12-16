--!nonstrict
-- Tailscale bar widget — the [[widget]] entry.
--
-- State-colored glyph, plus (optionally) the online peer count and this
-- node's Tailscale IP. Left click opens the panel, right click toggles the
-- connection up/down.

local snapshot = nil
local cmdNonce = 0

local CITY_EMOJIS = {
  ["san francisco"] = "🌉",
  ["new york"] = "🗽",
  tokyo = "🗼",
}

local function locationBadge(exitNode)
  if not exitNode then
    return nil
  end
  local city = (exitNode.mullvadCity or ""):lower():gsub(",.*$", "")
  local emoji = CITY_EMOJIS[city]
  if emoji then
    return emoji
  end
  local countryCode = exitNode.mullvadCountryCode
  if countryCode and countryCode:match("^[A-Z][A-Z]$") then
    -- Regional indicators render as a country flag using Noctalia's emoji font.
    return utf8.char(0x1F1E6 + countryCode:byte(1) - 65, 0x1F1E6 + countryCode:byte(2) - 65)
  end
  return nil
end

-- Real Tailscale logo, shipped with the plugin: light fill for dark themes,
-- dark fill for light themes. Problem states add a small colored glyph overlay
-- since the image itself cannot be tinted.
local function logo(state, badge)
  local image = ui.image({
    path = noctalia.isDarkMode() and "icon.svg" or "icon-light.svg",
    width = 16,
    height = 16,
    fit = "contain",
    opacity = state == "running" and 1 or 0.45,
  })
  if not badge then
    return image
  end

  -- Pull the badge over the logo and align it with the bottom edge.
  return ui.row({ gap = -10, align = "end" }, {
    image,
    ui.label({ text = badge, fontSize = 11, maxLines = 1 }),
  })
end

local BADGES = {
  ["needs-login"] = { glyph = "lock-exclamation", color = "error" },
  ["error"] = { glyph = "alert-triangle", color = "error" },
  ["not-installed"] = { glyph = "x", color = "outline_variant" },
}

local COLORS = {
  ["running"] = "primary",
  ["stopped"] = "outline_variant",
  ["needs-login"] = "error",
  ["not-installed"] = "outline_variant",
  ["error"] = "error",
}

local function sendCmd(action)
  cmdNonce += 1
  noctalia.state.set("tn.cmd", noctalia.json.encode({ n = cmdNonce, action = action }))
end

local function stateOf()
  return snapshot and snapshot.state or "stopped"
end

local function render()
  local state = stateOf()

  local hidden = state == "not-installed" and noctalia.getConfig("hide_not_installed") == true
  barWidget.setVisible(not hidden)
  if hidden then
    return
  end

  local color = COLORS[state] or "outline_variant"
  local exitNode = state == "running" and snapshot.exitNode
  local children = { logo(state, locationBadge(exitNode)) }
  local badge = BADGES[state]
  if badge then
    table.insert(children, ui.glyph({ name = badge.glyph, size = 11, color = badge.color }))
  end

  if state == "running" and snapshot and not barWidget.isVertical() then
    if noctalia.getConfig("show_count") ~= false then
      table.insert(children, ui.label({
        text = `{snapshot.online}/{snapshot.total}`,
        fontWeight = "bold",
        color = color,
      }))
    end
    if noctalia.getConfig("show_ip") == true and snapshot.self.ip ~= "" then
      table.insert(children, ui.label({ text = snapshot.self.ip, color = "on_surface/0.7" }))
    end
  end

  local container = barWidget.isVertical() and ui.column or ui.row
  barWidget.render(container({ gap = 5, align = "center" }, children))

  local rows = { { key = noctalia.tr("tooltip.state"), value = noctalia.tr(`state.{state}`) } }
  if snapshot and state == "running" then
    table.insert(rows, { key = noctalia.tr("tooltip.self"), value = `{snapshot.self.name} ({snapshot.self.ip})` })
    table.insert(rows, { key = noctalia.tr("tooltip.online"), value = `{snapshot.online}/{snapshot.total}` })
    if snapshot.exitNode then
      table.insert(rows, { key = noctalia.tr("tooltip.exit-node"), value = snapshot.exitNode.name })
    end
  end
  barWidget.setTooltip(rows)
end

noctalia.state.watch("tn.snapshot", function(encoded)
  snapshot = encoded and noctalia.json.decode(encoded) or nil
  render()
end)

function update()
  noctalia.setUpdateInterval(2000)
  render()
end

function onClick()
  noctalia.togglePanel("rylos/tailnet:panel")
end

function onRightClick()
  local state = stateOf()
  if state == "running" then
    sendCmd("down")
  elseif state == "stopped" then
    sendCmd("up")
  end
end

function onIpc(event)
  if event == "refresh" then
    sendCmd("refresh")
  end
end
