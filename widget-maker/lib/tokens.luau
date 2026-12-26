--!nonstrict
-- Live Noctalia API token resolver and catalog for Widget Maker.

local M = {}

local DAYS_SHORT = { "SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT" }
local DAYS_FULL = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }
local MONTHS_SHORT = { "JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC" }
local MONTHS_FULL = {
  "January", "February", "March", "April", "May", "June",
  "July", "August", "September", "October", "November", "December",
}

local function pad2(n)
  local v = tonumber(n) or 0
  return string.format("%02d", math.floor(v))
end

local function fmtBytesRate(bps)
  local v = tonumber(bps)
  if not v or v < 0 then
    return "--"
  end
  if v >= 1048576 then
    return string.format("%.1f MB/s", v / 1048576)
  elseif v >= 1024 then
    return string.format("%.0f KB/s", v / 1024)
  end
  return string.format("%.0f B/s", v)
end

local function fmtGb(mb)
  local v = tonumber(mb)
  if not v then
    return "--"
  end
  return string.format("%.1f", v / 1024)
end

local function fmtBytesGb(bytes)
  local v = tonumber(bytes)
  if not v then
    return "--"
  end
  return string.format("%.1f", v / 1073741824)
end

local function fmtPct(value)
  local v = tonumber(value)
  if not v then
    return "--"
  end
  return tostring(math.floor(math.max(0, math.min(100, v)) + 0.5))
end

local function fmtTemp(value)
  local v = tonumber(value)
  if not v or v <= 0 then
    return "--"
  end
  return tostring(math.floor(v + 0.5))
end

local function findOutput(outputs, outputName)
  if type(outputs) ~= "table" or #outputs == 0 then
    return nil, 1
  end
  if type(outputName) == "string" and outputName ~= "" then
    for i, o in ipairs(outputs) do
      if type(o) == "table" and o.name == outputName then
        return o, i
      end
    end
  end
  for i, o in ipairs(outputs) do
    if type(o) == "table" and o.focused then
      return o, i
    end
  end
  return outputs[1], 1
end

local EDID_VENDORS = {
  ["Samsung Electric Company"] = "Samsung",
  ["LG Electronics"] = "LG",
  ["Dell Inc."] = "Dell",
  ["Acer Technologies"] = "Acer",
  ["Microstep"] = "MSI",
  ["Micro-Star International"] = "MSI",
  ["ASUSTek COMPUTER INC"] = "ASUS",
  ["Lenovo Group Limited"] = "Lenovo",
  ["Hewlett Packard"] = "HP",
  ["BOE Technology Group Co., Ltd"] = "BOE",
  ["AU Optronics"] = "AUO",
  ["Chimei Innolux Corporation"] = "Innolux",
}

local function cleanMonitorDesc(rawDesc, monName)
  local s = tostring(rawDesc or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if s == "" then return "" end
  if type(monName) == "string" and monName ~= "" then
    local escaped = monName:gsub("([%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1")
    s = s:gsub("%s*%(" .. escaped .. "%)%s*$", "")
  end
  for longName, shortName in pairs(EDID_VENDORS) do
    if s == longName then
      s = shortName
      break
    elseif s:sub(1, #longName + 1) == longName .. " " then
      s = shortName .. s:sub(#longName + 1)
      break
    end
  end
  return s:gsub("^%s+", ""):gsub("%s+$", "")
end

local function parseRefreshHz(out)
  local raw = tonumber(out.refreshRate)
    or tonumber(out.refresh_rate)
    or tonumber(out.refreshHz)
    or tonumber(out.refresh_hz)
    or tonumber(out.hz)
    or tonumber(out.refreshMhz)
    or tonumber(out.refresh_mhz)
    or 0
  if raw > 1000 then
    raw = raw / 1000
  end
  return raw
end

local function formatScale(scale)
  local s = tonumber(scale) or 1
  if math.abs(s - math.floor(s)) < 0.01 then
    return tostring(math.floor(s))
  end
  return string.format("%.2g", s)
end

function M.buildContext(snapshot, outputName, opts)
  snapshot = type(snapshot) == "table" and snapshot or {}
  opts = type(opts) == "table" and opts or {}

  local now = os.time()
  local d = os.date("*t", now) or {
    year = 2026, month = 1, day = 1, wday = 1,
    hour = 0, min = 0, sec = 0,
  }

  local use24h = opts.use24h ~= false
  local h24 = d.hour or 0
  local h12 = h24 % 12
  if h12 == 0 then h12 = 12 end
  local ampm = h24 >= 12 and "PM" or "AM"
  local displayHour = use24h and pad2(h24) or pad2(h12)
  local timeHm = displayHour .. ":" .. pad2(d.min)
  local timeHms = timeHm .. ":" .. pad2(d.sec)
  local time12h = string.format("%d:%s %s", h12, pad2(d.min), ampm)

  local wday = d.wday or 1
  local month = d.month or 1
  local wShort = DAYS_SHORT[wday] or "SUN"
  local wFull = DAYS_FULL[wday] or "Sunday"
  local mShort = MONTHS_SHORT[month] or "JAN"
  local mFull = MONTHS_FULL[month] or "January"
  local dateDots = string.format("%04d.%s.%s", d.year, pad2(month), pad2(d.day))
  local dateIso = string.format("%04d-%s-%s", d.year, pad2(month), pad2(d.day))
  local dateLong = string.format("%s, %s %d, %04d", wFull, mFull, d.day, d.year)

  local outputs = snapshot.outputs or {}
  local targetName = outputName
  if (type(targetName) ~= "string" or targetName == "") and type(snapshot.focusedOutput) == "string" then
    targetName = snapshot.focusedOutput
  end
  local out, outIndex = findOutput(outputs, targetName)
  out = type(out) == "table" and out or {}

  local monName = tostring(out.name or targetName or "DISPLAY")
  local monDesc = cleanMonitorDesc(out.description or "", monName)
  local monMake = tostring(out.make or "")
  local monModel = tostring(out.model or "")
  if monDesc == "" then
    local joined = cleanMonitorDesc(((monMake .. " " .. monModel):gsub("^%s+", ""):gsub("%s+$", "")), monName)
    monDesc = joined ~= "" and joined or "MONITOR"
  end
  local monW = tonumber(out.width) or 0
  local monH = tonumber(out.height) or 0
  local monHz = parseRefreshHz(out)
  local monHzRounded = monHz > 0 and tostring(math.floor(monHz + 0.5)) or "--"
  local monScale = formatScale(out.scale)
  local monRes = (monW > 0 and monH > 0) and (tostring(math.floor(monW)) .. "×" .. tostring(math.floor(monH))) or "--"

  local stats = type(snapshot.stats) == "table" and snapshot.stats or {}
  local cpu = type(stats.cpu) == "table" and stats.cpu or {}
  local ram = type(stats.ram) == "table" and stats.ram or {}
  local swap = type(stats.swap) == "table" and stats.swap or {}
  local gpu = type(stats.gpu) == "table" and stats.gpu or {}
  local net = type(stats.net) == "table" and stats.net or {}
  local loadAvg = type(stats.loadAvg) == "table" and stats.loadAvg or {}

  local swapPct = nil
  if tonumber(swap.usedMb) and tonumber(swap.totalMb) and tonumber(swap.totalMb) > 0 then
    swapPct = (tonumber(swap.usedMb) / tonumber(swap.totalMb)) * 100
  end
  local vramPct = nil
  if tonumber(gpu.vramUsedBytes) and tonumber(gpu.vramTotalBytes) and tonumber(gpu.vramTotalBytes) > 0 then
    vramPct = (tonumber(gpu.vramUsedBytes) / tonumber(gpu.vramTotalBytes)) * 100
  end

  local disk = type(snapshot.disk) == "table" and snapshot.disk or {}
  local diskPct = nil
  if tonumber(disk.usedBytes) and tonumber(disk.totalBytes) and tonumber(disk.totalBytes) > 0 then
    diskPct = (tonumber(disk.usedBytes) / tonumber(disk.totalBytes)) * 100
  end

  local media = type(snapshot.media) == "table" and snapshot.media or {}
  local host = tostring(snapshot.host or "HOST")
  local user = tostring(snapshot.user or "user")
  local osName = tostring(snapshot.os or "Linux")
  local kernel = tostring(snapshot.kernel or "linux")
  local uptime = tostring(snapshot.uptime or "--")
  local compositor = tostring(snapshot.compositor or "WAYLAND")
  local darkMode = snapshot.isDarkMode == true
  local modeLabel = darkMode and "Dark" or "Light"

  local values = {
    -- Time & Date
    time_hm = timeHm,
    time_hms = timeHms,
    time_12h = time12h,
    hour = displayHour,
    hour_12 = pad2(h12),
    minute = pad2(d.min),
    second = pad2(d.sec),
    ampm = ampm,
    date_iso = dateIso,
    date_dots = dateDots,
    date_long = dateLong,
    weekday = wFull,
    weekday_short = wShort,
    day = pad2(d.day),
    month = pad2(month),
    month_name = mFull,
    month_short = mShort,
    year = tostring(d.year),
    timezone = tostring(os.date("%Z", now) or "LOCAL"),

    -- Display / Monitor
    monitor_name = monName,
    monitor_desc = monDesc,
    monitor_make = monMake,
    monitor_model = monModel,
    monitor_width = monW > 0 and tostring(math.floor(monW)) or "--",
    monitor_height = monH > 0 and tostring(math.floor(monH)) or "--",
    monitor_resolution = monRes,
    monitor_hz = monHzRounded,
    monitor_scale = monScale,
    monitor_x = tostring(math.floor(tonumber(out.x) or 0)),
    monitor_y = tostring(math.floor(tonumber(out.y) or 0)),
    monitor_index = tostring(outIndex),
    monitor_index_p2 = pad2(outIndex),
    monitor_count = tostring(math.max(1, #outputs)),
    monitor_focused = tostring(snapshot.focusedOutput or monName),
    wallpaper_path = tostring(snapshot.wallpaperPath or ""),

    -- System Stats
    cpu_pct = fmtPct(cpu.usagePercent),
    cpu_temp = fmtTemp(cpu.tempC),
    ram_pct = fmtPct(ram.usagePercent),
    ram_used_gb = fmtGb(ram.usedMb),
    ram_total_gb = fmtGb(ram.totalMb),
    ram_used_mb = tonumber(ram.usedMb) and tostring(math.floor(tonumber(ram.usedMb))) or "--",
    ram_total_mb = tonumber(ram.totalMb) and tostring(math.floor(tonumber(ram.totalMb))) or "--",
    swap_pct = fmtPct(swapPct),
    swap_used_gb = fmtGb(swap.usedMb),
    swap_total_gb = fmtGb(swap.totalMb),
    gpu_pct = fmtPct(gpu.usagePercent),
    gpu_temp = fmtTemp(gpu.tempC),
    vram_pct = fmtPct(vramPct),
    vram_used_gb = fmtBytesGb(gpu.vramUsedBytes),
    vram_total_gb = fmtBytesGb(gpu.vramTotalBytes),
    load_1 = tonumber(loadAvg[1]) and string.format("%.2f", tonumber(loadAvg[1])) or "--",
    load_5 = tonumber(loadAvg[2]) and string.format("%.2f", tonumber(loadAvg[2])) or "--",
    load_15 = tonumber(loadAvg[3]) and string.format("%.2f", tonumber(loadAvg[3])) or "--",
    net_rx = fmtBytesRate(net.rxBytesPerSec),
    net_tx = fmtBytesRate(net.txBytesPerSec),
    disk_pct = fmtPct(diskPct),
    disk_free_gb = fmtBytesGb(disk.freeBytes or disk.availableBytes),
    disk_used_gb = fmtBytesGb(disk.usedBytes),
    disk_total_gb = fmtBytesGb(disk.totalBytes),
    disk_mount = tostring(disk.mount or "/"),

    -- Host & Session
    host = host,
    host_upper = host:upper(),
    host_initial = host:sub(1, 1):upper(),
    user = user,
    os = osName,
    os_upper = osName:upper(),
    kernel = kernel,
    uptime = uptime,
    compositor = compositor,
    compositor_upper = compositor:upper(),
    mode = modeLabel,
    mode_upper = modeLabel:upper(),

    -- Media Player
    media_title = tostring(media.title ~= nil and media.title ~= "" and media.title or "Nothing Playing"),
    media_artist = tostring(media.artist ~= nil and media.artist ~= "" and media.artist or ""),
    media_album = tostring(media.album ~= nil and media.album ~= "" and media.album or ""),
    media_status = tostring(media.status ~= nil and media.status ~= "" and media.status or "Stopped"),
    media_player = tostring(media.player ~= nil and media.player ~= "" and media.player or ""),
  }

  local ratios = {
    cpu_pct = math.max(0, math.min(1, (tonumber(cpu.usagePercent) or 0) / 100)),
    ram_pct = math.max(0, math.min(1, (tonumber(ram.usagePercent) or 0) / 100)),
    swap_pct = math.max(0, math.min(1, (swapPct or 0) / 100)),
    gpu_pct = math.max(0, math.min(1, (tonumber(gpu.usagePercent) or 0) / 100)),
    vram_pct = math.max(0, math.min(1, (vramPct or 0) / 100)),
    disk_pct = math.max(0, math.min(1, (diskPct or 0) / 100)),
  }

  return {
    values = values,
    ratios = ratios,
  }
end

function M.resolve(template, ctx)
  if type(template) ~= "string" then
    return ""
  end
  local values = (type(ctx) == "table" and type(ctx.values) == "table") and ctx.values or {}
  local result = template:gsub("{{([a-zA-Z0-9_]+)}}", function(key)
    local v = values[key]
    if v == nil then
      return ""
    end
    return tostring(v)
  end)
  return result
end

function M.ratio(tokenName, ctx)
  if type(ctx) == "table" and type(ctx.ratios) == "table" then
    local r = ctx.ratios[tokenName]
    if type(r) == "number" then
      return r
    end
  end
  return 0
end

M.CATALOG = {
  { category = "Time & Date", key = "time_hm", desc = "Current time (HH:MM)" },
  { category = "Time & Date", key = "time_hms", desc = "Current time with seconds" },
  { category = "Time & Date", key = "time_12h", desc = "12-hour time with AM/PM" },
  { category = "Time & Date", key = "hour", desc = "Hour (00-23 or 01-12)" },
  { category = "Time & Date", key = "minute", desc = "Minute (00-59)" },
  { category = "Time & Date", key = "second", desc = "Second (00-59)" },
  { category = "Time & Date", key = "ampm", desc = "AM or PM" },
  { category = "Time & Date", key = "date_dots", desc = "Date (YYYY.MM.DD)" },
  { category = "Time & Date", key = "date_iso", desc = "Date (YYYY-MM-DD)" },
  { category = "Time & Date", key = "date_long", desc = "Full formatted date" },
  { category = "Time & Date", key = "weekday_short", desc = "Short weekday (SUN-SAT)" },
  { category = "Time & Date", key = "weekday", desc = "Full weekday name" },
  { category = "Time & Date", key = "month_short", desc = "Short month (JAN-DEC)" },
  { category = "Time & Date", key = "month_name", desc = "Full month name" },
  { category = "Time & Date", key = "day", desc = "Day of month (01-31)" },
  { category = "Time & Date", key = "month", desc = "Month number (01-12)" },
  { category = "Time & Date", key = "year", desc = "4-digit year" },
  { category = "Time & Date", key = "timezone", desc = "System timezone" },

  { category = "Display", key = "monitor_name", desc = "Output connector (e.g. DP-1)" },
  { category = "Display", key = "monitor_desc", desc = "Monitor description / make + model" },
  { category = "Display", key = "monitor_resolution", desc = "Resolution (e.g. 1920×1080)" },
  { category = "Display", key = "monitor_width", desc = "Output width in pixels" },
  { category = "Display", key = "monitor_height", desc = "Output height in pixels" },
  { category = "Display", key = "monitor_hz", desc = "Refresh rate in Hz" },
  { category = "Display", key = "monitor_scale", desc = "Display scale factor" },
  { category = "Display", key = "monitor_index_p2", desc = "Display number (01, 02...)" },
  { category = "Display", key = "monitor_count", desc = "Total connected monitors" },
  { category = "Display", key = "monitor_x", desc = "Monitor X origin" },
  { category = "Display", key = "monitor_y", desc = "Monitor Y origin" },
  { category = "Display", key = "monitor_focused", desc = "Currently focused output" },
  { category = "Display", key = "wallpaper_path", desc = "Active wallpaper file path" },

  { category = "System Stats", key = "cpu_pct", desc = "CPU usage percent" },
  { category = "System Stats", key = "cpu_temp", desc = "CPU temperature (°C)" },
  { category = "System Stats", key = "ram_pct", desc = "RAM usage percent" },
  { category = "System Stats", key = "ram_used_gb", desc = "RAM used (GiB)" },
  { category = "System Stats", key = "ram_total_gb", desc = "RAM total (GiB)" },
  { category = "System Stats", key = "ram_used_mb", desc = "RAM used (MiB)" },
  { category = "System Stats", key = "ram_total_mb", desc = "RAM total (MiB)" },
  { category = "System Stats", key = "swap_pct", desc = "Swap usage percent" },
  { category = "System Stats", key = "swap_used_gb", desc = "Swap used (GiB)" },
  { category = "System Stats", key = "swap_total_gb", desc = "Swap total (GiB)" },
  { category = "System Stats", key = "gpu_pct", desc = "GPU usage percent" },
  { category = "System Stats", key = "gpu_temp", desc = "GPU temperature (°C)" },
  { category = "System Stats", key = "vram_pct", desc = "VRAM usage percent" },
  { category = "System Stats", key = "vram_used_gb", desc = "VRAM used (GiB)" },
  { category = "System Stats", key = "vram_total_gb", desc = "VRAM total (GiB)" },
  { category = "System Stats", key = "load_1", desc = "1-min load average" },
  { category = "System Stats", key = "load_5", desc = "5-min load average" },
  { category = "System Stats", key = "load_15", desc = "15-min load average" },
  { category = "System Stats", key = "net_rx", desc = "Network download speed" },
  { category = "System Stats", key = "net_tx", desc = "Network upload speed" },
  { category = "System Stats", key = "disk_pct", desc = "Primary disk usage percent" },
  { category = "System Stats", key = "disk_used_gb", desc = "Primary disk used (GiB)" },
  { category = "System Stats", key = "disk_free_gb", desc = "Primary disk free (GiB)" },
  { category = "System Stats", key = "disk_total_gb", desc = "Primary disk total (GiB)" },
  { category = "System Stats", key = "disk_mount", desc = "Primary disk mount path" },

  { category = "Host & Session", key = "host", desc = "Hostname" },
  { category = "Host & Session", key = "host_upper", desc = "Hostname (UPPERCASE)" },
  { category = "Host & Session", key = "host_initial", desc = "First letter of hostname" },
  { category = "Host & Session", key = "user", desc = "Current username" },
  { category = "Host & Session", key = "os", desc = "Operating system name" },
  { category = "Host & Session", key = "os_upper", desc = "OS name (UPPERCASE)" },
  { category = "Host & Session", key = "kernel", desc = "Kernel version" },
  { category = "Host & Session", key = "uptime", desc = "System uptime" },
  { category = "Host & Session", key = "compositor", desc = "Wayland compositor" },
  { category = "Host & Session", key = "compositor_upper", desc = "Compositor (UPPERCASE)" },
  { category = "Host & Session", key = "mode", desc = "Theme mode (Dark/Light)" },
  { category = "Host & Session", key = "mode_upper", desc = "Theme mode (DARK/LIGHT)" },

  { category = "Media", key = "media_title", desc = "Active track title" },
  { category = "Media", key = "media_artist", desc = "Active track artist" },
  { category = "Media", key = "media_album", desc = "Active track album" },
  { category = "Media", key = "media_status", desc = "Playback status" },
  { category = "Media", key = "media_player", desc = "Media player name" },
}

return M
