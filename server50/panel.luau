--!nonstrict
-- server-metrics / panel.luau
-- Shortcuts panel: lists the services configured in "services"
-- (Settings → Plugins → Server Monitor) and opens each one in the browser.

local opener = require("./lib/open.luau")

local SNAPSHOT = "server-metrics.snapshot"
local REFRESH = "server-metrics.refresh"

local snapshot = noctalia.state.get(SNAPSHOT)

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

local function openUrl(url)
  opener.open(url)
end

-- ── per-service icons ──────────────────────────────────────────────────────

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

local function services()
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

-- ── blocos ─────────────────────────────────────────────────────────────────

local function header()
  local ok = snapshot ~= nil and snapshot.ok == true
  local status = tr("services.status_offline", "server offline")

  if ok then
    local parts = { tostring(snapshot.host or cfg("ssh_host", "myserver")) }
    if snapshot.cpu and snapshot.cpu.temp_c ~= nil then
      parts[#parts + 1] = string.format("%d°C", tonumber(snapshot.cpu.temp_c))
    end
    if snapshot.ram and snapshot.ram.pct ~= nil then
      parts[#parts + 1] = string.format("%d%%", tonumber(snapshot.ram.pct))
    end
    status = table.concat(parts, "  ·  ")
  end

  return ui.row({ align = "center", gap = 10 }, {
    ui.glyph({ name = "apps", size = 20, color = "primary" }),
    ui.column({ gap = 1, flexGrow = 1 }, {
      ui.label({
        text = tr("services.title", "Services"),
        fontSize = 16,
        fontWeight = "bold",
        color = "on_surface",
      }),
      ui.label({
        text = status,
        fontSize = 11,
        color = ok and "on_surface_variant" or "error",
        maxLines = 1,
      }),
    }),
    ui.button({
      glyph = "close",
      glyphSize = 14,
      variant = "ghost",
      tooltip = tr("services.close", "Close"),
      onClick = function()
        panel.close()
      end,
    }),
  })
end

local function serviceRow(svc)
  return ui.row({
    key = "svc-" .. svc.label,
    align = "center",
    gap = 10,
    padding = 9,
    radius = 10,
    fill = "surface_container",
    onClick = function()
      openUrl(svc.url)
      panel.close()
    end,
  }, {
    ui.glyph({ name = svc.glyph, size = 18, color = "primary" }),
    ui.column({ gap = 1, flexGrow = 1 }, {
      ui.label({
        text = svc.label,
        fontSize = 13,
        fontWeight = "bold",
        color = "on_surface",
        maxLines = 1,
      }),
      ui.label({
        text = svc.url,
        fontSize = 10,
        color = "on_surface_variant",
        maxLines = 1,
      }),
    }),
    ui.glyph({ name = "external-link", size = 14, color = "on_surface_variant" }),
  })
end

local function footer()
  return ui.row({ gap = 8, align = "center" }, {
    ui.button({
      glyph = "layout-dashboard",
      text = tr("services.cockpit", "Open Cockpit"),
      variant = "primary",
      flexGrow = 1,
      onClick = function()
        opener.openCockpit(cfg("cockpit_url", "http://localhost:9090"), cfg("cockpit_app_window", true) ~= false)
        panel.close()
      end,
    }),
    ui.button({
      glyph = "refresh",
      variant = "secondary",
      tooltip = tr("services.refresh", "Refresh now"),
      onClick = function()
        noctalia.state.set(REFRESH, noctalia.nowMs())
      end,
    }),
  })
end

-- ── render ─────────────────────────────────────────────────────────────────

local function render()
  local list = services()
  local rows = { header(), ui.separator({ thickness = 1, color = "outline_variant/0.6" }) }

  if #list == 0 then
    rows[#rows + 1] = ui.label({
      text = tr(
        "services.empty",
        "No services configured. Add name → URL pairs in Settings → Plugins → Server Monitor."
      ),
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 4,
    })
  else
    local items = {}
    for _, svc in ipairs(list) do
      items[#items + 1] = serviceRow(svc)
    end
    rows[#rows + 1] = ui.scroll({ flexGrow = 1, gap = 8 }, items)
  end

  rows[#rows + 1] = ui.separator({ thickness = 1, color = "outline_variant/0.6" })
  rows[#rows + 1] = footer()

  panel.render(ui.column({ gap = 10, padding = 14, height = 572 }, rows))
end

function onOpen(context)
  snapshot = noctalia.state.get(SNAPSHOT)
  render()
end

function onConfigChanged()
  render()
end

noctalia.state.watch(SNAPSHOT, function(value)
  snapshot = value
end)
