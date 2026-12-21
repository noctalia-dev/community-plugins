--!nonstrict
-- ASUS Control bar widget: the active performance mode at a glance.
-- Hover for mode, battery charge limit, keyboard backlight and graphics mode.
-- Click to open the panel; one vertical scroll flick steps the mode.

local model = require("./lib/model.luau")

local snapshot = { available = false }

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function gpuLabel(s)
  if s.gpu ~= nil then
    local g = model.gpuMode(s.gpu.mode)
    return g ~= nil and tr(g.key) or tr("gpu.other")
  end
  local fw = s.asusd ~= nil and s.asusd.gpuFirmware or nil
  if fw ~= nil then
    if fw.muxDiscrete then
      return tr("gpu.ultimate")
    end
    return tr(fw.dgpuDisabled and "gpu.eco" or "gpu.standard")
  end
  return nil
end

local function kbdLabel(s)
  local a = s.asusd
  if a ~= nil and a.aura ~= nil and a.aura.brightness ~= nil then
    local key = model.kbdLevelLabel(a.aura.brightness, 3)
    return key ~= nil and tr(key) or tostring(a.aura.brightness)
  end
  if s.kbd ~= nil and s.kbd.maxBrightness > 0 then
    local key = model.kbdLevelLabel(s.kbd.brightness, s.kbd.maxBrightness)
    return key ~= nil and tr(key) or `{s.kbd.brightness}/{s.kbd.maxBrightness}`
  end
  return nil
end

local function batteryLabel(s)
  local a = s.asusd
  if a ~= nil and a.chargeLimit ~= nil then
    return a.chargeLimit < 100 and tr("tooltip.limit", { percent = a.chargeLimit }) or tr("tooltip.full")
  end
  if s.charge ~= nil then
    return s.charge.enabled and tr("tooltip.limit", { percent = s.charge.limit or 80 }) or tr("tooltip.full")
  end
  return nil
end

local function render()
  local a = snapshot.asusd
  if snapshot.available ~= true or a == nil then
    barWidget.render(ui.glyph({ name = "device-laptop", color = "on_surface_variant" }))
    barWidget.setTooltip(snapshot.error or tr("error.no_asusd"))
    return
  end

  local p = model.profile(a.profile)
  local glyph = ui.glyph({ name = p ~= nil and p.glyph or "gauge" })

  local rows = { { key = tr("tooltip.mode"), value = p ~= nil and tr(p.key) or "?" } }
  local bat = batteryLabel(snapshot)
  if bat ~= nil then
    table.insert(rows, { key = tr("tooltip.battery"), value = bat })
  end
  local kbd = kbdLabel(snapshot)
  if kbd ~= nil then
    table.insert(rows, { key = tr("tooltip.keyboard"), value = kbd })
  end
  local gpu = gpuLabel(snapshot)
  if gpu ~= nil then
    table.insert(rows, { key = tr("tooltip.graphics"), value = gpu })
  end
  barWidget.setTooltip(rows)

  if barWidget.isVertical() or noctalia.getConfig("show_label") ~= true then
    barWidget.render(glyph)
    return
  end
  barWidget.render(ui.row({ gap = 6, align = "center" }, {
    glyph,
    ui.label({ text = p ~= nil and tr(p.key) or "", fontWeight = "medium" }),
  }))
end

function onClick()
  noctalia.togglePanel(model.PANEL_ID)
end

function onScroll(axis, steps, startsGesture)
  if axis ~= "vertical" or not startsGesture or noctalia.getConfig("scroll_changes_mode") == false then
    return
  end
  noctalia.state.set(model.REQUEST, { action = "cycleProfile", value = steps > 0 and 1 or -1, at = noctalia.nowMs() })
end

function onConfigChanged()
  render()
end

noctalia.state.watch(model.STATE, function(value)
  if type(value) == "table" then
    snapshot = value
    render()
  end
end)

noctalia.setUpdateInterval(3600000)
snapshot = noctalia.state.get(model.STATE) or snapshot
render()
