--!nonstrict
-- One navigation model per panel entry. Only sampler replies replace the displayed frame.
local series = require("./series.luau")
local stream = require("./plot/stream.luau")
local nav = {
  range = { mode = "preset", seconds = 300 },
  series = { "read", "write" },
  axes = {},
  displays = {},
  soloNetwork = false,
  compare = false,
  period = "",
  interface = "",
  search = "",
  showVirtual = false,
  collapsed = false,
}
local pointer = require("./plot/pointer.luau").new(function(cursor)
  stream.publish(nav.root, cursor)
end)
nav.pointer = pointer
local selection = { mode = "live" }
local scope, render
local gpu, gpuRoot
local focus = "write"
local direction = "write"
local token = 0

local function resetLists()
  nav.expanded, nav.limit, nav.page = "", 24, 1
  nav.search, nav.searchOpen, nav.resume = "", false, 0
end

function nav.filter(s)
  nav.search, nav.limit = s, 24
  render()
end
function nav.toggleSearch()
  nav.searchOpen = not nav.searchOpen
  nav.filter("")
end
function nav.toggleCompare()
  nav.compare = not nav.compare
  render()
end
function nav.toggleVirtual()
  nav.showVirtual = not nav.showVirtual
  render()
end
function nav.more()
  nav.limit += 24
  render()
end

function nav.setPage(page)
  nav.page = page
  render()
end
function nav.detach()
  if nav.root then
    noctalia.writeFile(nav.root .. "/request", '{"closed":true}')
  end
  nav.root, nav.view, nav.parentList, nav.plot = nil, nil, nil, nil
  pointer.clear()
end
-- Changing the active line in a comparison keeps the graph's scale and display.
local function chartKey()
  if scope.metric == "read" or scope.metric == "write" then
    return "disk"
  end
  if scope.metric == "down" or scope.metric == "up" then
    return "network"
  end
  return scope.metric
end
local function request()
  if not nav.root then
    return
  end
  pointer.clear()
  token += 1
  local axis = nav.axes[chartKey()] or {}
  local data = {
    axis = axis.mode or "auto",
    fixedMax = axis.limit,
    display = nav.displays[chartKey()] or "both",
    soloNetwork = nav.soloNetwork,
    period = nav.period,
    expanded = nav.expanded,
    interface = nav.interface,
    background = noctalia.getColor("surface_container"),
    foreground = noctalia.getColor("on_surface"),
    metric = scope.metric,
    gpu = gpu,
    app = scope.app,
    mode = selection.mode,
    stamp = selection.stamp,
    window = nav.range.seconds,
    start = nav.range.start,
    ["end"] = nav.range.stop or selection.stop,
    dark = noctalia.isDarkMode(),
    token = token,
  }
  data.series, data.focus, data.rank = nav.series, scope.focus, direction
  noctalia.writeFile(nav.root .. "/request", noctalia.json.encode(data))
end
function nav.expand(name)
  nav.expanded = nav.expanded == name and "" or name
  nav.resume = nav.expanded == "" and 1 or 0
  request()
  render()
end
function nav.setPeriod(period)
  nav.period = period
  resetLists()
  request()
end
function nav.option(kind, value)
  local key = chartKey()
  if kind == "axis" then
    if value == nav.view.axis then
      return
    end
    nav.axes[key] = { mode = value, limit = nav.view.scale }
  else
    nav.displays[key] = value
  end
  request()
end
function nav.toggleNetwork(id)
  if nav.soloNetwork and id == scope.metric then
    return
  end
  if nav.soloNetwork then
    nav.soloNetwork = false
    request()
  else
    nav.soloNetwork = true
    nav.change(id == "up" and "down" or "up", scope.app)
  end
end
function nav.goLive()
  selection = { mode = "live" }
  nav.range = { mode = "preset", seconds = nav.range.seconds }
  request()
end
function nav.preset(seconds)
  nav.range = { mode = "preset", seconds = seconds }
  if selection.stamp and selection.stamp < selection.stop - seconds then
    selection = { mode = "live" }
  end
  request()
end
local function persist()
  noctalia.state.set(
    "disk-lines",
    noctalia.json.encode({ series = nav.series, focus = focus, rank = direction })
  )
end
function nav.change(metric, name)
  if selection.mode == "peak" then
    selection = { mode = "manual", stamp = nav.view.time, stop = nav.view["end"] }
  end
  local key = metric:match("^([^:]+)")
  local app = name or ""
  if app == "" then
    nav.parentList = nil
  end
  if key == "up" or key == "down" then
    nav.interface = metric:match(":(.+)$") or nav.interface
  end
  if app ~= "" then
    nav.period = ""
  end
  if
    nav.period == "total"
    and key ~= "read"
    and key ~= "write"
    and key ~= "up"
    and key ~= "down"
    and key ~= "latency"
    and key ~= "ioPressure"
  then
    nav.period = "average"
  end
  nav.collapsed = false
  if (key == "up" or key == "down") and not (scope.metric == "up" or scope.metric == "down") then
    nav.soloNetwork = false
  end
  if key == "read" or key == "write" or key == "latency" then
    if key ~= "latency" then
      direction = key
      if app == "" and not table.find(nav.series, metric) then
        table.insert(nav.series, metric)
      end
    end
    focus = metric
    if app == "" then
      persist()
    end
  end
  scope = { metric = key, app = app, focus = metric }
  resetLists()
  request()
end
-- Keep the parent list mounted while inspecting an app. Its native
-- scroll position survives a round trip, even with expanded processes.
function nav.inspectApp(name, rows, key)
  nav.parentList = {
    scope = scope,
    rows = rows,
    key = key,
    period = nav.period,
    search = nav.search,
    searchOpen = nav.searchOpen,
    limit = nav.limit,
    page = nav.page,
    expanded = nav.expanded,
    interface = nav.interface,
    collapsed = nav.collapsed,
    gpu = gpu,
    focus = focus,
    direction = direction,
    series = table.clone(nav.series),
    soloNetwork = nav.soloNetwork,
  }
  nav.change(nav.view.rank, name)
end
function nav.back()
  local parent = nav.parentList
  if not parent then
    nav.change(nav.view.focus or nav.view.metric)
    return
  end
  scope, gpu, focus, direction = parent.scope, parent.gpu, parent.focus, parent.direction
  nav.series, nav.soloNetwork, nav.interface, nav.collapsed =
    parent.series, parent.soloNetwork, parent.interface, parent.collapsed
  nav.period, nav.search, nav.searchOpen = parent.period, parent.search, parent.searchOpen
  nav.limit, nav.page, nav.expanded = parent.limit, parent.page, parent.expanded
  nav.parentList = nil
  request()
end
function nav.selectNetwork(name)
  nav.interface = name
  nav.change(nav.view.metric)
end
function nav.selectGPU(index)
  gpu = index
  nav.change(nav.view.metric, nav.view.app)
end
function nav.rank(metric)
  direction = metric
  nav.change(nav.view.focus)
end
function nav.sidebar(key, toggle)
  if toggle then
    nav.collapsed = not nav.collapsed
    render()
    return
  end
  local app = nav.view.app
  if nav.view.rank:find(":") then
    app = ""
  end
  if key == "write" and app == "" then
    key = focus
  end
  nav.change(key, app)
end
function nav.setLines(ids, id)
  nav.series = ids
  nav.change(id)
end
function nav.isolate(read, write)
  nav.setLines({ read, write }, direction == "read" and read or write)
end
function nav.peak()
  if nav.view and nav.view.peak then
    selection = { mode = "peak", stop = nav.view["end"] }
    request()
  end
end
function nav.toggleLine(id)
  local ids = table.clone(nav.series)
  local index = table.find(ids, id)
  local rates = scope.metric == "read" or scope.metric == "write"
  if not rates then
    nav.change(id)
  elseif not index then
    table.insert(ids, id)
    nav.setLines(ids, focus)
  elseif #ids > 1 then
    table.remove(ids, index)
    nav.setLines(ids, focus == id and ids[#ids] or focus)
  end
end

function nav.plotMove(x, y)
  if nav.view and pointer.move(nav.plot, tonumber(x), tonumber(y)) then
    render()
  end
end
function nav.plotDown(x, y)
  if nav.view then
    pointer.down(nav.plot, tonumber(x), tonumber(y))
    render()
  end
end
function nav.plotUp(x, y)
  if pointer.cursor.mode ~= "drag" or not nav.view then
    return
  end
  local hit = pointer.release(nav.plot, tonumber(x), tonumber(y))
  if not hit then
    nav.noticeUntil = noctalia.nowMs() + 2500
    nav.plotCancel()
    return
  elseif hit.start then
    nav.range = { mode = "zoom", seconds = nav.range.seconds, start = hit.start, stop = hit.stop }
    selection = { mode = "peak" }
  else
    selection = { mode = "manual", stamp = hit.stamp, stop = nav.view["end"] }
    local id = hit.line.id
    if id ~= (nav.view.focus or nav.view.metric) then
      nav.change(id, nav.view.app)
      return
    end
  end
  request()
end
function nav.plotCancel()
  pointer.clear()
  if nav.view then
    render()
  end
end
function nav.outsidePlot(inside)
  if inside == "true" and pointer.cursor.mode == "hover" then
    nav.plotCancel()
  end
end
-- A reply can arrive after a new request or while the user is dragging.
-- Keep the order while inspecting a group. Use fresh readings, discard
-- departed rows and append newcomers in the order supplied by the sampler.
local function hold(previous, fresh, field, expanded)
  local byID, ordered = {}, {}
  for _, row in ipairs(fresh) do
    byID[row[field]] = row
  end
  for _, row in ipairs(previous) do
    local current = byID[row[field]]
    if current then
      if expanded and row.name == expanded and current.members and row.members then
        current.members = hold(row.members, current.members, "pid")
      end
      table.insert(ordered, current)
      byID[row[field]] = nil
    end
  end
  for _, row in ipairs(fresh) do
    if byID[row[field]] then
      table.insert(ordered, row)
    end
  end
  return ordered
end

-- Only accept frames that still match the active selection.
function nav.refresh()
  if not nav.root then
    return
  end
  local raw = noctalia.readFile(nav.root .. "/view")
  if not raw then
    return
  end
  local data = noctalia.json.decode(raw)
  if not data or data.token ~= token or pointer.cursor.mode == "drag" then
    return
  end
  if data.empty then
    nav.noticeUntil = noctalia.nowMs() + 2500
    nav.goLive()
    return
  end
  local old = nav.view
  if
    old
    and old.rank == data.rank
    and old.app == data.app
    and old.period == data.period
    and data.mode == "live"
    and (nav.expanded ~= "" or nav.resume > 0 or data.app ~= "")
  then
    data.rows = hold(old.rows, data.rows, "name", nav.expanded ~= "" and nav.expanded or data.app)
    if nav.expanded ~= "" then
      local present = false
      for _, row in ipairs(data.rows) do
        if row.name == nav.expanded then
          present = true
          break
        end
      end
      if not present then
        nav.expanded = ""
      end
    end
    nav.resume = 0
  end
  nav.view = data
  if data.links then
    nav.interface = data.interface
  end
  gpu = data.selectedGPU
  selection = {
    mode = data.mode,
    stamp = data.pinned and data.time or nil,
    stop = data.pinned and data["end"] or nil,
  }
  if data.lines or data.rank:find(":") then
    data.devices = {}
    for _, drive in ipairs(data.drives) do
      if drive.label then
        data.devices[drive.name] = drive
      end
    end
  end
  if data.lines then
    if data.metric ~= "ioPressure" then
      focus = data.focus
      scope.focus = data.focus
    end
    scope.metric = data.metric
    nav.series = {}
    for _, line in ipairs(data.lines) do
      if line.enabled then
        table.insert(nav.series, line.id)
      end
    end
  end
  nav.plot = series.model(data)
  pointer.refresh(nav.plot)
  render()
end
function nav.tick(now)
  if pointer.expired(now) then
    nav.plotCancel()
  end
  if nav.noticeUntil > 0 and now >= nav.noticeUntil then
    nav.noticeUntil = 0
    render()
  end
end

function nav.open(metric, redraw)
  render = redraw
  nav.detach()
  nav.soloNetwork = false
  nav.period, nav.interface, nav.collapsed, nav.compare, nav.showVirtual =
    "", "", false, false, false
  scope = { metric = metric, app = "" }
  nav.noticeUntil = 0
  resetLists()
  local raw = noctalia.state.get("disk-lines")
  if raw and raw ~= "" then
    local saved = noctalia.json.decode(raw)
    nav.series, focus = saved.series, saved.focus
    direction = saved.rank or focus:match("^read") or "write"
  end
  if metric == "read" or metric == "write" or metric == "latency" then
    nav.series, focus = { "read", "write" }, metric
    scope.focus = metric
    direction = metric == "read" and "read" or "write"
  end
end

function nav.attach(path)
  nav.detach()
  if gpuRoot ~= path then
    gpuRoot, gpu = path, nil
  end
  nav.root = path
  nav.goLive()
end

return nav
