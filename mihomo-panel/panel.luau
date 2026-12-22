--!nonstrict
-- Panel: a home screen, a node list per group and a connection list. Renders the service's state
-- and never touches the network itself.

local logic = require("./logic.luau")

local MODES = { "rule", "global", "direct" }
local SORTS = { "config", "delay", "name" }
local MAX_ROWS = 60 -- keeps a render well inside the script time budget
local GRAPH_POINTS = 60
local PLAIN_GROUPS = 6
local BAND_COLOR = {
  none = "on_surface_variant",
  good = "primary",
  medium = "tertiary",
  slow = "error",
  timeout = "error",
}

local is_open = false
local screen = nil -- nil: home, otherwise the name of the open group
local inspecting = nil -- { name, via } or { all = true } on the connection screen
local selected = 0 -- keyboard position; 0 means none yet
local search = ""
local search_rev = 0
local actions_open = false
local confirming = nil
local hover = nil -- graph sample under the pointer
local seq = 0
local prefs = { sort = "config", favourites = {} }
local rows = {} -- node rows of the last render, for the keyboard

local render

local function state(key, fallback)
  local value = noctalia.state.get(key)
  if value == nil then
    return fallback
  end
  return value
end

local function send(cmd)
  seq = seq + 1
  cmd.seq = tostring(noctalia.nowMs()) .. "-" .. seq -- equal commands must still differ
  noctalia.state.set("cmd", cmd)
end

-- ── Preferences (sort order and favourites) ─────────────────────────────────

local function prefs_path()
  local dir = noctalia.pluginDataDir()
  return dir and dir .. "/prefs.json" or nil
end

local function load_prefs()
  local path = prefs_path()
  local raw = path and noctalia.fileExists(path) and noctalia.readFile(path) or nil
  local data = raw and noctalia.json.decode(raw) or nil
  if type(data) ~= "table" then
    return
  end
  for _, sort in ipairs(SORTS) do
    if data.sort == sort then
      prefs.sort = sort
    end
  end
  if type(data.favourites) == "table" then
    for _, name in ipairs(data.favourites) do
      prefs.favourites[name] = true
    end
  end
end

local function save_prefs()
  local path = prefs_path()
  if path == nil then
    return
  end
  local names = {}
  for name in pairs(prefs.favourites) do
    table.insert(names, name)
  end
  table.sort(names)
  noctalia.writeFile(path, noctalia.json.encode({ sort = prefs.sort, favourites = names }))
end

-- ── Building blocks ─────────────────────────────────────────────────────────

local function muted(text, props)
  props = props or {}
  props.text = text
  props.fontSize = 12
  props.color = props.color or "on_surface_variant"
  props.maxLines = props.maxLines or 1
  return ui.label(props)
end

local function delay_label(delay)
  local band = logic.band(delay)
  local text = "—"
  if band == "timeout" then
    text = noctalia.tr("node.timeout")
  elseif band ~= "none" then
    text = string.format("%d ms", math.floor(delay))
  end
  return ui.label({ text = text, fontSize = 12, color = BAND_COLOR[band], maxLines = 1 })
end

local function icon_button(glyph, tooltip, on_click, extra)
  local props = { glyph = glyph, tooltip = tooltip, variant = "ghost", controlSize = "sm", onClick = on_click }
  for key, value in pairs(extra or {}) do
    props[key] = value
  end
  return ui.button(props)
end

local function inspect(target)
  inspecting, selected = target, 0
  noctalia.state.set("details", {})
  noctalia.state.set("inspect", target)
  render()
end

local function open_group(name)
  screen, selected, search = name, 0, ""
  search_rev = search_rev + 1
  render()
end

local function go_home()
  screen, selected = nil, 0
  if inspecting ~= nil then
    inspecting = nil
    noctalia.state.set("inspect", false)
  end
  render()
end

local function test_button(glyph_key, is_testing, tooltip, on_click)
  return icon_button(is_testing and "loader-2" or "bolt", tooltip, on_click, { key = glyph_key, enabled = not is_testing })
end

-- ── Home screen ─────────────────────────────────────────────────────────────

local function header(conn)
  local dot = conn.status == "online" and "primary" or (conn.status == "offline" and "error" or "on_surface_variant")
  local detail = conn.endpoint or ""
  if conn.status == "online" then
    detail = conn.version or ""
    local memory = tonumber(state("memory", 0)) or 0
    if memory > 0 then
      detail = detail .. " · " .. logic.bytes(memory)
    end
  end
  return ui.row({ key = "header", gap = 8, align = "center" }, {
    ui.box({ width = 8, height = 8, radius = 4, fill = dot }),
    ui.label({ text = "mihomo", fontSize = 15, fontWeight = "bold", flexGrow = 1 }),
    muted(detail),
    icon_button("dots", noctalia.tr("panel.more"), function()
      actions_open = not actions_open
      confirming = nil
      render()
    end, { selected = actions_open }),
  })
end

-- Restarting the core and dropping connections interrupt traffic, so both ask
-- for a second click.
local function guarded(id, text, op)
  return ui.button({
    key = "action-" .. id,
    text = confirming == id and noctalia.tr("panel.confirm") or text,
    variant = confirming == id and "destructive" or "outline",
    controlSize = "sm",
    flexGrow = 1,
    onClick = function()
      if confirming == id then
        confirming = nil
        send({ op = op })
      else
        confirming = id
      end
      render()
    end,
  })
end

local function actions(online)
  local first = {
    ui.button({
      key = "action-dashboard",
      text = noctalia.tr("panel.dashboard"),
      glyph = "external-link",
      variant = "outline",
      controlSize = "sm",
      flexGrow = 1,
      onClick = function()
        local url = tostring(noctalia.getConfig("dashboard_url") or "")
        if string.match(url, "^https?://") then
          noctalia.runAsync({ "xdg-open", url })
          panel.close()
        end
      end,
    }),
    ui.button({
      key = "action-settings",
      text = noctalia.tr("panel.settings"),
      glyph = "settings",
      variant = "outline",
      controlSize = "sm",
      flexGrow = 1,
      onClick = function()
        noctalia.openSettings()
      end,
    }),
  }
  local children = { ui.row({ gap = 8 }, first) }
  if online then
    table.insert(children, ui.row({ gap = 8 }, {
      guarded("close", noctalia.tr("panel.close_connections"), "close_connections"),
      guarded("restart", noctalia.tr("panel.restart"), "restart"),
    }))
  end
  return ui.column({ key = "actions", gap = 8 }, children)
end

-- ui.segmented hugs its labels and cannot stretch them (API 63), which leaves
-- an empty track in a full-width row, so the switch is built from buttons.
local function mode_switch()
  local mode = state("mode", "rule")
  local buttons = {}
  for i, name in ipairs(MODES) do
    buttons[i] = ui.button({
      key = "mode-" .. name,
      text = noctalia.tr("mode." .. name),
      variant = name == mode and "primary" or "ghost",
      contentAlign = "center",
      controlSize = "sm",
      flexGrow = 1,
      onClick = function()
        if name ~= state("mode", "rule") then
          send({ op = "mode", mode = name })
        end
      end,
    })
  end
  return ui.row({ key = "mode", gap = 4, padding = 4, radius = 10, fill = "surface_container/0.6" }, buttons)
end

-- Pads on the left, so a fresh graph fills from the right at a steady pace.
-- The square root keeps ordinary traffic visible next to a short spike.
local function normalized(values, peak)
  local out = {}
  local missing = GRAPH_POINTS - #values
  for i = 1, GRAPH_POINTS do
    out[i] = (i > missing and peak > 0) and math.sqrt(values[i - missing] / peak) or 0
  end
  return out
end

local function traffic()
  local live = state("live", {})
  local down, up = live.downHistory or {}, live.upHistory or {}
  local peak = 0
  for i = 1, #down do
    peak = math.max(peak, down[i], up[i] or 0)
  end
  local shown_down, shown_up = live.down, live.up
  local note = noctalia.tr("traffic.peak", { rate = logic.rate(peak) })
  local index = hover and hover - (GRAPH_POINTS - #down) or 0
  if index >= 1 and down[index] ~= nil then
    shown_down, shown_up = down[index], up[index]
    note = noctalia.tr("traffic.ago", { seconds = #down - index })
  end
  return ui.column({ key = "traffic", gap = 6 }, {
    ui.row({ gap = 10, align = "center" }, {
      ui.label({ text = "↓ " .. logic.rate(shown_down), fontSize = 18, fontWeight = "bold", maxLines = 1 }),
      muted("↑ " .. logic.rate(shown_up), { flexGrow = 1 }),
      muted(note),
    }),
    ui.graph({
      key = "graph",
      values = normalized(down, peak),
      values2 = normalized(up, peak),
      color = "primary",
      color2 = "tertiary",
      lineWidth = 1.5,
      fillOpacity = 0.15,
      height = 56,
      onPointerMove = "onGraphMove",
      onPointerLeave = "onGraphLeave",
    }),
    muted(noctalia.tr("traffic.total", {
      down = logic.bytes(live.downTotal),
      up = logic.bytes(live.upTotal),
    })),
  })
end

local function group_row(group, index)
  local target = #group.path > 0 and table.concat(group.path, " → ") or group.type
  local children = {
    ui.label({ text = group.name, fontWeight = "bold", maxWidth = 150, maxLines = 1 }),
    muted(target, { flexGrow = 1 }),
  }
  if group.fixed ~= "" then
    table.insert(children, ui.glyph({ name = "pin", size = 12, color = "on_surface_variant" }))
  end
  table.insert(children, delay_label(group.delay))
  table.insert(children, ui.glyph({ name = "chevron-right", size = 14, color = "on_surface_variant" }))
  return ui.row({
    key = "group-" .. group.name,
    gap = 8,
    align = "center",
    paddingH = 8,
    paddingV = 8,
    radius = 8,
    fill = index == selected and "primary/0.15" or "surface_container/0.5",
    onClick = function()
      open_group(group.name)
    end,
  }, children)
end

local function apps_section()
  local apps = state("apps", { count = 0, top = {} })
  local children = {
    ui.row({
      key = "apps-title",
      gap = 8,
      align = "center",
      onClick = function()
        inspect({ all = true })
      end,
    }, {
      muted(noctalia.tr("apps.title"), { flexGrow = 1 }),
      muted(apps.count >= 0 and noctalia.trp("apps.connections", apps.count) or ""),
      ui.glyph({ name = "chevron-right", size = 14, color = "on_surface_variant" }),
    }),
  }
  for index, app in ipairs(apps.top or {}) do
    table.insert(children, ui.row({
      key = "app-" .. index,
      gap = 8,
      align = "center",
      paddingH = 8,
      paddingV = 4,
      radius = 8,
      tooltip = noctalia.tr("apps.why"),
      onClick = function()
        inspect({ name = app.name, via = app.via })
      end,
    }, {
      ui.label({ text = app.name, fontSize = 13, flexGrow = 1, maxLines = 1 }),
      muted(app.via, { maxWidth = 110 }),
      ui.label({ text = logic.rate(app.down + app.up), fontSize = 12, maxLines = 1 }),
    }))
  end
  if #(apps.top or {}) == 0 then
    local key = apps.tooMany and "apps.too_many" or (apps.measuring and "apps.measuring" or "apps.idle")
    table.insert(children, muted(noctalia.tr(key), { maxLines = 2 }))
  end
  return ui.column({ key = "apps", gap = 6 }, children)
end

local function home()
  local conn = state("conn", { status = "connecting" })
  local online = conn.status == "online"
  local children = { header(conn) }
  if actions_open then
    table.insert(children, actions(online))
  end
  if not online then
    table.insert(children, ui.column({ key = "offline", gap = 10, align = "center", padding = 24 }, {
      ui.glyph({ name = "plug-connected-x", size = 28, color = "on_surface_variant" }),
      ui.label({ text = noctalia.tr("status." .. conn.status), fontWeight = "bold" }),
      muted(conn.error ~= nil and conn.error ~= "" and conn.error or conn.endpoint or "", { maxLines = 3, textAlign = "center" }),
      ui.button({
        text = noctalia.tr("panel.retry"),
        onClick = function()
          send({ op = "refresh" })
        end,
      }),
    }))
    return children
  end

  table.insert(children, mode_switch())
  table.insert(children, traffic())

  local groups = logic.visible_groups(state("groups", {}), state("mode", "rule"))
  local list = {}
  for index, group in ipairs(groups) do
    table.insert(list, group_row(group, index))
  end
  if #groups == 0 then
    local key = state("groups_too_large", false) and "groups.too_large" or "groups.empty"
    table.insert(list, muted(noctalia.tr(key), { maxLines = 3 }))
  end
  local any_testing = next(state("testing", {})) ~= nil
  table.insert(children, ui.row({ key = "groups-title", gap = 8, align = "center" }, {
    muted(noctalia.tr(state("mode", "rule") == "direct" and "groups.unused" or "groups.title"), { flexGrow = 1 }),
    test_button("test-all", any_testing, noctalia.tr("groups.test_all"), function()
      send({ op = "test_all" })
    end),
  }))
  if #groups <= PLAIN_GROUPS then
    -- A scroll view insets its content; a short list lines up better without it.
    table.insert(children, ui.column({ key = "groups-plain", gap = 4 }, list))
  else
    table.insert(children, ui.scroll({
      key = "groups",
      flexGrow = 1,
      gap = 4,
      revealKey = groups[selected] and "group-" .. groups[selected].name or nil,
    }, list))
  end
  table.insert(children, ui.separator({ key = "line" }))
  table.insert(children, apps_section())
  return children
end

-- ── Node list ───────────────────────────────────────────────────────────────

local function find_group(name)
  for _, group in ipairs(state("groups", {})) do
    if group.name == name then
      return group
    end
  end
  return nil
end

local function choose(group, name)
  if group.selectable and (group.now ~= name or (group.type ~= "Selector" and group.fixed ~= name)) then
    send({ op = "select", group = group.name, proxy = name })
  end
end

local function node_row(group, row, index)
  local member = row.member
  local current = member.name == group.now
  return ui.row({
    key = "node-" .. member.name,
    gap = 8,
    align = "center",
    paddingH = 8,
    paddingV = 4,
    radius = 8,
    fill = current and "primary/0.15" or "surface_container/0.4",
    border = index == selected and "primary" or nil,
    borderWidth = index == selected and 1 or 0,
    onClick = function()
      choose(group, member.name)
    end,
  }, {
    ui.glyph({ name = "check", size = 14, color = "primary", opacity = current and 1 or 0 }),
    ui.label({ text = member.name, fontSize = 13, flexGrow = 1, maxLines = 1 }),
    delay_label(member.delay),
    icon_button(row.fav and "star-filled" or "star", noctalia.tr("node.favourite"), function()
      prefs.favourites[member.name] = not row.fav and true or nil
      save_prefs()
      render()
    end, { glyphSize = 14 }),
  })
end

local function nodes(group)
  local query = noctalia.string.trim(search)
  rows = logic.arrange(group.members, prefs.sort, prefs.favourites, query ~= "" and function(name)
    return noctalia.fuzzyScore(query, name) ~= nil
  end or nil)
  selected = math.min(selected, #rows, MAX_ROWS)

  local list = {}
  for index, row in ipairs(rows) do
    if index > MAX_ROWS then
      table.insert(list, muted(noctalia.tr("node.more", { count = #rows - MAX_ROWS }), { key = "more" }))
      break
    end
    table.insert(list, node_row(group, row, index))
  end
  if #rows == 0 then
    table.insert(list, muted(noctalia.tr("node.none"), { key = "none" }))
  end

  local children = {
    ui.row({ key = "nodes-header", gap = 8, align = "center" }, {
      icon_button("arrow-left", noctalia.tr("panel.back"), go_home),
      ui.label({ text = group.name, fontSize = 15, fontWeight = "bold", flexGrow = 1, maxLines = 1 }),
      muted(group.type .. " · " .. #group.members),
      test_button("test-group", state("testing", {})[group.name] == true, noctalia.tr("node.test"), function()
        send({ op = "test", group = group.name })
      end),
    }),
    ui.row({ key = "nodes-tools", gap = 8, align = "center" }, {
      ui.input({
        key = "search-" .. search_rev,
        value = search,
        placeholder = noctalia.tr("node.search"),
        controlSize = "sm",
        flexGrow = 1,
        focus = true,
        selectAll = true,
        onChange = function(value)
          search, selected = value, value ~= "" and 1 or 0
          render()
        end,
      }),
      ui.button({
        key = "sort",
        text = noctalia.tr("sort." .. prefs.sort),
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          for index, sort in ipairs(SORTS) do
            if sort == prefs.sort then
              prefs.sort = SORTS[index % #SORTS + 1]
              break
            end
          end
          save_prefs()
          render()
        end,
      }),
    }),
  }
  if group.fixed ~= "" then
    table.insert(children, ui.row({ key = "pinned", gap = 8, align = "center" }, {
      ui.glyph({ name = "pin", size = 14, color = "on_surface_variant" }),
      muted(noctalia.tr("node.pinned"), { flexGrow = 1, maxLines = 2 }),
      ui.button({
        text = noctalia.tr("node.unpin"),
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          send({ op = "unpin", group = group.name })
        end,
      }),
    }))
  elseif not group.selectable then
    table.insert(children, muted(noctalia.tr("node.balanced"), { key = "balanced", maxLines = 2 }))
  end
  table.insert(children, ui.scroll({
    key = "nodes-" .. group.name,
    flexGrow = 1,
    gap = 4,
    revealKey = rows[selected] and "node-" .. rows[selected].member.name or nil,
  }, list))
  table.insert(children, muted(noctalia.tr("node.keys"), { key = "keys" }))
  return children
end

-- ── Connections ─────────────────────────────────────────────────────────────

local function duration(seconds)
  if seconds < 60 then
    return noctalia.tr("time.seconds", { count = math.floor(seconds) })
  elseif seconds < 3600 then
    return noctalia.tr("time.minutes", { count = math.floor(seconds / 60) })
  end
  return noctalia.tr("time.hours", { count = math.floor(seconds / 3600) })
end

local function rule_text(item)
  if item.rule == "" then
    return noctalia.tr("conn.no_rule")
  elseif item.rule == "Match" then
    return noctalia.tr("conn.match")
  end
  return item.payload ~= "" and item.rule .. ": " .. item.payload or item.rule
end

local function fact(name, value)
  return ui.row({ gap = 8, align = "start" }, {
    muted(noctalia.tr(name), { width = 72 }),
    ui.label({ text = value, fontSize = 12, flexGrow = 1, maxLines = 2 }),
  })
end

local function connection_card(item, index)
  local address = item.ip ~= "" and item.ip or "—"
  if item.network ~= "" then
    address = address .. " · " .. string.upper(item.network)
  end
  local traffic_text = "↓ " .. logic.bytes(item.down) .. " · ↑ " .. logic.bytes(item.up)
  if item.age ~= nil then
    traffic_text = traffic_text .. " · " .. duration(item.age)
  end
  local title = item.port ~= "" and item.host .. ":" .. item.port or item.host
  local children = {
    ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = title, fontSize = 13, fontWeight = "bold", flexGrow = 1, maxLines = 1 }),
      muted(logic.rate(item.rate)),
      icon_button("x", noctalia.tr("conn.close"), function()
        send({ op = "close", id = item.id })
      end, { glyphSize = 14 }),
    }),
  }
  if inspecting.all and item.app ~= item.host then
    table.insert(children, fact("conn.app", item.app))
  end
  table.insert(children, fact("conn.rule", rule_text(item)))
  table.insert(children, fact("conn.path", #item.path > 0 and table.concat(item.path, " → ") or "—"))
  table.insert(children, fact("conn.address", address))
  table.insert(children, fact("conn.traffic", traffic_text))
  return ui.column({
    key = "conn-" .. item.id,
    gap = 4,
    padding = 8,
    radius = 8,
    fill = "surface_container/0.5",
    border = index == selected and "primary" or nil,
    borderWidth = index == selected and 1 or 0,
  }, children)
end

local function connections()
  local details = state("details", {})
  local items = details.list
  local list = {}
  for index, item in ipairs(items or {}) do
    table.insert(list, connection_card(item, index))
  end
  if items == nil or #items == 0 then
    table.insert(list, muted(noctalia.tr(items == nil and "conn.loading" or "conn.none"), { key = "none" }))
  elseif details.total > #items then
    table.insert(list, muted(noctalia.tr("conn.more", { count = details.total - #items }), { key = "more" }))
  end
  selected = math.min(selected, items and #items or 0)
  return {
    ui.row({ key = "conn-header", gap = 8, align = "center" }, {
      icon_button("arrow-left", noctalia.tr("panel.back"), go_home),
      ui.label({
        text = inspecting.all and noctalia.tr("conn.all") or inspecting.name,
        fontSize = 15,
        fontWeight = "bold",
        flexGrow = 1,
        maxLines = 1,
      }),
      muted(details.total ~= nil and noctalia.trp("apps.connections", details.total) or ""),
    }),
    ui.scroll({
      key = "connections",
      flexGrow = 1,
      gap = 6,
      revealKey = items and items[selected] and "conn-" .. items[selected].id or nil,
    }, list),
  }
end

render = function()
  if not is_open then
    return
  end
  local group = screen and find_group(screen) or nil
  local online = state("conn", {}).status == "online"
  if screen ~= nil and (group == nil or not online) then
    screen, selected, group = nil, 0, nil
  end
  if inspecting ~= nil and not online then
    inspecting = nil
    noctalia.state.set("inspect", false)
  end
  if inspecting ~= nil then
    panel.render(ui.column({ key = "inspect", gap = 12, flexGrow = 1 }, connections()))
    return
  end
  panel.render(ui.column({ key = group and "nodes" or "home", gap = 12, flexGrow = 1 }, group and nodes(group) or home()))
end

-- ── Input and lifecycle ─────────────────────────────────────────────────────

function onGraphMove(x)
  hover = math.max(1, math.min(GRAPH_POINTS, math.floor((tonumber(x) or 0) * (GRAPH_POINTS - 1) + 0.5) + 1))
  render()
end

function onGraphLeave()
  hover = nil
  render()
end

function onKey(chord, pressed)
  if not pressed then
    return
  end
  local group = screen and find_group(screen) or nil
  local groups = logic.visible_groups(state("groups", {}), state("mode", "rule"))
  local count = group and math.min(#rows, MAX_ROWS) or #groups
  if inspecting ~= nil then
    count = #(state("details", {}).list or {})
  end
  if chord == "up" or chord == "down" then
    if count > 0 then
      local step = chord == "down" and 1 or -1
      if selected == 0 then
        selected = step == 1 and 1 or count
      else
        selected = (selected - 1 + step) % count + 1
      end
    end
  elseif chord == "return" then
    if inspecting ~= nil then
      return
    elseif group and rows[selected] then
      choose(group, rows[selected].member.name)
    elseif not group and groups[selected] then
      open_group(groups[selected].name)
      return
    end
  elseif chord == "alt+left" then
    go_home()
    return
  elseif chord == "ctrl+t" and inspecting == nil then
    send(group and { op = "test", group = group.name } or { op = "test_all" })
  end
  render()
end

local function heartbeat()
  noctalia.state.set("open", noctalia.nowMs())
end

function onOpen()
  is_open = true
  screen, inspecting, selected, search = nil, nil, 0, ""
  noctalia.state.set("inspect", false)
  actions_open, confirming, hover = false, nil, nil
  heartbeat()
  render()
end

function onClose()
  is_open = false
  noctalia.state.set("open", 0)
  noctalia.state.set("inspect", false)
end

function update()
  if is_open then
    heartbeat()
  end
end

for _, key in ipairs({ "conn", "mode", "live", "memory", "groups", "groups_too_large", "testing", "apps", "details" }) do
  noctalia.state.watch(key, function()
    -- Each screen skips the frequent updates that it does not show.
    local wanted
    if inspecting ~= nil then
      wanted = key == "details" or key == "conn"
    elseif screen ~= nil then
      wanted = key ~= "live" and key ~= "memory" and key ~= "apps" and key ~= "details"
    else
      wanted = key ~= "details"
    end
    if wanted then
      render()
    end
  end)
end

load_prefs()
-- Panels tick only on request; setUpdateInterval does nothing for them.
panel.setWantsSecondTicks(true)
