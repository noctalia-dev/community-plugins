--!nonstrict

local BOX = 220

local function screenBounds()
  local w, h = 0, 0
  for _, out in ipairs(noctalia.outputs() or {}) do
    w = math.max(w, out.width or 0)
    h = math.max(h, out.height or 0)
  end
  return w, h
end

local function makeCell(x, y)
  return ui.button({
    width = BOX,
    height = BOX,
    variant = "ghost",
    onClick = function()
      noctalia.state.set("place_pos", { x = x, y = y })
    end,
  })
end

local function buildGrid()
  local w, h = screenBounds()
  local rowsUi = {}
  for r = 0, math.max(1, math.ceil(h / BOX)) - 1 do
    local cells = {}
    for c = 0, math.max(1, math.ceil(w / BOX)) - 1 do
      cells[#cells + 1] = makeCell(c * BOX, r * BOX)
    end
    rowsUi[#rowsUi + 1] = ui.row({ gap = 0 }, cells)
  end
  return ui.column({ gap = 0 }, rowsUi)
end

layer.render(buildGrid())
