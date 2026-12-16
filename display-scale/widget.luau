--!nonstrict
local model = noctalia.state.get("display-scale.model")
local dirty = true
local lastScroll = 0
local lastEmit = 0
local scrollAccum = 0
local sequence = 0
local lastRenderedText = nil
local lastTooltipScale = nil
local function own()
  if not model then return nil end
  local name = barWidget.outputName()
  if type(name) == "string" and name ~= "" then
    for _, m in ipairs(model.monitors or {}) do if m.name == name then return m end end
    return nil
  end
  for _, m in ipairs(model.monitors or {}) do if m.focused then return m end end
  return model.monitors and model.monitors[1]
end
local function send(action, extra)
  local m = own()
  if not m then return end
  extra = extra or {}
  sequence += 1
  extra.action, extra.output, extra.n = action, m.name, tostring(noctalia.nowMs()) .. ":" .. tostring(sequence)
  noctalia.state.set("display-scale.command", extra)
end
local function render()
  local m = own()
  barWidget.setGlyph("device-desktop")
  if not m then
    lastRenderedText, lastTooltipScale = "—", "Unavailable"
    barWidget.setText(lastRenderedText); barWidget.setTooltip("No display found"); return
  end
  local applied = m.appliedScale
  if m.pendingScale or type(applied) ~= "number" then
    lastRenderedText = "…"
  else
    lastRenderedText = string.format("%d%%", math.floor(applied * 100 + 0.5))
  end
  barWidget.setText(lastRenderedText)
  lastTooltipScale = m.pendingScale and "Applying…" or (applied and string.format("%d%%", math.floor(applied * 100 + 0.5)) or "Unavailable")
  barWidget.setTooltip({
    { key = "Monitor", value = m.name },
    { key = "Physical", value = string.format("%d × %d", m.width, m.height) },
    { key = "Scale", value = lastTooltipScale },
    { key = "Logical", value = applied and string.format("%d × %d", math.floor(m.width / applied + 0.5), math.floor(m.height / applied + 0.5)) or "Unavailable" },
  })
end
noctalia.state.watch("display-scale.model", function(value)
  model = value; dirty = true; noctalia.setUpdateInterval(16)
end)
function update()
  if dirty then render(); dirty = false end
  noctalia.setUpdateInterval(1000)
end
function onClick() noctalia.togglePanel("janhaverkamp/display-scale:panel") end
function onMiddleClick() send("reset") end
function onScroll(axis, steps, startsGesture)
  if axis ~= "vertical" or type(steps) ~= "number" then return end
  local now = noctalia.nowMs()
  if startsGesture or now - lastScroll > 600 then scrollAccum = 0 end
  lastScroll = now
  scrollAccum = math.clamp(scrollAccum - steps, -3, 3)
  if math.abs(scrollAccum) >= 1 and now - lastEmit >= 500 then
    local rawDirection = scrollAccum > 0 and 1 or -1
    scrollAccum -= rawDirection
    local direction = noctalia.getConfig("invert_scroll") and -rawDirection or rawDirection
    lastEmit = now
    send("step", { delta = direction, cursor_mode = noctalia.getConfig("cursor_mode"), vertical = barWidget.isVertical() })
  end
end

-- Integration hook. It runs in the widget entry and exercises its normal scroll path.
function onIpc(event, payload)
  if event == "test-state" then
    local m = own()
    noctalia.log("display-scale widget state " .. tostring(payload) .. " " .. tostring(m and m.name)
      .. " applied=" .. tostring(m and m.appliedScale) .. " pending=" .. tostring(m and m.pendingScale)
      .. " rendered=" .. tostring(lastRenderedText) .. " tooltip=" .. tostring(lastTooltipScale)
      .. " cursor_mode=" .. tostring(noctalia.getConfig("cursor_mode"))
      .. " generation=" .. tostring(model and model.requestGeneration))
  elseif event == "test-scroll-up" then onScroll("vertical", -1, true)
  elseif event == "test-scroll-down" then onScroll("vertical", 1, true)
  elseif event == "test-reset" then onMiddleClick()
  elseif event == "test-touchpad-up" or event == "test-touchpad-down" then
    local step = event == "test-touchpad-up" and -0.25 or 0.25
    for _ = 1, 4 do onScroll("vertical", step, false) end
  elseif event == "test-burst-up" or event == "test-burst-down" then
    local step = event == "test-burst-up" and -1 or 1
    for i = 1, 8 do onScroll("vertical", step, i == 1) end
  end
end
