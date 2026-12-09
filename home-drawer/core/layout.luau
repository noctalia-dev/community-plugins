--!nonstrict

local M = {}


local function layoutPath()
  return noctalia.pluginDataDir() .. "/layout.json"
end


function M.load()
  local raw = noctalia.readFile(layoutPath())
  if raw then
    local ok, data = pcall(noctalia.json.decode, raw)
    if ok and type(data) == "table" and type(data.items) == "table" then
      data.cols = tonumber(data.cols) or 5
      data.rows = tonumber(data.rows) or 4
      if data.showLabels == nil then
        data.showLabels = true
      end
      return data
    end
  end

  return { cols = 5, rows = 4, showLabels = true, items = {} }
end


function M.save(layout)
  local encoded = noctalia.json.encode(layout, true)
  if encoded then
    noctalia.writeFile(layoutPath(), encoded)
    noctalia.state.set("layout", layout)
  end
end


function M.findIndex(layout, id)
  for i, item in ipairs(layout.items) do
    if item.id == id then
      return i
    end
  end
  return nil
end


function M.findAtCell(layout, r, c)
  for i, item in ipairs(layout.items) do
    if item.row == r and item.col == c then
      return i, item
    end
  end
  return nil, nil
end


function M.findFirstEmpty(layout)
  for r = 1, (layout.rows or 4) do
    for c = 1, (layout.cols or 5) do
      local _, existing = M.findAtCell(layout, r, c)
      if not existing then
        return r, c
      end
    end
  end
  return nil, nil
end


function M.makeAppTile(app, r, c)
  return {
    id = app.id .. "-" .. tostring(noctalia.nowMs()),
    kind = "app",
    appId = app.id,
    name = app.name,
    icon = app.icon,
    exec = app.exec,
    row = r,
    col = c,
  }
end


function M.adjustGrid(layout, dCols, dRows)
  layout.cols = math.max(1, math.min(12, (layout.cols or 5) + dCols))
  layout.rows = math.max(1, math.min(10, (layout.rows or 4) + dRows))
  M.save(layout)
end


function M.removeById(layout, id)
  local idx = M.findIndex(layout, id)
  if not idx then
    return false
  end

  table.remove(layout.items, idx)
  M.save(layout)
  return true
end


function M.pinToFirstEmpty(layout, app)
  local r, c = M.findFirstEmpty(layout)
  if not r then
    return false
  end

  table.insert(layout.items, M.makeAppTile(app, r, c))
  M.save(layout)
  return true
end


function M.placeIncoming(layout, incoming, r, c, srcRow, srcCol)
  local targetIdx, targetItem = M.findAtCell(layout, r, c)

  if targetItem == nil then
    incoming.row, incoming.col = r, c
    table.insert(layout.items, incoming)
    return
  end

  if targetItem.kind == "folder" and incoming.kind == "app" then
    incoming.row, incoming.col = nil, nil
    table.insert(targetItem.items, incoming)
    return
  end

  if targetItem.kind == "app" and incoming.kind == "app" then
    targetItem.row, targetItem.col = nil, nil
    incoming.row, incoming.col = nil, nil
    layout.items[targetIdx] = {
      id = "folder-" .. tostring(noctalia.nowMs()),
      kind = "folder",
      name = "Folder",
      row = r,
      col = c,
      items = { targetItem, incoming },
    }
    return
  end

  if srcRow and srcCol then
    targetItem.row, targetItem.col = srcRow, srcCol
  end
  incoming.row, incoming.col = r, c
  table.insert(layout.items, incoming)
end


return M
