--!nonstrict
-- server-metrics / desktop_widget.luau
-- Desktop tile with the server snapshot published by the monitor service.
-- The host owns position, size and rotation; this script only draws content.

local opener = require("./lib/open.luau")

local SNAPSHOT = "server-metrics.snapshot"
local REFRESH = "server-metrics.refresh"

local snapshot = noctalia.state.get(SNAPSHOT)
local loading = false

local function tr(key, fallback)
  local text = noctalia.tr(key)
  if text == nil or text == "" or text == key then
    return fallback
  end
  return text
end

local function cfg(key, fallback)
  local value = noctalia.getConfig(key)
  if value == nil then
    return fallback
  end
  return value
end

local function num(value, fallback)
  local n = tonumber(value)
  if n == nil then
    return fallback
  end
  return n
end

local function uptimeText(seconds)
  local s = tonumber(seconds)
  if s == nil then
    return "?"
  end
  local days = math.floor(s / 86400)
  local hours = math.floor((s % 86400) / 3600)
  local minutes = math.floor((s % 3600) / 60)
  if days > 0 then
    return string.format("%dd %dh", days, hours)
  elseif hours > 0 then
    return string.format("%dh %dmin", hours, minutes)
  end
  return string.format("%dmin", minutes)
end


local function boolCfg(key, fallback)
  local value = noctalia.getConfig(key)
  if type(value) ~= "boolean" then
    return fallback
  end
  return value
end

-- Accent color from settings; empty = default theme.
local function accent(fallback)
  local value = noctalia.getConfig("accent_color")
  if type(value) ~= "string" or value == "" then
    return fallback
  end
  return value
end

-- ── service shortcuts ──────────────────────────────────────────────────────

local SERVICE_GLYPHS = {
  adguard = "shield",
  ["adguard home"] = "shield",
  jellyfin = "device-tv",
  nextcloud = "cloud",
  seerr = "movie",
  overseerr = "movie",
  sonarr = "movie",
  radarr = "movie",
  prowlarr = "search",
  bazarr = "subtitles",
  qbittorrent = "download",
  npm = "network",
  ["nginx proxy manager"] = "network",
  cockpit = "layout-dashboard",
  portainer = "brand-docker",
  grafana = "chart-line",
  prometheus = "flame",
  router = "router",
  nas = "server",
}

local function glyphFor(label)
  local key = label:lower():gsub("^%s+", ""):gsub("%s+$", "")
  return SERVICE_GLYPHS[key] or SERVICE_GLYPHS[(key:gsub("[%s%-_%.]", ""))] or "link"
end

local function servicesList()
  local raw = noctalia.getConfig("services")
  local list = {}
  if type(raw) ~= "table" then
    return list
  end
  for label, url in pairs(raw) do
    if type(label) == "string" and type(url) == "string" and label ~= "" and url ~= "" then
      list[#list + 1] = { label = label, url = url, glyph = glyphFor(label) }
    end
  end
  table.sort(list, function(a, b)
    return a.label:lower() < b.label:lower()
  end)
  return list
end

local function catalogEntry(name)
  local raw = noctalia.getConfig("services")
  if type(raw) ~= "table" then
    return nil
  end
  local key = tostring(name):gsub("^%s+", ""):gsub("%s+$", "")
  local url = raw[key]
  if type(url) ~= "string" or url == "" then
    return nil
  end
  return { label = key, url = url, glyph = glyphFor(key) }
end

local function selectedButtons()
  local raw = noctalia.getConfig("card_buttons")
  local list = {}

  if type(raw) == "table" then
    -- Order and selection set by the user.
    for _, name in ipairs(raw) do
      if type(name) == "string" then
        local svc = catalogEntry(name)
        if svc ~= nil then
          list[#list + 1] = svc
        end
      end
    end
  else
    -- Fallback: first 6 from the catalog, alphabetically.
    local all = servicesList()
    for i = 1, math.min(#all, 6) do
      list[#list + 1] = all[i]
    end
  end

  local count = tonumber(noctalia.getConfig("card_button_count"))
  if count == nil then
    count = 6
  end
  if count < 0 then
    count = 0
  end
  if count < #list then
    local trimmed = {}
    for i = 1, count do
      trimmed[i] = list[i]
    end
    list = trimmed
  end

  return list
end

local function openUrl(url)
  opener.open(url)
end

local function servicesBlock()
  if not boolCfg("show_services", true) then
    return nil
  end
  local list = selectedButtons()
  if #list == 0 then
    return nil
  end

  local total = #servicesList()
  local block = {
    ui.separator({ thickness = 1, color = "outline_variant/0.5" }),
    ui.label({
      text = tr("services.title", "Services"),
      fontSize = 10,
      color = "on_surface_variant",
    }),
  }

  local perRow = 2
  local index = 0
  while index < #list do
    local buttons = {}
    for _ = 1, perRow do
      index = index + 1
      local svc = list[index]
      if svc == nil then
        break
      end
      buttons[#buttons + 1] = ui.button({
        key = "svc-" .. svc.label,
        text = svc.label,
        glyph = svc.glyph,
        fontSize = 11,
        glyphSize = 13,
        controlSize = "sm",
        variant = "secondary",
        flexGrow = 1,
        onClick = function()
          openUrl(svc.url)
        end,
      })
    end
    block[#block + 1] = ui.row({ gap = 6 }, buttons)
  end

  if total > #list then
    block[#block + 1] = ui.button({
      text = tr("services.more", "see all"),
      glyph = "apps",
      variant = "ghost",
      controlSize = "sm",
      fontSize = 10,
      onClick = "openServicesPanel",
    })
  end

  return ui.column({ gap = 8 }, block)
end

-- ── blocks ─────────────────────────────────────────────────────────────────

local function gaugeBar(ratio, color)
  return ui.progress({
    progress = math.max(0, math.min(1, ratio)),
    height = 5,
    radius = 3,
    fill = color,
    track = "surface_container/0.6",
  })
end

local function metricValue(_glyph, text, color)
  return ui.label({ text = text, fontSize = 13, color = color or "on_surface_variant" })
end

local function metricBlock(titleGlyph, title, valueItems, ratio, color)
  return ui.column({ gap = 4 }, {
    ui.row({ align = "center", justify = "space_between" }, {
      ui.row({ gap = 6, align = "center" }, {
        ui.glyph({ name = titleGlyph, size = 13, color = "on_surface_variant" }),
        ui.label({ text = title, fontSize = 11, color = "on_surface_variant" }),
      }),
      ui.row({ gap = 10, align = "center" }, valueItems),
    }),
    gaugeBar(ratio, color),
  })
end

local function detailRow(glyph, text)
  return ui.row({ gap = 6, align = "center" }, {
    ui.glyph({ name = glyph, size = 13, color = "on_surface_variant" }),
    ui.label({ text = text, fontSize = 13, color = "on_surface_variant", maxLines = 1 }),
  })
end

-- "132 GB · 34%" (or just the percentage when the collector sends no GB).
local function diskText(label, pct, usedGb)
  local value = tonumber(pct)
  if value == nil then
    return label .. " ?"
  end
  local gb = tonumber(usedGb)
  if gb ~= nil then
    return string.format("%s %d GB · %d%%", label, gb, value)
  end
  return string.format("%s %d%%", label, value)
end

-- ── render ─────────────────────────────────────────────────────────────────

local function render()
  local snap = snapshot
  local ok = snap ~= nil and snap.ok == true

  local warnTemp = num(cfg("warn_temp_c", 80), 80)
  local warnRam = num(cfg("warn_ram_pct", 90), 90)

  local temp = ok and snap.cpu and tonumber(snap.cpu.temp_c) or nil
  local cpuPct = ok and snap.cpu and tonumber(snap.cpu.pct) or nil
  local ramPct = ok and snap.ram and tonumber(snap.ram.pct) or nil
  local ramUsed = ok and snap.ram and num(snap.ram.used_mb, 0) / 1024 or nil
  local ramTotal = ok and snap.ram and num(snap.ram.total_mb, 0) / 1024 or nil
  local batPct = ok and snap.battery and tonumber(snap.battery.pct) or nil
  local batStatus = ok and snap.battery and tostring(snap.battery.status or "") or ""

  local statusColor = "#4CAF50"
  if not ok then
    statusColor = "error"
  end

  local headerGlyph = ok and "server" or "server-off"
  if loading then
    headerGlyph = "loader-2"
    statusColor = accent("primary")
  end
  local hostName = ok and tostring(snap.host or "") or ""
  if hostName == "" then
    hostName = tostring(cfg("ssh_host", "myserver"))
  end

  -- Offline: same layout, with "—" in place of the values.
  local muted = "on_surface_variant"

  local bodyRows = {}

  -- header
  bodyRows[#bodyRows + 1] = ui.row({ align = "center", gap = 8 }, {
    ui.glyph({ name = headerGlyph, size = 18, color = statusColor }),
    ui.label({
      text = ok and hostName or tr("desktop.offline", "server offline"),
      fontSize = 14,
      fontWeight = "bold",
      color = "on_surface",
      maxLines = 1,
      flexGrow = 1,
    }),
  })

  bodyRows[#bodyRows + 1] = ui.separator({ thickness = 1, color = "outline_variant/0.5" })

  -- CPU (always visible; offline shows "—")
  local cpuColor = muted
  if ok then
    cpuColor = temp ~= nil and temp >= warnTemp and "error" or accent("primary")
  end
  local cpuItems = {
    metricValue("activity", cpuPct ~= nil and string.format("%d%%", cpuPct) or "—", cpuColor),
    metricValue("temperature", temp ~= nil and string.format("%d°C", temp) or "—", cpuColor),
  }
  bodyRows[#bodyRows + 1] = metricBlock(
    "cpu",
    tr("desktop.cpu", "CPU"),
    cpuItems,
    cpuPct ~= nil and cpuPct / 100 or (temp ~= nil and temp / 100 or 0),
    cpuColor
  )

  -- RAM (always visible; offline shows "—")
  local ramColor = muted
  if ok then
    ramColor = ramPct ~= nil and ramPct >= warnRam and "error" or accent("primary")
  end
  bodyRows[#bodyRows + 1] = metricBlock(
    "device-analytics",
    tr("desktop.ram", "RAM"),
    {
      metricValue("chart-donut-2", ramPct ~= nil and string.format("%d%%", ramPct) or "—", ramColor),
      metricValue(
        "gauge",
        ramUsed ~= nil and string.format("%d GiB", math.floor(ramUsed + 0.5)) or "—",
        muted
      ),
    },
    ramPct ~= nil and ramPct / 100 or 0,
    ramColor
  )

  -- Storage (always visible; offline shows "—")
  if boolCfg("show_disk", true) then
    local diskPct = ok and snap.disk and tonumber(snap.disk.srv_pct) or nil
    local diskUsedGb = ok and snap.disk and tonumber(snap.disk.srv_used_gb) or nil
    local diskColor = ok and accent("primary") or muted
    bodyRows[#bodyRows + 1] = metricBlock(
      "database",
      "/srv",
      {
        metricValue(
          "database",
          diskUsedGb ~= nil and string.format("%d GB", math.floor(diskUsedGb + 0.5)) or "—",
          diskColor
        ),
      },
      diskPct ~= nil and diskPct / 100 or 0,
      diskColor
    )
  end

  -- Battery (always visible when enabled; offline shows "—")
  if boolCfg("show_battery", true) then
    local batColor = muted
    if ok then
      batColor = batPct ~= nil and batPct <= 15 and "error" or accent("primary")
    end
    local batGlyph = "battery"
    if batStatus == "Charging" or batStatus == "Full" then
      batGlyph = "battery-charging"
    end
    bodyRows[#bodyRows + 1] = metricBlock(
      batGlyph,
      tr("desktop.battery", "Battery"),
      {
        metricValue(
          "battery",
          batPct ~= nil and string.format("%d%%", batPct) or "—",
          batColor
        ),
      },
      batPct ~= nil and batPct / 100 or 0,
      batColor
    )
  end

  -- Containers and uptime (always visible; offline shows "—")
  local details = {}
  if boolCfg("show_containers", true) then
    local running, total = nil, nil
    if ok and snap.containers then
      running = tonumber(snap.containers.running)
      total = tonumber(snap.containers.total)
    end
    details[#details + 1] = detailRow(
      "brand-docker",
      running ~= nil and string.format("%d/%d", running, total or 0) or "—"
    )
  end
  if boolCfg("show_uptime", true) then
    details[#details + 1] = detailRow("clock", ok and snap.uptime_s ~= nil and uptimeText(snap.uptime_s) or "—")
  end

  if #details > 0 then
    bodyRows[#bodyRows + 1] = ui.separator({ thickness = 1, color = "outline_variant/0.5" })
    bodyRows[#bodyRows + 1] = ui.row({ gap = 12, align = "center" }, details)
  end

  -- Metrics area: left click opens Cockpit; right click refreshes.
  local sections = {
    ui.column({ gap = 10, onClick = "openCockpit", onRightClick = "onRightClick" }, bodyRows),
  }

  local shortcuts = servicesBlock()
  if shortcuts ~= nil then
    sections[#sections + 1] = shortcuts
  end

  desktopWidget.render(ui.column({
    fill = "surface_container/0.72",
    radius = 16,
    padding = 14,
    gap = 10,
    onRightClick = "onRightClick",
  }, sections))
end

function openCockpit()
  local url = tostring(cfg("cockpit_url", "http://localhost:9090"))
  if url == "" then
    return
  end
  opener.openCockpit(url, boolCfg("cockpit_app_window", true))
end

function openServicesPanel()
  noctalia.togglePanel("pietro/server50:services")
end

function onRightClick()
  loading = true
  render()
  noctalia.state.set(REFRESH, noctalia.nowMs())
end

function update()
  render()
end

function onConfigChanged()
  render()
end

noctalia.state.watch(SNAPSHOT, function(value)
  snapshot = value
  loading = false
  render()
end)

desktopWidget.setWantsSecondTicks(false)
noctalia.setUpdateInterval(5000)
render()
