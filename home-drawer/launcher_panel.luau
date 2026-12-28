--!nonstrict

local apps = require("./core/apps.luau")
local layoutMod = require("./core/layout.luau")
local tile = require("./ui/tile.luau")
local appDrawer = require("./ui/app_drawer.luau")
local gridEditor = require("./ui/grid_editor.luau")

local layout = layoutMod.load()
local selectedIdx = 1
local catalog = {}
local loading = false
local mode = "drawer"
local query = ""
local page = 1


local function saveAndRender()
  layoutMod.save(layout)
  render()
end


local function launchAndClose(app)
  apps.launch(app)
  panel.close()
end


local function pinApp(app)
  if not app then
    return
  end
  layoutMod.pinToFirstEmpty(layout, app)
  render()
end


local function parseCellTarget(target)
  if type(target) == "table" then
    return tonumber(target.row or target.r), tonumber(target.col or target.c)
  end

  local raw = tostring(target or "")
  local r, c = string.match(raw, "(%d+)[:%-](%d+)")
  return tonumber(r), tonumber(c)
end


local function parseDragPayload(raw)
  local text = tostring(raw or "")
  local kind, id = string.match(text, "^([^|]+)|(.+)$")
  if kind and id then
    return kind, id
  end
  return nil, nil
end


local function buildContext()
  return {
    apps = apps,
    layoutMod = layoutMod,
    tile = tile,
    layout = layout,
    catalog = catalog,
    loading = loading,
    query = query,
    page = page,
    onLaunch = launchAndClose,
    onPin = pinApp,
    selectedIdx = selectedIdx,
    onQueryChange = function(val)
      query = val or ""
      page = 1
      selectedIdx = 1
      render()
    end,
    onSubmitTop = function()
      local matches = apps.filter(catalog, query)
      local target = matches[selectedIdx] or matches[1]
      if target then
        launchAndClose(target)
      end
    end,
    onOpenEditor = function()
      mode = "editor"
      query = ""
      render()
    end,
    onBackToDrawer = function()
      mode = "drawer"
      query = ""
      page = 1
      render()
    end,
    onClose = function()
      panel.close()
    end,
    onPageChange = function(nextPage)
      page = nextPage
      local pageSize = (layout.cols or 5) * (layout.rows or 4)
      selectedIdx = ((page -1) * pageSize) + 1
      render()
    end,
    onAdjustGrid = function(dCols, dRows)
      layoutMod.adjustGrid(layout, dCols, dRows)
      render()
    end,
    onToggleLabels = function(val)
      if type(val) == "boolean" then
        layout.showLabels = val
      else
        layout.showLabels = (layout.showLabels == false)
      end
      saveAndRender()
    end,
  }
end


function onKey(chord, pressed)
  if not pressed or mode ~= "drawer" then
    return
  end

  local matches = apps.filter(catalog, query)
  local total = #matches
  if total == 0 then
    return
  end

  local cols = layout.cols or 5
  local rows = layout.rows or 4
  local pageSize = cols * rows
  local totalPages = math.max(1, math.ceil(total / pageSize))

  if chord == "Right" then
    selectedIdx = math.min(total, selectedIdx + 1)
  elseif chord == "Left" then
    selectedIdx = math.max(1, selectedIdx - 1)
  elseif chord == "Down" then
    selectedIdx = math.min(total, selectedIdx + cols)
  elseif chord == "Up" then
    selectedIdx = math.max(1, selectedIdx - cols)
  elseif chord == "Page_Down" then
    page = math.min(totalPages, page + 1)
    selectedIdx = math.min(total, ((page - 1) * pageSize) + 1)
  elseif chord == "Page_Up" then
    page = math.max(1, page - 1)
    selectedIdx = ((page - 1) * pageSize) + 1
  elseif chord == "Return" then
    local target = matches[selectedIdx] or matches[1]
    if target then
      launchAndClose(target)
    end
    return
  else
    return
  end

  page = math.floor((selectedIdx - 1) / pageSize) + 1
  render()
end


function onDrawerDrop(payload)
  local kind, id = parseDragPayload(payload)
  if kind ~= "drawer_app" or not id then
    return
  end

  local app = apps.findById(catalog, id)
  if app then
    layoutMod.pinToFirstEmpty(layout, app)
  end

  mode = "editor"
  query = ""
  render()
end


function render()
  local outW, outH = tile.focusedOutputSize()
  local ctx = buildContext()
  local tree = (mode == "editor")
    and gridEditor.render(ctx, outW, outH)
    or appDrawer.render(ctx, outW, outH)

  panel.render(tree)
end


function onGridDrop(payload, target)
  local r, c = parseCellTarget(target)
  local kind, id = parseDragPayload(payload)
  if not r or not c or not kind or not id then
    return
  end

  local incoming, srcRow, srcCol = nil, nil, nil
  if kind == "tile" then
    local idx = layoutMod.findIndex(layout, id)
    if not idx then
      return
    end
    incoming = layout.items[idx]
    srcRow, srcCol = incoming.row, incoming.col
    if srcRow == r and srcCol == c then
      return
    end
    table.remove(layout.items, idx)
  elseif kind == "catalog" then
    local app = apps.findById(catalog, id)
    if app then
      incoming = layoutMod.makeAppTile(app, r, c)
    end
  end

  if incoming then
    layoutMod.placeIncoming(layout, incoming, r, c, srcRow, srcCol)
    saveAndRender()
  end
end


function onTrashDrop(payload)
  local kind, id = parseDragPayload(payload)
  if kind == "tile" and id and id ~= "" then
    layoutMod.removeById(layout, id)
    render()
  end
end


function onOpen()
  layout = layoutMod.load()
  selectedIdx = 1
  mode = "drawer"
  query = ""
  page = 1

  local cached, stale = apps.loadCache()
  if type(cached) == "table" and #cached > 0 then
    catalog = cached
    loading = false
    render()
    if not stale then
      return
    end
  else
    loading = true
    render()
  end

  apps.scanAsync(function(fresh, changed)
    if changed and type(fresh) == "table" and #fresh > 0 then
      catalog = fresh
      loading = false
      render()
    elseif loading then
      catalog = apps.loadCache() or {}
      loading = false
      render()
    end
  end)
end


function onClose()
  selectedIdx = 1
  mode = "drawer"
  query = ""
  page = 1
end
