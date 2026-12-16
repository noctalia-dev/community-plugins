--!nonstrict
-- NetBird manager panel: status, peers, exit nodes / networks and client settings.
-- A view of the service snapshot; every action is a command for service.luau.

local common = require("./common.luau")

local FEEDBACK_SEC = 6 -- how long an action result stays under the tabs

-- Same keys as TOGGLES in service.luau, in display order.
local TOGGLE_ORDER = { "block_inbound", "dns", "client_routes", "server_routes", "block_lan", "ssh_server", "ipv6", "rosenpass", "auto_connect" }

local TABS = { "status", "peers", "networks", "settings" }

local tr = noctalia.tr
local lower = common.lower
local send = common.sender("panel")

local snapshot = common.snapshot()
local tab = "status"
local expandedPeer = ""
local filterText = ""
local filterKey = 0
local feedback = ""
local feedbackError = false
local feedbackNeutral = false
local feedbackAt = 0
local dirty = true

local render

-- ── Formatting ───────────────────────────────────────────────

local function orDash(value)
  value = tostring(value or "")
  return value ~= "" and value or "—"
end

local function formatBytes(n)
  n = tonumber(n) or 0
  for _, unit in ipairs({ { 1e9, "G" }, { 1e6, "M" }, { 1e3, "K" } }) do
    if n >= unit[1] then
      return string.format("%.1f%s", n / unit[1], unit[2])
    end
  end
  return tostring(math.floor(n))
end

local function formatLatency(ms)
  ms = tonumber(ms) or 0
  return ms > 0 and string.format("%.0f ms", ms) or ""
end

local function stateColor(state)
  if state == "connected" then
    return common.COLOR_OK
  elseif state == "error" or state == "login" then
    return "error"
  end
  return "on_surface_variant"
end

local function peerColor(peer)
  if peer.connected then
    return common.COLOR_OK
  end
  return peer.status == "Connecting" and "tertiary" or "on_surface_variant/0.45"
end

-- Space-separated terms must all match; a leading "!" excludes.
local function matchesFilter(...)
  local query = common.trim(filterText)
  if query == "" then
    return true
  end
  local haystack = lower(table.concat({ ... }, " "))
  for raw in query:gmatch("%S+") do
    local negate = raw:sub(1, 1) == "!"
    local term = lower(negate and raw:sub(2) or raw)
    if term ~= "" and (haystack:find(term, 1, true) ~= nil) == negate then
      return false
    end
  end
  return true
end

-- ── Building blocks ──────────────────────────────────────────

local function busy()
  return snapshot.busy == true
end

local function smallButton(props)
  props.controlSize = props.controlSize or "sm"
  props.variant = props.variant or "ghost"
  return ui.button(props)
end

local function copyButton(text, key)
  return smallButton({
    key = key,
    glyph = "copy",
    tooltip = tr("actions.copy"),
    visible = (text or "") ~= "",
    onClick = function()
      send("copy", { text = text })
    end,
  })
end

local function dot(color, size)
  size = size or 8
  return ui.box({ width = size, height = size, radius = size / 2, fill = color })
end

local function caption(text, key)
  return ui.label({ key = key, text = text, fontSize = 11, fontWeight = "semibold", color = "on_surface_variant" })
end

-- A rounded group of rows with an optional title.
local function card(key, title, children)
  local body = {}
  if title then
    table.insert(body, caption(title))
  end
  for _, child in ipairs(children) do
    table.insert(body, child)
  end
  return ui.column({ key = key, gap = 6, padding = 12, fill = "surface_container/0.45", radius = 12, align = "stretch" }, body)
end

-- "Key   value  [copy]" line of an info card.
local function infoRow(key, label, value, opts)
  opts = opts or {}
  return ui.row({ key = key, gap = 8, align = "center", minHeight = 26, visible = opts.visible ~= false }, {
    -- a fixed-width row, not label.width (ignored inside a row), keeps the values in one column
    ui.row({ width = 110 }, {
      ui.label({ text = label, fontSize = 12, color = "on_surface_variant", maxLines = 1 }),
    }),
    ui.label({ text = orDash(value), flexGrow = 1, maxLines = 2, color = opts.color or "on_surface" }),
    copyButton(opts.copy and value or "", key .. "-copy"),
  })
end

local function emptyState(glyph, message)
  return ui.column({ key = "empty-" .. tab, align = "center", justify = "center", padding = 28, gap = 8, flexGrow = 1 }, {
    ui.glyph({ name = glyph, size = 34, color = "on_surface_variant/0.6" }),
    ui.label({ text = message, color = "on_surface_variant", textAlign = "center", maxLines = 3 }),
  })
end

-- ── Status tab ───────────────────────────────────────────────

local function statusTab()
  local items = {}
  -- management/signal are only reported while the client tries to be connected (like the health warnings)
  local up = common.isUp(snapshot)
  local okText = function(ok)
    return up and tr(ok and "status_tab.ok" or "status_tab.down") or ""
  end
  local okColor = function(ok)
    return (ok or not up) and "on_surface" or "error"
  end

  table.insert(items, card("device", tr("status_tab.device"), {
    infoRow("name", tr("status_tab.name"), snapshot.fqdn, { copy = true }),
    infoRow("ip", tr("status_tab.ipv4"), snapshot.ip, { copy = true }),
    infoRow("ipv6", tr("status_tab.ipv6"), snapshot.ipv6, { copy = true, visible = (snapshot.ipv6 or "") ~= "" }),
    infoRow("profile", tr("status_tab.profile"), snapshot.profile, { visible = (snapshot.profile or "") ~= "" }),
  }))

  table.insert(items, card("connection", tr("status_tab.connection"), {
    infoRow("peers", tr("status_tab.peers"), tr("status_tab.peers_value", { online = snapshot.connectedCount or 0, total = snapshot.totalCount or 0 })),
    infoRow("exit", tr("status_tab.exit"), (snapshot.exitNode or "") ~= "" and snapshot.exitNode or tr("status_tab.none")),
    infoRow("management", tr("status_tab.management"), okText(snapshot.managementOk), { color = okColor(snapshot.managementOk) }),
    infoRow("signal", tr("status_tab.signal"), okText(snapshot.signalOk), { color = okColor(snapshot.signalOk) }),
    infoRow("relays", tr("status_tab.relays"), `{snapshot.relaysAvailable or 0}/{snapshot.relaysTotal or 0}`),
  }))

  local client = {
    infoRow("ssh", tr("status_tab.ssh"), tr("status_tab.ssh_value", {
      state = tr(snapshot.sshEnabled and "status_tab.on" or "status_tab.off"),
      sessions = snapshot.sshSessions or 0,
    })),
    infoRow("version", tr("status_tab.version"), snapshot.version),
  }
  if (snapshot.port or 0) > 0 then
    table.insert(client, 1, infoRow("iface", tr("status_tab.interface"), tr("status_tab.interface_value", {
      name = orDash(snapshot.interfaceName),
      kind = snapshot.kernel and "kernel" or "userspace",
      port = snapshot.port,
    })))
  end
  if (snapshot.newVersion or "") ~= "" then
    table.insert(client, infoRow("update", tr("status_tab.update"), snapshot.newVersion, { color = "primary" }))
  end
  table.insert(items, card("client", tr("status_tab.client"), client))

  local problems = {}
  for index, text in ipairs(snapshot.health or {}) do
    table.insert(problems, { key = "health-" .. index, text = text })
  end
  for index, event in ipairs(snapshot.events or {}) do
    table.insert(problems, { key = "event-" .. index, text = `{event.severity}: {event.message}` })
  end
  if #problems > 0 then
    local rows = {}
    for _, problem in ipairs(problems) do
      table.insert(rows, ui.row({ key = problem.key, gap = 8, align = "center" }, {
        ui.glyph({ name = "alert-triangle", size = 14, color = "error" }),
        ui.label({ text = problem.text, flexGrow = 1, maxLines = 3, fontSize = 12, color = "error" }),
      }))
    end
    table.insert(items, card("problems", tr("status_tab.problems"), rows))
  end

  table.insert(items, ui.row({ key = "status-actions", gap = 6 }, {
    smallButton({
      text = tr("actions.extend_session"),
      glyph = "clock",
      variant = "outline",
      enabled = not busy() and snapshot.state == "connected",
      onClick = function()
        send("extend_session")
      end,
    }),
    smallButton({
      text = tr("actions.open_admin"),
      glyph = "external-link",
      variant = "outline",
      onClick = function()
        send("open_admin")
      end,
    }),
  }))
  return items
end

-- ── Peers tab ────────────────────────────────────────────────

local function peerMeta(peer)
  local parts = {}
  if peer.connected then
    table.insert(parts, peer.connType ~= "" and peer.connType or lower(peer.status))
    local latency = formatLatency(peer.latencyMs)
    if latency ~= "" then
      table.insert(parts, latency)
    end
  else
    table.insert(parts, lower(peer.status))
  end
  return table.concat(parts, " · ")
end

-- Right-click menu of a peer; the chosen id arrives in onPeerMenu below.
local function openPeerMenu(peer)
  local items = {
    { kind = "header", label = peer.name },
    { id = "ping", label = tr("actions.ping"), enabled = peer.ip ~= "" },
    { id = "ssh", label = tr("actions.ssh"), enabled = peer.fqdn ~= "" },
    { kind = "separator" },
    { id = "copy_ip", label = tr("actions.copy_ip"), enabled = peer.ip ~= "" },
  }
  if peer.ipv6 ~= "" then
    table.insert(items, { id = "copy_ipv6", label = tr("actions.copy_ipv6") })
  end
  table.insert(items, { id = "copy_name", label = tr("actions.copy_name"), enabled = peer.fqdn ~= "" })
  panel.openContextMenu({ items = items, onActivate = "onPeerMenu", context = peer.id })
end

function onPeerMenu(actionId, context)
  local peer = common.findById(snapshot.peers, context)
  if not peer then
    return
  end
  if actionId == "ping" then
    send("ping", { host = peer.ip })
  elseif actionId == "ssh" then
    send("ssh", { host = peer.fqdn })
  elseif actionId == "copy_ip" then
    send("copy", { text = peer.ip })
  elseif actionId == "copy_ipv6" then
    send("copy", { text = peer.ipv6 })
  elseif actionId == "copy_name" then
    send("copy", { text = peer.fqdn })
  end
end

local function peerDetails(peer)
  local routes = table.concat(peer.routes or {}, ", ")
  local lines = {
    infoRow("ip", tr("peer.ip"), peer.ip .. (peer.ipv6 ~= "" and ("  ·  " .. peer.ipv6) or "")),
    infoRow("fqdn", tr("peer.name"), peer.fqdn),
    infoRow("traffic", tr("peer.traffic"), tr("peer.traffic_value", { rx = formatBytes(peer.rx), tx = formatBytes(peer.tx) })),
  }
  if peer.relay ~= "" then
    table.insert(lines, infoRow("relay", tr("peer.relay"), peer.relay))
  end
  if routes ~= "" then
    table.insert(lines, infoRow("routes", tr("peer.routes"), routes))
  end
  table.insert(lines, ui.row({ key = "actions", gap = 6 }, {
    smallButton({ text = tr("actions.ping"), glyph = "activity", variant = "primary", enabled = peer.ip ~= "", onClick = function()
      send("ping", { host = peer.ip })
    end }),
    smallButton({ text = tr("actions.ssh"), glyph = "terminal-2", variant = "outline", enabled = peer.fqdn ~= "", onClick = function()
      send("ssh", { host = peer.fqdn })
    end }),
    smallButton({ text = tr("actions.copy_ip"), glyph = "copy", enabled = peer.ip ~= "", onClick = function()
      send("copy", { text = peer.ip })
    end }),
    smallButton({ text = tr("actions.copy_name"), glyph = "copy", enabled = peer.fqdn ~= "", onClick = function()
      send("copy", { text = peer.fqdn })
    end }),
  }))
  return ui.column({ key = "details", gap = 2, paddingH = 18, paddingV = 4 }, lines)
end

local function peersTab()
  local rows = {}
  for _, peer in ipairs(snapshot.peers or {}) do
    local exitTag = peer.isExit and "exit" or ""
    if matchesFilter(peer.name, peer.fqdn, peer.ip, peer.ipv6, peer.status, peer.connType, exitTag, table.concat(peer.routes or {}, " ")) then
      local expanded = peer.id == expandedPeer
      local children = {
        ui.row({ key = "head", gap = 8, align = "center" }, {
          dot(peerColor(peer)),
          ui.button({
            text = peer.name,
            variant = "ghost",
            controlSize = "sm",
            contentAlign = "start",
            flexGrow = 1,
            selected = expanded,
            tooltip = peer.fqdn,
            onClick = function()
              expandedPeer = expanded and "" or peer.id
              render()
            end,
            onRightClick = function()
              openPeerMenu(peer)
            end,
          }),
          ui.glyph({ name = "world", size = 14, color = "on_surface_variant", visible = peer.isExit }),
          ui.label({ text = peerMeta(peer), fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
        }),
      }
      if expanded then
        table.insert(children, peerDetails(peer))
      end
      table.insert(rows, ui.column({
        key = "peer-" .. peer.id,
        gap = 2,
        paddingH = 6,
        paddingV = 2,
        radius = 10,
        fill = expanded and "surface_container/0.6" or "surface_container/0.25",
      }, children))
    end
  end
  if #rows == 0 then
    return { emptyState("users", tr((snapshot.peers and #snapshot.peers > 0) and "panel.no_match" or "peers.empty")) }
  end
  table.insert(rows, 1, caption(tr("peers.hint"), "hint"))
  return rows
end

-- ── Networks tab ─────────────────────────────────────────────

local function networkRow(network)
  local control
  if network.isExit then
    control = smallButton({
      text = tr(network.selected and "actions.exit_in_use" or "actions.use_exit"),
      variant = network.selected and "primary" or "outline",
      enabled = not busy() and not network.selected,
      onClick = function()
        send("set_exit_node", { id = network.id })
      end,
    })
  else
    control = ui.toggle({
      checked = network.selected,
      enabled = not busy(),
      onChange = function(value)
        send(value == "true" and "select_network" or "deselect_network", { id = network.id })
      end,
    })
  end
  return ui.row({ key = "net-" .. network.id, gap = 10, align = "center", padding = 8, radius = 10, fill = "surface_container/0.3" }, {
    ui.glyph({
      name = network.isExit and "world" or "route",
      size = 18,
      color = network.selected and common.COLOR_OK or "on_surface_variant",
    }),
    ui.column({ flexGrow = 1, gap = 0 }, {
      ui.label({ text = network.id, fontWeight = "semibold", maxLines = 1 }),
      ui.label({ text = orDash(network.target), fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    }),
    control,
  })
end

local function sectionHeader(key, title, button)
  return ui.row({ key = key, gap = 8, align = "center" }, {
    ui.label({ text = title, fontWeight = "semibold", color = "on_surface_variant", flexGrow = 1 }),
    button,
  })
end

-- "Select all" only touches ordinary networks (the service never changes exit nodes with it).
local function hasUnselectedRoute()
  for _, network in ipairs(snapshot.networks or {}) do
    if not network.isExit and not network.selected then
      return true
    end
  end
  return false
end

local function networksTab()
  local exits, routes = {}, {}
  for _, network in ipairs(snapshot.networks or {}) do
    local kind = network.isExit and "exit" or "route"
    if matchesFilter(network.id, network.target, kind, network.selected and "selected" or "unselected") then
      table.insert(network.isExit and exits or routes, networkRow(network))
    end
  end
  if #exits == 0 and #routes == 0 then
    return { emptyState("route", tr(#(snapshot.networks or {}) > 0 and "panel.no_match" or "networks.empty")) }
  end
  local rows = {}
  if #exits > 0 then
    table.insert(rows, sectionHeader("exit-header", tr("networks.exit_nodes"), smallButton({
      text = tr("actions.clear_exit"),
      glyph = "x",
      enabled = not busy() and (snapshot.exitNode or "") ~= "",
      onClick = function()
        send("clear_exit_node")
      end,
    })))
    for _, row in ipairs(exits) do
      table.insert(rows, row)
    end
  end
  if #routes > 0 then
    table.insert(rows, sectionHeader("route-header", tr("networks.routes"), smallButton({
      text = tr("actions.select_all"),
      glyph = "checks",
      enabled = not busy() and hasUnselectedRoute(),
      onClick = function()
        send("select_all_networks")
      end,
    })))
    for _, row in ipairs(routes) do
      table.insert(rows, row)
    end
  end
  return rows
end

-- ── Settings tab ─────────────────────────────────────────────

local function settingsTab()
  local hint = "settings_tab.hint"
  if snapshot.state ~= "connected" then
    hint = "settings_tab.needs_connection"
  elseif snapshot.configKnown ~= true then
    hint = "settings_tab.config_unavailable"
  end
  local canChange = snapshot.state == "connected" and not busy() and snapshot.configKnown == true

  local toggles = {}
  for _, key in ipairs(TOGGLE_ORDER) do
    table.insert(toggles, ui.row({ key = "set-" .. key, gap = 10, align = "center", minHeight = 40 }, {
      ui.column({ flexGrow = 1, gap = 0 }, {
        ui.label({ text = tr("settings_tab." .. key), fontWeight = "semibold", maxLines = 1 }),
        ui.label({ text = tr("settings_tab." .. key .. "_desc"), fontSize = 11, color = "on_surface_variant", maxLines = 2 }),
      }),
      ui.toggle({
        checked = (snapshot.config or {})[key] == true,
        enabled = canChange,
        onChange = function(value)
          send("set_config", { key = key, enabled = value == "true" })
        end,
      }),
    }))
  end

  local items = {
    ui.label({ key = "hint", text = tr(hint), fontSize = 12, color = "on_surface_variant", maxLines = 3 }),
    card("toggles", nil, toggles),
  }

  if #(snapshot.profiles or {}) > 0 then
    local profiles = {}
    for _, profile in ipairs(snapshot.profiles) do
      table.insert(profiles, ui.row({ key = "profile-" .. profile.name, gap = 10, align = "center", minHeight = 32 }, {
        ui.glyph({ name = "user", size = 16, color = profile.active and common.COLOR_OK or "on_surface_variant" }),
        ui.label({ text = profile.name, flexGrow = 1, maxLines = 1, fontWeight = profile.active and "semibold" or "normal" }),
        profile.active and ui.label({ text = tr("settings_tab.active"), fontSize = 11, color = common.COLOR_OK })
          or smallButton({
            text = tr("actions.switch_profile"),
            variant = "outline",
            enabled = not busy(),
            onClick = function()
              send("select_profile", { name = profile.name })
            end,
          }),
      }))
    end
    table.insert(items, card("profiles", tr("settings_tab.profiles"), profiles))
  end
  return items
end

-- ── Layout ───────────────────────────────────────────────────

local function header()
  local state = snapshot.state or "disconnected"
  local subtitle = {}
  for _, part in ipairs({ snapshot.ip, snapshot.fqdn }) do
    if (part or "") ~= "" then
      table.insert(subtitle, part)
    end
  end
  return ui.row({ align = "center", gap = 12, padding = 12, radius = 14, fill = "surface_container/0.55" }, {
    ui.image({ path = common.icon(state), width = 36, height = 36, fit = "contain" }),
    ui.column({ flexGrow = 1, gap = 2 }, {
      ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = (snapshot.name or "") ~= "" and snapshot.name or tr("title"), fontSize = 16, fontWeight = "bold", maxLines = 1 }),
        dot(stateColor(state), 7),
        ui.label({ text = tr("status." .. state), fontSize = 12, color = stateColor(state), maxLines = 1 }),
      }),
      ui.label({ text = #subtitle > 0 and table.concat(subtitle, "  ·  ") or tr("title"), fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    }),
    ui.toggle({
      checked = common.isUp(snapshot),
      enabled = not busy() and snapshot.installed == true,
      onChange = function(value)
        send(value == "true" and "up" or "down")
      end,
    }),
    smallButton({ glyph = "refresh", tooltip = tr("actions.refresh"), onClick = function()
      send("refresh")
    end }),
    smallButton({ glyph = "x", tooltip = tr("actions.close"), onClick = function()
      panel.close()
    end }),
  })
end

-- Messages between the tabs and the content: missing client, login, busy, errors, the last result.
local function notices()
  local rows = {}
  local function add(key, glyph, text, color, button)
    table.insert(rows, ui.row({ key = key, gap = 8, align = "center", paddingH = 10, paddingV = 6, radius = 10, fill = "surface_container/0.35" }, {
      ui.glyph({ name = glyph, size = 14, color = color }),
      ui.label({ text = text, flexGrow = 1, maxLines = 3, fontSize = 12, color = color }),
      button,
    }))
  end
  if not snapshot.installed and not snapshot.loading then
    add("missing", "alert-triangle", tr("panel.not_installed"), "error")
  elseif snapshot.state == "error" and (snapshot.error or "") ~= "" then
    add("error", "alert-triangle", snapshot.error, "error")
  elseif snapshot.state == "login" then
    add("login", "lock", tr("panel.login_needed"), "error", smallButton({
      text = tr("actions.login"),
      glyph = "login",
      variant = "primary",
      onClick = function()
        send("login")
      end,
    }))
  end
  if snapshot.loading then
    add("loading", "loader", tr("panel.loading"), "on_surface_variant")
  end
  if busy() then
    add("busy", "loader", (snapshot.busyLabel or "") ~= "" and snapshot.busyLabel or tr("panel.busy"), "primary")
  elseif feedback ~= "" and feedbackNeutral then
    add("feedback", "info-circle", feedback, "on_surface_variant")
  elseif feedback ~= "" then
    add("feedback", feedbackError and "alert-circle" or "check", feedback, feedbackError and "error" or "tertiary")
  end
  return ui.column({ gap = 4, visible = #rows > 0 }, rows)
end

local function tabBar()
  local buttons = {}
  for _, id in ipairs(TABS) do
    local label = tr("tabs." .. id)
    if id == "peers" and (snapshot.totalCount or 0) > 0 then
      label = `{label} {snapshot.connectedCount or 0}/{snapshot.totalCount}`
    end
    table.insert(buttons, ui.button({
      key = "tab-" .. id,
      text = label,
      controlSize = "sm",
      flexGrow = 1,
      selected = tab == id,
      variant = tab == id and "primary" or "ghost",
      onClick = function()
        if tab ~= id then
          tab = id
          filterText = ""
          filterKey += 1
          render()
        end
      end,
    }))
  end
  return ui.row({ gap = 4, padding = 4, radius = 12, fill = "surface_container/0.35" }, buttons)
end

local function filterRow()
  return ui.row({ gap = 6, align = "center", visible = tab == "peers" or tab == "networks" }, {
    ui.input({
      key = `filter-{tab}-{filterKey}`,
      value = filterText,
      placeholder = tr("filter.placeholder"),
      flexGrow = 1,
      controlSize = "sm",
      onChange = function(value)
        filterText = value or ""
        render()
      end,
    }),
    smallButton({ glyph = "x", visible = filterText ~= "", onClick = function()
      filterText = ""
      filterKey += 1
      render()
    end }),
  })
end

local function content()
  if tab == "peers" then
    return peersTab()
  elseif tab == "networks" then
    return networksTab()
  elseif tab == "settings" then
    return settingsTab()
  end
  return statusTab()
end

render = function()
  dirty = false
  local updated = (snapshot.updatedAt or 0) > 0 and tr("panel.updated", { time = noctalia.formatTime("%H:%M:%S", snapshot.updatedAt) }) or ""
  panel.render(ui.column({ flexGrow = 1, gap = 10 }, {
    header(),
    tabBar(),
    notices(),
    filterRow(),
    ui.scroll({ key = "scroll-" .. tab, flexGrow = 1, gap = 6, align = "stretch" }, content()),
    ui.label({ text = updated, fontSize = 10, color = "on_surface_variant/0.7", textAlign = "end" }),
  }))
end

-- ── Wiring ───────────────────────────────────────────────────

noctalia.state.watch(common.STATE_KEY, function(value)
  if type(value) == "table" then
    snapshot = value
    if expandedPeer ~= "" and not common.findById(snapshot.peers, expandedPeer) then
      expandedPeer = ""
    end
    dirty = true
  end
end)

noctalia.state.watch(common.RESULT_KEY, function(result)
  if type(result) == "table" and type(result.requestId) == "string" and result.requestId:match("^panel%-") then
    feedback = tostring(result.message or "")
    feedbackError = result.ok ~= true
    feedbackNeutral = result.neutral == true
    feedbackAt = noctalia.nowMs()
    dirty = true
  end
end)

panel.setWantsSecondTicks(true)

function onOpen(_context)
  feedback = ""
  send("refresh")
  render()
end

function update()
  if feedback ~= "" and noctalia.nowMs() - feedbackAt > FEEDBACK_SEC * 1000 then
    feedback = ""
    dirty = true
  end
  if dirty then
    render()
  end
end
