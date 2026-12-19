--!nonstrict
-- OpenWrt DHCP Monitor - device panel.
--
-- Lists the leases from the last successful poll and drives the service over
-- the plugin state channel: "mark-seen" clears the bar badge, "refresh" polls
-- immediately, and "forget" resets the known-device history.
--
-- The search field filters by hostname, IP, or MAC. Clicking a client row
-- copies its IP address and confirms with a short OSD popup.

local isOpen = false
local confirmingForget = false
local status = nil
local search = ""
local searchEpoch = 0

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function trp(key, count, subst)
  return noctalia.trp(key, count, subst)
end

local function checkedTime(epoch)
  if type(epoch) ~= "number" then
    return ""
  end
  return noctalia.formatTime("%H:%M", epoch)
end

local function deviceGlyph(hostname)
  local name = type(hostname) == "string" and hostname:lower() or ""
  if name:find("iphone", 1, true) or name:find("android", 1, true) or name:find("phone", 1, true) then
    return "device-mobile"
  end
  if name:find("ipad", 1, true) or name:find("tablet", 1, true) then
    return "device-tablet"
  end
  if name:find("laptop", 1, true) or name:find("macbook", 1, true) or name:find("notebook", 1, true) then
    return "device-laptop"
  end
  if name:find("tv", 1, true) or name:find("roku", 1, true) or name:find("chromecast", 1, true) then
    return "device-tv"
  end
  if name:find("print", 1, true) then
    return "printer"
  end
  return "device-desktop"
end

local function filteredClients(clients)
  local query = noctalia.string.trim(search):lower()
  if query == "" then
    return clients
  end
  local matches = {}
  for _, client in ipairs(clients) do
    local hostname = type(client.hostname) == "string" and client.hostname:lower() or ""
    local ip = type(client.ip) == "string" and client.ip:lower() or ""
    local mac = type(client.mac) == "string" and client.mac:lower() or ""
    if hostname:find(query, 1, true) or ip:find(query, 1, true) or mac:find(query, 1, true) then
      matches[#matches + 1] = client
    end
  end
  return matches
end

local function copyAddress(client)
  local ip = type(client.ip) == "string" and client.ip or ""
  if ip == "" then
    return
  end
  if noctalia.copyToClipboard(ip, "text/plain") then
    noctalia.osd.show("clipboard", ip)
  else
    noctalia.notifyError(tr("panel.copy_failed"), ip)
  end
end

local function clientRow(client)
  local hostname = type(client.hostname) == "string" and client.hostname or ""
  local name = hostname ~= "" and hostname or tr("panel.unknown_device")
  local meta = tostring(client.ip or "")
  if type(client.mac) == "string" and client.mac ~= "" then
    meta = meta .. "  ·  " .. client.mac
  end

  local title = {
    ui.label({ text = name, fontWeight = "medium", flexGrow = 1, maxLines = 1 }),
  }
  if client.new then
    title[#title + 1] = ui.label({ text = tr("panel.new"), fontSize = 10, fontWeight = "bold", color = "primary" })
  end

  return ui.row({
    key = "client-" .. tostring(client.mac),
    gap = 10,
    align = "center",
    tooltip = tr("panel.copy_tooltip", { ip = tostring(client.ip or "") }),
    onClick = function()
      copyAddress(client)
    end,
  }, {
    ui.glyph({ name = deviceGlyph(hostname), size = 18, color = "on_surface_variant" }),
    ui.column({ gap = 2, flexGrow = 1 }, {
      ui.row({ gap = 6, align = "center" }, title),
      ui.label({ text = meta, fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    }),
  })
end

local function renderFooter()
  local row = {
    ui.button({ text = tr("panel.refresh"), glyph = "refresh", onClick = "onRefreshClicked" }),
    ui.spacer({ flexGrow = 1 }),
    ui.button({
      glyph = "settings",
      variant = "ghost",
      tooltip = tr("panel.settings_tooltip"),
      onClick = "onSettingsClicked",
    }),
  }

  local footer = { ui.row({ gap = 8, align = "center" }, row) }

  if status ~= nil and status.configured then
    local label = confirmingForget
      and tr("panel.confirm_forget", { count = tonumber(status.knownCount) or 0 })
      or tr("panel.forget")
    footer[#footer + 1] = ui.button({
      text = label,
      variant = "destructive",
      tooltip = tr("panel.forget_tooltip"),
      onClick = "onForgetClicked",
    })
    if confirmingForget then
      footer[#footer + 1] = ui.label({
        text = tr("panel.forget_hint"),
        fontSize = 11,
        color = "on_surface_variant",
        maxLines = 4,
      })
    end
  end

  return footer
end

local function render()
  local header = ui.row({ align = "center", justify = "space_between", gap = 8 }, {
    ui.row({ gap = 8, align = "center", flexGrow = 1 }, {
      ui.glyph({ name = "router", size = 18, color = "primary" }),
      ui.label({ text = tr("panel.title"), fontSize = 16, fontWeight = "bold", flexGrow = 1 }),
    }),
    ui.button({
      glyph = "refresh",
      variant = "ghost",
      tooltip = tr("panel.refresh_tooltip"),
      onClick = "onRefreshClicked",
    }),
    ui.button({
      glyph = "close",
      variant = "ghost",
      tooltip = tr("panel.close"),
      onClick = "onCloseClicked",
    }),
  })

  local body = {}
  if status == nil then
    body[#body + 1] = ui.label({ text = tr("panel.status.waiting"), color = "on_surface_variant" })
  elseif not status.configured then
    body[#body + 1] = ui.column({ gap = 10 }, {
      ui.label({ text = tr("panel.configure.title"), fontWeight = "bold" }),
      ui.label({ text = tr("panel.configure.body"), color = "on_surface_variant", maxLines = 8 }),
      ui.button({ text = tr("panel.open_settings"), variant = "primary", onClick = "onSettingsClicked" }),
    })
  else
    local statusText
    local statusColor = "on_surface_variant"
    if status.connected then
      statusText = trp("panel.status.connected", tonumber(status.activeCount) or 0, {
        host = status.host or "",
      })
    elseif type(status.error) == "string" and status.error ~= "" then
      statusText = tr("panel.status.error", { error = status.error })
      statusColor = "error"
    else
      statusText = tr("panel.status.waiting")
    end
    body[#body + 1] = ui.label({ text = statusText, color = statusColor, maxLines = 3 })

    if type(status.lastChecked) == "number" then
      body[#body + 1] = ui.label({
        text = tr("panel.checked", { time = checkedTime(status.lastChecked) }),
        fontSize = 11,
        color = "on_surface_variant",
      })
    end
    if status.stale then
      body[#body + 1] = ui.label({
        text = tr("panel.stale"),
        fontSize = 11,
        color = "on_surface_variant",
      })
    end

    local clients = type(status.clients) == "table" and status.clients or {}
    if #clients > 0 then
      body[#body + 1] = ui.input({
        key = "search-" .. tostring(searchEpoch),
        value = search,
        placeholder = tr("panel.search_placeholder"),
        onChange = "onSearchChanged",
        focus = true,
      })
      body[#body + 1] = ui.label({
        text = tr("panel.copy_hint"),
        fontSize = 11,
        color = "on_surface_variant",
      })
    end

    local matches = filteredClients(clients)
    if #clients == 0 then
      body[#body + 1] = ui.column({ gap = 6, align = "center", paddingV = 20 }, {
        ui.glyph({ name = "device-desktop-off", size = 24, color = "on_surface_variant" }),
        ui.label({ text = tr("panel.no_clients"), color = "on_surface_variant" }),
      })
    elseif #matches == 0 then
      body[#body + 1] = ui.column({ gap = 6, align = "center", paddingV = 20 }, {
        ui.glyph({ name = "search", size = 24, color = "on_surface_variant" }),
        ui.label({
          text = tr("panel.no_matches", { query = noctalia.string.trim(search) }),
          color = "on_surface_variant",
        }),
      })
    else
      local rows = {}
      for _, client in ipairs(matches) do
        rows[#rows + 1] = clientRow(client)
      end
      body[#body + 1] = ui.scroll({ flexGrow = 1, gap = 12 }, rows)
    end
  end

  local root = {
    header,
    ui.separator({}),
  }
  for _, node in ipairs(body) do
    root[#root + 1] = node
  end
  root[#root + 1] = ui.separator({})
  for _, node in ipairs(renderFooter()) do
    root[#root + 1] = node
  end

  panel.render(ui.column({ flexGrow = 1, gap = 14, minHeight = 440 }, root))
end

function onOpen(_context)
  isOpen = true
  confirmingForget = false
  searchEpoch += 1
  search = ""
  status = noctalia.state.get("status")
  noctalia.state.set("command", { action = "mark-seen", nonce = noctalia.nowMs() })
  render()
end

function onClose()
  isOpen = false
  confirmingForget = false
  search = ""
end

function onSearchChanged(value)
  search = type(value) == "string" and value or ""
  render()
end

function onRefreshClicked()
  noctalia.state.set("command", { action = "refresh", nonce = noctalia.nowMs() })
end

function onForgetClicked()
  if not confirmingForget then
    confirmingForget = true
    render()
    return
  end
  confirmingForget = false
  noctalia.state.set("command", { action = "forget", nonce = noctalia.nowMs() })
  render()
end

function onSettingsClicked()
  noctalia.openSettings()
end

function onCloseClicked()
  panel.close()
end

noctalia.state.watch("status", function(value)
  status = value
  if isOpen then
    render()
  end
end)
