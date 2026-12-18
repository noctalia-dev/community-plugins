--!nonstrict
local widgets = require("./widgets.luau")
local nav = require("./navigation.luau")
local status = require("./status.luau")
local tr = noctalia.tr
local text, dim, cell = widgets.text, widgets.dim, widgets.cell

local iconCache = {}
local friendly = {
  obs = { "OBS Studio", "com.obsproject.Studio" },
  chrome = { "Google Chrome", "google-chrome" },
  ["qbittorrent-nox"] = { "qBittorrent", "qbittorrent" },
  qbittorrent = { "qBittorrent", "qbittorrent" },
  ["code"] = { "Visual Studio Code", "code" },
  ["steamwebhelper"] = { "Steam Web Helper", "steam" },
  ["ffmpeg"] = { "FFmpeg", "ffmpeg" },
}
local function title(name)
  if friendly[name] then
    return friendly[name][1]
  end
  return (name:gsub("^%l", string.upper))
end
local function icon(name)
  local id = friendly[name] and friendly[name][2] or name
  if iconCache[id] == nil then
    iconCache[id] = id:match("^[%w_%.%-]+$") and noctalia.appIconPath(id, 32) or false
  end
  if iconCache[id] then
    return ui.image({ path = iconCache[id], width = 18, height = 18, fit = "contain" })
  end
  return ui.glyph({ name = "app-window", size = 17, color = dim })
end
local function rankings(view, key, color)
  local app = view.app
  local _, drive = widgets.parts(view.rank)
  local grouped = drive ~= ""
  local scale = math.max(0.001, view.rows[1] and view.rows[1].value or 0)
  local rows = {}
  local function tail(value)
    local tint = widgets.warn(widgets.pct(view, key, value), color)
    local label = widgets.number(key, value, true)
    return ui.row({ gap = 16, align = "center" }, {
      widgets.meter(value / scale, 146, tint),
      cell(102, text(label, 12, tint, "bold"), "end"),
    })
  end
  local function more()
    table.insert(rows, widgets.button(tr("more"), false, nav.more))
  end
  for index, entry in ipairs(view.rows) do
    if index > nav.limit then
      more()
      break
    end
    local name = entry.name
    local count = grouped and 0 or #entry.members
    local show = nav.expanded == name or app ~= ""
    local arrow = ui.row({
      width = 22,
      height = 26,
      align = "center",
      justify = "center",
      tooltip = tr("expand"),
      onClick = function()
        nav.expand(name)
      end,
    }, {
      ui.glyph({ name = show and "chevron-down" or "chevron-right", size = 15, color = dim }),
    })
    local openApp = ui.row({
      gap = 8,
      height = 27,
      align = "center",
      tooltip = name .. " · " .. tr("app-tip"),
      onClick = function()
        nav.change(view.rank, app == "" and name or "")
      end,
    }, {
      icon(name),
      cell(206, text(title(name), 13, "on_surface", "medium")),
      cell(
        76,
        text(
          grouped and ""
            or count > 1 and "×" .. count
            or entry.members[1].pid > 0 and "PID " .. tostring(entry.members[1].pid)
            or "Docker",
          11,
          dim
        ),
        "end"
      ),
      tail(entry.value),
    })
    table.insert(
      rows,
      ui.row({
        key = "app-" .. name,
        gap = 8,
        align = "center",
        fill = show and "primary/0.10" or "on_surface/0",
        radius = 7,
      }, {
        count > 1 and app == "" and arrow or widgets.box(22, 1, "on_surface/0"),
        openApp,
      })
    )
    if show and not grouped then
      for j, member in ipairs(entry.members) do
        if j > nav.limit then
          more()
          break
        end
        local pid = member.pid > 0 and "PID " .. member.pid or "Docker"
        local label = member.role and tr("process." .. member.role)
        table.insert(
          rows,
          ui.row({ height = 24, align = "center", gap = 8 }, {
            widgets.box(49, 1, "on_surface/0"),
            cell(204, text(label or pid, 12, label and "on_surface" or dim, "normal", 204)),
            cell(76, text(label and pid or "", 11, dim), "end"),
            tail(member.value),
          })
        )
      end
    end
  end
  if key == "down" or key == "up" then
    if not view.tcp then
      table.insert(rows, 1, text(status.networkMessage(), 12, dim))
      if view.docker then
        table.insert(rows, 2, text(tr("status.network-partial"), 12, dim))
      end
    end
    if noctalia.getConfig("docker") and not view.docker then
      table.insert(
        rows,
        1,
        text(tr(status.hasDocker and "status.docker-access" or "status.needs-docker"), 12, dim)
      )
    end
  end
  if #rows == 0 then
    local message = app ~= "" and tr("no-app") or tr("idle")
    if grouped then
      message = tr(view.groupIO and "group-idle" or "group-unavailable")
    elseif (key == "write" or key == "read") and #view.drives == 0 then
      message = tr("no-drives")
    end
    table.insert(rows, text(message, 13, dim))
  end
  local scope = grouped and widgets.driveName(view, drive) or tr("all-drives")
  local label = tr("tab." .. key) .. "  ·  " .. tr(app == "" and "apps" or "processes")
  if grouped then
    label = tr("tab." .. key) .. "  ·  " .. scope .. "  ·  " .. tr("groups")
  elseif key == "read" or key == "write" then
    label = tr("tab." .. key)
      .. "  ·  "
      .. scope
      .. "  ·  "
      .. tr(app == "" and "apps" or "processes")
  end
  local heading = ui.row(
    { tooltip = grouped and tr("groups-tip") or status.note(view, key), width = 438, clip = true },
    { text(label, 14, "on_surface", "bold", 436) }
  )
  if view.metric == "latency" or view.metric == "ioPressure" then
    local tabs = {}
    for _, metric in ipairs({ "read", "write" }) do
      table.insert(
        tabs,
        widgets.button(tr("tab." .. metric), metric == key, function()
          nav.rank(metric)
        end)
      )
    end
    table.insert(
      tabs,
      text(scope .. "  ·  " .. tr(grouped and "groups" or "apps"), 12, dim, "bold", 244)
    )
    heading = ui.row({ gap = 4, align = "center", tooltip = tr("related") }, tabs)
  end
  return ui.column({ gap = 6, align = "stretch", flexGrow = 1 }, {
    widgets.between(
      heading,
      text(
        view.pinned and (tr("pin") .. "  " .. widgets.timeLabel(view, view.time))
          or tr("refresh", { interval = tostring(view.interval) }),
        12,
        view.pinned and widgets.pinColor or dim
      )
    ),
    ui.column({ flexGrow = 1, clip = true, align = "stretch" }, {
      ui.scroll(
        { key = "rows-" .. view.rank .. app, flexGrow = 1, gap = 2, align = "stretch" },
        rows
      ),
    }),
  })
end

return { title = title, rankings = rankings }
