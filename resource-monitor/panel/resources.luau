--!nonstrict
local widgets = require("./widgets.luau")
local nav = require("./navigation.luau")
local status = require("./status.luau")
local tr = noctalia.tr
local text, dim, number, warn = widgets.text, widgets.dim, widgets.number, widgets.warn
local applications = require("./applications.luau")
local history = require("./graph.luau")
local disks = require("./disks.luau")
local graphics = require("./graphics.luau")

local cards = {
  { "cpu", tr("cpu"), "cpu", "primary", { "cpu", "cpuPressure" } },
  { "ram", tr("ram"), "device-desktop", "secondary", { "ram", "swap", "memoryPressure" } },
  { "gpu", tr("gpu"), "device-gamepad-2", "error", { "gpu", "vram", "encode", "decode", "video" } },
  { "down", tr("down"), "arrows-transfer-up-down", "tertiary", { "down", "up" } },
  { "write", tr("write"), "database", "primary", { "read", "write", "latency", "ioPressure" } },
}
local accents = { "#82aaff", "#bb9af7", "#f7a8b8", "#9ece6a", "#e0af68" }
if noctalia.isDarkMode() then
  for i, card in ipairs(cards) do
    card[4] = accents[i]
  end
end
local function tile(view, card, expandable, compact)
  local main, title, icon, color, alt = table.unpack(card)
  local active = table.find(alt, view.metric) ~= nil
  local key = active and (view.metric == "up" or view.metric == "read") and view.metric or main
  local u = view.usage
  local v = u[key]
  local info = ""
  if key == "cpu" then
    info = u.cpuTemp and (u.cpuTemp .. "°C") or ""
  elseif key == "gpu" then
    if view.gpus and #view.gpus > 1 then
      title ..= " " .. view.selectedGPU
    end
    info = u.gpuTemp and (u.gpuTemp .. "°C") or ""
  elseif key == "ram" then
    info = string.format("%.0f%%", widgets.pct(view, key, v))
  elseif key == "down" or key == "up" then
    info = key == "down" and "↑ " .. number("up", u.up) or "↓ " .. number("down", u.down)
  else
    info = tr("total-" .. key)
  end
  local missing = main == "gpu" and not v
  local caption
  if missing then
    caption = not noctalia.getConfig("gpu") and "disabled"
      or view.gpuPaused and "paused"
      or not status.hasGPU and "not-installed"
      or "no-data"
  end
  local prefix = key == "down" and "↓ " or key == "up" and "↑ " or ""
  local load = widgets.pct(view, key, v)
  local heading = ui.row({ gap = 5, align = "center" }, {
    ui.glyph({ name = icon, size = 15, color = color }),
    text(title, 13, active and color or "on_surface", "bold"),
  })
  -- With a device list open, fit the reading and sparkline on one row.
  local reading = missing and text(tr("status." .. caption), 15, dim, "bold")
    or text(prefix .. number(key, v), compact and 15 or 18, warn(load, "on_surface"), "bold")
  local spark
  if not missing then
    spark = widgets.tiny(
      view.mini[key],
      compact and 52 or 158,
      compact and 18 or 26,
      warn(load, color),
      (key == "cpu" or key == "gpu") and 100 or u[key .. "Total"],
      view.breaks
    )
    if compact then
      reading, spark = widgets.between(reading, spark), nil
    end
  end
  return ui.column({
    align = "stretch",
    flexGrow = 1,
    justify = compact and "center" or missing and "start" or "space_between",
    radius = 13,
    paddingH = 13,
    paddingV = compact and 7 or 12,
    gap = missing and 9 or 6,
    fill = active and "primary/0.17" or "on_surface/0.045",
    tooltip = status.note(view, key),
    onClick = function()
      nav.sidebar(main, expandable)
    end,
  }, {
    widgets.between(heading, expandable and ui.row({ align = "center", gap = 3 }, {
      text(info, 10, dim, "normal", 64),
      ui.glyph({
        name = nav.collapsed and "chevron-right" or "chevron-down",
        size = 15,
        color = dim,
      }),
    }) or text(info, 11, dim)),
    reading,
    spark,
  })
end
local function coreRows(view, color)
  local byId = {}
  for i, id in ipairs(view.ids) do
    byId[id] = view.threads[i]
  end
  local blocks = {}
  for i, ids in ipairs(view.cores) do
    local mean = 0
    for _, id in ipairs(ids) do
      mean += byId[id] or 0
    end
    for j = 1, #ids, 2 do
      table.insert(blocks, { i = i, ids = { ids[j], ids[j + 1] }, avg = mean / #ids })
    end
  end
  local pages = math.ceil(#blocks / 8)
  local page = math.clamp(nav.page, 1, pages)
  local rows = {}
  local offset = (page - 1) * 8
  for start = offset + 1, math.min(offset + 8, #blocks), 4 do
    local cards = {}
    for i = start, math.min(start + 3, #blocks) do
      local b = blocks[i]
      local tint = warn(b.avg, color)
      local lines = {
        ui.row({ justify = "space_between", align = "center" }, {
          text(tr("core", { id = tostring(b.i - 1) }), 12, dim, "bold"),
          widgets.tiny(view.coreSeries[b.i] or { 0 }, 46, 17, tint, 100, view.breaks),
          text(string.format("%.0f%%", b.avg), 12, tint, "bold"),
        }),
      }
      for _, id in ipairs(b.ids) do
        local v = byId[id]
        table.insert(
          lines,
          ui.row({ justify = "space_between", align = "center" }, {
            widgets.cell(28, text("T" .. id, 10, dim)),
            widgets.meter(v / 100, 64, warn(v, color)),
            widgets.cell(32, text(string.format("%.0f%%", v), 11, warn(v, "on_surface")), "end"),
          })
        )
      end
      table.insert(
        cards,
        ui.column({
          paddingH = 10,
          paddingV = 6,
          width = 154,
          height = 72,
          gap = 2,
          align = "stretch",
          radius = 10,
          tooltip = tr("core-tip"),
          fill = "on_surface/0.055",
        }, lines)
      )
    end
    table.insert(rows, ui.row({ gap = 8 }, cards))
  end
  return ui.column({ gap = 7 }, rows), pages, page
end
local function stat(title, value, color, tip)
  return ui.column(
    { width = 206, fill = "on_surface/0.05", radius = 10, gap = 4, padding = 10, tooltip = tip },
    {
      text(title, 12, dim),
      text(value, 16, color, "bold"),
    }
  )
end
local function memory(view, color)
  local u = view.usage
  return ui.row({ gap = 10 }, {
    stat(tr("private"), number("ram", u.apps), color, tr("memory-tip")),
    stat(tr("cache"), number("ram", u.cache), "primary", tr("memory-tip")),
    stat(tr("available"), number("ram", u.available), "tertiary", tr("memory-tip")),
  })
end
local function tiles(view, card, colors, device)
  local items = {}
  for _, key in ipairs(card[5]) do
    local system = key:find("Pressure") or key == "latency"
    local video = key == "video" or key == "encode" or key == "decode"
    if (not video or view.mini[key] or key == view.metric) and (not system or view.app == "") then
      local scoped = key == "read" or key == "write" or key == "latency"
      local id = widgets.id(
        key,
        scoped and device or (key == "up" or key == "down") and view.interface or ""
      )
      table.insert(items, { key = key, id = id })
    end
  end
  local width = (640 - 8 * (#items - 1)) / #items
  local nodes = {}
  for _, item in ipairs(items) do
    local key, id = item.key, item.id
    local active = key == view.metric
    local source = view.app ~= "" and ("app:" .. id) or id
    local series = view.mini[source]
    local value = view.readings[source]
    local ink = active and colors[key] or dim
    local title = status.label("tab", key)
    local tip = status.note(view, key)
    if view.app ~= "" then
      tip = view.app .. " · " .. tip
    end
    if device ~= "" and key ~= "ioPressure" then
      tip = widgets.driveName(view, device) .. " · " .. tip
    end
    if not active then
      tip = tr("metric-tip", { metric = title }) .. "\n" .. tip
    end
    local small = width < 170
    local spark =
      widgets.tiny(series, math.min(94, math.floor(width * 0.31)), 17, ink, nil, view.breaks)
    table.insert(
      nodes,
      ui.column({
        width = width,
        height = 54,
        gap = 2,
        paddingV = 5,
        paddingH = small and 7 or 10,
        radius = 10,
        align = "stretch",
        fill = active and "primary/0.18" or "on_surface/0.05",
        tooltip = tip,
        onClick = function()
          nav.change(id, view.app)
        end,
      }, {
        widgets.between(
          text(title, 12, active and "on_surface" or dim, "bold", width * 0.61),
          spark
        ),
        text(number(key, value), small and 16 or 17, active and ink or "on_surface", "bold"),
      })
    )
  end
  return ui.row({ gap = 8 }, nodes)
end

local function detail(view, card)
  local key = view.metric
  local rank, device = widgets.parts(view.rank)
  local colors = {}
  for _, metric in ipairs(card[5]) do
    colors[metric] = widgets.color(metric, card[4])
  end
  for _, line in ipairs(view.lines or {}) do
    if line.name == device then
      colors[line.metric] = line.color
    end
  end
  local extra
  if card[1] == "cpu" then
    local pages, page
    extra, pages, page = coreRows(view, card[4])
    if pages > 1 then
      local controls = {}
      for _, delta in ipairs({ -1, 1 }) do
        table.insert(
          controls,
          ui.button({
            glyph = delta < 0 and "chevron-left" or "chevron-right",
            controlSize = "sm",
            variant = "ghost",
            enabled = page + delta >= 1 and page + delta <= pages,
            onClick = function()
              nav.setPage(page + delta)
            end,
          })
        )
        if delta < 0 then
          table.insert(
            controls,
            text(
              tr("threads", { cores = tostring(#view.cores), threads = tostring(#view.ids) })
                .. "   "
                .. page
                .. "/"
                .. pages,
              12,
              dim
            )
          )
        end
      end
      extra = ui.column({ gap = 4 }, { ui.row({ gap = 6, align = "center" }, controls), extra })
    end
  elseif card[1] == "ram" then
    extra = memory(view, card[4])
  elseif card[1] == "gpu" then
    extra = graphics.details(view)
  elseif card[1] == "down" then
    extra = widgets.between(
      text(tr(view.interface ~= "" and "net-global-tip" or "net-tip"), 12, dim, "normal", 412),
      text(
        "≈  ↓ "
          .. widgets.bytes(view.traffic[1])
          .. "     ↑ "
          .. widgets.bytes(view.traffic[2]),
        12,
        dim
      )
    )
  elseif view.lines then
    extra = disks.rows(view)
  else
    extra = text(tr(device ~= "" and "groups-tip" or "app-io"), 12, dim)
  end
  local showApps = card[1] ~= "gpu"
    or (not view.gpuPaused and not status.missingGraphics(view, key))
  local nodes = {
    tiles(view, card, colors, device),
    history(view, key, colors[key]),
    extra,
    showApps and applications.rankings(view, rank, colors[rank]) or nil,
  }
  return ui.column({ width = 640, align = "stretch", gap = 10, flexGrow = 1 }, nodes)
end
return { cards = cards, tile = tile, detail = detail, driveControls = disks.controls }
