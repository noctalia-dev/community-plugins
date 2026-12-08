--!nonstrict
-- Monitor Control panel - arrange monitors by dragging them on the map (they
-- snap to each other's edges), then pick one and set its resolution, refresh
-- rate, rotation and exact position. Only the selected monitor's card shows.
--
-- Every change becomes one "monitor.request" on the plugin's shared state: the
-- service patches the Umbriel config, validates and reloads it, and answers
-- with a fresh "monitor.state" snapshot. The panel owns no compositor calls.
--
-- Resolution and refresh are drafted per monitor (two selects that must agree
-- on one mode line), and only an explicit "Apply" writes the config - so
-- fiddling with the dropdowns never re-modes a live display. Rotation applies
-- on the pick instead: one select, no second value to agree with, and which of
-- the eight transforms is the right one is only visible on screen.

local snapshot = { available = false, outputs = {} }

-- connector -> { width, height, refresh_mhz, index } draft selections, kept
-- across renders and refreshed from the live mode when the panel opens.
local drafts = {}

-- connector -> { x, y, seedX, seedY, gen, invalid } exact-position fields.
-- ui.input seeds from `value` once per `key`, so a field that the live geometry
-- moves underneath (a drag on the map, an apply, another tool) has to change
-- its key to take the new value - while an untouched-at-the-time re-render must
-- not eat what is being typed. `gen` carries that, `seedX/seedY` decide whether
-- the field is still untouched.
local positionDrafts = {}

-- Forward declaration, before anything that re-renders: the card closures and
-- submitPosition() call render(), and a `local function render` further down
-- would leave them calling a nil global instead.
local render

-- Pure geometry for the arrangement map (see layout.luau + tests/run.lua), and
-- the transform vocabulary the rotation select offers (config.luau).
local layout = require("./layout.luau")
local config = require("./config.luau")

-- Canvas the arrangement is drawn into, and the palette that ties a map
-- rectangle to its legend row.
local MAP_WIDTH, MAP_HEIGHT = 390, 240
-- Margin kept free around everything drawn on the map.
local MAP_INSET = 6
-- Snap markers: an invisible line this thick through the centre of each slot
-- a monitor can land in, reachable from this far away (logical px, the
-- host's maximum). See layoutMap.
local MARKER_PX = 4
local MARKER_REACH = 128
local MONITOR_COLORS = { "#7aa2f7", "#bb9af7", "#9ece6a", "#f7768e", "#e0af68", "#7dcfff" }

-- The monitor whose settings card is shown; picked on the map or the chips,
-- seeded with the focused output when the panel opens.
local selected = nil

-- The map's frame (scale + offset) for as long as the panel is open, so the
-- arrangement does not rescale under the pointer after every move; refitted
-- only when something would fall off the canvas.
local mapFrame = nil

-- A drop that the service is still applying: { name, x, y }. The map draws the
-- monitor there straight away instead of waiting for the reload.
local pendingMove = nil

-- Brightness: the service reads a monitor's level on request (a DDC read is
-- not free, so only for the monitor being shown); `brightnessAsked` keeps that
-- to one request per monitor per opening. While the slider is being dragged,
-- `brightnessDraft` holds { name, percent } so the label follows the thumb and
-- a republish does not snap it back; release applies it.
local brightnessAsked = {}
local brightnessDraft = nil

-- A stable colour per output, by its place in the compositor's list, so a
-- monitor keeps its colour on the map and on its chip.
local function colorFor(name)
  for index, output in ipairs(snapshot.outputs or {}) do
    if output.name == name then
      return MONITOR_COLORS[((index - 1) % #MONITOR_COLORS) + 1]
    end
  end
  return MONITOR_COLORS[1]
end

local function findOutput(name)
  for _, output in ipairs(snapshot.outputs or {}) do
    if output.name == name then
      return output
    end
  end
  return nil
end

-- Keep `selected` pointing at an output that exists: the focused one first,
-- then the first enabled one, then anything.
local function ensureSelection()
  local outputs = snapshot.outputs or {}
  if selected ~= nil and findOutput(selected) ~= nil then
    return
  end
  selected = nil
  local focused = snapshot.focused
  if noctalia.focusedOutputName ~= nil then
    focused = noctalia.focusedOutputName() or focused
  end
  if focused ~= nil and findOutput(focused) ~= nil then
    selected = focused
    return
  end
  for _, output in ipairs(outputs) do
    if output.enabled == true then
      selected = output.name
      return
    end
  end
  if outputs[1] ~= nil then
    selected = outputs[1].name
  end
end

local function selectMonitor(name)
  if name ~= selected and findOutput(name) ~= nil then
    selected = name
    render()
  end
end

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

-- Labels the rotation select shows, one per transform value in select order
-- (config.luau holds the vocabulary and the wording of a label; only the word
-- for "flipped" is local to the UI). Built per render so it follows the UI
-- language.
local function rotationOptions()
  local labels = {}
  for _, value in ipairs(config.TRANSFORMS) do
    table.insert(labels, config.rotationLabel(value, tr("panel.flipped")))
  end
  return labels
end

local function hzText(refreshMhz)
  local hz = refreshMhz / 1000
  local rounded = math.floor(hz + 0.5)
  if math.abs(hz - rounded) < 0.02 then
    return tostring(rounded)
  end
  return string.format("%.2f", hz)
end

local function modeId(mode)
  return `{mode.width}x{mode.height}@{hzText(mode.refresh_mhz)}`
end

-- The modes a draft selects, deduplicated: widths for the resolution list, and
-- refreshes for the selected resolution.
local function resolutions(modes)
  local seen, list = {}, {}
  for _, mode in ipairs(modes) do
    local key = `{mode.width}x{mode.height}`
    if not seen[key] then
      seen[key] = true
      table.insert(list, key)
    end
  end
  return list
end

local function refreshesFor(modes, resolution)
  local seen, list = {}, {}
  for _, mode in ipairs(modes) do
    if `{mode.width}x{mode.height}` == resolution then
      local key = hzText(mode.refresh_mhz)
      if not seen[key] then
        seen[key] = true
        table.insert(list, { label = key, mode = mode })
      end
    end
  end
  return list
end

local function draftFor(output)
  local draft = drafts[output.name]
  if draft ~= nil then
    return draft
  end
  local modes = output.modes or {}
  local current = nil
  for _, mode in ipairs(modes) do
    if mode.current == true then
      current = mode
      break
    end
  end
  current = current or modes[1]
  draft = {}
  if current ~= nil then
    draft.resolution = `{current.width}x{current.height}`
    draft.mode = modeId(current)
  end
  drafts[output.name] = draft
  return draft
end

local function request(value)
  noctalia.state.set("monitor.request", value)
end

-- Live position of an output as the two texts a field is seeded with.
local function positionFields(output)
  local position = output.position or {}
  return layout.coordinateText(position.x or 0), layout.coordinateText(position.y or 0)
end

local function positionDraft(output)
  local liveX, liveY = positionFields(output)
  local draft = positionDrafts[output.name]
  if draft == nil then
    draft = { x = liveX, y = liveY, seedX = liveX, seedY = liveY, gen = 0 }
    positionDrafts[output.name] = draft
  elseif draft.x == draft.seedX and draft.y == draft.seedY
    and (draft.seedX ~= liveX or draft.seedY ~= liveY) then
    -- untouched field, moved geometry: re-seed and force the input to take it
    draft.x, draft.y, draft.seedX, draft.seedY = liveX, liveY, liveX, liveY
    draft.gen = draft.gen + 1
  end
  return draft
end

-- Send the typed position, or mark the field invalid and re-render to say so.
local function submitPosition(output)
  local draft = positionDraft(output)
  local x = layout.coordinate(draft.x)
  local y = layout.coordinate(draft.y)
  if x == nil or y == nil then
    draft.invalid = true
    render()
    return
  end
  draft.invalid = false
  draft.x, draft.y = tostring(x), tostring(y)
  draft.seedX, draft.seedY = draft.x, draft.y
  request({ action = "place", name = output.name, x = x, y = y })
end

local function sectionTitle(text)
  return ui.label({ text = text, fontWeight = "bold", fontSize = 13 })
end

-- One row: a sun glyph, a 0-100 slider applied on release, and the level.
local function brightnessRow(output)
  local known = (snapshot.brightness or {})[output.name]
  if known == nil and not brightnessAsked[output.name] then
    brightnessAsked[output.name] = true
    request({ action = "brightness-read", name = output.name })
  end
  if known ~= nil and known.unavailable == true then
    return ui.row({ gap = 6, align = "center" }, {
      ui.glyph({ name = "sun", size = 16, color = "on_surface_variant" }),
      ui.label({ text = tr("panel.brightness_unavailable"), color = "on_surface_variant", fontSize = 11, flexGrow = 1 }),
    })
  end
  local percent = known ~= nil and known.percent or nil
  if brightnessDraft ~= nil and brightnessDraft.name == output.name then
    percent = brightnessDraft.percent
  end
  return ui.row({ gap = 6, align = "center" }, {
    ui.row({ tooltip = tr("panel.brightness"), padding = 0, gap = 0 }, {
      ui.glyph({ name = "sun", size = 16, color = "on_surface_variant" }),
    }),
    ui.slider({
      key = "brightness-" .. output.name,
      min = 0, max = 100, step = 1,
      value = percent or 0,
      flexGrow = 1,
      enabled = percent ~= nil and output.enabled == true,
      onChange = "onBrightnessChange",
      onDragEnd = "onBrightnessCommit",
    }),
    ui.label({
      text = percent ~= nil and `{percent}%` or "…",
      color = "on_surface_variant", fontSize = 11, width = 36,
    }),
  })
end

local function outputCard(output)
  local modes = output.modes or {}
  local draft = draftFor(output)
  local liveTransform = output.transform or "normal"
  local resolutionsList = resolutions(modes)

  local resolutionIndex = 0
  for index, label in ipairs(resolutionsList) do
    if label == draft.resolution then
      resolutionIndex = index - 1
    end
  end

  local refreshList = refreshesFor(modes, draft.resolution or resolutionsList[1] or "")
  local refreshIndex = 0
  for index, entry in ipairs(refreshList) do
    if modeId(entry.mode) == draft.mode then
      refreshIndex = index - 1
    end
  end

  local currentText = nil
  for _, mode in ipairs(modes) do
    if mode.current == true then
      currentText = `{mode.width}x{mode.height} @ {hzText(mode.refresh_mhz)}Hz`
    end
  end

  -- Rotation: one pick, applied at once (see the header note). The key carries
  -- the live transform, so a select left showing a value whose request the
  -- service dropped re-seeds from the compositor's own answer.
  local rotateSelect = ui.select({
    key = `rot-{output.name}-{liveTransform}`,
    options = rotationOptions(),
    selectedIndex = config.rotationIndex(liveTransform),
    flexGrow = 1,
    enabled = snapshot.busy ~= true,
    onChange = function(index, _text)
      local value = config.TRANSFORMS[tonumber(index) + 1]
      if value ~= nil and value ~= liveTransform then
        request({ action = "rotate", name = output.name, transform = value })
      end
    end,
  })

  -- Exact position: the two logical-pixel coordinates Umbriel stores in the
  -- config, editable by hand. Enter or the crosshair sends them; dragging on
  -- the map stays the coarse move.
  local position = positionDraft(output)
  -- Rotation and position share one row: a glyph (named by its tooltip) in
  -- front of each, the rotation select taking whatever width is left.
  local function rowGlyph(name, tooltip)
    return ui.row({ tooltip = tooltip, padding = 0, gap = 0 }, {
      ui.glyph({ name = name, size = 16, color = "on_surface_variant" }),
    })
  end
  local transformRow = ui.row({ gap = 6, align = "center" }, {
    rowGlyph("rotate", tr("panel.rotation")),
    rotateSelect,
    rowGlyph("arrows-move", tr("panel.position")),
    ui.input({
      key = `posx-{output.name}-{position.gen}`,
      value = position.x,
      placeholder = tr("panel.position_x"),
      width = 64,
      controlSize = "sm",
      enabled = snapshot.busy ~= true,
      submitOnEnter = true,
      onChange = function(value)
        position.x = tostring(value)
        position.invalid = false
      end,
      onSubmit = function()
        submitPosition(output)
      end,
    }),
    ui.input({
      key = `posy-{output.name}-{position.gen}`,
      value = position.y,
      placeholder = tr("panel.position_y"),
      width = 64,
      controlSize = "sm",
      enabled = snapshot.busy ~= true,
      submitOnEnter = true,
      onChange = function(value)
        position.y = tostring(value)
        position.invalid = false
      end,
      onSubmit = function()
        submitPosition(output)
      end,
    }),
    ui.button({
      glyph = "crosshair",
      tooltip = tr("panel.apply_position"),
      variant = "outline",
      enabled = snapshot.busy ~= true,
      onClick = function()
        submitPosition(output)
      end,
    }),
  })

  local children = {
    ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "device-desktop", size = 18, color = output.enabled == true and "primary" or "on_surface_variant" }),
      ui.column({ gap = 0, flexGrow = 1 }, {
        ui.label({ text = output.name, fontWeight = "bold", fontSize = 13 }),
        ui.label({
          text = (output.description ~= nil and output.description ~= "") and output.description
            or (output.make or "") .. " " .. (output.model or ""),
          color = "on_surface_variant", fontSize = 11, maxWidth = 300, maxLines = 1,
        }),
      }),
      ui.label({ text = currentText or tr("panel.off"), color = "on_surface_variant", fontSize = 11 }),
    }),

    ui.row({ gap = 6, align = "center" }, {
      ui.select({
        key = `res-{output.name}`,
        options = resolutionsList,
        selectedIndex = resolutionIndex,
        placeholder = tr("panel.resolution"),
        flexGrow = 1,
        enabled = snapshot.busy ~= true and #resolutionsList > 0,
        onChange = function(index, text)
          local fresh = draftFor(output)
          fresh.resolution = tostring(text)
          local options = refreshesFor(modes, tostring(text))
          fresh.mode = #options > 0 and modeId(options[1].mode) or nil
          drafts[output.name] = fresh
          render()
        end,
      }),
      ui.select({
        key = `hz-{output.name}`,
        options = (function()
          local labels = {}
          for _, entry in ipairs(refreshList) do
            table.insert(labels, entry.label .. " Hz")
          end
          return labels
        end)(),
        selectedIndex = refreshIndex,
        placeholder = tr("panel.refresh"),
        width = 120,
        enabled = snapshot.busy ~= true and #refreshList > 0,
        onChange = function(index, text)
          local entry = refreshList[tonumber(index) + 1]
          if entry ~= nil then
            local fresh = draftFor(output)
            fresh.mode = modeId(entry.mode)
            drafts[output.name] = fresh
            render()
          end
        end,
      }),
      ui.button({
        glyph = "check",
        tooltip = tr("panel.apply"),
        variant = "primary",
        enabled = snapshot.busy ~= true and draft.mode ~= nil,
        onClick = function()
          if draft.mode ~= nil then
            request({ action = "set-mode", name = output.name, mode = draft.mode })
          end
        end,
      }),
    }),

    brightnessRow(output),

    transformRow,
  }

  if position.invalid == true then
    table.insert(children, ui.label({
      text = tr("panel.position_invalid"), color = "error", fontSize = 10,
    }))
  end

  return ui.column({ gap = 8, padding = 10, radius = 8, border = "outline_variant/0.4", borderWidth = 1 }, children)
end

-- Drag type of one monitor: each monitor's snap markers accept only its own
-- drag, so the markers of every monitor can sit on the map at once.
local function dragTypeOf(name)
  return "umbriel-monitor:" .. name
end

-- Enabled outputs as rects, with a move still being applied already in place.
local function currentRects(outputs)
  local rects = layout.rects(outputs)
  if pendingMove ~= nil then
    for _, rect in ipairs(rects) do
      if rect.name == pendingMove.name then
        rect.x, rect.y = pendingMove.x, pendingMove.y
      end
    end
  end
  return rects
end

-- One monitor on the map: a coloured, labelled rectangle that is its own drag
-- source. Clicking it (a press released before the drag threshold) selects it.
local function monitorBox(item, color, isSelected)
  return ui.dragSource({
    key = "map:" .. item.name,
    dragType = dragTypeOf(item.name),
    payload = item.name,
    previewAncestor = 0,
    enabled = snapshot.busy ~= true,
    tooltip = item.name,
    width = item.w, height = item.h, flexGrow = 0,
    justify = "center", align = "center", padding = 0, gap = 0,
    radius = 4,
    fill = color .. (isSelected and "DD" or "88"),
    border = isSelected and "on_surface" or color,
    borderWidth = isSelected and 2 or 1,
    onClick = function()
      selectMonitor(item.name)
    end,
  }, {
    ui.label({
      text = item.name, fontSize = 10, fontWeight = isSelected and "bold" or "normal",
      color = "on_surface", maxWidth = math.max(item.w - 6, 1), maxLines = 1,
    }),
  })
end

-- Snap markers, one per slot (layout.slots) per monitor. Each is a thin
-- ui.dropZone line through the slot's centre that accepts only that monitor's
-- drag. While dragging, the host targets the accepting marker nearest the
-- pointer (hitSlop) and, because of expandOnDrag, grows it to the dragged
-- monitor's own size about its centre - the primary-coloured highlight is the
-- exact spot the monitor will land in, and it jumps from slot to slot as the
-- pointer moves. That is the snap preview; the host gives scripts no pointer
-- events during a drag, so it has to be done with zones.
--
-- Every marker sits in its own full-canvas column, painted over the canvas
-- with translateY (paint-only, hit-testing follows; plugin_api 52), because the
-- host only considers a zone whose ancestors all contain the pointer.
-- `firstLayer` is how many canvas-high layers precede these in layout.
local function snapMarkers(rects, frame, firstLayer)
  local layers = {}
  local layerIndex = firstLayer
  for _, rect in ipairs(rects) do
    local others = {}
    for _, other in ipairs(rects) do
      if other.name ~= rect.name then
        table.insert(others, other)
      end
    end
    for _, slot in ipairs(layout.slots(rect, others)) do
      local placed = layout.place(slot, frame.scale, frame.offsetX, frame.offsetY)
      local centerX = placed.x + placed.w / 2
      local centerY = placed.y + placed.h / 2
      local horizontal = slot.axis == "h"
      table.insert(layers, ui.column({
        key = `snap-layer-{rect.name}-{slot.x}-{slot.y}`,
        width = MAP_WIDTH, height = MAP_HEIGHT, flexGrow = 0,
        gap = 0, padding = 0, justify = "center", align = "center",
        translateY = -layerIndex * MAP_HEIGHT,
      }, {
        ui.dropZone({
          key = `snap-{rect.name}-{slot.x}-{slot.y}`,
          accepts = { dragTypeOf(rect.name) },
          value = `{rect.name}|{slot.x}|{slot.y}`,
          onDrop = "onMonitorDrop",
          enabled = snapshot.busy ~= true,
          hitSlop = MARKER_REACH,
          expandOnDrag = true,
          radius = 4,
          width = horizontal and placed.w or MARKER_PX,
          height = horizontal and MARKER_PX or placed.h,
          flexGrow = 0,
          translateX = centerX - MAP_WIDTH / 2,
          translateY = centerY - MAP_HEIGHT / 2,
        }),
      }))
      layerIndex += 1
    end
  end
  return layers
end

-- The arrangement itself: every enabled output as a rectangle at its real
-- position, drawn in a frame that also leaves room for every snap slot.
-- Umbriel's y grows downward, so an output placed above another draws above
-- it, and a side-by-side pair draws in one row.
local function layoutMap(outputs)
  local rects = currentRects(outputs)
  if #rects == 0 then
    return {}
  end
  if not layout.frameHolds(mapFrame, rects, MAP_WIDTH, MAP_HEIGHT) then
    mapFrame = layout.frame(rects, MAP_WIDTH, MAP_HEIGHT, MAP_INSET)
  end
  local map = layout.map(rects, MAP_WIDTH, MAP_HEIGHT, MAP_INSET, mapFrame)

  local cells = {}
  local plan = layout.plan(map)
  for _, row in ipairs(plan.rows) do
    if row.offsetY > 0 then
      table.insert(cells, ui.spacer({ height = row.offsetY, flexGrow = 0 }))
    end
    local rowChildren = {}
    for _, item in ipairs(row.items) do
      if item.offsetX > 0 then
        table.insert(rowChildren, ui.spacer({ width = item.offsetX, flexGrow = 0 }))
      end
      local stack = {}
      if item.offsetY > 0 then
        table.insert(stack, ui.spacer({ height = item.offsetY, flexGrow = 0 }))
      end
      table.insert(stack, monitorBox(item, colorFor(item.name), item.name == selected))
      table.insert(rowChildren, ui.column({ gap = 0, padding = 0, width = item.w, height = row.height, flexGrow = 0 }, stack))
    end
    table.insert(cells, ui.row({ gap = 0, padding = 0, height = row.height, align = "start", flexGrow = 0 }, rowChildren))
  end

  -- Markers first, monitors last: later siblings paint and hit-test on top,
  -- and the monitors must get the press that starts a drag. The markers do not
  -- need to be on top - the host finds them by distance, not by hit-testing.
  local canvas = snapMarkers(rects, mapFrame, 0)
  table.insert(canvas, ui.column({
    key = "monitor-layer",
    gap = 0, padding = 0,
    width = MAP_WIDTH, height = MAP_HEIGHT, flexGrow = 0,
    translateY = -#canvas * MAP_HEIGHT,
  }, cells))

  return {
    ui.column({
      key = "arrangement",
      width = MAP_WIDTH, height = MAP_HEIGHT, gap = 0, padding = 0, radius = 8, clip = true,
      fill = "surface_container/0.3", border = "outline_variant/0.4", borderWidth = 1,
    }, canvas),
    ui.label({ text = tr("panel.drag_hint"), color = "on_surface_variant", fontSize = 10 }),
  }
end

-- Monitor picker: one chip per output (disabled ones too - they are not on the
-- map), the selected one highlighted. Only the selected monitor's card shows.
local function monitorChips(outputs)
  local chips = {}
  for _, output in ipairs(outputs) do
    local isSelected = output.name == selected
    local color = output.enabled == true and colorFor(output.name) or "#808080"
    table.insert(chips, ui.row({
      key = "chip:" .. output.name,
      gap = 6, align = "center", paddingH = 10, paddingV = 5, radius = 12,
      fill = isSelected and "primary/0.18" or "surface_container/0.35",
      border = isSelected and "primary" or "outline_variant/0.4",
      borderWidth = 1,
      tooltip = (output.enabled ~= true) and tr("panel.off") or nil,
      onClick = function()
        selectMonitor(output.name)
      end,
    }, {
      ui.box({ width = 10, height = 10, radius = 3, fill = color .. "AA", border = color, borderWidth = 1 }),
      ui.label({
        text = output.name, fontSize = 11, fontWeight = isSelected and "bold" or "normal",
        color = isSelected and "primary" or "on_surface",
      }),
    }))
  end
  return ui.row({ gap = 6, align = "center" }, chips)
end

function render()
  local header = ui.row({ align = "center", gap = 8 }, {
    ui.glyph({ name = "device-desktop", size = 20, color = "primary" }),
    ui.label({ text = tr("title"), fontSize = 16, fontWeight = "bold", flexGrow = 1 }),
    ui.button({ glyph = "refresh", variant = "ghost", tooltip = tr("panel.refresh_state"), onClick = "onRefresh" }),
    ui.button({ glyph = "close", variant = "ghost", onClick = "onCloseClicked" }),
  })

  if snapshot.available ~= true then
    panel.render(ui.column({ flexGrow = 1, gap = 8, padding = 10 }, {
      header,
      ui.row({ gap = 10, align = "center", padding = 10, radius = 8, fill = "surface_container/0.35" }, {
        ui.glyph({ name = "alert-triangle", size = 20, color = "error" }),
        ui.label({ text = tr("panel.unavailable"), color = "on_surface_variant", fontSize = 12, flexGrow = 1 }),
      }),
    }))
    return
  end

  local children = { header }
  if snapshot.busy == true then
    table.insert(children, ui.label({ text = tr("panel.busy"), color = "primary", fontSize = 12 }))
  end
  if type(snapshot.error) == "string" and snapshot.error ~= "" then
    table.insert(children, ui.label({ text = snapshot.error, color = "error", fontSize = 11 }))
  end

  table.insert(children, sectionTitle(tr("panel.layout")))
  for _, node in ipairs(layoutMap(snapshot.outputs or {})) do
    table.insert(children, node)
  end

  ensureSelection()
  local current = selected ~= nil and findOutput(selected) or nil
  if current == nil then
    table.insert(children, ui.label({ text = tr("panel.no_outputs"), color = "on_surface_variant", fontSize = 12 }))
  else
    table.insert(children, sectionTitle(tr("panel.monitor")))
    table.insert(children, monitorChips(snapshot.outputs or {}))
    table.insert(children, outputCard(current))
  end

  table.insert(children, ui.label({
    text = tr("panel.persist_note"), color = "on_surface_variant", fontSize = 10, opacity = 0.8,
  }))

  panel.render(ui.scroll({ flexGrow = 1, gap = 10, padding = 10 }, children))
end

-- A monitor was dropped on one of its snap markers: payload is its name,
-- value "<name>|<x>|<y>" the slot it lands in, in logical pixels.
function onMonitorDrop(payload, value)
  if snapshot.busy == true then
    return
  end
  local name, x, y = string.match(tostring(value), "^(.+)|(%-?%d+)|(%-?%d+)$")
  if name == nil or name ~= tostring(payload) then
    return
  end
  local output = findOutput(name)
  if output == nil then
    return
  end
  x, y = tonumber(x), tonumber(y)
  selected = name
  local position = output.position or {}
  if x == math.floor((tonumber(position.x) or 0) + 0.5) and y == math.floor((tonumber(position.y) or 0) + 0.5) then
    render() -- dropped back where it was
    return
  end
  -- Land it on the map now; the service's answer replaces this.
  pendingMove = { name = name, x = x, y = y }
  render()
  request({ action = "place", name = name, x = x, y = y })
end

function onBrightnessChange(value)
  local percent = tonumber(value)
  if selected == nil or percent == nil then
    return
  end
  brightnessDraft = { name = selected, percent = math.floor(percent + 0.5) }
  render()
end

function onBrightnessCommit()
  local draft = brightnessDraft
  brightnessDraft = nil
  if draft ~= nil then
    request({ action = "brightness-set", name = draft.name, percent = draft.percent })
  end
end

function onRefresh()
  request({ action = "refresh" })
end

function onCloseClicked()
  panel.close()
end

function onOpen(_context)
  snapshot = noctalia.state.get("monitor.state") or snapshot
  drafts = {}
  positionDrafts = {}
  selected = nil
  mapFrame = nil
  pendingMove = nil
  brightnessAsked = {}
  brightnessDraft = nil
  request({ action = "refresh" })
  render()
end

noctalia.state.watch("monitor.state", function(value)
  if type(value) == "table" then
    local wasBusy = snapshot.busy
    snapshot = value
    if wasBusy == true and value.busy ~= true then
      -- An apply landed (or failed): re-read drafts from the new live state,
      -- and draw the real position instead of the one a drop predicted.
      drafts = {}
      pendingMove = nil
    end
    render()
  end
end)
