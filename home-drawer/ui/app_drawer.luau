--!nonstrict

local M = {}

local OUTER_PAD = 24
local SECTION_GAP = 16
local TILE_GAP = 12
local CHROME_H = 184


local function buildTile(ctx, app, cellW, cellH, iconPx, fontPx, showLabels, isSelected)
  local children = {
    ctx.tile.icon(ctx.apps, app, iconPx, false),
  }

  if showLabels then
    table.insert(children, ui.label({
      text = app.name,
      fontSize = fontPx,
      maxWidth = cellW - 12,
      maxLines = 1,
      textAlign = "center",
      color = isSelected and "on_primary_container" or "on_surface",
    }))
  end

  return ui.dragSource({
    key = "dapp-" .. app.id,
    dragType = "drawer_app",
    payload = "drawer_app|" .. app.id,
    grabCursor = false,
    width = cellW,
    height = cellH,
    align = "stretch",
    justify = "center",
    onClick = function()
      ctx.onLaunch(app)
    end,
  }, {
    ui.column({
      width = cellW,
      height = cellH,
      padding = 6,
      gap = 6,
      align = "center",
      justify = "center",
      radius = 14,
      fill = isSelected and "primary_container/0.75" or nil,
      border = isSelected and "primary/0.85" or nil,
      borderWidth = isSelected and 1 or 0,
    }, children),
  })
end


local function buildPinDropZone(availW)
  return ui.row({ key = "drawer-drop-wrap", justify = "center" }, {
    ui.dropZone({
      key = "drawer-pin-zone",
      accepts = { "drawer_app" },
      value = "edit_pin",
      onDrop = "onDrawerDrop",
      width = math.min(760, availW),
      height = 4,
      expandOnDrag = true,
      hitSlop = 64,
      radius = 12,
    }, {}),
  })
end


local function buildGrid(ctx, matches, numRows, numCols, startIdx, cellW, cellH, iconPx, fontPx, showLabels)
  if ctx.loading then
    return {
      ui.label({ text = "Loading apps...", fontSize = 14, color = "on_surface_variant" }),
    }
  end

  local rows = {}
  local idx = startIdx

  for r = 1, numRows do
    local cells = {}
    for c = 1, numCols do
      local app = matches[idx]
      if app then
        local isSelected = (idx == ctx.selectedIdx)
        table.insert(cells, buildTile(ctx, app, cellW, cellH, iconPx, fontPx, showLabels, isSelected))
      else
        table.insert(cells, ui.box({
          key = "dempty-" .. tostring(r) .. "-" .. tostring(c),
          width = cellW,
          height = cellH,
        }))
      end
      idx += 1
    end

    table.insert(rows, ui.row({
      key = "drow-" .. tostring(r),
      gap = TILE_GAP,
    }, cells))
  end

  return rows
end


local function buildHeader(ctx, availW)
  return ui.row({ key = "drawer-hdr-wrap", justify = "center" }, {
    ui.row({
      key = "drawer-hdr",
      width = math.min(760, availW),
      gap = 10,
      align = "center",
    }, {
      ui.input({
        key = "drawer-search",
        value = ctx.query,
        placeholder = "Search apps... (Enter to launch)",
        focus = true,
        flexGrow = 1,
        onChange = ctx.onQueryChange,
        onSubmit = ctx.onSubmitTop,
      }),
      ui.button({
        key = "btn-edit-home",
        text = "Edit Home",
        glyph = "layout-grid",
        variant = "secondary",
        controlSize = "md",
        onClick = ctx.onOpenEditor,
      }),
      ui.button({
        key = "btn-close",
        glyph = "x",
        variant = "ghost",
        controlSize = "md",
        onClick = ctx.onClose,
      }),
    }),
  })
end


local function buildPager(ctx, page, totalPages)
  return ui.row({ key = "drawer-pager", gap = 12, align = "center", justify = "center" }, {
    ui.button({
      key = "page-prev",
      glyph = "chevron-left",
      variant = "ghost",
      controlSize = "sm",
      enabled = page > 1,
      onClick = function()
        ctx.onPageChange(math.max(1, page - 1))
      end,
    }),
    ui.label({
      text = tostring(page) .. " / " .. tostring(totalPages),
      fontSize = 12,
      color = "on_surface_variant",
    }),
    ui.button({
      key = "page-next",
      glyph = "chevron-right",
      variant = "ghost",
      controlSize = "sm",
      enabled = page < totalPages,
      onClick = function()
        ctx.onPageChange(math.min(totalPages, page + 1))
      end,
    }),
  })
end


function M.render(ctx, outW, outH)
  local numCols = ctx.layout.cols or 5
  local numRows = ctx.layout.rows or 4
  local showLabels = (ctx.layout.showLabels ~= false)
  local pageSize = numCols * numRows

  local matches = ctx.apps.filter(ctx.catalog, ctx.query)
  local totalPages = math.max(1, math.ceil(#matches / pageSize))
  local page = math.min(ctx.page, totalPages)
  local startIdx = ((page - 1) * pageSize) + 1

  local availW = math.max(360, outW - (OUTER_PAD * 2) - 36)
  local availH = math.max(260, (outH or 800) - CHROME_H)
  local cellW = math.max(72, math.floor((availW - ((numCols - 1) * TILE_GAP)) / numCols))
  local cellH = math.max(72, math.floor((availH - ((numRows - 1) * TILE_GAP)) / numRows))
  local iconPx = math.max(28, math.min(64, math.floor(math.min(cellW, cellH) * (showLabels and 0.38 or 0.48))))
  local fontPx = (cellW < 90) and 10 or 12

  return ui.column({
    gap = SECTION_GAP,
    padding = OUTER_PAD,
    flexGrow = 1,
    align = "stretch",
  }, {
    buildHeader(ctx, availW),
    buildPinDropZone(availW),
    ui.column({
      key = "drawer-grid",
      flexGrow = 1,
      gap = TILE_GAP,
      align = "center",
      justify = "center",
    }, buildGrid(ctx, matches, numRows, numCols, startIdx, cellW, cellH, iconPx, fontPx, showLabels)),
    buildPager(ctx, page, totalPages),
  })
end


return M
