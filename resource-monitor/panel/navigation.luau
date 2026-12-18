--!nonstrict
-- One navigation model per panel entry. Only sampler replies replace the displayed frame.
local pointer = require("./pointer.luau")
local nav = {
  range = { mode = "preset", seconds = 300 },
  series = { "read", "write" },
  axes = {},
  displays = {},
  soloNetwork = false,
}
local selection = { mode = "live" }
local scope, render
local gpu, gpuRoot
local focus = "write"
local direction = "write"
local token = 0

local function resetLists()
  nav.expanded, nav.limit, nav.page = "", 24, 1
end

function nav.expand(name)
  nav.expanded = nav.expanded == name and "" or name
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
  nav.root, nav.view = nil, nil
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
  pointer.clear(nav.root)
  token += 1
  local axis = nav.axes[chartKey()] or {}
  local data = {
    axis = axis.mode or "auto",
    fixedMax = axis.limit,
    display = nav.displays[chartKey()] or "both",
    soloNetwork = nav.soloNetwork,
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
    persist()
  end
  scope = { metric = key, app = app, focus = metric }
  resetLists()
  request()
end
function nav.selectGPU(index)
  gpu = index
  nav.change(nav.view.metric, nav.view.app)
end
function nav.rank(metric)
  direction = metric
  nav.change(nav.view.focus)
end
function nav.sidebar(key)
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
  if nav.view and pointer.move(nav.root, nav.view, tonumber(x), tonumber(y)) then
    render()
  end
end
function nav.plotDown(x, y)
  if nav.view then
    pointer.down(nav.root, nav.view, tonumber(x), tonumber(y))
    render()
  end
end
function nav.plotUp(x, y)
  if pointer.cursor.mode ~= "drag" or not nav.view then
    return
  end
  local hit = pointer.release(nav.view, tonumber(x), tonumber(y))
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
  pointer.clear(nav.root)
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
  nav.view = data
  pointer.refresh(nav.root, data)
  gpu = data.selectedGPU
  selection = {
    mode = data.mode,
    stamp = data.pinned and data.time or nil,
    stop = data.pinned and data["end"] or nil,
  }
  if data.lines or (data.focus and data.focus:find(":")) then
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
