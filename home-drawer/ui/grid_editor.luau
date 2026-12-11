--!nonstrict

local M = {}
local OUTER_PAD = 24
local BODY_GAP = 24
local CATALOG_W = 280
local GAP = 12


local function buildTile(ctx, item, cellW, cellH, iconPx, fontPx, showLabels)
  local children = {
    ctx.tile.icon(ctx.apps, item, showLabels and iconPx or (iconPx + 6), false),
  }

  if showLabels then
    table.insert(children, ui.label({
      text = item.name,
      fontSize = fontPx,
      maxWidth = cellW - 10,
      maxLines = 1,
      textAlign = "center",
      color = "on_surface",
    }))
  end

  return ui.dragSource({
    key = "drag-" .. item.id,
    dragType = "tile",
    payload = "tile|" .. item.id,
    width = cellW - 6,
    height = cellH - 6,
  }, {
    ui.column({
      width = cellW - 6,
      height = cellH - 6,
      padding = 4,
      gap = 4,
      align = "center",
      justify = "center",
      radius = 12,
      fill = (item.kind == "folder") and "secondary_container/0.75" or "surface_container_high/0.85",
    }, children),
  })
end


local function buildCell(ctx, r, c, cellW, cellH, iconPx, fontPx, showLabels)
  local _, item = ctx.layoutMod.findAtCell(ctx.layout, r, c)
  local content = {}

  if item then
    table.insert(content, buildTile(ctx, item, cellW, cellH, iconPx, fontPx, showLabels))
  end

  return ui.dropZone({
    key = "cell-" .. tostring(r) .. "-" .. tostring(c),
    accepts = { "tile", "catalog" },
    value = tostring(r) .. ":" .. tostring(c),
    onDrop = "onGridDrop",
    width = cellW,
    height = cellH,
    radius = 12,
    fill = "surface_container/0.5",
    border = "outline_variant/0.35",
    borderWidth = 1,
    align = "center",
    justify = "center",
  }, content)
end


local function buildGrid(ctx, outW, outH, showLabels)
  local numCols = ctx.layout.cols or 5
  local numRows = ctx.layout.rows or 4

  local availW = math.max(320, outW - (OUTER_PAD * 2) - BODY_GAP - CATALOG_W - 24)
  local availH = math.max(240, (outH or 800) - (OUTER_PAD * 2) - 96)
  local cellW = math.max(52, math.floor((availW - ((numCols - 1) * GAP)) / numCols) - 2)
  local cellH = math.max(52, math.floor((availH - ((numRows - 1) * GAP)) / numRows) - 2)
  local iconPx = math.max(24, math.min(64, math.floor(math.min(cellW, cellH) * (showLabels and 0.38 or 0.48))))
  local fontPx = (cellW < 80) and 10 or 12

  local rows = {}
  for r = 1, numRows do
    local cells = {}
    for c = 1, numCols do
      table.insert(cells, buildCell(ctx, r, c, cellW, cellH, iconPx, fontPx, showLabels))
    end
    table.insert(rows, ui.row({ key = "erow-" .. tostring(r), gap = GAP }, cells))
  end

  return ui.column({
    key = "grid-col",
    flexGrow = 1,
    gap = GAP,
    align = "center",
    justify = "center",
  }, rows)
end


local function buildCatalog(ctx)
  local appRows = {}
  for _, app in ipairs(ctx.apps.filter(ctx.catalog, ctx.query)) do
    if #appRows >= 40 then
      break
    end

    table.insert(appRows, ui.dragSource({
      key = "cat-" .. app.id,
      dragType = "catalog",
      payload = "catalog|" .. app.id,
    }, {
      ui.row({
        gap = 8,
        padding = 6,
        radius = 8,
        align = "center",
        fill = "surface_container_high/0.6",
      }, {
        ctx.tile.icon(ctx.apps, app, 22, false),
        ui.label({ text = app.name, fontSize = 12, flexGrow = 1, maxLines = 1, color = "on_surface" }),
      }),
    }))
  end

  return ui.column({ key = "catalog-col", width = CATALOG_W, gap = 8 }, {
    ui.input({
      key = "edit-search",
      value = ctx.query,
      placeholder = "Search apps to drag...",
      onChange = ctx.onQueryChange,
    }),
    ui.scroll({ key = "catalog-scroll", flexGrow = 1, gap = 4 }, appRows),
  })
end


local function buildTrashZone()
  return ui.dropZone({
    key = "trash-zone",
    accepts = { "tile" },
    value = "trash",
    onDrop = "onTrashDrop",
    padding = 6,
    radius = 10,
    fill = "error_container/0.55",
    border = "error/0.6",
    borderWidth = 1,
    align = "center",
    justify = "center",
  }, {
    ui.row({ gap = 4, align = "center" }, {
      ui.glyph({ name = "trash", size = 14, color = "on_error_container" }),
      ui.label({ text = "Remove", fontSize = 11, color = "on_error_container" }),
    }),
  })
end


local function buildHeader(ctx, showLabels)
  return ui.row({ key = "edit-hdr", align = "center", justify = "space_between", gap = 10 }, {
    ui.button({
      key = "btn-back-drawer",
      text = "App Drawer",
      glyph = "arrow-left",
      variant = "secondary",
      controlSize = "sm",
      onClick = ctx.onBackToDrawer,
    }),
    ui.label({ text = "Edit Home Screen", fontSize = 15, fontWeight = "bold", flexGrow = 1 }),
    ctx.tile.stepper("cols", "Cols", ctx.layout.cols or 5,
      function() ctx.onAdjustGrid(-1, 0) end,
      function() ctx.onAdjustGrid(1, 0) end),
    ctx.tile.stepper("rows", "Rows", ctx.layout.rows or 4,
      function() ctx.onAdjustGrid(0, -1) end,
      function() ctx.onAdjustGrid(0, 1) end),
    ui.row({ key = "labels-ctrl", gap = 6, align = "center" }, {
      ui.label({ text = "Labels", fontSize = 12 }),
      ui.toggle({
        key = "labels-toggle",
        checked = showLabels,
        onChange = ctx.onToggleLabels,
      }),
    }),
    buildTrashZone(),
    ui.button({
      key = "edit-close",
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      onClick = ctx.onClose,
    }),
  })
end


function M.render(ctx, outW, outH)
  local showLabels = (ctx.layout.showLabels ~= false)

  return ui.column({ gap = 14, padding = OUTER_PAD, flexGrow = 1 }, {
    buildHeader(ctx, showLabels),
    ui.row({ key = "edit-body", gap = BODY_GAP, flexGrow = 1 }, {
      buildGrid(ctx, outW, outH, showLabels),
      buildCatalog(ctx),
    }),
  })
end


return M
