local view, draft = {}, {}
local draftTopologyToken
local selected, anchor, profile = nil, nil, nil
local profileName, chosenInternal = "", nil
local tab = "arrangement"
local mirrorSource
local mirrorTargets = {}
local customScale = {}
local revision, sequence = 0, 0
local opened, approved = false, false
local localError = nil
local render
local canvasDir, canvasError, canvasStarted, canvasReady, canvasProbe
local canvasMap, dragging
local width, height = 496, 192
local tr = noctalia.tr
local transforms = { "normal", "90", "180", "270" }
local scalePresets = { 1, 1.25, 1.5, 1.75, 2 }

local function send(action, request)
  sequence += 1
  request = request or {}
  request.action, request.sequence = action, sequence
  noctalia.state.set("displayCommand", request)
end

local function sortedKeys(t)
  local keys = {}
  for key in pairs(t) do table.insert(keys, key) end
  table.sort(keys)
  return keys
end

local function button(label, callback, enabled, primary)
  return ui.button({ text = label, onClick = callback, enabled = enabled ~= false,
    variant = primary and "primary" or "default", controlSize = "sm" })
end

local function label(text)
  return ui.label({ text = text, maxLines = 4 })
end

local function muted(text)
  return ui.label({ text = text, color = "on_surface_variant", fontSize = 12, maxLines = 4 })
end

local function section(title, content)
  return ui.column({ gap = 7 }, {
    ui.label({ text = title, fontWeight = "semibold", fontSize = 13 }),
    content,
  })
end

local function card(children)
  return ui.column({ gap = 7, padding = 12, radius = 12, fill = "surface_container" }, children)
end

local function iconButton(glyph, tooltip, callback, enabled)
  return ui.button({ key = "toolbar-" .. glyph, glyph = glyph, tooltip = tooltip, onClick = callback,
    enabled = enabled ~= false, variant = "ghost", width = 34, height = 34 })
end

local function input(key, value, callback, width, placeholder)
  return ui.input({ key = key .. tostring(revision), value = tostring(value or ""),
    width = width, flexGrow = width and 0 or 1, placeholder = placeholder, controlSize = "sm", onChange = callback })
end

local function select(options, selectedIndex, callback, width)
  return ui.select({ options = options, selectedIndex = selectedIndex, onChange = callback,
    width = width, flexGrow = width and 0 or 1, controlSize = "sm" })
end

local function row(children)
  return ui.row({ gap = 8, align = "center" }, children)
end

local function field(title, control)
  return row({ ui.label({ text = title, flexGrow = 1 }), control })
end

local function modeString(mode)
  return string.format("%dx%d@%d.%03d", mode.width, mode.height,
    math.floor(mode.refresh_rate / 1000), mode.refresh_rate % 1000)
end

local function choose(name)
  selected, anchor, localError = name, nil, nil
  revision += 1
  render()
end

local function clearDraft(errorKey)
  draft, draftTopologyToken, customScale = {}, nil, {}
  dragging, canvasMap, anchor, localError = nil, nil, nil, errorKey
  revision += 1
end

local function edit(name, key, value)
  if not (view.detected or {})[name] or type(view.topologyToken) ~= "string" then return end
  if not draftTopologyToken then draftTopologyToken = view.topologyToken end
  if not draft[name] then draft[name] = {} end
  draft[name][key] = value
  localError = nil
end

local function scaleValue(value)
  if type(value) == "string" and not value:match("^%s*%d*%.?%d+%s*$") then return nil end
  local number = tonumber(value)
  if number and number >= 0.001 and number <= 10 then return number end
  return nil
end

local function positionX(old)
  if old.x ~= nil then return old.x end
  local right = nil
  for _, state in pairs(view.current) do
    if state.enabled then right = math.max(right or -math.huge, state.x + state.width) end
  end
  return right or 0
end

local function geometry(name)
  local old = view.current[name]
  local editState = draft[name] or {}
  local mode = editState.mode or old.mode
  local w, h
  for _, candidate in ipairs(view.detected[name].modes) do
    if modeString(candidate) == mode then w, h = candidate.width, candidate.height; break end
  end
  if not w then
    for _, candidate in ipairs(view.detected[name].modes) do
      if not w or candidate.is_preferred then w, h = candidate.width, candidate.height end
      if candidate.is_preferred then break end
    end
  end
  if not w then return nil end
  local scale = scaleValue(editState.scale or old.scale or 1)
  if not scale then return nil end
  local transform = editState.transform or old.transform
  if transform == "90" or transform == "270" or transform == "flipped-90" or transform == "flipped-270" then w, h = h, w end
  return { x = tonumber(editState.x or positionX(old)), y = tonumber(editState.y or old.y or 0),
    width = math.floor(w / scale + .5), height = math.floor(h / scale + .5) }
end

local function align(side)
  local a, b = geometry(selected), anchor and geometry(anchor)
  if not a or not b or not b.x or not b.y then localError = "invalid_input"; render(); return end
  local x, y = b.x, b.y
  if side == "left" then x -= a.width end
  if side == "right" then x += b.width end
  if side == "above" then y -= a.height end
  if side == "below" then y += b.height end
  edit(selected, "x", x)
  edit(selected, "y", y)
  revision += 1
  render()
end

local function preview()
  if not draftTopologyToken or draftTopologyToken ~= view.topologyToken then
    clearDraft("draft_stale"); render(); return
  end
  local edits = {}
  for name, fields in pairs(draft) do
    if view.detected[name] then
      edits[name] = table.clone(fields)
      if fields.scale ~= nil then
        local scale = scaleValue(fields.scale)
        if not scale then localError = "invalid_scale"; render(); return end
        edits[name].scale = scale
      end
      for _, key in ipairs({ "x", "y" }) do
        if fields[key] ~= nil then
          local number = tonumber(fields[key])
          if not number then localError = "invalid_input"; render(); return end
          edits[name][key] = number
        end
      end
      if fields.enabled == nil then edits[name].enabled = view.current[name].enabled end
    end
  end
  send("preview-draft", { payload = { edits = edits, topologyToken = draftTopologyToken } })
end

local function staticDiagram(names)
  local items = {}
  local minX, maxX, maxHeight = math.huge, -math.huge, 0
  for _, name in ipairs(names) do
    local old = view.current[name]
    local fields = draft[name] or {}
    local enabled = if fields.enabled == nil then old.enabled else fields.enabled
    local state = enabled and not (old.mirror and old.mirror ~= "") and geometry(name)
    if state and state.x and state.y and math.abs(state.x) < 2^31 and math.abs(state.y) < 2^31 then
      minX, maxX = math.min(minX, state.x), math.max(maxX, state.x + state.width)
      maxHeight = math.max(maxHeight, state.height)
      table.insert(items, { name = name, state = state })
    end
  end
  table.sort(items, function(a, b)
    if a.state.y == b.state.y then return a.state.x < b.state.x end
    return a.state.y < b.state.y
  end)
  if #items == 0 then return card({ muted(tr("no_enabled")) }) end
  local scale = math.min(90 / math.max(1, maxHeight), 474 / math.max(1, maxX - minX))
  local bands = {}
  local y, x, cells
  for _, item in ipairs(items) do
    local state, name = item.state, item.name
    if y ~= state.y or state.x < x then
      if cells then table.insert(bands, ui.row({ align = "start", justify = "center" }, cells)) end
      cells, y, x = {}, state.y, minX
    end
    local offset = (state.x - x) * scale
    if offset > 0 then table.insert(cells, ui.spacer({ width = offset })) end
    local width = math.max(2, state.width * scale)
    local height = math.max(2, state.height * scale)
    local active = name == selected
    local children = {}
    if width >= 54 and height >= 25 then
      table.insert(children, ui.label({ text = name, fontSize = 11, fontWeight = "semibold",
        color = active and "on_primary_container" or "on_surface" }))
    end
    if width >= 105 and height >= 45 then
      table.insert(children, ui.label({ text = string.format("%d × %d", state.width, state.height),
        fontSize = 10, color = active and "on_primary_container" or "on_surface_variant" }))
    end
    table.insert(cells, ui.column({ key = "monitor-" .. name, width = width, height = height,
      radius = 7, gap = 3, justify = "center", align = "center", borderWidth = 1,
      border = active and "primary" or "outline_variant",
      fill = active and "primary_container" or "surface",
      tooltip = width < 54 and name or nil,
      onClick = function() choose(name) end,
    }, children))
    x = state.x + state.width
  end
  table.insert(bands, ui.row({ align = "start", justify = "center" }, cells))
  return card(bands)
end

local function arrangementItems(names)
  local items = {}
  for number, name in ipairs(names) do
    local old = view.current[name]
    local enabled = (draft[name] or {}).enabled
    if enabled == nil then enabled = old.enabled end
    local state = enabled and not (old.mirror and old.mirror ~= "") and geometry(name)
    if state and state.x and state.y and math.abs(state.x) < 2^31 and math.abs(state.y) < 2^31 then
      state.name, state.number = name, number
      table.insert(items, state)
    end
  end
  return items
end

local function mapLayout(items)
  local left, right, top, bottom = math.huge, -math.huge, math.huge, -math.huge
  local maxWidth, maxHeight = 0, 0
  for _, item in ipairs(items) do
    left, right = math.min(left, item.x), math.max(right, item.x + item.width)
    top, bottom = math.min(top, item.y), math.max(bottom, item.y + item.height)
    maxWidth, maxHeight = math.max(maxWidth, item.width), math.max(maxHeight, item.height)
  end
  local scale = math.min(0.15, (width - 24) / (right - left + maxWidth * 1.8),
    (height - 24) / (bottom - top + maxHeight * 1.8))
  return { items = items, scale = scale, x = (width - (left + right) * scale) / 2,
    y = (height - (top + bottom) * scale) / 2 }
end

local function writeCanvas(map, moved)
  if not canvasDir then return false end
  local function color(role, fallback)
    return noctalia.getColor(role) or fallback
  end
  local items = {}
  local function add(item)
    local px = math.round(map.x + item.x * map.scale)
    local py = math.round(map.y + item.y * map.scale)
    table.insert(items, {
      name = item.name, number = item.number, selected = item.name == selected, invalid = item.invalid,
      x = px, y = py, width = math.round(map.x + (item.x + item.width) * map.scale) - px,
      height = math.round(map.y + (item.y + item.height) * map.scale) - py,
    })
  end
  for _, item in ipairs(map.items) do
    if not moved or item.name ~= moved.name then add(item) end
  end
  if moved then add(moved) end
  local payload = noctalia.json.encode({ items = items, colors = {
    background = color("surface_container", "#252735"), grid = color("outline_variant", "#484b5a"),
    tile = color("surface", "#20212c"), text = color("on_surface", "#e8e9f3"),
    selected = color("primary_container", "#46496b"), selected_text = color("on_primary_container", "#ffffff"),
    primary = color("primary", "#b9c3ff"), error = color("error", "#ffb4ab"),
  } })
  if not payload then return false end
  local nextFrame = canvasDir .. "/layout.next"
  return noctalia.writeFile(nextFrame, payload) and noctalia.renameFile(nextFrame, canvasDir .. "/layout.json")
end

local function closeCanvas()
  if canvasDir then
    noctalia.removeFile(canvasDir .. "/layout.json")
    if not canvasStarted then
      noctalia.removeFile(canvasDir .. "/keepalive")
      -- The startup helper also owns cleanup of any directory it has been given.
      noctalia.runAsync({ "rmdir", canvasDir })
    end
  end
  canvasDir, canvasStarted, canvasReady, canvasError, canvasProbe = nil, nil, nil, nil, nil
  canvasMap, dragging = nil, nil
end

local function startCanvas()
  if canvasDir or canvasProbe or canvasError then return end
  local runtime = noctalia.getenv("XDG_RUNTIME_DIR")
  if not runtime then canvasError = true; return end
  local token = tostring(noctalia.nowMs()) .. "-" .. tostring(math.random(10000, 99999))
  local directory = runtime .. "/dm-" .. token
  canvasProbe = token
  local helper = noctalia.pluginDir() .. "/backend/canvas.py"
  if not noctalia.runAsync({ "python3", helper, "--probe" }, function(result)
    if not opened or canvasProbe ~= token then return end
    if result.exitCode == 0 and noctalia.mkdirAll(directory) then
      canvasDir = directory
    else
      canvasError = true
    end
    render()
  end) then
    canvasError = true
  end
end

local function overlaps(map, moved)
  for _, other in ipairs(map.items) do
    if other.name ~= moved.name and moved.x < other.x + other.width and other.x < moved.x + moved.width
      and moved.y < other.y + other.height and other.y < moved.y + moved.height then return true end
  end
  return false
end

local function snapped(map, item)
  local tolerance = 11 / map.scale
  local xValues, yValues = { item.x }, { item.y }
  local function near(values, current, candidate)
    if math.abs(current - candidate) <= tolerance then table.insert(values, candidate) end
  end
  for _, other in ipairs(map.items) do
    if other.name ~= item.name then
      if item.y <= other.y + other.height + tolerance and other.y <= item.y + item.height + tolerance then
        near(xValues, item.x, other.x - item.width)
        near(xValues, item.x, other.x + other.width)
        near(xValues, item.x, other.x)
        near(xValues, item.x, other.x + other.width - item.width)
      end
      if item.x <= other.x + other.width + tolerance and other.x <= item.x + item.width + tolerance then
        near(yValues, item.y, other.y - item.height)
        near(yValues, item.y, other.y + other.height)
        near(yValues, item.y, other.y)
        near(yValues, item.y, other.y + other.height - item.height)
      end
    end
  end
  local best, score = nil, math.huge
  local candidate = table.clone(item)
  for xi, x in ipairs(xValues) do
    for yi, y in ipairs(yValues) do
      candidate.x, candidate.y = x, y
      -- Prefer a legal snap, then the shortest adjustment. A raw drop is still legal.
      local penalty = (xi == 1 and tolerance or 0) + (yi == 1 and tolerance or 0)
      local cost = math.abs(x - item.x) + math.abs(y - item.y) + penalty
      if cost < score and not overlaps(map, candidate) then best, score = table.clone(candidate), cost end
    end
  end
  if best then return best end
  item.invalid = true
  return item
end

local function pointerDown(x, y)
  if view.pending or view.status == "applying" or not canvasMap then return end
  local map = canvasMap
  local px, py = tonumber(x) * width, tonumber(y) * height
  local lx, ly = (px - map.x) / map.scale, (py - map.y) / map.scale
  for index = #map.items, 1, -1 do
    local item = map.items[index]
    if lx >= item.x and lx <= item.x + item.width and ly >= item.y and ly <= item.y + item.height then
      dragging = { map = map, item = item, px = px, py = py }
      return
    end
  end
end

local function pointerMove(x, y)
  if not dragging then return end
  local drag = dragging
  local dx, dy = tonumber(x) * width - drag.px, tonumber(y) * height - drag.py
  if not drag.moved and dx * dx + dy * dy < 16 then return end
  local moved = table.clone(drag.item)
  moved.x = math.round(drag.item.x + dx / drag.map.scale)
  moved.y = math.round(drag.item.y + dy / drag.map.scale)
  drag.moved = snapped(drag.map, moved)
  selected = drag.item.name
  writeCanvas(drag.map, drag.moved)
end

local function commitDrop(drag)
  -- Translate the snapped layout as a group, only on a successful drop.
  local left, top = drag.moved.x, drag.moved.y
  for _, item in ipairs(drag.map.items) do
    if item ~= drag.item then
      left, top = math.min(left, item.x), math.min(top, item.y)
    end
  end
  for _, item in ipairs(drag.map.items) do
    local target = if item == drag.item then drag.moved else item
    local x, y = target.x - left, target.y - top
    if x ~= item.x then edit(item.name, "x", x) end
    if y ~= item.y then edit(item.name, "y", y) end
  end
end

local function pointerUp(x, y)
  if not dragging then return end
  pointerMove(x, y)
  local drag = dragging
  dragging = nil
  localError = nil
  if drag.moved then
    if drag.moved.invalid then
      localError = "overlap"
    elseif drag.moved.x ~= drag.item.x or drag.moved.y ~= drag.item.y then
      commitDrop(drag)
    end
  end
  selected, anchor = drag.item.name, nil
  revision += 1
  render()
end

local function pointerCancel()
  if not dragging then return end
  local map = dragging.map
  dragging = nil
  writeCanvas(map)
end

local function diagram(names)
  local items = arrangementItems(names)
  if #items == 0 then return staticDiagram(names) end
  startCanvas()
  local function unavailable()
    return ui.column({ gap = 6 }, { staticDiagram(names), muted(tr("canvas_unavailable")) })
  end
  if canvasError then return unavailable() end
  local placeholder = ui.column({ align = "center" }, {
    ui.box({ width = width, height = height, radius = 12, fill = "surface_container" }),
  })
  if not canvasDir then return placeholder end
  if not dragging then
    canvasMap = mapLayout(items)
    if not writeCanvas(canvasMap) then return unavailable() end
  end
  if not canvasStarted then
    local directory = canvasDir
    local helper = noctalia.pluginDir() .. "/backend/canvas.py"
    noctalia.writeFile(directory .. "/keepalive", "")
    canvasStarted = noctalia.runAsync({ "python3", helper, directory }) and
      noctalia.runAsync({ "python3", helper, "--wait", directory }, function(result)
        if not opened or canvasDir ~= directory then return end
        canvasReady = result.exitCode == 0
        canvasError = not canvasReady
        render()
      end, 3500)
    if not canvasStarted then
      canvasError = true
      return unavailable()
    end
  end
  if not canvasReady then return placeholder end
  return ui.column({ align = "center" }, {
    ui.pixelStream({ key = "display-layout", path = canvasDir .. "/layout.sock",
      width = width, height = height, radius = 12, onPointerDown = pointerDown,
      onPointerMove = pointerMove, onPointerUp = pointerUp, onPointerCancel = pointerCancel }),
  })
end

local function modeControls(name, output, old, fields)
  local sizes, bySize, activeSize, activeRate = {}, {}, 1, 1
  local active = fields.mode or old.mode
  if not active then
    for _, mode in ipairs(output.modes) do
      if not active or mode.is_preferred then active = modeString(mode) end
      if mode.is_preferred then break end
    end
  end
  for _, mode in ipairs(output.modes) do
    local size = string.format("%d × %d", mode.width, mode.height)
    if not bySize[size] then
      bySize[size] = { index = #sizes + 1, values = {}, labels = {}, seen = {} }
      table.insert(sizes, size)
    end
    local group, value = bySize[size], modeString(mode)
    if not group.seen[value] then
      group.seen[value] = true
      table.insert(group.values, value)
      table.insert(group.labels, string.format("%.3f Hz", mode.refresh_rate / 1000))
      if mode.is_preferred then group.preferred = #group.values end
      if value == active then activeSize, activeRate = group.index, #group.values end
    end
  end
  if #sizes == 0 then return { muted(tr("no_modes")) } end
  local rates = bySize[sizes[activeSize]]
  return {
    field(tr("resolution"), select(sizes, activeSize - 1, function(i)
      local group = bySize[sizes[tonumber(i) + 1]]
      if group then edit(name, "mode", group.values[group.preferred or 1]); render() end
    end, 210)),
    field(tr("refresh_rate"), select(rates.labels, activeRate - 1, function(i)
      edit(name, "mode", rates.values[tonumber(i) + 1]); render()
    end, 210)),
  }
end

local function displaySelector(name, names)
  local options = {}
  for number, connector in ipairs(names) do
    local live = view.current[connector]
    local enabled = (draft[connector] or {}).enabled
    local suffix = ""
    if enabled ~= nil and enabled ~= live.enabled then
      suffix = " · " .. tr(enabled and "will_enable" or "will_disable")
    elseif view.detected[connector].outputStatus ~= "active" then
      suffix = " · " .. tr("output_" .. view.detected[connector].outputStatus)
    end
    table.insert(options, number .. "  ·  " .. connector .. suffix)
  end
  return field(tr("selected_display"), select(options, (table.find(names, name) or 1) - 1,
    function(i) choose(names[tonumber(i) + 1]) end, 210))
end

local function arrangementPage(name, names)
  local old = view.current[name]
  local fields = draft[name] or {}
  local enabled = if fields.enabled == nil then old.enabled else fields.enabled
  local arrangement = { diagram(names) }
  if #names > 1 and not canvasError then table.insert(arrangement, muted(tr("drag_hint"))) end
  local children = { ui.column({ key = "arrangement-canvas", gap = 5 }, arrangement) }
  if #names > 1 then table.insert(children, displaySelector(name, names)) end
  if enabled then
    local pos = row({ label("X"), input("x", fields.x or positionX(old), function(value) edit(name, "x", value); render() end, 84),
      label("Y"), input("y", fields.y or old.y or 0, function(value) edit(name, "y", value); render() end, 84) })
    local placement = { field(tr("coordinates"), pos) }
    local anchors = {}
    for _, other in ipairs(names) do
      local otherState = view.current[other]
      if other ~= name and otherState.enabled and not (otherState.mirror and otherState.mirror ~= "")
          and (draft[other] or {}).enabled ~= false then
        table.insert(anchors, other)
      end
    end
    if #anchors > 0 then
      anchor = table.find(anchors, anchor) and anchor or anchors[1]
      table.insert(placement, field(tr("relative_to"), select(anchors, table.find(anchors, anchor) - 1, function(i)
        anchor = anchors[tonumber(i) + 1]; render()
      end, 210)))
      local directions = {}
      for _, side in ipairs({ "left", "right", "above", "below" }) do
        table.insert(directions, button(tr(side), function() align(side) end))
      end
      table.insert(placement, ui.row({ gap = 7, justify = "end" }, directions))
    end
    table.insert(children, section(tr("position"), card(placement)))
  end
  return children
end

local function scaleControls(name, value)
  local options = {}
  for _, preset in ipairs(scalePresets) do table.insert(options, string.format("%g%%", preset * 100)) end
  table.insert(options, tr("scale_custom"))
  local index = if not customScale[name] then table.find(scalePresets, scaleValue(value)) else nil
  local children = { field(tr("scale"), select(options, (index or #options) - 1, function(i)
    local preset = scalePresets[tonumber(i) + 1]
    customScale[name] = not preset or nil
    if preset then edit(name, "scale", preset) end
    render()
  end, 158)) }
  if not index then
    table.insert(children, field(tr("scale_factor"), input("scale-" .. name, value,
      function(text) edit(name, "scale", text); render() end, 104)))
    table.insert(children, muted(tr(scaleValue(value) and "scale_hint" or "status.invalid_scale")))
  end
  return children
end

local function settingsPage(name, names)
  local output, old = view.detected[name], view.current[name]
  local fields = draft[name] or {}
  local enabled = if fields.enabled == nil then old.enabled else fields.enabled
  local identity = {}
  if output.make and output.make ~= "" then table.insert(identity, output.make) end
  if output.model and output.model ~= "" then table.insert(identity, output.model) end
  if output.serial and output.serial ~= "" then table.insert(identity, output.serial) end
  local identityText = #identity > 0 and table.concat(identity, " · ") or tr("unknown")
  local powerControl
  if (view.capabilities or {}).outputToggle ~= true or output.outputStatus == "incomplete" then
    powerControl = muted(tr("output_" .. output.outputStatus))
  else
    powerControl = ui.toggle({ checked = enabled, onChange = function(value)
      edit(name, "enabled", value == "true"); render()
    end })
  end
  local settings = {
    row({ ui.glyph({ name = "device-desktop", size = 20, color = "primary" }),
      ui.column({ flexGrow = 1, gap = 2, tooltip = not output.serial and tr("no_serial") or nil },
        { label(name), muted(identityText) }), powerControl }),
  }
  if (view.capabilities or {}).outputToggle == true and fields.enabled == nil
      and (output.outputStatus == "asleep" or output.outputStatus == "mirrored") then
    table.insert(settings, muted(tr("output_" .. output.outputStatus)))
  end
  if enabled then
    for _, control in ipairs(modeControls(name, output, old, fields)) do table.insert(settings, control) end
    for _, control in ipairs(scaleControls(name, fields.scale or old.scale or 1)) do table.insert(settings, control) end
    local angle = table.find(transforms, fields.transform or old.transform or "normal")
    if angle then
      table.insert(settings, field(tr("rotation"), select({ "0°", "90°", "180°", "270°" }, angle - 1,
        function(i) edit(name, "transform", transforms[tonumber(i) + 1]); render() end, 104)))
    end
    local mode = (view.capabilities or {}).vrrMode
    local policies = (view.capabilities or {}).vrrPolicies or {}
    if mode == "policy" and old.vrrPolicy and #policies > 0 then
      local values = {}
      for _, policy in ipairs(policies) do table.insert(values, tr("vrr_policy." .. policy)) end
      local index = table.find(policies, fields.vrrPolicy or old.vrrPolicy) or 1
      table.insert(settings, field(tr("vrr"), select(values, index - 1, function(i)
        edit(name, "vrrPolicy", policies[tonumber(i) + 1]); render()
      end)))
      table.insert(settings, muted(tr(output.vrr_enabled and "vrr_active" or "vrr_inactive")))
    elseif output.vrr_supported and mode == "activity" then
      table.insert(settings, field(tr("vrr"), muted(tr(output.vrr_enabled and "vrr_active" or "vrr_inactive"))))
      table.insert(settings, muted(tr("vrr_activity_only")))
    elseif output.vrr_supported and mode == "toggle" then
      local vrr = if fields.vrr == nil then old.vrr else fields.vrr
      table.insert(settings, field(tr("vrr"), ui.toggle({ checked = vrr == true, onChange = function(value)
        edit(name, "vrr", value == "true"); render()
      end })))
    end
  end
  local children = {}
  if #names > 1 then table.insert(children, displaySelector(name, names)) end
  table.insert(children, section(tr("monitor"), card(settings)))
  return children
end

local function profiles(names)
  local toggles = (view.capabilities or {}).outputToggle == true
  local list = if toggles then { "internal", "external", "extend" } else {}
  local options = if toggles then { tr("internal"), tr("external"), tr("extend") } else {}
  local builtins = #list
  for _, key in ipairs(sortedKeys(view.profiles or {})) do
    table.insert(list, key)
    table.insert(options, key)
  end
  local index = table.find(list, profile) or 1
  local custom = list[index] ~= nil and index > builtins
  local children = {}
  if #list ~= 0 then
    table.insert(children, row({
      select(options, index - 1, function(i) profile = list[tonumber(i) + 1]; render() end),
      button(tr("apply_profile"), function() send("profile", { name = list[index], internal = chosenInternal }) end),
    }))
  else
    table.insert(children, muted(tr("no_saved_profiles")))
  end
  local selectedProfile = custom and view.profiles[list[index]]
  if selectedProfile and selectedProfile.duplication then
    local duplication = selectedProfile.duplication
    table.insert(children, muted(tr("mirror") .. " · " .. duplication.source .. " → " .. table.concat(duplication.targets, ", ")))
  end
  if view.status == "choose_internal" and #names > 0 then
    local chosen = table.find(names, chosenInternal) or 1
    table.insert(children, row({ label(tr("choose_internal")), select(names, chosen - 1, function(i)
      chosenInternal = names[tonumber(i) + 1]
    end), button(tr("use_display"), function()
      send("profile", { name = list[index], internal = chosenInternal or names[chosen] })
    end) }))
  end
  if view.activeProfile then table.insert(children, label(tr("active_profile") .. " · " ..
    ((view.activeProfile == "internal" or view.activeProfile == "external" or view.activeProfile == "extend")
      and tr(view.activeProfile) or view.activeProfile))) end
  table.insert(children, row({ input("profile-name", profileName, function(value) profileName = value end, nil, tr("profile_name")),
    button(tr("save_profile"), function() send("saveProfile", { name = profileName }) end) }))
  if custom then
    table.insert(children, row({
      button(tr("overwrite_profile"), function() send("saveProfile", { name = list[index], old = list[index] }) end),
      button(tr("rename_profile"), function() send("renameProfile", { name = profileName, old = list[index] }) end),
      button(tr("delete_profile"), function() send("deleteProfile", { old = list[index] }) end),
    }))
  end
  return section(tr("profiles"), card(children))
end

local function mirrorPage(names)
  if (view.capabilities or {}).mirrorMode == "none" then
    return section(tr("mirror"), card({ muted(tr("mirror_unsupported")) }))
  end
  local info = view.mirror or {}
  local children = { muted(tr((view.capabilities or {}).mirrorMode == "native" and "mirror_native_hint" or "mirror_window_hint")) }
  if info.status == "running" then
    table.insert(children, field(tr("mirror_source"), label(info.source)))
    table.insert(children, field(tr("mirror_target"), label(table.concat(info.targets, ", "))))
    table.insert(children, muted(tr("mirror_save_profile")))
    table.insert(children, row({
      ui.label({ text = tr("mirror_running"), flexGrow = 1, fontWeight = "semibold" }),
      button(tr("mirror_stop"), function() send("mirror-stop") end, not view.pending),
    }))
  elseif not info.available then
    table.insert(children, label(tr("mirror_missing")))
  else
    local active = {}
    for _, name in ipairs(names) do
      if view.detected[name].outputStatus == "active" then table.insert(active, name) end
    end
    if #active < 2 then
      table.insert(children, label(tr("mirror_needs_two")))
      for _, name in ipairs(names) do
        if not view.current[name].enabled then
          table.insert(children, ui.row({ justify = "end" }, {
            button(tr("mirror_open_display"), function()
              tab = "displays"
              choose(name)
            end),
          }))
          break
        end
      end
    else
      if not table.find(active, mirrorSource) then
        local focused = noctalia.focusedOutputName()
        mirrorSource = table.find(active, focused) and focused or active[1]
      end
      mirrorTargets[mirrorSource] = nil
      local targets = {}
      for _, name in ipairs(active) do
        if name ~= mirrorSource and mirrorTargets[name] then table.insert(targets, name) end
      end
      table.insert(children, field(tr("mirror_source"), select(active, table.find(active, mirrorSource) - 1,
        function(i) mirrorSource = active[tonumber(i) + 1]; render() end, 210)))
      table.insert(children, label(tr("mirror_target")))
      for _, name in ipairs(active) do
        if name ~= mirrorSource then
          table.insert(children, field(name, ui.toggle({ checked = mirrorTargets[name] == true, onChange = function(value)
            mirrorTargets[name] = value == "true"
            render()
          end })))
        end
      end
      table.insert(children, ui.row({ justify = "end" }, {
        button(tr("mirror_start"), function()
          send("mirror-start", { payload = { source = mirrorSource, targets = targets } })
        end, #targets > 0 and not view.pending, true),
      }))
    end
    if info.status == "ended" or info.status == "disconnected" then
      table.insert(children, muted(tr(info.status == "ended" and "mirror_ended" or "mirror_disconnected")))
    end
  end
  return section(tr("mirror"), card(children))
end

local function previewActions(pending)
  local waiting = view.status ~= "applying"
  local allowed = #(pending.approvals or {}) == 0 or approved
  local seconds = pending.remaining or 0
  return ui.column({ gap = 7, padding = 10, radius = 10, fill = "surface_container" }, {
    row({ ui.glyph({ name = "clock", size = 16, color = "primary" }),
      ui.label({ text = tr("revert_in") .. " " .. tostring(seconds) .. " s", flexGrow = 1, fontWeight = "semibold" }),
      button(tr("restore"), function() send("restore", { payload = { id = pending.id } }) end, waiting),
      button(tr((view.capabilities or {}).persist == false and "keep_session" or "keep"), function() send("keep", { payload = { id = pending.id, approved = approved } }) end,
        waiting and allowed, true),
    }),
    ui.progress({ height = 3, radius = 2, progress = math.clamp(seconds / 15, 0, 1),
      fill = "primary", track = "outline_variant/0.35" }),
  })
end

local function readOnlyOutputs(names)
  local capabilities = view.capabilities or {}
  local intro = { label(tr("read_only_title")),
    muted(tr(capabilities.nativeSettings == "kde" and "kde_read_only_detail" or "read_only_detail")) }
  if capabilities.nativeSettings == "kde" and capabilities.nativeSettingsAvailable then
    table.insert(intro, button(tr("open_kde_display_settings"), function() send("nativeDisplaySettings") end))
  end
  local children = { card(intro) }
  if #names == 0 then table.insert(children, card({ label(tr("no_outputs")) })) end
  for _, name in ipairs(names) do
    local output = view.detected[name]
    local status = "output_" .. output.outputStatus
    local identity = table.concat({ output.make or "", output.model or "" }, " ")
    local lines = { label(name .. " · " .. tr(status)) }
    if identity:match("%S") then table.insert(lines, muted(identity)) end
    if output.logical then
      local geometry = output.logical
      table.insert(lines, muted(string.format("%s×  ·  X %d  Y %d", geometry.scale, geometry.x, geometry.y)))
    end
    if output.kde_replication_source then
      table.insert(lines, field(tr("kde_replication_source"), label(output.kde_replication_source)))
    end
    if output.kde_vrr_policy then
      table.insert(lines, field(tr("kde_vrr_policy_label"), label(tr("kde_vrr_policy." .. output.kde_vrr_policy))))
    end
    if output.current_mode ~= nil then
      table.insert(lines, field(tr("current_mode"), label(modeString(output.modes[output.current_mode + 1]) .. " Hz")))
    end
    if #output.modes > 0 then
      local modes = {}
      for _, mode in ipairs(output.modes) do table.insert(modes, modeString(mode)) end
      table.insert(lines, muted(tr("available_modes") .. " · " .. table.concat(modes, "  /  ")))
    end
    table.insert(children, card(lines))
  end
  return children
end

render = function()
  if not opened then return end
  if view.reviewOnOutputs then
    panel.close()
    return
  end
  local names = sortedKeys(view.detected or {})
  if not selected or not (view.detected or {})[selected] then selected = names[1] end
  local pending = view.pending
  local busy = view.status == "applying"
  local readOnly = (view.capabilities or {}).edit == false
  local arrangement = not readOnly and not pending and selected and arrangementPage(selected, names) or {}
  local showArrangement = not readOnly and tab == "arrangement" and not pending and not busy and selected ~= nil
  local children = {}
  if pending then
    table.insert(children, section(tr("arrangement"), diagram(names)))
    if selected and view.current[selected].enabled then
      local state = view.current[selected]
      table.insert(children, card({ label(selected),
        muted(string.format("%s · %s× · X %d · Y %d", state.mode, state.scale, state.x, state.y)) }))
    end
    if #(pending.approvals or {}) > 0 then
      table.insert(children, card({ label(tr("append_to")), ui.label({
        text = table.concat(pending.approvals, "\n"), color = "on_surface_variant",
        fontSize = 12, maxLines = 4 * #pending.approvals }),
        field(tr("allow_additions"), ui.toggle({ checked = approved, enabled = not busy,
          onChange = function(value) approved = value == "true"; render() end })) }))
    end
  elseif readOnly then
    children = readOnlyOutputs(names)
  elseif #names == 0 then
    table.insert(children, card({ label(tr(view.detected and "no_outputs" or "loading_outputs")) }))
  elseif busy then
    table.insert(children, card({ label(tr("status.applying")) }))
  elseif tab == "profiles" then
    table.insert(children, profiles(names))
  elseif tab == "displays" then
    children = settingsPage(selected, names)
  elseif tab == "mirror" then
    table.insert(children, mirrorPage(names))
  else
    children = arrangement
  end
  local recoveryNeeded = view.status == "restore_failed" or view.status == "restore_blocked"
  local status = if recoveryNeeded then view.status else localError or view.status
  if status and status ~= "ready" and status ~= "preview" and status ~= "applying" and status ~= "saved"
      and (readOnly or tab ~= "mirror" or status == "error" or status == "draft_stale" or recoveryNeeded) then
    local messages = { label(tr("status." .. status)) }
    if (recoveryNeeded or not localError) and view.detail and view.detail ~= "" then
      table.insert(messages, muted(view.detail))
    end
    if recoveryNeeded then
      local retry = view.retryRestore
      if retry and not pending and type(retry.uiDeadlineMs) == "number" and noctalia.nowMs() < retry.uiDeadlineMs then
        table.insert(messages, button(tr("retry_restore"), function()
          if view.retryRestore and view.retryRestore.id == retry.id and noctalia.nowMs() < retry.uiDeadlineMs then
            send("retry-restore", { payload = { id = retry.id } })
          end
        end, not busy, true))
      end
      table.insert(messages, muted(tr("restore_failed_hint")))
    end
    table.insert(children, 1, card(messages))
  end
  if view.profileMismatch and view.profileMismatch ~= "" then
    table.insert(children, muted(tr("unmatched") .. " " .. view.profileMismatch))
  end
  local toolbar = {
    ui.glyph({ name = "device-desktop", size = 19, color = "primary" }),
    ui.label({ text = tr("title"), flexGrow = 1, maxLines = 1, fontSize = 17, fontWeight = "bold" }),
  }
  if #names > 0 then
    table.insert(toolbar, ui.button({ key = "toolbar-identify", text = tr("identify"),
      controlSize = "sm", variant = "default", enabled = not busy, onClick = function() send("identify") end }))
  end
  table.insert(toolbar, iconButton("refresh", tr("refresh"), function() send("view") end, not busy))
  table.insert(toolbar, iconButton("close", tr("close"), function() panel.close() end))
  local layout = { row(toolbar) }
  if pending then
    table.insert(layout, previewActions(pending))
  elseif not readOnly then
    local tabs = {}
    for _, name in ipairs({ "arrangement", "displays", "profiles", "mirror" }) do
      local wideTab = name == "arrangement" or name == "displays"
      table.insert(tabs, ui.button({ text = tr(name), flexGrow = wideTab and 1.35 or 1, controlSize = "sm",
        variant = tab == name and "secondary" or "ghost", selected = tab == name,
        enabled = not busy, onClick = function()
          tab, localError = name, nil; render()
        end }))
    end
    table.insert(layout, row(tabs))
  end
  -- Let the active view scroll within the space left by the header and footer.
  -- Retain the pixel stream so switching tabs preserves its current frame and connection.
  table.insert(layout, ui.scroll({ key = "arrangement-view", visible = showArrangement, gap = 11, flexGrow = 1 }, arrangement))
  if not showArrangement then
    table.insert(layout, ui.scroll({ key = pending and "preview" or tab, gap = 11, flexGrow = 1 }, children))
  end
  if not readOnly and not pending and (tab == "arrangement" or tab == "displays") and #names > 0 then
    local changed = next(draft) ~= nil
    local actions = { ui.spacer({ flexGrow = 1 }) }
    if changed then
      actions[1] = ui.label({ text = tr((view.capabilities or {}).persist == false and "apply_session_hint" or "apply_hint"), fontSize = 11, maxLines = 2,
        color = "on_surface_variant", flexGrow = 1 })
      table.insert(actions, iconButton("restore", tr("reset"), function()
        clearDraft(); render()
      end, not busy))
    end
    table.insert(actions, button(tr("apply"), preview, changed and not busy, true))
    table.insert(layout, ui.column({ gap = 7 }, { ui.separator({ spacing = 0 }), row(actions) }))
  end
  panel.render(ui.column({ padding = 16, gap = 9, flexGrow = 1 }, layout))
end

local function updateView(value)
  if view.topologyToken ~= value.topologyToken then chosenInternal = nil end
  local priorId = view.pending and view.pending.id
  local nextId = value.pending and value.pending.id
  if nextId ~= priorId then
    approved = false
    clearDraft()
  elseif value.topologyToken ~= view.topologyToken or value.status == "draft_stale" then
    -- Drafts, anchors, and drags all use the same live layout as their starting point.
    local hadEdits = draftTopologyToken ~= nil or dragging ~= nil
    clearDraft(hadEdits and "draft_stale" or nil)
  end
  view = value
end

noctalia.state.watch("displayView", function(value)
  if type(value) ~= "table" then return end
  updateView(value)
  render()
end)

function onOpen(context)
  opened = true
  local current = noctalia.state.get("displayView")
  if type(current) == "table" then updateView(current) end
  panel.setWantsSecondTicks(true)
  tab = if context == "displays" or context == "profiles" or context == "mirror" then context else "arrangement"
  render()
  send("view")
end

function update()
  if opened and canvasDir and canvasStarted and not canvasError then
    noctalia.writeFile(canvasDir .. "/keepalive", "")
  end
end

function onClose()
  opened = false
  panel.setWantsSecondTicks(false)
  closeCanvas()
  clearDraft()
end

function onKey(chord, pressed)
  if pressed and chord == "Escape" then panel.close(); return true end
  return false
end
