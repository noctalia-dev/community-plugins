--!nonstrict

local apps = require("./core/apps.luau")
local layoutMod = require("./core/layout.luau")
local tile = require("./ui/tile.luau")

local CELL_W = 84
local CELL_H = 86
local CELL_GAP = 8

local layout = layoutMod.load()
local openFolder = nil
local hoveredKey = nil


noctalia.state.watch("layout", function(newLayout)
  if type(newLayout) == "table" and type(newLayout.items) == "table" then
    layout = newLayout
    openFolder = nil
    update()
  end
end)


local function buildTile(item)
  local tileKey = "tile-" .. item.id
  local isHovered = (hoveredKey == tileKey)
  local showLabels = (layout.showLabels ~= false)
  local iconSize = showLabels and 44 or 54

  local children = {
    tile.icon(apps, item, iconSize, false),
  }

  if showLabels then
    table.insert(children, ui.label({
      text = item.name,
      fontSize = 11,
      maxWidth = CELL_W - 8,
      maxLines = 1,
      textAlign = "center",
      color = "on_surface",
      shadow = true,
    }))
  end

  return ui.column({
    key = tileKey,
    width = CELL_W,
    height = CELL_H,
    padding = 6,
    gap = 6,
    align = "center",
    justify = "center",
    radius = 14,
    fill = isHovered and "surface_container_highest/0.35" or nil,
    onHover = function(state)
      local nextKey = (state == "true") and tileKey or nil
      if hoveredKey ~= nextKey then
        hoveredKey = nextKey
        update()
      end
    end,
    onClick = function()
      if item.kind == "folder" then
        openFolder = item
        hoveredKey = nil
        update()
      else
        apps.launch(item)
        if openFolder ~= nil then
          openFolder = nil
          update()
        end
      end
    end,
  }, children)
end

local function buildHomeRows(numRows, numCols)
  local rows = {}
  for r = 1, numRows do
    local cells = {}
    for c = 1, numCols do
      local _, item = layoutMod.findAtCell(layout, r, c)
      table.insert(cells, item and buildTile(item) or ui.box({
        key = "e-" .. tostring(r) .. "-" .. tostring(c),
        width = CELL_W,
        height = CELL_H,
      }))
    end
    table.insert(rows, ui.row({ key = "grow-" .. tostring(r), gap = CELL_GAP }, cells))
  end
  return rows
end


local function buildFolderRows(numCols)
  local rows = {
    ui.row({ key = "fhdr", gap = 8, align = "center" }, {
      ui.button({
        key = "fback",
        glyph = "arrow-left",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          openFolder = nil
          update()
        end,
      }),
      ui.label({ text = openFolder.name, fontSize = 14, fontWeight = "bold", flexGrow = 1 }),
    }),
  }

  local idx = 1
  local totalRows = math.max(1, math.ceil(#openFolder.items / numCols))
  for r = 1, totalRows do
    local cells = {}
    for c = 1, numCols do
      local sub = openFolder.items[idx]
      table.insert(cells, sub and buildTile(sub) or ui.box({
        key = "fe-" .. tostring(r) .. "-" .. tostring(c),
        width = CELL_W,
        height = CELL_H,
      }))
      idx += 1
    end
    table.insert(rows, ui.row({ key = "frow-" .. tostring(r), gap = CELL_GAP }, cells))
  end

  return rows
end


function update()
  local numCols = layout.cols or 5
  local numRows = layout.rows or 4
  local gridW = (numCols * CELL_W) + ((numCols - 1) * CELL_GAP)
  local gridH = (numRows * CELL_H) + ((numRows - 1) * CELL_GAP)

  local children = openFolder and buildFolderRows(numCols) or buildHomeRows(numRows, numCols)

  desktopWidget.render(ui.column({
    gap = CELL_GAP,
    padding = 8,
    minWidth = gridW + 16,
    minHeight = gridH + 16,
  }, children))
end
