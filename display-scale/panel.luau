--!nonstrict
local Scale = require("./lib/scale.luau")
local model = noctalia.state.get("display-scale.model")
local dirty = true
local isOpen = false
local selected = nil
local sequence = 0
local lastRenderedPercent = nil
local function current()
  if not model then return nil end
  for _, m in ipairs(model.monitors or {}) do if m.name == selected then return m end end
  for _, m in ipairs(model.monitors or {}) do if m.name == model.selectedMonitor then return m end end
  for _, m in ipairs(model.monitors or {}) do if m.focused then return m end end
  return model.monitors and model.monitors[1]
end
local function send(action, extra)
  local m = current()
  if not m then return end
  extra = extra or {}
  sequence += 1
  extra.action, extra.output, extra.n = action, m.name, tostring(noctalia.nowMs()) .. ":" .. tostring(sequence)
  noctalia.state.set("display-scale.command", extra)
end
local function render()
  local m = current()
  local children = { ui.row({ align = "center" }, {
    ui.label({ text = "Display Scale", fontSize = 16, fontWeight = "bold", flexGrow = 1 }),
    ui.button({ glyph = "close", onClick = "onClose" }),
  }) }
  if m then
    local names, chosen = {}, 0
    for i, item in ipairs(model.monitors) do
      table.insert(names, item.name)
      if item.name == m.name then chosen = i - 1 end
    end
    local applied = m.appliedScale
    local scales = Scale.candidates(m.width, m.height, noctalia.getConfig("min_scale"), noctalia.getConfig("max_scale"), applied)
    local index = applied and Scale.nearest(scales, applied) or nil
    table.insert(children, ui.select({ options = names, selectedIndex = chosen, onChange = "onSelect" }))
    lastRenderedPercent = m.pendingScale and "Applying…" or (applied and string.format("%d%%", math.floor(applied * 100 + 0.5)) or "Unavailable")
    table.insert(children, ui.label({ text = lastRenderedPercent, fontSize = 24, color = "primary" }))
    table.insert(children, ui.label({ text = string.format("Physical %d × %d", m.width, m.height) }))
    table.insert(children, ui.label({ text = applied and string.format("Logical %d × %d", math.floor(m.width / applied + 0.5), math.floor(m.height / applied + 0.5)) or "Logical unavailable" }))
    if #scales > 0 and index and not m.pendingScale then
      table.insert(children, ui.slider({ min = 1, max = #scales, step = 1, value = index, onChange = "onSlider" }))
    end
    table.insert(children, ui.row({ gap = 8 }, {
      ui.button({ text = "−", onClick = "onDecrease" }),
      ui.button({ text = "+", onClick = "onIncrease" }),
      ui.button({ text = "Reset", onClick = "onReset" }),
    }))
    local presets = {}
    for _, value in ipairs({ 1, 1.25, 1.5, 1.75, 2 }) do
      for _, candidate in ipairs(scales) do
        if math.abs(candidate - value) < 0.001 then
          local presetIndex = Scale.nearest(scales, candidate)
          table.insert(presets, ui.button({ text = string.format("%d%%", value * 100), onClick = function() send("set_index", { index = presetIndex }) end }))
        end
      end
    end
    table.insert(children, ui.row({ gap = 4 }, presets))
  else lastRenderedPercent = "Unavailable"; table.insert(children, ui.label({ text = "No Hyprland display found" })) end
  if model and model.lastError then table.insert(children, ui.label({ text = model.lastError, color = "error" })) end
  panel.render(ui.column({ gap = 12, align = "stretch" }, children))
end
noctalia.state.watch("display-scale.model", function(value)
  model = value
  if isOpen then render() else dirty = true end
end)
function onOpen() isOpen = true; send("refresh"); render(); dirty = false end
function onClose() isOpen = false; panel.close() end
function onSelect(index) local item = model and model.monitors[tonumber(index) + 1]; if item then selected = item.name; send("select"); render() end end
function onSlider(value)
  local m = current()
  if not m then return end
  local scales = Scale.candidates(m.width, m.height, noctalia.getConfig("min_scale"), noctalia.getConfig("max_scale"), m.appliedScale)
  local index = math.floor(tonumber(value) or 0)
  if scales[index] then send("set_index", { index = index }) end
end
function onIncrease() send("step", { delta = 1 }) end
function onDecrease() send("step", { delta = -1 }) end
function onReset() send("reset") end
function onIpc(event, payload)
  if event == "test-state" then
    local m = current()
    noctalia.log("display-scale panel state " .. tostring(payload) .. " " .. tostring(m and m.name)
      .. " applied=" .. tostring(m and m.appliedScale) .. " pending=" .. tostring(m and m.pendingScale)
      .. " rendered=" .. tostring(lastRenderedPercent)
      .. " generation=" .. tostring(model and model.requestGeneration))
  elseif event == "test-slider" then onSlider(payload)
  elseif event == "test-increase" then onIncrease()
  elseif event == "test-decrease" then onDecrease()
  elseif event == "test-reset" then onReset() end
end
