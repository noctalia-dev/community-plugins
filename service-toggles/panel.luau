--!nonstrict
-- Two views: the unit list (toggle per row, restart while running, remove for units
-- added here) and an "add" view that searches installed service unit files.
local common = require("./common.luau")
local tr = noctalia.tr

local MAX_RESULTS = 40

local open = false
local mode = "list" -- "list" | "add"
local units = {} -- resolved { scope, unit, added }
local states = {} -- key -> ActiveState
local busy = {} -- key -> true while an action runs
local catalog = nil -- { { scope, unit } } of every installed service, loaded on demand
local query = ""

local render

local function refresh()
  common.resolve(function(list)
    units = list
    common.queryAll(list, function(s)
      states = s
      render()
    end)
  end)
end

local function act(u, verb)
  busy[common.key(u)] = true
  render()
  noctalia.state.set("command", { verb = verb, unit = u.unit, scope = u.scope, seq = noctalia.nowMs() })
end

local function setAdded(list)
  common.saveAdded(list)
  noctalia.state.set("units_changed", noctalia.nowMs())
  refresh()
end

local function addUnit(u)
  local list = common.added()
  table.insert(list, common.key(u))
  setAdded(list)
end

local function removeUnit(u)
  local list = {}
  for _, raw in common.added() do
    local p = common.parse(raw)
    if p == nil or common.key(p) ~= common.key(u) then
      table.insert(list, raw)
    end
  end
  setAdded(list)
end

local function loadCatalog()
  local all, pending = {}, 2
  for _, scope in { "system", "user" } do
    common.listUnitFiles(scope, nil, function(names)
      for _, n in names do
        table.insert(all, { scope = scope, unit = n })
      end
      pending -= 1
      if pending == 0 then
        table.sort(all, function(a, b)
          return a.unit < b.unit
        end)
        catalog = all
        render()
      end
    end)
  end
end

local function stateDot(st)
  if common.isRunning(st) then
    return "circle-filled", "primary"
  elseif st == "failed" or st == "not-found" then
    return "circle-x", "error"
  end
  return "circle", "on_surface_variant"
end

local function unitRow(u)
  local k = common.key(u)
  local st = states[k] or "unknown"
  local running = common.isRunning(st)
  local isBusy = busy[k] == true
  local glyph, color = stateDot(st)
  local usable = not isBusy and st ~= "not-found" and st ~= "unknown"

  local children = {
    ui.glyph({ name = glyph, color = color, size = 12 }),
    ui.column({ gap = 0, flexGrow = 1 }, {
      ui.label({ text = common.shortName(u.unit), fontSize = 12, maxLines = 1 }),
      ui.label({
        text = u.scope .. " · " .. (if isBusy then "…" else st),
        fontSize = 10,
        color = "on_surface_variant",
        maxLines = 1,
      }),
    }),
  }
  if running then
    table.insert(children, ui.button({
      glyph = "refresh",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("panel.restart"),
      enabled = usable,
      onClick = function()
        act(u, "restart")
      end,
    }))
  end
  if u.added then
    table.insert(children, ui.button({
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("panel.remove"),
      onClick = function()
        removeUnit(u)
      end,
    }))
  end
  table.insert(children, ui.toggle({
    key = "t:" .. k,
    checked = running,
    enabled = usable,
    onChange = function(v)
      act(u, if v == "true" then "start" else "stop")
    end,
  }))
  return ui.row({ gap = 6, align = "center" }, children)
end

local function header(title, glyph, tooltip, onClick)
  return ui.row({ gap = 6, align = "center" }, {
    ui.label({ text = title, fontSize = 13, fontWeight = "semibold", flexGrow = 1 }),
    ui.button({ glyph = glyph, variant = "ghost", controlSize = "sm", tooltip = tooltip, onClick = onClick }),
  })
end

local function listView()
  local rows = {}
  for _, u in units do
    -- hide settings entries that match no installed unit (e.g. a shared config)
    if u.added or states[common.key(u)] ~= "not-found" then
      table.insert(rows, unitRow(u))
    end
  end
  if #rows == 0 then
    table.insert(rows, ui.label({ text = tr("panel.empty"), color = "on_surface_variant", fontSize = 11 }))
  end
  return ui.column({ gap = 8, flexGrow = 1 }, {
    header(tr("panel.title"), "plus", tr("panel.add"), function()
      mode = "add"
      query = ""
      if catalog == nil then
        loadCatalog()
      end
      render()
    end),
    ui.scroll({ gap = 4, flexGrow = 1 }, rows),
  })
end

local function addView()
  local shown = {}
  for _, u in units do
    shown[common.key(u)] = true
  end
  local rows = {}
  if catalog == nil then
    table.insert(rows, ui.label({ text = tr("panel.loading"), color = "on_surface_variant", fontSize = 11 }))
  else
    local q = string.lower(noctalia.string.trim(query))
    local scored = {}
    for _, u in catalog do
      if not shown[common.key(u)] then
        local score = if q == "" then 0 else noctalia.fuzzyScore(q, string.lower(u.unit))
        if score ~= nil then
          table.insert(scored, { u = u, score = score })
        end
      end
    end
    if q ~= "" then
      table.sort(scored, function(a, b)
        return a.score > b.score
      end)
    end
    for i = 1, math.min(#scored, MAX_RESULTS) do
      local u = scored[i].u
      table.insert(rows, ui.row({ gap = 6, align = "center" }, {
        ui.column({ gap = 0, flexGrow = 1 }, {
          ui.label({ text = common.shortName(u.unit), fontSize = 12, maxLines = 1 }),
          ui.label({ text = u.scope, fontSize = 10, color = "on_surface_variant" }),
        }),
        ui.button({
          glyph = "plus",
          variant = "ghost",
          controlSize = "sm",
          tooltip = tr("panel.add"),
          onClick = function()
            addUnit(u)
          end,
        }),
      }))
    end
    if #rows == 0 then
      table.insert(rows, ui.label({ text = tr("panel.no-matches"), color = "on_surface_variant", fontSize = 11 }))
    end
  end
  return ui.column({ gap = 8, flexGrow = 1 }, {
    header(tr("panel.add-title"), "arrow-left", tr("panel.back"), function()
      mode = "list"
      render()
    end),
    ui.input({
      key = "search",
      placeholder = tr("panel.search"),
      controlSize = "sm",
      focus = true,
      onChange = function(v)
        query = v
        render()
      end,
    }),
    ui.scroll({ gap = 4, flexGrow = 1 }, rows),
  })
end

render = function()
  panel.render(if mode == "add" then addView() else listView())
end

function onOpen(_ctx)
  open = true
  mode = "list"
  busy = {}
  catalog = nil -- re-scan on next "add", units may have been installed meanwhile
  render()
  refresh()
end

function onClose()
  open = false
end

-- Pick up state changes made outside the panel while it is open.
noctalia.setUpdateInterval(3000)
function update()
  if open and mode == "list" then
    refresh()
  end
end

noctalia.state.watch("result", function(r)
  if type(r) == "table" and type(r.unit) == "string" and type(r.scope) == "string" then
    busy[r.scope .. ":" .. r.unit] = nil
  end
  refresh()
end)
