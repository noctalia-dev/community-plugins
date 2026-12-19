--!nonstrict
local CANVAS_W, CANVAS_H = 500, 330
local EDGE = 10
local COLORS = { "primary", "secondary", "tertiary" }
local SCALES = { 1, 1.25, 1.5, 1.75, 2 }
local ROTATIONS = { "normal", "90", "180", "270" }
local STEPS = { 1, 10, 50, 100 }

local state: { outputs: { any }, mirror: string?, busy: boolean? } = { outputs = {} }
local draft = nil
local selected = nil
local step = 10
local gen = 0

local tr = noctalia.tr
local render

local function send(request)
  noctalia.state.set("screens.request", request)
end

local function radius(base)
  return math.floor(base * (tonumber(noctalia.getSetting("shell.corner_radius_scale")) or 1) + 0.5)
end

local function hz(mhz)
  local value = mhz / 1000
  local rounded = math.floor(value + 0.5)
  return math.abs(value - rounded) < 0.02 and tostring(rounded) or string.format("%.2f", value)
end

local function screens()
  local list = {}
  for i, output in ipairs(state.outputs) do
    if output.mode then
      local v = draft and draft[output.name] or output
      local w, h = v.mode.width / v.scale, v.mode.height / v.scale
      if v.transform == "90" or v.transform == "270" then
        w, h = h, w
      end
      table.insert(list, {
        output = output,
        name = output.name,
        color = COLORS[(i - 1) % #COLORS + 1],
        enabled = v.enabled,
        mode = v.mode,
        scale = v.scale,
        transform = v.transform,
        x = v.x,
        y = v.y,
        w = math.floor(w + 0.5),
        h = math.floor(h + 0.5),
      })
    end
  end
  return list
end

local function enabledScreens()
  local list = {}
  for _, s in ipairs(screens()) do
    if s.enabled then
      table.insert(list, s)
    end
  end
  return list
end

local function find(name)
  for _, s in ipairs(screens()) do
    if s.name == name then
      return s
    end
  end
  return nil
end

local function edit(name, changes)
  if not draft then
    draft = {}
    for _, s in ipairs(screens()) do
      draft[s.name] = { enabled = s.enabled, mode = s.mode, scale = s.scale, transform = s.transform, x = s.x, y = s.y }
    end
  end
  if draft[name] then
    for key, value in pairs(changes) do
      draft[name][key] = value
    end
  end
  gen += 1
  render()
end

local function overlapping()
  local list = enabledScreens()
  for i = 1, #list do
    for j = i + 1, #list do
      local a, b = list[i], list[j]
      if a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h then
        return true
      end
    end
  end
  return false
end

local function setEnabled(s, on)
  local others = 0
  local right, top = 0, 0
  for _, other in ipairs(enabledScreens()) do
    if other.name ~= s.name then
      others += 1
      right = math.max(right, other.x + other.w)
      top = others == 1 and other.y or math.min(top, other.y)
    end
  end
  if on then
    edit(s.name, { enabled = true, x = right, y = top })
  elseif others > 0 then
    edit(s.name, { enabled = false })
  else
    render()
  end
end

local function picker(key, items, current, label, pick, width)
  local labels, index = {}, 0
  for i, item in ipairs(items) do
    labels[i] = label(item)
    if labels[i] == label(current) then
      index = i - 1
    end
  end
  return ui.select({
    key = key,
    options = labels,
    selectedIndex = index,
    controlSize = "sm",
    width = width,
    flexGrow = width == nil and 1 or nil,
    onChange = function(i)
      local item = items[(tonumber(i) or 0) + 1]
      if item ~= nil and label(item) ~= label(current) then
        pick(item)
      end
    end,
  })
end

local function modeRow()
  local source = find(selected)
  return ui.row({ gap = 6 }, {
    ui.button({
      text = tr("mode.extend"),
      glyph = "layout-columns",
      variant = state.mirror and "outline" or "primary",
      flexGrow = 1,
      onClick = function()
        send({ action = "extend" })
      end,
    }),
    ui.button({
      text = tr("mode.mirror", { name = state.mirror or selected or "" }),
      glyph = "copy",
      variant = state.mirror and "primary" or "outline",
      flexGrow = 1,
      tooltip = tr("mode.source"),
      enabled = source ~= nil and source.output.enabled and #enabledScreens() > 1,
      onClick = function()
        send({ action = "mirror", name = selected })
      end,
    }),
  })
end

local function edge(name, side, width, height)
  return ui.dropZone({
    key = `edge-{name}-{side}`,
    accepts = { "screen" },
    value = `{side}|{name}`,
    onDrop = "onDrop",
    hitSlop = 14,
    width = width,
    height = height,
  }, {})
end

local function screenBox(s, w, h)
  local middle = math.max(h - 2 * EDGE, 0)
  return ui.column({
    width = w,
    height = h,
    gap = 0,
    fill = s.color .. (s.name == selected and "/0.6" or "/0.3"),
    border = s.color,
    borderWidth = s.name == selected and 2 or 1,
    radius = radius(6),
  }, {
    edge(s.name, "top", w, EDGE),
    ui.row({ gap = 0, height = middle }, {
      edge(s.name, "left", EDGE, middle),
      ui.dragSource({
        key = "drag-" .. s.name,
        dragType = "screen",
        payload = s.name,
        grabCursor = false,
        flexGrow = 1,
        align = "center",
        justify = "center",
        onClick = function()
          selected = s.name
          render()
        end,
      }, {
        ui.label({ text = s.name, fontSize = 12, fontWeight = "bold" }),
      }),
      edge(s.name, "right", EDGE, middle),
    }),
    edge(s.name, "bottom", w, EDGE),
  })
end

-- No absolute positioning in flex: screens are grouped into bands of rows,
-- and spacers push each box to its place.
local function arrangement()
  local list = enabledScreens()
  local frame = {
    width = CANVAS_W,
    height = CANVAS_H,
    gap = 0,
    radius = radius(8),
    fill = "surface_container/0.3",
    border = "outline_variant/0.4",
    borderWidth = 1,
  }
  if #list == 0 then
    return ui.column(frame, {})
  end

  local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
  for _, s in ipairs(list) do
    minX, minY = math.min(minX, s.x), math.min(minY, s.y)
    maxX, maxY = math.max(maxX, s.x + s.w), math.max(maxY, s.y + s.h)
  end
  local k = math.min((CANVAS_W - 20) / (maxX - minX), (CANVAS_H - 20) / (maxY - minY))
  local ox, oy = (CANVAS_W - (maxX - minX) * k) / 2, (CANVAS_H - (maxY - minY) * k) / 2

  local boxes = {}
  for _, s in ipairs(list) do
    table.insert(boxes, {
      s = s,
      x = math.floor((s.x - minX) * k + ox),
      y = math.floor((s.y - minY) * k + oy),
      w = math.floor(s.w * k),
      h = math.floor(s.h * k),
    })
  end
  table.sort(boxes, function(a, b)
    return a.y < b.y or (a.y == b.y and a.x < b.x)
  end)

  local bands = {}
  for _, box in ipairs(boxes) do
    local band = bands[#bands]
    if band and box.y < band.bottom then
      table.insert(band.boxes, box)
      band.bottom = math.max(band.bottom, box.y + box.h)
    else
      table.insert(bands, { top = box.y, bottom = box.y + box.h, boxes = { box } })
    end
  end

  local rows, y = {}, 0
  for _, band in ipairs(bands) do
    table.sort(band.boxes, function(a, b)
      return a.x < b.x
    end)
    local height = band.bottom - band.top
    local cells, x = {}, 0
    for _, box in ipairs(band.boxes) do
      table.insert(cells, ui.spacer({ width = math.max(box.x - x, 0), flexGrow = 0 }))
      table.insert(cells, ui.column({ gap = 0, width = box.w, height = height }, {
        ui.spacer({ height = box.y - band.top, flexGrow = 0 }),
        screenBox(box.s, box.w, box.h),
      }))
      x = math.max(x, box.x) + box.w
    end
    table.insert(rows, ui.spacer({ height = math.max(band.top - y, 0), flexGrow = 0 }))
    table.insert(rows, ui.row({ gap = 0, height = height, align = "start" }, cells))
    y = band.bottom
  end
  return ui.column(frame, rows)
end

local function positionRow()
  local s = find(selected)
  if not s or not s.enabled then
    return ui.label({ text = tr("panel.select_hint"), fontSize = 11, color = "on_surface_variant" })
  end

  local function coordinate(axis)
    return ui.input({
      key = `{axis}-{s.name}-{gen}`,
      value = tostring(s[axis]),
      width = 70,
      controlSize = "sm",
      submitOnEnter = true,
      onSubmit = function(text)
        local value = tonumber(text)
        if value then
          edit(s.name, { [axis] = math.floor(value) })
        end
      end,
    })
  end

  local function arrow(glyph, dx, dy)
    return ui.button({
      glyph = glyph,
      variant = "outline",
      controlSize = "sm",
      onClick = function()
        edit(s.name, { x = s.x + dx * step, y = s.y + dy * step })
      end,
    })
  end

  return ui.row({ gap = 6, align = "center" }, {
    ui.label({ text = "X", fontSize = 11, color = "on_surface_variant" }),
    coordinate("x"),
    ui.label({ text = "Y", fontSize = 11, color = "on_surface_variant" }),
    coordinate("y"),
    arrow("arrow-left", -1, 0),
    arrow("arrow-up", 0, -1),
    arrow("arrow-down", 0, 1),
    arrow("arrow-right", 1, 0),
    picker("step", STEPS, step, function(v)
      return `{v} px`
    end, function(v)
      step = v
      render()
    end, 80),
  })
end

local function footer()
  local overlap = overlapping()
  return ui.row({ gap = 6, align = "center" }, {
    ui.label({ text = overlap and tr("panel.overlap") or "", fontSize = 11, color = "error", flexGrow = 1 }),
    ui.button({
      text = tr("panel.reset"),
      variant = "outline",
      enabled = draft ~= nil,
      onClick = function()
        draft = nil
        gen += 1
        render()
      end,
    }),
    ui.button({
      text = tr("panel.apply"),
      glyph = "check",
      variant = "primary",
      enabled = draft ~= nil and not overlap and not state.busy,
      onClick = function()
        send({ action = "apply", screens = draft })
        draft = nil
        gen += 1
      end,
    }),
  })
end

local function card(s)
  local children = {
    ui.row({ gap = 8, align = "center" }, {
      ui.box({ width = 10, height = 10, radius = radius(3), fill = s.enabled and s.color or "outline_variant" }),
      ui.column({ gap = 0, flexGrow = 1 }, {
        ui.label({ text = s.output.label, fontSize = 13, fontWeight = "bold", maxLines = 1 }),
        ui.label({ text = s.name, fontSize = 11, color = "on_surface_variant" }),
      }),
      ui.toggle({
        key = `on-{s.name}-{s.enabled}`,
        checked = s.enabled,
        onChange = function(value)
          setEnabled(s, value == "true")
        end,
      }),
    }),
  }

  if s.enabled then
    local resolutions, rates, fastest = {}, {}, {}
    for _, mode in ipairs(s.output.modes) do
      local res = `{mode.width}x{mode.height}`
      if not fastest[res] then
        table.insert(resolutions, mode)
      end
      if not fastest[res] or mode.refresh_mhz > fastest[res].refresh_mhz then
        fastest[res] = mode
      end
      if mode.width == s.mode.width and mode.height == s.mode.height then
        table.insert(rates, mode)
      end
    end
    table.sort(resolutions, function(a, b)
      return a.width * a.height > b.width * b.height
    end)
    table.sort(rates, function(a, b)
      return a.refresh_mhz > b.refresh_mhz
    end)

    table.insert(children, ui.row({ gap = 6 }, {
      picker("res-" .. s.name, resolutions, s.mode, function(m)
        return `{m.width}x{m.height}`
      end, function(m)
        edit(s.name, { mode = fastest[`{m.width}x{m.height}`] })
      end),
      picker("hz-" .. s.name, rates, s.mode, function(m)
        return hz(m.refresh_mhz) .. " Hz"
      end, function(m)
        edit(s.name, { mode = m })
      end),
    }))
    table.insert(children, ui.row({ gap = 6 }, {
      picker("scale-" .. s.name, SCALES, s.scale, function(v)
        return `{math.floor(v * 100 + 0.5)}%`
      end, function(v)
        edit(s.name, { scale = v })
      end),
      picker("rot-" .. s.name, ROTATIONS, s.transform, function(t)
        return t == "normal" and "0°" or t .. "°"
      end, function(t)
        edit(s.name, { transform = t })
      end),
    }))
  end

  return ui.column({ gap = 8, padding = 10, radius = radius(8), border = "outline_variant/0.4", borderWidth = 1 }, children)
end

render = function()
  local list = screens()
  if not find(selected) then
    selected = list[1] and list[1].name
  end
  local cards = {}
  for _, s in ipairs(list) do
    table.insert(cards, card(s))
  end

  panel.render(ui.column({ flexGrow = 1, gap = 10, padding = 12 }, {
    ui.row({ align = "center", gap = 8 }, {
      ui.glyph({ name = "device-desktop", size = 20, color = "primary" }),
      ui.label({ text = tr("title"), fontSize = 16, fontWeight = "bold", flexGrow = 1 }),
      ui.button({ glyph = "file-text", variant = "ghost", tooltip = tr("panel.open_file"), onClick = "onOpenFile" }),
      ui.button({ glyph = "x", variant = "ghost", onClick = "onCloseClicked" }),
    }),
    ui.row({ gap = 12, flexGrow = 1, align = "start" }, {
      ui.column({ gap = 10, width = CANVAS_W }, { modeRow(), arrangement(), positionRow() }),
      ui.scroll({ flexGrow = 1, gap = 10 }, cards),
    }),
    footer(),
  }))
end

function onDrop(payload, value)
  local side, target = string.match(value, "^(%a+)|(.+)$")
  local moved, anchor = find(payload), find(target)
  if not moved or not anchor or moved.name == anchor.name then
    return
  end
  local x, y = anchor.x, anchor.y
  if side == "left" then
    x -= moved.w
  elseif side == "right" then
    x += anchor.w
  elseif side == "top" then
    y -= moved.h
  else
    y += anchor.h
  end
  selected = payload
  edit(payload, { x = x, y = y })
end

function onOpenFile()
  send({ action = "open" })
end

function onCloseClicked()
  panel.close()
end

function onKey(chord, pressed)
  if pressed and chord == "escape" then
    panel.close()
  end
end

function onOpen()
  state = noctalia.state.get("screens.state") or state
  draft = nil
  send({ action = "refresh" })
  render()
end

noctalia.state.watch("screens.state", function(value)
  if type(value) == "table" then
    state = value
    render()
  end
end)
