--!nonstrict
local displays = require("./outputs.luau")
local controls = require("./controls.luau")

local CANVAS_W = 830
local CANVAS_H = 400
-- Wide hit areas keep narrow slots reachable without consuming canvas space.
local SLOT = 22
local END_SLOT = 44
local ROW_SLOT = 20
local HIT = 90
-- Limit vertical reach to avoid competing with side slots along the entire row.
local ROW_HIT = 24
local LINE = 10
local MARK = 6
local END_MARK = 22
local MARK_FILL = "surface_container"
local MARK_RADIUS = 4
local MIN_BOX_W = 96
local MIN_BOX_H = 58
local DEFAULT_STEP = 10
local STEP_CHOICES = { 1, 10, 100 }

local opened = false
local outputs = {}
local rows = {}
local free = false
local selectedName = ""
local step = DEFAULT_STEP
local inputX = nil
local inputY = nil
local status = ""
local statusIsError = false

local render

local tr = noctalia.tr

-- ── Model ──────────────────────────────────────────────────────────────────

local function offline()
  local list = {}
  for _, output in ipairs(outputs) do
    if not output.enabled or output.currentMode == nil then
      table.insert(list, output)
    end
  end
  return list
end

local function active()
  local list = {}
  for _, output in ipairs(outputs) do
    if output.enabled and output.currentMode ~= nil then
      table.insert(list, output)
    end
  end
  return list
end

local function selectedOutput()
  for _, output in ipairs(active()) do
    if output.name == selectedName then
      return output
    end
  end
  return nil
end

local function ensureSelection()
  if not free or selectedOutput() ~= nil then
    return
  end
  local list = active()
  selectedName = list[1] ~= nil and list[1].name or ""
  inputX, inputY = nil, nil
end

local function freePositions()
  local places = {}
  for _, output in ipairs(active()) do
    places[output.name] = { x = output.x, y = output.y }
  end
  return places
end

local function load()
  displays.query(function(result)
    if result == nil then
      outputs, rows = {}, {}
      status, statusIsError = tr("status.query_failed"), true
    else
      outputs = result
      rows = displays.rows(outputs)
    end
    inputX, inputY = nil, nil
    if opened then
      render()
    end
  end)
end

-- A display dragged to the tray keeps its section, so its mode and scale come
-- back with it.
local function commit(places)
  local sections, changed = displays.apply(outputs, places)
  rows = displays.rows(outputs)
  if not changed then
    render()
    return
  end

  displays.write(sections, function(ok, err, unsupported)
    if ok then
      status, statusIsError = tr("status.applied"), false
    else
      status, statusIsError = unsupported ~= nil and tr("status.unsupported", { key = unsupported })
        or tr("status.write_failed", { error = tostring(err) }), true
      load()
    end
    render()
  end)
end

local function validate(places, moved)
  for _, name in ipairs(moved) do
    local output = displays.findOutput(outputs, name)
    local place = places[name]
    if output ~= nil and place ~= nil then
      local hit = displays.collision(outputs, output, place.x, place.y, places)
      if hit ~= nil then
        status, statusIsError = tr("status.overlap", { name = hit.name }), true
        return false
      end
    end
  end
  return true
end

-- Reject overlapping candidates untouched; accepted ones are normalized and
-- written through the ordinary validation path.
local function accept(places, moved, onAccepted)
  if not validate(places, moved) then
    render()
    return false
  end
  status, statusIsError = "", false
  inputX, inputY = nil, nil
  if onAccepted ~= nil then
    onAccepted()
  end
  commit(displays.normalize(places))
  return true
end

local function selectOutput(name)
  if selectedName == name then
    return
  end
  selectedName = name
  inputX, inputY = nil, nil
  status, statusIsError = "", false
  render()
end

local function freeDrop(payload, value)
  local output = displays.findOutput(outputs, payload)
  if output == nil then
    return
  end

  if value == "off" then
    local list = active()
    if #list == 1 and list[1].name == payload then
      status, statusIsError = tr("status.last_output"), true
      render()
      return
    end
    local places = freePositions()
    places[payload] = nil
    output.enabled = false
    if selectedName == payload then
      selectedName = ""
    end
    status, statusIsError = "", false
    inputX, inputY = nil, nil
    commit(displays.normalize(places))
    return
  end

  if output.currentMode == nil then
    status, statusIsError = tr("status.no_mode", { name = payload }), true
    render()
    return
  end

  local side, align, anchor = string.match(value, "^(%a+)%-?(%a*)|(.+)$")
  if side == nil then
    return
  end
  if side == "swap" then
    if anchor == payload then
      return
    end
    local target = displays.findOutput(outputs, anchor)
    if target == nil or not target.enabled or target.currentMode == nil then
      return
    end
    local places = freePositions()
    if output.enabled then
      local place = places[anchor]
      places[anchor] = places[payload]
      places[payload] = place
      accept(places, { payload, anchor })
    else
      local place = places[anchor]
      local targetRect = displays.rect(target, place and place.x or target.x, place and place.y or target.y)
      places[payload] = displays.snap(targetRect, displays.rect(output), "right", "center")
      accept(places, { payload }, function()
        output.enabled = true
      end)
    end
    return
  end

  if anchor == payload then
    return
  end
  local target = displays.findOutput(outputs, anchor)
  if target == nil or not target.enabled or target.currentMode == nil then
    return
  end
  local places = freePositions()
  local place = places[anchor]
  local targetRect = displays.rect(target, place and place.x or target.x, place and place.y or target.y)
  local snapping = align ~= "" and align or "center"
  places[payload] = displays.snap(targetRect, displays.rect(output), side, snapping)
  if output.enabled then
    accept(places, { payload })
  else
    accept(places, { payload }, function()
      output.enabled = true
    end)
  end
end

-- ── View ───────────────────────────────────────────────────────────────────

-- Use one scale factor to preserve relative geometry; shrink minimum sizes
-- when necessary to keep crowded rows within the canvas.
local function metrics()
  local totalW, totalH, widest = 0, 0, 1
  for _, row in ipairs(rows) do
    local rowW, rowH = 0, 0
    for _, output in ipairs(row) do
      local w, h = displays.logicalSize(output)
      rowW = rowW + w
      rowH = math.max(rowH, h)
    end
    totalW = math.max(totalW, rowW)
    totalH = totalH + rowH
    widest = math.max(widest, #row)
  end

  local availW = CANVAS_W - (END_SLOT * 2 + SLOT * (widest - 1))
  local availH = CANVAS_H - ROW_SLOT * (#rows + 1)
  if totalW == 0 or totalH == 0 then
    return { k = 0.1, minW = MIN_BOX_W, minH = MIN_BOX_H }
  end
  return {
    k = math.min(availW / totalW, availH / totalH, 0.5),
    minW = math.min(MIN_BOX_W, availW / widest),
    minH = math.min(MIN_BOX_H, availH / #rows),
  }
end

local function rowHeight(row, m)
  local tallest = 0
  for _, output in ipairs(row) do
    local _, h = displays.logicalSize(output)
    tallest = math.max(tallest, h)
  end
  return math.floor(math.max(tallest * m.k, m.minH))
end

local function tileLabels(output, width, height)
  local children = {
    ui.label({ text = output.name, fontSize = 13, fontWeight = "bold", textAlign = "center", maxLines = 1 }),
  }
  local mode = output.currentMode
  -- A crowded canvas leaves room for the name and nothing else.
  if mode ~= nil and width >= 130 and height >= 52 then
    table.insert(children, ui.label({
      text = string.format("%s · %s", displays.resolutionOf(mode), displays.hzLabel(mode)),
      fontSize = 11,
      color = "on_surface_variant",
      textAlign = "center",
      maxLines = 1,
    }))
  end
  if math.abs(output.scale - 1.0) > 0.001 and height >= 70 then
    table.insert(children, ui.label({
      text = string.format("%gx", output.scale),
      fontSize = 10,
      color = "primary",
      textAlign = "center",
      maxLines = 1,
    }))
  end
  return children
end

local function screen(output, m)
  local w, h = displays.logicalSize(output)
  -- Floored, so a row of rounded-up boxes can never total past the canvas.
  local width = math.floor(math.max(w * m.k, m.minW))
  local height = math.floor(math.max(h * m.k, m.minH))
  local children = tileLabels(output, width, height)

  local box = ui.dragSource({
    key = "screen-" .. output.name,
    dragType = "display",
    payload = output.name,
    tooltip = output.description,
    width = width,
    height = height,
    align = "center",
    justify = "center",
    gap = 2,
    fill = "surface",
    border = "primary",
    borderWidth = 1,
    radius = 8,
  }, children)

  -- The nested drag source is not a drop zone, so its parent receives the drop.
  return ui.dropZone({
    key = "swap-" .. output.name,
    accepts = { "display" },
    value = "swap|" .. output.name,
    onDrop = "onDrop",
    align = "center",
    justify = "center",
  }, { box })
end

-- Grow outer slots so drops at the canvas edge still reach a target.
local function slot(value, width, height, reach, grow, mark)
  local vertical = height > width
  local thickness = mark or MARK
  return ui.dropZone({
    key = "slot-" .. value,
    accepts = { "display" },
    value = value,
    onDrop = "onDrop",
    hitSlop = reach,
    flexGrow = grow,
    align = "center",
    justify = "center",
    width = width,
    height = height,
    radius = 4,
  }, {
    ui.box({
      width = vertical and thickness or math.max(width - 12, LINE),
      height = vertical and height or thickness,
      fill = MARK_FILL,
      radius = MARK_RADIUS,
    }),
  })
end

local function canvas()
  local m = metrics()
  local nodes = {}

  for r, row in ipairs(rows) do
    local height = rowHeight(row, m)
    table.insert(nodes, slot("above|" .. row[1].name, CANVAS_W, ROW_SLOT, ROW_HIT,
      r == 1 and 1 or nil, LINE))

    local cells = {}
    for i, output in ipairs(row) do
      local first = i == 1
      table.insert(cells, slot("left|" .. output.name, first and END_SLOT or SLOT, height, HIT,
        first and 1 or nil, first and END_MARK or MARK))
      table.insert(cells, screen(output, m))
    end
    table.insert(cells, slot("right|" .. row[#row].name, END_SLOT, height, HIT, 1, END_MARK))
    table.insert(nodes, ui.row({ align = "center", justify = "center", gap = 0 }, cells))

    if r == #rows then
      table.insert(nodes, slot("below|" .. row[1].name, CANVAS_W, ROW_SLOT, ROW_HIT, 1, LINE))
    end
  end

  return ui.column({
    gap = 0,
    align = "center",
    justify = "center",
    flexGrow = 1,
    padding = 12,
    radius = controls.RADIUS,
    fill = "surface_container/0.35",
  }, nodes)
end

local function edgeLength(length, fraction)
  return math.min(math.max(math.floor(length * fraction), 4), math.floor(length / 3))
end

local function placeZone(output, side, props, onSelect)
  local zone = {
    key = "place-" .. side .. "-" .. output.name,
    accepts = { "display" },
    value = side .. "|" .. output.name,
    onDrop = "onDrop",
    hitSlop = 1,
    onClick = onSelect,
    align = "center",
    justify = "center",
  }
  for key, value in pairs(props) do
    zone[key] = value
  end
  return ui.dropZone(zone, {})
end

local function freeScreen(output, width, height, selected)
  local w, h = math.max(width, 1), math.max(height, 1)
  local edgeW = edgeLength(w, 0.2)
  local edgeH = edgeLength(h, 0.25)
  local function select()
    selectOutput(output.name)
  end

  local function strip(side)
    return ui.row({ height = edgeH, gap = 0, align = "stretch" }, {
      placeZone(output, side .. "-start", { width = edgeW }, select),
      placeZone(output, side, { flexGrow = 1 }, select),
      placeZone(output, side .. "-end", { width = edgeW }, select),
    })
  end

  local drag = ui.dragSource({
    key = "screen-" .. output.name,
    dragType = "display",
    payload = output.name,
    tooltip = output.description,
    flexGrow = 1,
    align = "center",
    justify = "center",
    gap = 2,
    onClick = select,
  }, tileLabels(output, w, h))

  return ui.column({
    key = "tile-" .. output.name,
    width = w,
    height = h,
    gap = 0,
    fill = selected and "surface_container" or "surface",
    border = selected and "primary" or "outline_variant",
    borderWidth = selected and 2 or 1,
    radius = 8,
  }, {
    strip("above"),
    ui.row({ flexGrow = 1, gap = 0, align = "stretch" }, {
      placeZone(output, "left", { width = edgeW }, select),
      ui.dropZone({
        key = "swap-" .. output.name,
        accepts = { "display" },
        value = "swap|" .. output.name,
        onDrop = "onDrop",
        direction = "column",
        flexGrow = 1,
        align = "stretch",
        justify = "center",
      }, { drag }),
      placeZone(output, "right", { width = edgeW }, select),
    }),
    strip("below"),
  })
end

local function spacer(width, height)
  return ui.box({ width = width, height = height })
end

local function drawBand(band, draw)
  if band.rect then
    return draw(band.rect)
  end
  local row = band.dir == "row"
  local children, cursor = {}, row and band.x or band.y
  for _, part in ipairs(band.parts) do
    local lead = (row and part.x or part.y) - cursor
    if lead > 0 then
      table.insert(children, row and spacer(lead, 1) or spacer(1, lead))
    end
    local cross = row and (part.y - band.y) or (part.x - band.x)
    local inner = drawBand(part, draw)
    if cross > 0 then
      inner = row and ui.column({ gap = 0, align = "start" }, { spacer(1, cross), inner })
        or ui.row({ gap = 0, align = "start" }, { spacer(cross, 1), inner })
    end
    table.insert(children, inner)
    cursor = row and (part.x + part.w) or (part.y + part.h)
  end
  if row then
    return ui.row({ gap = 0, align = "start" }, children)
  else
    return ui.column({ gap = 0, align = "start" }, children)
  end
end

local function scaled(rects, area)
  local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
  for _, r in ipairs(rects) do
    minX, minY = math.min(minX, r.x), math.min(minY, r.y)
    maxX, maxY = math.max(maxX, r.x + r.w), math.max(maxY, r.y + r.h)
  end
  local f = math.min(area.w / math.max(maxX - minX, 1), area.h / math.max(maxY - minY, 1))
  local out = {}
  for _, r in ipairs(rects) do
    local x1, y1 = math.floor((r.x - minX) * f + 0.5), math.floor((r.y - minY) * f + 0.5)
    local x2, y2 = math.floor((r.x + r.w - minX) * f + 0.5), math.floor((r.y + r.h - minY) * f + 0.5)
    table.insert(out, { name = r.name, x = x1, y = y1, w = math.max(x2 - x1, 1), h = math.max(y2 - y1, 1) })
  end
  return out
end

local function freeCanvas()
  local rects = {}
  for _, output in ipairs(active()) do
    local rect = displays.rect(output)
    rect.name = output.name
    table.insert(rects, rect)
  end

  local nodes = {}
  if #rects > 0 then
    local small = scaled(rects, { w = CANVAS_W, h = CANVAS_H })
    local function draw(rect, width, height)
      local output = displays.findOutput(outputs, rect.name)
      if output == nil then
        return ui.box({})
      end
      return freeScreen(output, width or rect.w, height or rect.h, output.name == selectedName)
    end
    local band = displays.bands(small)
    if band ~= nil then
      table.insert(nodes, drawBand(band, draw))
    else
      local tiles = {}
      for _, rect in ipairs(small) do
        table.insert(tiles, draw(rect, math.max(math.floor(rect.w / 2), 1), math.max(math.floor(rect.h / 2), 1)))
      end
      table.insert(nodes, ui.row({ key = "pinwheel-tiles", gap = 8, align = "center", justify = "center" }, tiles))
      table.insert(nodes, ui.label({
        text = tr("arrange.pinwheel"),
        fontSize = 11,
        color = "on_surface_variant",
        textAlign = "center",
      }))
    end
  end

  return ui.column({
    gap = 8,
    align = "center",
    justify = "center",
    flexGrow = 1,
    padding = 12,
    radius = controls.RADIUS,
    fill = "surface_container/0.35",
  }, nodes)
end

local function tray()
  local children = {}
  local list = offline()
  local hint = tr("tray.hint")

  if #list > 0 then
    hint = tr("tray.restore")
    local chips = {}
    for _, output in ipairs(list) do
      table.insert(chips, ui.dragSource({
        key = "off-" .. output.name,
        dragType = "display",
        payload = output.name,
        tooltip = tr("tray.restore"),
        gap = 6,
        align = "center",
        paddingH = 12,
        paddingV = 8,
        fill = "surface_container",
        border = "outline_variant",
        borderWidth = 1,
        radius = 10,
      }, {
        ui.glyph({ name = "grip-vertical", size = 13, color = "on_surface_variant" }),
        ui.glyph({ name = "device-desktop-off", size = 14, color = "on_surface_variant" }),
        ui.label({ text = output.name, fontSize = 12, fontWeight = "medium" }),
      }))
    end
    table.insert(children, ui.row({ gap = 8, justify = "center" }, chips))
  else
    table.insert(children, ui.glyph({ name = "device-desktop-off", size = 20, color = "on_surface_variant" }))
  end

  table.insert(children, ui.label({
    text = hint,
    fontSize = 12,
    color = "on_surface_variant",
    textAlign = "center",
  }))

  return ui.dropZone({
    key = "tray",
    accepts = { "display" },
    value = "off",
    onDrop = "onDrop",
    hitSlop = 40,
    direction = "column",
    align = "center",
    justify = "center",
    gap = 8,
    padding = 16,
    radius = controls.RADIUS,
    border = "outline_variant",
    borderWidth = 1,
  }, children)
end

local function moveSelected(dx, dy)
  local output = selectedOutput()
  if output == nil then
    return
  end
  local places = freePositions()
  places[output.name] = { x = output.x + dx, y = output.y + dy }
  accept(places, { output.name })
end

local function applyInputs()
  local output = selectedOutput()
  if output == nil then
    return
  end
  local xText = inputX ~= nil and inputX or tostring(output.x)
  local yText = inputY ~= nil and inputY or tostring(output.y)
  local x, y = tonumber(xText), tonumber(yText)
  if x == nil or y == nil then
    status, statusIsError = tr("status.invalid_position"), true
    render()
    return
  end
  local places = freePositions()
  places[output.name] = { x = math.floor(x + 0.5), y = math.floor(y + 0.5) }
  accept(places, { output.name })
end

local function setFree(on)
  free = on
  status, statusIsError = "", false
  inputX, inputY = nil, nil
  if free then
    ensureSelection()
  else
    rows = displays.rows(outputs)
  end
  render()
end

local function stepButton(value)
  local picked = step == value
  return ui.button({
    key = "step-" .. value,
    text = tostring(value),
    variant = picked and "primary" or "outline",
    selected = picked,
    controlSize = "sm",
    onClick = function()
      step = value
      render()
    end,
  })
end

local function arrowButton(glyph, tooltip, dx, dy)
  return ui.button({
    key = "nudge-" .. glyph,
    glyph = glyph,
    variant = "outline",
    controlSize = "sm",
    tooltip = tooltip,
    onClick = function()
      moveSelected(dx, dy)
    end,
  })
end

local function positionControls()
  local output = selectedOutput()
  if output == nil then
    return ui.column({
      padding = 12,
      radius = controls.RADIUS,
      fill = "surface_container",
    }, {
      ui.label({ text = tr("arrange.select_hint"), fontSize = 12, color = "on_surface_variant" }),
    })
  end
  local keyBase = string.format("%s-%d-%d", output.name, output.x, output.y)
  return ui.column({
    padding = 12,
    gap = 10,
    radius = controls.RADIUS,
    fill = "surface_container",
  }, {
    ui.row({ align = "center", gap = 8 }, {
      ui.label({ text = tr("arrange.position", { name = output.name }), fontSize = 13, fontWeight = "bold", flexGrow = 1 }),
      ui.label({ text = tr("arrange.step"), fontSize = 12, color = "on_surface_variant" }),
      stepButton(STEP_CHOICES[1]),
      stepButton(STEP_CHOICES[2]),
      stepButton(STEP_CHOICES[3]),
    }),
    ui.row({ align = "center", gap = 8 }, {
      ui.label({ text = tr("arrange.x"), fontSize = 12, fontWeight = "bold" }),
      ui.input({
        key = "x-" .. keyBase,
        value = inputX ~= nil and inputX or tostring(output.x),
        placeholder = tr("arrange.x"),
        controlSize = "sm",
        flexGrow = 1,
        onChange = function(value)
          inputX = value or ""
        end,
        onSubmit = function(value)
          if value ~= nil then
            inputX = value
          end
          applyInputs()
        end,
      }),
      ui.label({ text = tr("arrange.y"), fontSize = 12, fontWeight = "bold" }),
      ui.input({
        key = "y-" .. keyBase,
        value = inputY ~= nil and inputY or tostring(output.y),
        placeholder = tr("arrange.y"),
        controlSize = "sm",
        flexGrow = 1,
        onChange = function(value)
          inputY = value or ""
        end,
        onSubmit = function(value)
          if value ~= nil then
            inputY = value
          end
          applyInputs()
        end,
      }),
      ui.button({
        key = "position-apply",
        text = tr("action.apply"),
        variant = "primary",
        controlSize = "sm",
        onClick = function()
          applyInputs()
        end,
      }),
    }),
    ui.row({ align = "center", gap = 8, justify = "center" }, {
      arrowButton("arrow-left", tr("arrange.move_left"), -step, 0),
      arrowButton("arrow-up", tr("arrange.move_up"), 0, -step),
      arrowButton("arrow-down", tr("arrange.move_down"), 0, step),
      arrowButton("arrow-right", tr("arrange.move_right"), step, 0),
    }),
  })
end

render = function()
  ensureSelection()
  local nodes = {
    controls.header(tr("arrange.title"), {
      ui.button({ glyph = "arrow-left", variant = "ghost", controlSize = "sm", tooltip = tr("action.back"), onClick = "onBack" }),
      ui.label({ text = tr(free and "arrange.free_hint" or "arrange.hint"), fontSize = 11, color = "on_surface_variant" }),
      ui.button({ glyph = "refresh", variant = "ghost", controlSize = "sm", tooltip = tr("action.refresh"), onClick = "onRefresh" }),
      ui.button({ glyph = "x", variant = "ghost", controlSize = "sm", onClick = "onCloseClick" }),
    }),
    controls.toggleRow(tr("arrange.free"), free, setFree, "arrange-free"),
  }

  if #outputs == 0 then
    table.insert(nodes, controls.message(status ~= "" and status or tr("status.no_outputs")))
  else
    table.insert(nodes, ui.scroll({ flexGrow = 1 }, { free and freeCanvas() or canvas() }))
    if free then
      table.insert(nodes, positionControls())
    end
    table.insert(nodes, tray())
    if status ~= "" then
      table.insert(nodes, ui.label({
        text = status,
        fontSize = 12,
        color = statusIsError and "error" or "on_surface_variant",
      }))
    end
  end

  panel.render(ui.column({ flexGrow = 1, gap = 12, align = "stretch" }, nodes))
end

-- ── Callbacks ──────────────────────────────────────────────────────────────

function onOpen(_context)
  opened = true
  status = ""
  statusIsError = false
  inputX, inputY = nil, nil
  render()
  load()
end

function onClose()
  opened = false
end

function onRefresh()
  status = ""
  statusIsError = false
  inputX, inputY = nil, nil
  load()
end

function onCloseClick()
  panel.close()
end

function onDrop(payload, value)
  if free then
    freeDrop(payload, value)
    return
  end

  local output = displays.findOutput(outputs, payload)
  if output == nil then
    return
  end

  if value == "off" then
    -- The last screen has nowhere to hand its windows to, and Umbriel would
    -- keep them without a workspace until one comes back.
    if #rows == 1 and #rows[1] == 1 and rows[1][1].name == payload then
      status, statusIsError = tr("status.last_output"), true
      render()
      return
    end
    output.enabled = false
    rows = displays.move(rows, output, "off")
  else
    if output.currentMode == nil then
      status, statusIsError = tr("status.no_mode", { name = payload }), true
      render()
      return
    end
    output.enabled = true
    local anchor = string.match(value, "^swap|(.+)$")
    if anchor ~= nil then
      if anchor == payload then
        return
      end
      rows = displays.swap(rows, output, anchor)
    else
      rows = displays.move(rows, output, value)
    end
  end

  commit(displays.positions(rows))
end

function onBack()
  panel.close()
  noctalia.togglePanel("prponkshe/umbriel-displays:panel")
end

-- Escape walks back to the panel this window was opened from, rather than
-- leaving the user on the desktop.
function onKey(chord, pressed)
  if pressed and chord == "escape" then
    onBack()
  end
end
