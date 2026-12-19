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
  local period = view.period ~= ""
  local total = view.period == "total"
  local scale = 0.001
  for _, row in ipairs(view.rows) do
    scale = math.max(scale, row.value)
  end
  local listKey = "rows-" .. view.rank .. app .. view.period .. nav.search
  local query = nav.search:lower()
  local function matches(s)
    return s:lower():find(query, 1, true) ~= nil
  end
  local rows = {}
  local function tail(value)
    local tint = widgets.warn(widgets.pct(view, key, value), color)
    local label = total and widgets.bytes(value) or widgets.number(key, value, true)
    return ui.row({ gap = 16, align = "center" }, {
      widgets.meter(value / scale, 146, tint),
      cell(102, text(label, 12, tint, "bold"), "end"),
    })
  end
  local function more()
    table.insert(rows, widgets.button(tr("more"), false, nav.more))
  end
  local shown = 0
  for _, entry in ipairs(view.rows) do
    local name = entry.name
    local members = entry.members or {}
    local match = matches(name) or matches(title(name))
    if not match then
      local results = {}
      for _, m in ipairs(members) do
        if
          matches("PID " .. m.pid)
          or (m.role and (matches(m.role) or matches(tr("process." .. m.role))))
        then
          table.insert(results, m)
        end
      end
      if #results == 0 then
        continue
      end
      members = results
    end
    shown += 1
    if shown > nav.limit then
      more()
      break
    end
    local count = entry.members and #entry.members or 0
    local show = not match or nav.expanded == name or app ~= ""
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
        if app == "" then
          nav.inspectApp(name, rows, listKey)
        else
          nav.back()
        end
      end,
    }, {
      icon(name),
      cell(206, text(title(name), 13, "on_surface", "medium")),
      cell(
        76,
        text(
          (grouped or period) and ""
            or count > 1 and "×" .. count
            or members[1].pid > 0 and "PID " .. tostring(members[1].pid)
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
        count > 1 and match and app == "" and arrow or widgets.box(22, 1, "on_surface/0"),
        openApp,
      })
    )
    if show and not grouped then
      for j, member in ipairs(members) do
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
  if not period and (key == "down" or key == "up") then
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
    if query ~= "" then
      message = tr("search-empty")
    elseif period then
      message = tr("period-empty")
    end
    table.insert(rows, text(message, 13, dim))
  end
  local scope = grouped and widgets.driveName(view, drive) or tr("all-drives")
  local label = tr("tab." .. key) .. "  ·  " .. tr(app == "" and "apps" or "processes")
  if key == "ram" and view.preferPSS then
    label ..= " · PSS / RSS"
  elseif view.interface ~= "" then
    label = tr("tab." .. key) .. " · " .. tr("net-global")
  elseif grouped then
    label = tr("tab." .. key) .. "  ·  " .. scope .. "  ·  " .. tr("groups")
  elseif key == "read" or key == "write" then
    label = tr("tab." .. key)
      .. "  ·  "
      .. scope
      .. "  ·  "
      .. tr(app == "" and "apps" or "processes")
  end
  local heading = ui.row(
    { tooltip = grouped and tr("groups-tip") or status.note(view, key), width = 228, clip = true },
    { text(label, 13, "on_surface", "bold", 225) }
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
      ui.column({ tooltip = scope }, {
        text(tr(grouped and "groups" or "apps"), 12, "on_surface", "bold", 110),
        text(scope, 11, dim, "normal", 110),
      })
    )
    heading = ui.row({ gap = 4, align = "center", tooltip = tr("related") }, tabs)
  end
  local controls = {}
  if app == "" then
    local function choice(id, caption, tip)
      table.insert(
        controls,
        widgets.button(caption, view.period == id, function()
          nav.setPeriod(id)
        end, tip)
      )
    end
    local span = widgets.duration(view["end"] - view.start)
    choice("", view.pinned and tr("pin") or tr("now"), widgets.timeLabel(view, view.time))
    choice("average", tr("avg") .. " · " .. span, tr("average-tip"))
    if key == "read" or key == "write" or key == "down" or key == "up" then
      choice("total", tr("total") .. " · " .. span, tr("period-tip"))
    end
  end
  table.insert(
    controls,
    widgets.button(
      "",
      nav.searchOpen,
      nav.toggleSearch,
      tr("search"),
      nav.searchOpen and "x" or "search"
    )
  )
  if nav.searchOpen then
    heading = ui.input({
      key = "search-" .. view.rank,
      width = 234,
      controlSize = "sm",
      value = nav.search,
      focus = true,
      placeholder = tr((period or grouped) and "search-app" or "search"),
      onChange = nav.filter,
    })
  end
  local lists = {}
  if nav.parentList and app ~= "" then
    table.insert(
      lists,
      ui.scroll(
        { key = nav.parentList.key, visible = false, flexGrow = 1, gap = 2, align = "stretch" },
        nav.parentList.rows
      )
    )
  end
  table.insert(
    lists,
    ui.scroll({ key = listKey, visible = true, flexGrow = 1, gap = 2, align = "stretch" }, rows)
  )
  return ui.column({ gap = 4, align = "stretch", flexGrow = 1 }, {
    widgets.between(
      heading,
      ui.row({ key = "rank-" .. view.rank .. app, gap = 3, align = "center" }, controls)
    ),
    ui.column({ flexGrow = 1, clip = true, align = "stretch" }, lists),
  })
end

return { title = title, rankings = rankings }
