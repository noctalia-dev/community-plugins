--!nonstrict
local util = require("./lib/util.luau")
local ipc = require("./lib/ipc.luau")

local send = ipc.newSender("widget:" .. tostring(barWidget.outputName() or "bar"))
local tr = util.tr

local PRESET_GLYPH = { ["local"] = "folder", wallhaven = "world", mixed = "arrows-shuffle", picks = "pin", custom = "adjustments" }

local function render()
  local st = noctalia.state.get("status") or {}
  local current = noctalia.state.get("current") or {}
  local glyph = PRESET_GLYPH[st.preset or "local"] or "photo"
  -- Off and paused look different: off is a setting, paused is one click away.
  if st.enabled == false then
    glyph = "photo-off"
  elseif st.paused then
    glyph = "player-pause"
  end
  barWidget.setGlyph(glyph)
  barWidget.setText("")
  local rows = {}
  local function nameOf(ref)
    return ref.kind == "wallhaven" and ("wallhaven-" .. tostring(ref.whId)) or util.basename(ref.path or "")
  end
  -- With different pictures per monitor, one row per monitor, named (report 11, S18).
  local outs = st.outputs or {}
  local distinct, first = {}, nil
  for _, o in ipairs(outs) do
    local ref = current[o.name]
    if ref and ref.id then
      distinct[ref.id] = true
      first = first or ref
    end
  end
  if util.count(distinct) > 1 then
    for _, o in ipairs(outs) do
      local ref = current[o.name]
      if ref then
        table.insert(rows, { o.label or o.name, nameOf(ref) })
      end
    end
  else
    local ref = current[st.colorSource or ""] or first
    if ref == nil then
      for _, r in pairs(current) do
        ref = r
        break
      end
    end
    if ref then
      table.insert(rows, { tr("widget.current"), nameOf(ref) })
      if ref.width and ref.height then
        table.insert(rows, { tr("widget.resolution"), string.format("%dx%d", ref.width, ref.height) })
      end
    end
  end
  table.insert(rows, { tr("widget.preset"), tr("preset." .. tostring(st.preset or "local")) })
  if st.enabled and not st.paused and st.nextChangeMs then
    table.insert(rows, { tr("widget.next"), util.formatCountdown(math.max(0, (st.nextChangeMs - util.nowMs()) / 1000)) })
  elseif st.paused then
    table.insert(rows, { tr("widget.next"), tr("status.paused") })
  end
  -- One short row per gesture: a single long row was cut off in the tooltip.
  table.insert(rows, { tr("widget.click"), tr("widget.click_value") })
  table.insert(rows, { tr("widget.right_click"), tr("widget.right_click_value") })
  table.insert(rows, { tr("widget.scroll"), tr("widget.scroll_value") })
  barWidget.setTooltip(rows)
end

noctalia.state.watch("status", render)
noctalia.state.watch("current", render)

function update()
  render()
end

function onClick()
  send("open", {})
end

function onRightClick()
  send("next", {})
end

function onScroll(axis, steps, startsGesture)
  if axis ~= "vertical" or not startsGesture then
    return
  end
  send(steps > 0 and "next" or "prev", {})
end

noctalia.setUpdateInterval(1000)
render()
