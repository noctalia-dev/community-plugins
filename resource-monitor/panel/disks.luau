--!nonstrict
local widgets = require("./widgets.luau")
local nav = require("./navigation.luau")
local status = require("./status.luau")
local tr = noctalia.tr
local text, dim, cell = widgets.text, widgets.dim, widgets.cell
local disks = {}

function disks.controls(view)
  local all = {}
  for _, line in ipairs(view.lines) do
    table.insert(all, line.id)
  end
  local direction, name = widgets.parts(view.rank)
  local id = widgets.id(direction, name)
  local rates = view.metric == "read" or view.metric == "write"
  local compare = widgets.button(tr("compare"), nav.compare, nav.toggleCompare, tr("compare-tip"))
  if not nav.compare then
    local nameText = name == "" and tr("all-drives") or widgets.driveName(view, name)
    if rates and #nav.series > 2 then
      nameText = tr("line-count", { count = tostring(#nav.series) })
    end
    return ui.row(
      { gap = 5, align = "center" },
      { text(nameText, 13, "on_surface", "bold", 100), compare }
    )
  end
  return ui.row({ gap = 2, align = "center" }, {
    compare,
    widgets.button(tr("show-all"), rates and #nav.series == #all, function()
      nav.setLines(all, id)
    end, tr("show-all-tip")),
    widgets.button(tr("solo"), rates and #nav.series == 1, function()
      nav.setLines({ id }, id)
    end, tr("solo-tip")),
  })
end

local function rate(view, line)
  local active = view.focus == line.id
  local shown = line.enabled and (view.metric == "read" or view.metric == "write")
  local ink = shown and line.color or dim
  local v = line.value
  -- The checkbox controls visibility. The number picks the series used by
  -- the peak button and rankings. These actions must never cancel each other.
  return ui.row({
    width = 98,
    height = 26,
    radius = 7,
    align = "center",
    fill = active and "primary/0.21" or shown and "on_surface/0.09" or "on_surface/0.035",
  }, {
    ui.row({
      width = 24,
      height = 26,
      align = "center",
      justify = "center",
      tooltip = tr("toggle-line"),
      onClick = function()
        nav.toggleLine(line.id)
      end,
    }, {
      ui.glyph({ name = shown and "square-check-filled" or "square", size = 15, color = ink }),
    }),
    ui.row({
      width = 74,
      height = 26,
      paddingH = 4,
      justify = "end",
      align = "center",
      tooltip = tr(
        "focus-rate",
        { metric = tr("tab." .. line.metric), drive = widgets.driveName(view, line.name) }
      ),
      onClick = function()
        nav.change(line.id)
      end,
    }, {
      text(widgets.number(line.metric, v), 11, ink, active and "bold" or "normal"),
    }),
  })
end

local function cumulative(value)
  if value and value >= 1024 ^ 4 then
    return string.format("%.2f TiB", value / 1024 ^ 4)
  end
  return widgets.number("ram", value)
end

function disks.rows(view)
  if not nav.compare then
    local _, device = widgets.parts(view.rank)
    for i = 1, #view.lines, 2 do
      local read, write = view.lines[i], view.lines[i + 1]
      if read.name == device then
        local name = device == "" and tr("all-drives") or widgets.driveName(view, device)
        return ui.row({ height = 29, gap = 12, align = "center", tooltip = tr("disk-tip") }, {
          cell(203, text(name .. "  ·  " .. tr("since-boot"), 12, dim, "medium", 203)),
          cell(193, text(tr("read-boot") .. "  " .. cumulative(read.bytes), 12, dim), "end"),
          cell(205, text(tr("written") .. "  " .. cumulative(write.bytes), 12, dim), "end"),
        })
      end
    end
  end
  local lat = widgets.color("latency")
  local head = ui.row({
    gap = 4,
    height = 22,
    align = "center",
    tooltip = status.hasUdev and tr("disk-tip") or tr("status.needs-udev"),
  }, {
    cell(121, text(tr("drive"), 12, dim)),
    cell(98, text(tr("tab.read"), 12, dim), "center"),
    cell(98, text(tr("tab.write"), 12, dim), "center"),
    cell(114, text(tr("tab.latency"), 12, view.metric == "latency" and lat or dim), "center"),
    cell(79, text(tr("read-boot"), 11, dim), "end"),
    cell(86, text(tr("written"), 11, dim), "end"),
  })
  local rows = {}
  local scale = 1
  for i = 1, #view.lines, 2 do
    local series = view.mini[widgets.id("latency", view.lines[i].name)]
    if series then
      scale = math.max(scale, table.unpack(series))
    end
  end
  for i = 1, #view.lines, 2 do
    local read, write = view.lines[i], view.lines[i + 1]
    local name = widgets.driveName(view, read.name)
    local info = view.devices[read.name]
    local id = widgets.id("latency", read.name)
    local series = view.mini[id]
    local active = view.focus == id
    local tone = active and lat or dim
    local tint = active and lat
      or view.focus == read.id and read.color
      or view.focus == write.id and write.color
      or "on_surface"
    local title = name .. "  ·  " .. read.name
    local detail = info and info.detail or ""
    if info and info.model ~= "" and info.model ~= name then
      title ..= "\n" .. info.model
    end
    if detail ~= "" and name ~= read.name then
      detail = read.name .. " · " .. detail
    end
    table.insert(
      rows,
      ui.row({ gap = 4, height = 35, align = "center" }, {
        ui.column({
          width = 121,
          clip = true,
          tooltip = title .. "\n" .. tr("pair"),
          onClick = function()
            nav.isolate(read.id, write.id)
          end,
        }, {
          text(name, #name > 18 and 11 or 12, tint, "bold", 121),
          detail ~= "" and text(detail, 10, dim, "normal", 121) or nil,
        }),
        rate(view, read),
        rate(view, write),
        ui.row({
          width = 114,
          height = 26,
          align = "center",
          paddingH = 6,
          radius = 7,
          justify = "space_between",
          fill = active and "primary/0.2" or "on_surface/0.04",
          tooltip = tr("latency-tip", { drive = name }),
          onClick = function()
            nav.change(id)
          end,
        }, {
          widgets.tiny(series, 38, 16, tone, scale, view.breaks),
          text(
            widgets.number("latency", view.readings[id]),
            11,
            tone,
            active and "bold" or "normal"
          ),
        }),
        cell(79, text(cumulative(read.bytes), 11, dim), "end"),
        cell(86, text(cumulative(write.bytes), 11, dim), "end"),
      })
    )
  end
  local h = math.min(4, #rows) * 35 + 31
  return ui.column(
    { height = h, clip = true, align = "stretch" },
    { head, ui.scroll({ flexGrow = 1, gap = 0, align = "stretch" }, rows) }
  )
end
return disks
