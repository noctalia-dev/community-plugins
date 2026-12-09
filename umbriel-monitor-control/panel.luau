--!nonstrict
-- Monitor Control panel, laid out like a system display page: the selected
-- monitor's name and live mode with a switch button per monitor, then its
-- brightness, resolution, refresh rate, scale and rotation, and at the bottom
-- a map of every display at its real relative size, where dragging a monitor
-- snaps it to the others' edges.
--
-- Every change becomes one "monitor.request" on the plugin's shared state: the
-- service patches the Umbriel config, validates and reloads it, and answers
-- with a fresh "monitor.state" snapshot. The panel owns no compositor calls.
--
-- Resolution and refresh are two stepped sliders drafted per monitor, and only
-- an explicit "Apply" writes the config - so sliding through sizes never
-- re-modes a live display. Scale and rotation apply on the press instead: one
-- value each, easy to judge on screen and easy to undo.

local snapshot = { available = false, outputs = {} }

-- connector -> { resolution, mode, refresh_mhz } draft selections, kept across
-- renders and refreshed from the live mode when the panel opens or an apply
-- lands. `refresh_mhz` is the rate last picked on the refresh slider, kept so
-- that sliding through sizes that lack it and back lands on it again.
local drafts = {}

-- Forward declaration, before anything that re-renders: the card closures and
-- the slider callbacks call render(), and a `local function render` further down
-- would leave them calling a nil global instead.
local render

-- Pure geometry for the arrangement map (see layout.luau + tests/run.lua), and
-- the transform vocabulary and mode steps the card offers (config.luau).
local layout = require("./layout.luau")
local config = require("./config.luau")

-- Canvas the arrangement is drawn into: the width the panel leaves inside its
-- own frame and padding.
local MAP_WIDTH, MAP_HEIGHT = 380, 200
-- Margin kept free around everything drawn on the map.
local MAP_INSET = 6
-- Snap markers: an invisible line this thick through the centre of each slot
-- a monitor can land in, reachable from this far away (logical px, the
-- host's maximum). See layoutMap.
local MARKER_PX = 4
local MARKER_REACH = 128

-- The monitor whose settings show; picked on the map or the header buttons,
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

local function request(value)
  noctalia.state.set("monitor.request", value)
end

local function currentMode(output)
  for _, mode in ipairs(output.modes or {}) do
    if mode.current == true then
      return mode
    end
  end
  return nil
end

local function draftFor(output)
  local draft = drafts[output.name]
  if draft ~= nil then
    return draft
  end
  local current = currentMode(output) or (output.modes or {})[1]
  draft = {}
  if current ~= nil then
    draft.resolution = current.width .. "x" .. current.height
    draft.mode = config.modeId(current)
    draft.refresh_mhz = current.refresh_mhz
  end
  drafts[output.name] = draft
  return draft
end

-- Zero-based slider position of the first step that matches (0 if none).
local function stepIndex(steps, matches)
  for index, step in ipairs(steps) do
    if matches(step) then
      return index - 1
    end
  end
  return 0
end

-- A slider's value as a 1-based step, clamped into the list.
local function stepAt(steps, value)
  local index = math.floor((tonumber(value) or 0) + 0.5) + 1
  return steps[math.max(1, math.min(#steps, index))]
end

-- A section of the panel: a small upper-case title, and on the same line the
-- value it stands at (`changed` marks a draft that is not applied yet).
local function sectionHead(title, valueText, changed)
  local children = {
    ui.label({
      text = string.upper(title), fontSize = 11, fontWeight = "bold",
      color = "on_surface_variant", flexGrow = 1,
    }),
  }
  if valueText ~= nil then
    table.insert(children, ui.label({
      text = valueText, fontSize = 11,
      color = changed and "primary" or "on_surface_variant",
      fontWeight = changed and "bold" or "normal",
    }))
  end
  return ui.row({ gap = 8, align = "center" }, children)
end

local function divider()
  return ui.separator({ thickness = 1, color = "outline_variant" })
end

-- Equal-width buttons in one row, the active ones filled: the scale steps and
-- the rotation angles.
local function choiceButton(key, text, glyph, active, tooltip, onPick)
  return ui.button({
    key = key,
    text = text,
    glyph = glyph,
    tooltip = tooltip,
    variant = active and "primary" or "outline",
    controlSize = "sm",
    flexGrow = text ~= nil and 1 or 0,
    enabled = snapshot.busy ~= true,
    onClick = onPick,
  })
end

local function sizeText(resolution)
  return resolution ~= nil and (string.gsub(resolution, "x", "×")) or "—"
end

-- "1440p · 2560×1440": the name people know, then the exact size.
local function resolutionText(resolution)
  if resolution == nil then
    return "—"
  end
  return `{config.resolutionLabel(resolution)} · {sizeText(resolution)}`
end

-- Width of the value at the end of a slider row, so the sliders line up.
local VALUE_WIDTH = 72
-- The same on a row of buttons, narrower: its values are short ("1.5×",
-- "270° ⇆") and the buttons need the room.
local BUTTON_VALUE_WIDTH = 44

-- One setting row: the setting's glyph (named by its tooltip), its control -
-- a slider, or a row of buttons - and the value it stands at, right-aligned. `changed` marks a draft that is not applied yet; `valueTip` is an
-- optional tooltip on the value.
local function sliderRow(glyph, tooltip, slider, valueText, changed, valueTip, valueWidth)
  return ui.row({ gap = 8, align = "center" }, {
    ui.row({ tooltip = tooltip, padding = 0, gap = 0 }, {
      ui.glyph({ name = glyph, size = 18, color = changed and "primary" or "on_surface_variant" }),
    }),
    slider,
    ui.row({ width = valueWidth or VALUE_WIDTH, flexGrow = 0, padding = 0, gap = 0, justify = "end", align = "center", tooltip = valueTip }, {
      ui.label({
        text = valueText, fontSize = 11,
        color = changed and "primary" or "on_surface_variant",
        fontWeight = changed and "bold" or "normal",
      }),
    }),
  })
end

-- Brightness: a 0-100 slider applied on release; left out for a display
-- whose level cannot be read or set.
local function brightnessSection(output)
  local known = (snapshot.brightness or {})[output.name]
  if known == nil and not brightnessAsked[output.name] then
    brightnessAsked[output.name] = true
    request({ action = "brightness-read", name = output.name })
  end
  if known ~= nil and known.unavailable == true then
    return {} -- nothing to control: the section stays out
  end
  local percent = known ~= nil and known.percent or nil
  if brightnessDraft ~= nil and brightnessDraft.name == output.name then
    percent = brightnessDraft.percent
  end
  return {
    sliderRow("sun", tr("panel.brightness"), ui.slider({
      key = "brightness-" .. output.name,
      min = 0, max = 100, step = 1,
      value = percent or 0,
      flexGrow = 1,
      enabled = percent ~= nil and output.enabled == true,
      onChange = "onBrightnessChange",
      onDragEnd = "onBrightnessCommit",
    }), percent ~= nil and `{percent}%` or "…", false),
  }
end

-- Resolution and refresh rate: two stepped sliders over what the display
-- advertises (smallest / slowest on the left), drafted until Apply. A size
-- or rate with nothing else to pick gets no row.
local function modeSection(output)
  local modes = output.modes or {}
  local draft = draftFor(output)
  local live = currentMode(output)
  local liveId = live ~= nil and config.modeId(live) or nil
  local liveSize = live ~= nil and (live.width .. "x" .. live.height) or nil
  local busy = snapshot.busy == true
  local nodes = {}

  -- A row only when there is something to choose: one size (or one rate) is
  -- already in the header's mode line.
  local sizes = config.resolutionSteps(modes)
  if #sizes > 1 then
    local sizeSlider = ui.slider({
      key = "res-" .. output.name,
      min = 0, max = #sizes - 1, step = 1,
      value = stepIndex(sizes, function(step)
        return step.key == draft.resolution
      end),
      flexGrow = 1,
      enabled = not busy,
      onChange = "onResolutionChange",
    })
    -- the exact size in the row, the name people know ("1440p") on hover
    table.insert(nodes, sliderRow("dimensions", tr("panel.resolution"), sizeSlider, sizeText(draft.resolution),
      draft.resolution ~= liveSize, draft.resolution ~= nil and config.resolutionLabel(draft.resolution) or nil))
  end

  local rates = config.refreshSteps(modes, draft.resolution or "")
  local rateIndex = stepIndex(rates, function(step)
    return config.modeId(step.mode) == draft.mode
  end)
  local rate = rates[rateIndex + 1]
  local rateText = rate ~= nil and `{rate.label} Hz` or "—"
  if #rates > 1 then
    local rateSlider = ui.slider({
      -- keyed by size too: a new size is a new range of rates
      key = `hz-{output.name}-{draft.resolution}`,
      min = 0, max = #rates - 1, step = 1,
      value = rateIndex,
      flexGrow = 1,
      enabled = not busy,
      onChange = "onRefreshChange",
    })
    table.insert(nodes, sliderRow("activity", tr("panel.refresh"), rateSlider, rateText, draft.mode ~= liveId))
  end

  -- A draft that differs from the live mode: say what Apply would set, with a
  -- way back. Nothing re-modes the display until Apply.
  if draft.mode ~= nil and draft.mode ~= liveId then
    table.insert(nodes, ui.row({ gap = 6, align = "center" }, {
      ui.label({
        text = tr("panel.mode_pending", { mode = `{resolutionText(draft.resolution)} @ {rateText}` }),
        color = "primary", fontSize = 11, flexGrow = 1,
      }),
      ui.button({
        glyph = "arrow-back-up",
        tooltip = tr("panel.discard"),
        variant = "ghost",
        controlSize = "sm",
        enabled = not busy,
        onClick = function()
          drafts[output.name] = nil
          render()
        end,
      }),
      ui.button({
        glyph = "check",
        text = tr("panel.apply"),
        variant = "primary",
        controlSize = "sm",
        enabled = not busy,
        onClick = function()
          request({ action = "set-mode", name = output.name, mode = draft.mode })
        end,
      }),
    }))
  end
  return nodes
end

-- Scale: one button per step, applied on the press like rotation - the
-- result is easy to judge and easy to undo. No row when only one step fits.
local function scaleSection(output)
  local live = tonumber(output.scale) or 1
  local buttons = {}
  local mode = currentMode(output) or {}
  local steps = config.scaleSteps(live, mode.width, mode.height)
  if #steps < 2 then
    return {} -- nothing to pick between
  end
  for _, value in ipairs(steps) do
    -- the "×" sits on the value at the end of the row, so the buttons stay
    -- narrow enough for five steps
    local text = config.scaleText(value)
    table.insert(buttons, choiceButton(`scale-{value}`, text, nil, math.abs(value - live) < 0.001, nil, function()
      if math.abs(value - live) >= 0.001 then
        request({ action = "scale", name = output.name, scale = value })
      end
    end))
  end
  return {
    sliderRow("zoom-in", tr("panel.scale"), ui.row({ gap = 4, align = "center", flexGrow = 1 }, buttons),
      config.scaleText(live) .. "×", false, nil, BUTTON_VALUE_WIDTH),
  }
end

-- Rotation: four angle buttons and a mirror toggle, together the eight
-- transforms. A press applies at once (see the header note); the highlighted
-- buttons are always the compositor's own answer, so a dropped request shows.
local function rotationSection(output)
  local liveTransform = output.transform or "normal"
  local degrees, flipped = config.transformParts(liveTransform)
  local function apply(toDegrees, toFlipped)
    local value = config.composeTransform(toDegrees, toFlipped)
    if value ~= nil and value ~= liveTransform then
      request({ action = "rotate", name = output.name, transform = value })
    end
  end
  local buttons = {}
  for _, angle in ipairs(config.ROTATIONS) do
    table.insert(buttons, choiceButton(`rot-{angle}`, `{angle}°`, nil, angle == degrees, nil, function()
      apply(angle, flipped)
    end))
  end
  table.insert(buttons, choiceButton("flip", nil, "flip-vertical", flipped, tr("panel.flip"), function()
    apply(degrees, not flipped)
  end))
  -- "90°", and "90° ⇆" when mirrored (named on hover)
  return {
    sliderRow("rotate-clockwise", tr("panel.rotation"), ui.row({ gap = 4, align = "center", flexGrow = 1 }, buttons),
      flipped and `{degrees}° ⇆` or `{degrees}°`, false, flipped and tr("panel.mirrored") or nil, BUTTON_VALUE_WIDTH),
  }
end

-- The panel's head: the selected monitor (name, and its live mode as
-- "2560×1440 · 144 Hz"), one switch button per monitor, refresh and close.
local function header(output, outputs)
  local function glyphOf(entry)
    if entry ~= nil and entry.enabled ~= true then
      return "device-desktop-off"
    end
    return entry ~= nil and config.isBuiltIn(entry.name) and "device-laptop" or "device-desktop"
  end
  local function titleOf(entry)
    return config.displayTitle(entry, tr("panel.built_in"))
  end
  local subtitle = ""
  if output ~= nil then
    local live = currentMode(output)
    subtitle = live ~= nil and config.displaySpecs(live, output.physical_size) or tr("panel.off")
  end
  local children = {
    ui.glyph({ name = glyphOf(output), size = 30, color = output ~= nil and output.enabled == true and "primary" or "on_surface_variant" }),
    ui.column({ gap = 2, flexGrow = 1 }, {
      ui.label({ text = output ~= nil and titleOf(output) or tr("title"), fontWeight = "bold", fontSize = 16, maxLines = 1 }),
      ui.label({ text = subtitle, color = "on_surface_variant", fontSize = 11, maxLines = 1 }),
    }),
  }
  -- One plain glyph per display: the shown one in the accent, the rest dim.
  -- Its tooltip names it and its connector.
  if #outputs > 1 then
    for _, other in ipairs(outputs) do
      local isSelected = output ~= nil and other.name == output.name
      local tooltip = `{titleOf(other)} · {other.name}`
      if other.enabled ~= true then
        tooltip = `{tooltip} ({tr("panel.off")})`
      end
      table.insert(children, ui.row({
        key = "pick:" .. other.name,
        tooltip = tooltip,
        padding = 4, gap = 0,
        onClick = function()
          selectMonitor(other.name)
        end,
      }, {
        ui.glyph({ name = glyphOf(other), size = 20, color = isSelected and "primary" or "on_surface_variant" }),
      }))
    end
    table.insert(children, ui.box({ width = 1, height = 20, fill = "outline_variant/0.5" }))
  end
  table.insert(children, ui.button({ glyph = "refresh", variant = "ghost", tooltip = tr("panel.refresh_state"), onClick = "onRefresh" }))
  table.insert(children, ui.button({ glyph = "close", variant = "ghost", onClick = "onCloseClicked" }))
  return ui.row({ gap = 6, align = "center" }, children)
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

-- One monitor on the map: a labelled rectangle at its real relative size that
-- is its own drag source. Clicking it (a press released before the drag
-- threshold) selects it; the selected one is outlined in the accent colour.
local function monitorBox(item, isSelected)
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
    fill = isSelected and "primary/0.22" or "surface_container_high/0.9",
    border = isSelected and "primary" or "outline_variant",
    borderWidth = isSelected and 2 or 1,
    onClick = function()
      selectMonitor(item.name)
    end,
  }, {
    ui.label({
      text = item.name, fontSize = 11, fontWeight = isSelected and "bold" or "normal",
      color = isSelected and "primary" or "on_surface_variant", maxWidth = math.max(item.w - 6, 1), maxLines = 1,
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
      table.insert(stack, monitorBox(item, item.name == selected))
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
    ui.row({ gap = 0, padding = 0, justify = "center" }, {
      ui.column({
        key = "arrangement",
        width = MAP_WIDTH, height = MAP_HEIGHT, gap = 0, padding = 0, radius = 8, clip = true,
        fill = "surface_container/0.25",
      }, canvas),
    }),
    ui.label({ text = tr("panel.drag_hint"), color = "on_surface_variant", fontSize = 10 }),
  }
end

function render()
  if snapshot.available ~= true then
    panel.render(ui.column({ flexGrow = 1, gap = 10, padding = 14 }, {
      header(nil, {}),
      ui.row({ gap = 10, align = "center", padding = 10, radius = 8, fill = "surface_container/0.35" }, {
        ui.glyph({ name = "alert-triangle", size = 20, color = "error" }),
        ui.label({ text = tr("panel.unavailable"), color = "on_surface_variant", fontSize = 12, flexGrow = 1 }),
      }),
    }))
    return
  end

  local outputs = snapshot.outputs or {}
  ensureSelection()
  local current = selected ~= nil and findOutput(selected) or nil

  local children = { header(current, outputs) }
  if snapshot.busy == true then
    table.insert(children, ui.label({ text = tr("panel.busy"), color = "primary", fontSize = 12 }))
  end
  if type(snapshot.error) == "string" and snapshot.error ~= "" then
    table.insert(children, ui.label({ text = snapshot.error, color = "error", fontSize = 11 }))
  end

  local function section(nodes)
    if #nodes == 0 then
      return
    end
    table.insert(children, divider())
    for _, node in ipairs(nodes) do
      table.insert(children, node)
    end
  end

  if current == nil then
    table.insert(children, ui.label({ text = tr("panel.no_outputs"), color = "on_surface_variant", fontSize = 12 }))
  else
    section(brightnessSection(current))
    section(modeSection(current))
    section(scaleSection(current))
    section(rotationSection(current))
  end

  -- The map only when there is something to arrange: a lone display has
  -- nothing to move against.
  local map = #layout.rects(outputs) > 1 and layoutMap(outputs) or {}
  if #map > 0 then
    section({ sectionHead(tr("panel.layout"), nil, false) })
    for _, node in ipairs(map) do
      table.insert(children, node)
    end
  end

  panel.render(ui.scroll({ flexGrow = 1, gap = 10, padding = 14 }, children))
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

-- The resolution slider moved: draft that size, at the refresh rate last
-- picked if the size offers it (else the nearest).
function onResolutionChange(value)
  local output = selected ~= nil and findOutput(selected) or nil
  if output == nil then
    return
  end
  local modes = output.modes or {}
  local size = stepAt(config.resolutionSteps(modes), value)
  local draft = draftFor(output)
  if size == nil or size.key == draft.resolution then
    return
  end
  draft.resolution = size.key
  local rates = config.refreshSteps(modes, size.key)
  local rate = rates[config.nearestRefresh(rates, draft.refresh_mhz) or 1]
  draft.mode = rate ~= nil and config.modeId(rate.mode) or nil
  render()
end

-- The refresh slider moved: draft that rate for the drafted size.
function onRefreshChange(value)
  local output = selected ~= nil and findOutput(selected) or nil
  if output == nil then
    return
  end
  local draft = draftFor(output)
  local rate = stepAt(config.refreshSteps(output.modes or {}, draft.resolution or ""), value)
  if rate == nil or config.modeId(rate.mode) == draft.mode then
    return
  end
  draft.mode = config.modeId(rate.mode)
  draft.refresh_mhz = rate.mode.refresh_mhz
  render()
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
