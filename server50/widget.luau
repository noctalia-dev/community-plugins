--!nonstrict
-- server-metrics / widget.luau
-- Bar widget: glyph + CPU temperature and RAM, tooltip with the full snapshot,
-- left click opens Cockpit, right click forces a refresh.

local opener = require("./lib/open.luau")

local shared = {}
shared.SNAPSHOT = "server-metrics.snapshot"
shared.REFRESH = "server-metrics.refresh"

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

local function intCfg(key, fallback)
  local value = tonumber(noctalia.getConfig(key))
  if value == nil then
    return fallback
  end
  return value
end

local function hasServices()
  local raw = noctalia.getConfig("services")
  if type(raw) ~= "table" then
    return false
  end
  for label, url in pairs(raw) do
    if type(label) == "string" and type(url) == "string" and label ~= "" and url ~= "" then
      return true
    end
  end
  return false
end

local snapshot = noctalia.state.get(shared.SNAPSHOT)
local loading = false

local function ago(ts)
  if ts == nil then
    return "?"
  end
  local seconds = math.max(0, math.floor((noctalia.nowMs() - ts) / 1000))
  if seconds < 60 then
    return tostring(seconds) .. "s"
  elseif seconds < 3600 then
    return tostring(math.floor(seconds / 60)) .. "min"
  end
  return tostring(math.floor(seconds / 3600)) .. "h"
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

-- "132 GB (34%)" or just "34%" when the snapshot has no GB value.
local function diskText(label, pct, usedGb)
  local value = tonumber(pct)
  if value == nil then
    return label .. " —"
  end
  local gb = tonumber(usedGb)
  if gb ~= nil then
    return string.format("%s %d GB (%d%%)", label, gb, value)
  end
  return string.format("%s %d%%", label, value)
end

-- ── derived state ──────────────────────────────────────────────────────────

local function pollMs()
  local seconds = tonumber(cfg("poll_seconds", 10)) or 10
  if seconds < 3 then
    seconds = 3
  end
  return math.floor(seconds * 1000)
end

local function view()
  local snap = snapshot
  local ok = snap ~= nil and snap.ok == true
  local warnTemp = intCfg("warn_temp_c", 80)
  local warnRam = intCfg("warn_ram_pct", 90)

  local temp = ok and snap.cpu and tonumber(snap.cpu.temp_c) or nil
  local cpuPct = ok and snap.cpu and tonumber(snap.cpu.pct) or nil
  local ramPct = ok and snap.ram and tonumber(snap.ram.pct) or nil
  local load1 = ok and snap.load and tonumber(snap.load[1]) or nil

  local stale = false
  if ok and snap.fetched_at then
    local until_ = pollMs() * 3 + 5000
    stale = noctalia.nowMs() - snap.fetched_at > until_
  end

  local hot = temp ~= nil and temp >= warnTemp
  local full = ramPct ~= nil and ramPct >= warnRam

  local glyph = tostring(cfg("glyph", "server"))
  if glyph == "" then
    glyph = "server"
  end
  if not ok then
    glyph = "server-off"
  end
  if loading then
    glyph = "loader-2"
  end

  local parts = {}
  if ok then
    if boolCfg("show_temp", true) and temp ~= nil then
      parts[#parts + 1] = string.format("%d°", temp)
    end
    if boolCfg("show_cpu", true) and cpuPct ~= nil then
      parts[#parts + 1] = string.format("%d%%", cpuPct)
    end
    if boolCfg("show_ram", true) and ramPct ~= nil then
      parts[#parts + 1] = string.format("%d%%", ramPct)
    end
    if boolCfg("show_load", false) and load1 ~= nil then
      parts[#parts + 1] = string.format("%.2f", load1)
    end
  end

  local text = table.concat(parts, " · ")
  if not ok then
    text = tr("widget.offline", "offline")
  elseif text == "" then
    text = ago(snap.fetched_at)
  end
  if stale then
    text = text .. " ?"
  end

  local color = accent("on_surface_variant")
  if not ok then
    color = "on_surface_variant"
  elseif hot or full then
    color = "error"
  end
  if loading then
    color = accent("primary")
  end

  return {
    ok = ok,
    snap = snap,
    stale = stale,
    glyph = glyph,
    text = text,
    color = color,
    temp = temp,
    ramPct = ramPct,
    load1 = load1,
  }
end

-- ── tooltip ────────────────────────────────────────────────────────────────

local function tooltipRows(state)
  local rows = {}
  local snap = state.snap
  local host = tostring(cfg("ssh_host", "myserver"))

  if not state.ok then
    rows[#rows + 1] = { key = host, value = tr("widget.offline", "offline") }
    if snap and snap.error then
      rows[#rows + 1] = { key = tr("tip.error", "Error"), value = tostring(snap.error) }
    end
    if snap and snap.last_ok_ts then
      rows[#rows + 1] = { key = tr("tip.last_ok", "Last data"), value = ago(snap.last_ok_ts) }
    end
  else
    local label = tostring(snap.host or host)
    if snap.ts then
      label = label .. "  ·  " .. ago(snap.ts)
    end
    if state.stale then
      label = label .. " (" .. tr("widget.stale", "stale") .. ")"
    end
    rows[#rows + 1] = { key = label, value = tr("tip.online", "online") }

    if snap.cpu then
      local cpu = string.format("%d%%", tonumber(snap.cpu.pct) or 0)
      if snap.cpu.temp_c ~= nil then
        cpu = string.format("%d°C  ·  %s", tonumber(snap.cpu.temp_c), cpu)
      end
      if snap.load then
        cpu = cpu .. string.format(
          "  ·  load %.2f",
          tonumber(snap.load[1]) or 0
        )
      end
      rows[#rows + 1] = { key = tr("tip.cpu", "CPU"), value = cpu }
    end

    if snap.ram then
      rows[#rows + 1] = {
        key = tr("tip.ram", "RAM"),
        value = string.format(
          "%d%%  ·  %.1f / %.1f GiB",
          tonumber(snap.ram.pct) or 0,
          (tonumber(snap.ram.used_mb) or 0) / 1024,
          (tonumber(snap.ram.total_mb) or 0) / 1024
        ),
      }
    end

    if snap.swap_used_mb ~= nil and tonumber(snap.swap_used_mb) > 0 then
      rows[#rows + 1] = {
        key = tr("tip.swap", "Swap"),
        value = string.format("%d MiB", tonumber(snap.swap_used_mb)),
      }
    end

    if snap.disk then
      local srv = snap.disk.srv_pct
      local root = snap.disk.root_pct
      if srv ~= nil or root ~= nil then
        rows[#rows + 1] = {
          key = tr("tip.disk", "Disk"),
          value = diskText("/", root, snap.disk.root_used_gb)
            .. "  ·  "
            .. diskText("/srv", srv, snap.disk.srv_used_gb),
        }
      end
    end

    if snap.containers and snap.containers.running ~= nil then
      rows[#rows + 1] = {
        key = tr("tip.containers", "Containers"),
        value = string.format(
          "%d / %d %s",
          tonumber(snap.containers.running) or 0,
          tonumber(snap.containers.total) or 0,
          tr("tip.running", "running")
        ),
      }
    end

    if snap.uptime_s ~= nil then
      rows[#rows + 1] = { key = tr("tip.uptime", "Uptime"), value = uptimeText(snap.uptime_s) }
    end
  end

  rows[#rows + 1] = { key = tr("tip.left_click", "Left click"), value = tr("tip.open_cockpit", "Open Cockpit") }
  rows[#rows + 1] = { key = tr("tip.right_click", "Right click"), value = tr("tip.refresh", "Refresh now") }
  return rows
end

-- ── render ─────────────────────────────────────────────────────────────────

local function render()
  local state = view()
  local vertical = barWidget.isVertical()
  local children = {}

  children[#children + 1] = ui.glyph({
    name = state.glyph,
    size = 16,
    color = state.color,
  })

  if state.text ~= "" then
    children[#children + 1] = ui.label({
      text = state.text,
      fontSize = 12,
      color = state.color,
      maxLines = 1,
    })
  end

  if boolCfg("show_services", true) and hasServices() then
    children[#children + 1] = ui.button({
      glyph = "apps",
      glyphSize = 14,
      variant = "ghost",
      tooltip = tr("services.open", "Services"),
      onClick = "onServicesClick",
    })
  end

  local container
  if vertical then
    container = ui.column({ gap = 2, align = "center" }, children)
  else
    container = ui.row({ gap = 4, align = "center" }, children)
  end

  barWidget.render(container)
  barWidget.setTooltip(tooltipRows(state))
end

-- ── events ─────────────────────────────────────────────────────────────────

function onClick()
  local url = tostring(cfg("cockpit_url", "http://localhost:9090"))
  if url == "" then
    return
  end
  opener.openCockpit(url, boolCfg("cockpit_app_window", true))
end

function onServicesClick()
  noctalia.togglePanel("pietro/server50:services")
end

function onRightClick()
  loading = true
  render()
  noctalia.state.set(shared.REFRESH, noctalia.nowMs())
end

function update()
  render()
end

function onConfigChanged()
  render()
end

noctalia.state.watch(shared.SNAPSHOT, function(value)
  snapshot = value
  loading = false
  render()
end)

noctalia.setUpdateInterval(5000)
render()
