--!nonstrict
-- ASUS Control panel.
--
-- Shows only the sections and controls supported by the current laptop.
-- Live sensors (temperatures, fan RPMs, dGPU runtime status, battery/AC state)
-- are read from sysfs once per second only while the panel is open.

local model = require("./lib/model.luau")
local power = require("./lib/power.luau")

local snapshot = { available = false }
local live = {}
local lastLiveSig = ""
local paths = nil
local product = nil
local isOpen = false

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function request(action, value)
  noctalia.state.set(model.REQUEST, { action = action, value = value, at = noctalia.nowMs() })
end

-- sysfs discovery & sampling ----------------------------------------------

local function read(path)
  local text = noctalia.readFile(path)
  return text ~= nil and noctalia.string.trim(text) or nil
end

local function discover()
  paths = {
    fans = {},
    acpiFans = {},
    cpuTemp = nil,
    cpuTempKey = "sensors.cpu",
    gpuTemp = nil,
    ssdTemp = nil,
    gpu = nil,
    gpuName = nil,
    battery = nil,
  }
  local fallbackTemp = nil

  for _, h in ipairs(noctalia.listDir("/sys/class/hwmon") or {}) do
    local base = `/sys/class/hwmon/{h}`
    local name = read(`{base}/name`)
    if name == "asus" then
      for i = 1, 4 do
        local label = read(`{base}/fan{i}_label`)
        local input = read(`{base}/fan{i}_input`)
        if input ~= nil then
          table.insert(paths.fans, { label = label or `fan{i}`, path = `{base}/fan{i}_input` })
        end
      end
    elseif name == "acpi_fan" then
      local input = read(`{base}/fan1_input`)
      if input ~= nil then
        table.insert(paths.acpiFans, { label = "cpu_fan", path = `{base}/fan1_input` })
      end
    elseif name == "coretemp" or name == "k10temp" or name == "zenpower" then
      if paths.cpuTemp == nil then
        paths.cpuTemp = `{base}/temp1_input`
        paths.cpuTempKey = "sensors.cpu"
      end
    elseif name == "acpitz" then
      if fallbackTemp == nil then
        fallbackTemp = `{base}/temp1_input`
      end
    elseif name == "amdgpu" then
      if paths.gpuTemp == nil and read(`{base}/temp1_input`) ~= nil then
        paths.gpuTemp = `{base}/temp1_input`
      end
    elseif name == "nvme" then
      if paths.ssdTemp == nil and read(`{base}/temp1_input`) ~= nil then
        paths.ssdTemp = `{base}/temp1_input`
      end
    end
  end

  if paths.cpuTemp == nil and fallbackTemp ~= nil then
    paths.cpuTemp = fallbackTemp
    paths.cpuTempKey = "sensors.thermal"
  end
  if #paths.fans == 0 and #paths.acpiFans > 0 then
    paths.fans = paths.acpiFans
  end

  -- Discrete GPU detection (skip integrated boot GPU unless NVIDIA MUX Ultimate)
  local bootNvidia = nil
  for _, dev in ipairs(noctalia.listDir("/sys/bus/pci/devices") or {}) do
    local base = `/sys/bus/pci/devices/{dev}`
    local class = read(`{base}/class`) or ""
    local vendor = read(`{base}/vendor`)
    if string.sub(class, 1, 4) == "0x03" and (vendor == "0x10de" or vendor == "0x1002") then
      local name = vendor == "0x10de" and "NVIDIA" or "AMD"
      local bootVga = read(`{base}/boot_vga`)
      if bootVga == "0" then
        paths.gpu, paths.gpuName = `{base}/power/runtime_status`, name
        break
      elseif bootVga == "1" and vendor == "0x10de" then
        bootNvidia = base
      end
    end
  end
  if paths.gpu == nil and bootNvidia ~= nil then
    paths.gpu, paths.gpuName = `{bootNvidia}/power/runtime_status`, "NVIDIA"
  end

  for _, name in ipairs(noctalia.listDir("/sys/class/power_supply") or {}) do
    local base = `/sys/class/power_supply/{name}`
    local kind = read(`{base}/type`)
    if kind == "Battery" and paths.battery == nil and read(`{base}/scope`) ~= "Device" then
      paths.battery = base
    end
  end
end

local function readTempC(path)
  if path == nil then
    return nil
  end
  local milli = tonumber(read(path))
  return milli ~= nil and math.round(milli / 1000) or nil
end

local function sample()
  if paths == nil then
    discover()
  end
  local fresh = { fans = {} }
  for _, fan in ipairs(paths.fans) do
    table.insert(fresh.fans, { label = fan.label, rpm = tonumber(read(fan.path)) })
  end
  fresh.cpuTemp = readTempC(paths.cpuTemp)
  fresh.gpuTemp = readTempC(paths.gpuTemp)
  fresh.ssdTemp = readTempC(paths.ssdTemp)
  if paths.gpu ~= nil then
    fresh.gpu = read(paths.gpu)
  end
  fresh.pluggedIn = power.pluggedIn(noctalia)
  if paths.battery ~= nil then
    fresh.capacity = tonumber(read(`{paths.battery}/capacity`))
    fresh.status = read(`{paths.battery}/status`)
  end
  live = fresh
end

-- Building blocks ---------------------------------------------------------

local function sectionTitle(key)
  return ui.label({ text = tr(key), fontWeight = "bold", fontSize = 13 })
end

local function caption(text)
  return ui.label({ text = text, color = "on_surface_variant", fontSize = 11, maxLines = 2 })
end

local function card(children)
  return ui.column({ gap = 8, padding = 12, radius = 8, fill = "surface_container/0.35" }, children)
end

local function settingRow(label, control)
  return ui.row({ gap = 10, align = "center" }, {
    ui.label({ text = label, fontSize = 13, flexGrow = 1 }),
    control,
  })
end

local function segmented(options, current, onPick, enabled)
  local buttons = {}
  for _, option in ipairs(options) do
    table.insert(buttons, ui.button({
      key = tostring(option.value),
      text = option.text,
      glyph = option.glyph,
      selected = option.value == current,
      enabled = enabled ~= false,
      controlSize = option.size or "md",
      flexGrow = 1,
      onClick = function()
        if option.value ~= current then
          onPick(option.value)
        end
      end,
    }))
  end
  return ui.row({ gap = 6 }, buttons)
end

-- Sections ----------------------------------------------------------------

local function header()
  if product == nil then
    product = read("/sys/class/dmi/id/product_family") or read("/sys/class/dmi/id/product_name") or "ASUS"
  end
  local parts = {}
  if live.pluggedIn ~= nil then
    table.insert(parts, tr(live.pluggedIn and "power.plugged_in" or "power.battery"))
  end
  if live.capacity ~= nil then
    table.insert(parts, `{live.capacity}%`)
  end
  local a = snapshot.asusd
  local limited = (a ~= nil and a.chargeLimit ~= nil and a.chargeLimit < 100)
    or (snapshot.charge ~= nil and snapshot.charge.enabled)
  if live.pluggedIn and live.status == "Not charging" and limited then
    table.insert(parts, tr("power.held"))
  elseif live.status == "Charging" then
    table.insert(parts, tr("power.charging"))
  end

  local titles = { ui.label({ text = product, fontWeight = "bold", fontSize = 14, maxLines = 1 }) }
  if #parts > 0 then
    table.insert(titles, caption(table.concat(parts, " · ")))
  end
  return ui.row({ gap = 10, align = "center" }, {
    ui.glyph({ name = "device-laptop", size = 22, color = "primary" }),
    ui.column({ gap = 2, flexGrow = 1 }, titles),
    ui.button({
      glyph = "settings",
      variant = "ghost",
      tooltip = tr("panel.settings"),
      onClick = function()
        noctalia.openSettings()
      end,
    }),
  })
end

local function profileSelect(choices, current, onPick)
  local names, values, selected = {}, {}, 0
  for i, p in ipairs(model.availableProfiles(choices)) do
    table.insert(names, tr(p.key))
    table.insert(values, p.value)
    if p.value == current then
      selected = i - 1
    end
  end
  return ui.select({
    options = names,
    selectedIndex = selected,
    controlSize = "sm",
    width = 148,
    onChange = function(index)
      local v = values[(tonumber(index) or 0) + 1]
      if v ~= nil and v ~= current then
        onPick(v)
      end
    end,
  })
end

local function performanceSection(a)
  local options = {}
  for _, p in ipairs(model.availableProfiles(a.profileChoices)) do
    table.insert(options, { value = p.value, text = tr(p.key), glyph = p.glyph })
  end
  local children = {
    sectionTitle("section.performance"),
    segmented(options, a.profile, function(value)
      request("profile", value)
    end),
  }

  local showTuning = noctalia.getConfig("show_power_tuning") ~= false
  local hasTuning = a.changeOnAc ~= nil or a.changeOnBattery ~= nil or a.linkedEpp ~= nil
  if showTuning and hasTuning then
    table.insert(children, ui.separator({ spacing = 2 }))
    if a.changeOnAc ~= nil then
      table.insert(children, settingRow(tr("performance.auto_ac"), ui.toggle({
        key = `auto-ac:{snapshot.failures or 0}`,
        checked = a.changeOnAc == true,
        onChange = function(value)
          request("changeOnAc", value == "true")
        end,
      })))
      if a.changeOnAc == true and a.profileOnAc ~= nil then
        table.insert(children, settingRow(tr("performance.ac_default"),
          profileSelect(a.profileChoices, a.profileOnAc, function(value)
            request("profileOnAc", value)
          end)
        ))
      end
    end
    if a.changeOnBattery ~= nil then
      table.insert(children, settingRow(tr("performance.auto_battery"), ui.toggle({
        key = `auto-bat:{snapshot.failures or 0}`,
        checked = a.changeOnBattery == true,
        onChange = function(value)
          request("changeOnBattery", value == "true")
        end,
      })))
      if a.changeOnBattery == true and a.profileOnBattery ~= nil then
        table.insert(children, settingRow(tr("performance.battery_default"),
          profileSelect(a.profileChoices, a.profileOnBattery, function(value)
            request("profileOnBattery", value)
          end)
        ))
      end
    end
    if a.linkedEpp ~= nil then
      table.insert(children, settingRow(tr("performance.link_epp"), ui.toggle({
        key = `linked-epp:{snapshot.failures or 0}`,
        checked = a.linkedEpp == true,
        onChange = function(value)
          request("linkedEpp", value == "true")
        end,
      })))
    end
  else
    local onBattery, onAc = model.profile(a.profileOnBattery), model.profile(a.profileOnAc)
    if onBattery ~= nil and onAc ~= nil then
      table.insert(children, caption(tr("performance.defaults", { battery = tr(onBattery.key), ac = tr(onAc.key) })))
    end
  end

  return card(children)
end

local function gpuStatusLine()
  local key, colour = nil, "on_surface_variant"
  if live.gpu == "suspended" then
    key = "gpu.asleep"
  elseif live.gpu == "active" or live.gpu == "resuming" then
    key, colour = "gpu.awake", "primary"
  end
  if key == nil then
    return nil
  end
  return ui.row({ gap = 8, align = "center" }, {
    ui.box({ width = 8, height = 8, radius = 4, fill = colour }),
    ui.label({ text = tr(key, { vendor = paths ~= nil and paths.gpuName or "" }), fontSize = 12, color = "on_surface_variant" }),
  })
end

local function graphicsSection(s)
  local gpu = s.gpu
  local fw = s.asusd ~= nil and s.asusd.gpuFirmware or nil
  if gpu == nil and fw == nil then
    return nil
  end

  local children = { sectionTitle("section.graphics") }
  if gpu ~= nil then
    local supported = {}
    for _, v in ipairs(gpu.supported or {}) do
      supported[v] = true
    end
    local options = {}
    for _, g in ipairs(model.GPU_MODES) do
      if supported[g.value] then
        table.insert(options, { value = g.value, text = tr(g.key), glyph = g.glyph })
      end
    end
    if #options >= 2 then
      table.insert(children, segmented(options, gpu.mode, function(value)
        request("gpuMode", value)
      end))
    else
      local current = model.gpuMode(gpu.mode)
      table.insert(children, settingRow(tr("gpu.mode"), ui.label({
        text = tr(current ~= nil and current.key or "gpu.other"), fontSize = 13, fontWeight = "medium",
      })))
    end

    local pending = model.gpuMode(gpu.pending)
    if gpu.action ~= nil and gpu.action ~= model.GPU_ACTION_NONE and pending ~= nil then
      local reboot = gpu.action == model.GPU_ACTION_REBOOT
      table.insert(children, ui.row({ gap = 8, align = "center", padding = 10, radius = 8, fill = "primary/0.12" }, {
        ui.glyph({ name = reboot and "refresh" or "logout", size = 16, color = "primary" }),
        ui.label({
          text = tr(reboot and "gpu.pending_reboot" or "gpu.pending_logout", { mode = tr(pending.key) }),
          fontSize = 12,
          flexGrow = 1,
          maxLines = 2,
        }),
        ui.button({
          text = tr(reboot and "gpu.restart" or "gpu.log_out"),
          variant = "primary",
          controlSize = "sm",
          onClick = function()
            noctalia.runAsync({ "noctalia", "msg", "panel-toggle", "session" })
          end,
        }),
        ui.button({
          text = tr("gpu.cancel"),
          variant = "ghost",
          controlSize = "sm",
          onClick = function()
            request("gpuMode", gpu.mode)
          end,
        }),
      }))
    end
  else
    local key = fw.muxDiscrete and "gpu.ultimate" or (fw.dgpuDisabled and "gpu.eco" or "gpu.standard")
    table.insert(children, settingRow(tr("gpu.mode"), ui.label({ text = tr(key), fontSize = 13, fontWeight = "medium" })))
  end

  local status = gpuStatusLine()
  if status ~= nil then
    table.insert(children, status)
  end
  return card(children)
end

local function batterySection(a, charge)
  -- Primary: asusd ChargeControlEndThreshold (20-100%, works reliably on generic ASUS laptops).
  if a.chargeLimit ~= nil then
    local limit = a.chargeLimit
    local presetOptions = {}
    for _, pct in ipairs(model.CHARGE_PRESETS) do
      table.insert(presetOptions, {
        value = pct,
        text = pct == 100 and tr("battery.max_limit") or tr("battery.limit_value", { percent = pct }),
        size = "sm",
      })
    end
    local children = {
      sectionTitle("section.battery"),
      settingRow(tr("battery.current_limit"), ui.row({ gap = 6, align = "center" }, {
        ui.button({
          key = "limit-down",
          glyph = "minus",
          variant = "outline",
          controlSize = "sm",
          enabled = limit > model.CHARGE_MIN,
          onClick = function()
            request("chargeLimitValue", math.max(model.CHARGE_MIN, limit - model.CHARGE_STEP))
          end,
        }),
        ui.label({
          text = tr("battery.limit_value", { percent = limit }),
          fontSize = 13,
          fontWeight = "bold",
        }),
        ui.button({
          key = "limit-up",
          glyph = "plus",
          variant = "outline",
          controlSize = "sm",
          enabled = limit < model.CHARGE_MAX,
          onClick = function()
            request("chargeLimitValue", math.min(model.CHARGE_MAX, limit + model.CHARGE_STEP))
          end,
        }),
      })),
      segmented(presetOptions, limit, function(value)
        request("chargeLimitValue", value)
      end),
    }
    if limit < 100 then
      table.insert(children, ui.button({
        text = tr("battery.full_once"),
        glyph = "battery-charging",
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          request("fullCharge")
        end,
      }))
    end
    return card(children)
  end

  -- Fallback: UPower EnableChargeThreshold toggle.
  if charge == nil then
    return nil
  end
  return card({
    sectionTitle("section.battery"),
    settingRow(tr("battery.limit", { percent = charge.limit or 80 }), ui.toggle({
      key = `charge-limit:{snapshot.failures or 0}`,
      checked = charge.enabled,
      onChange = function(value)
        request("chargeLimit", value == "true")
      end,
    })),
  })
end

local function displaySection(a)
  if a.overdrive == nil and a.bootSound == nil then
    return nil
  end
  local children = { sectionTitle("section.display") }
  if a.overdrive ~= nil then
    table.insert(children, settingRow(tr("display.overdrive"), ui.toggle({
      key = `overdrive:{snapshot.failures or 0}`,
      checked = a.overdrive == 1,
      onChange = function(value)
        request("overdrive", value == "true")
      end,
    })))
  end
  if a.bootSound ~= nil then
    table.insert(children, settingRow(tr("display.boot_sound"), ui.toggle({
      key = `boot-sound:{snapshot.failures or 0}`,
      checked = a.bootSound == 1,
      onChange = function(value)
        request("bootSound", value == "true")
      end,
    })))
  end
  return card(children)
end

local function auraRows(aura, prefs)
  local rows = {}

  local levels = {}
  for _, v in ipairs(aura.brightnessChoices) do
    local key = model.kbdLevelLabel(v, 3)
    if key ~= nil then
      table.insert(levels, { value = v, text = tr(key), size = "sm" })
    end
  end
  if #levels > 0 then
    table.insert(rows, ui.label({ text = tr("lighting.keyboard"), fontSize = 13 }))
    table.insert(rows, segmented(levels, aura.brightness, function(value)
      request("keyboardBrightness", value)
    end))
  end

  local colour = noctalia.getConfig("rgb_keyboard") == true
  local modeNames, modeValues, selected = {}, {}, nil
  for _, v in ipairs(model.auraModes(aura.modes, colour)) do
    table.insert(modeNames, tr(model.AURA_MODES[v]))
    table.insert(modeValues, v)
    if v == aura.mode then
      selected = #modeValues - 1
    end
  end
  if selected == nil and aura.mode ~= nil then
    table.insert(modeNames, 1, tr(model.AURA_MODES[aura.mode] or model.AURA_OTHER))
    table.insert(modeValues, 1, aura.mode)
    selected = 0
  end
  selected = selected or 0
  if #modeValues > 1 then
    table.insert(rows, settingRow(tr("lighting.effect"), ui.select({
      options = modeNames,
      selectedIndex = selected,
      controlSize = "sm",
      width = 170,
      onChange = function(index)
        local v = modeValues[(tonumber(index) or 0) + 1]
        if v ~= nil and v ~= aura.mode then
          request("keyboardMode", v)
        end
      end,
    })))
  end

  if colour and (aura.mode == 0 or aura.mode == 1 or aura.mode == 10) then
    table.insert(rows, settingRow(tr("lighting.follow_theme"), ui.toggle({
      checked = prefs.followTheme == true,
      onChange = function(value)
        request("followTheme", value == "true")
      end,
    })))
    if prefs.followTheme ~= true then
      local current = type(aura.data) == "table" and type(aura.data[3]) == "table"
          and model.hex(aura.data[3][1], aura.data[3][2], aura.data[3][3])
        or (prefs.colour or "#ffffff")
      table.insert(rows, ui.row({
        gap = 10,
        align = "center",
        onClick = function()
          noctalia.openColorPicker(current, function(picked)
            if picked ~= nil then
              request("keyboardColour", picked)
            end
          end)
        end,
      }, {
        ui.label({ text = tr("lighting.colour"), fontSize = 13, flexGrow = 1 }),
        ui.box({ width = 22, height = 22, radius = 11, fill = current, border = "outline_variant", borderWidth = 1 }),
      }))
    end
  end
  return rows
end

local function upowerKbdRows(kbd)
  local rows = { ui.label({ text = tr("lighting.keyboard_upower"), fontSize = 13 }) }
  if kbd.maxBrightness <= 3 then
    local levels = {}
    for v = 0, kbd.maxBrightness do
      local key = model.kbdLevelLabel(v, kbd.maxBrightness)
      table.insert(levels, { value = v, text = key ~= nil and tr(key) or tostring(v), size = "sm" })
    end
    table.insert(rows, segmented(levels, kbd.brightness, function(value)
      request("keyboardBrightness", value)
    end))
  else
    table.insert(rows, ui.row({ gap = 6, align = "center" }, {
      ui.button({
        key = "kbd-down",
        glyph = "minus",
        variant = "outline",
        controlSize = "sm",
        enabled = kbd.brightness > 0,
        onClick = function()
          request("keyboardBrightness", kbd.brightness - 1)
        end,
      }),
      ui.label({ text = `{kbd.brightness}/{kbd.maxBrightness}`, fontSize = 13, fontWeight = "bold" }),
      ui.button({
        key = "kbd-up",
        glyph = "plus",
        variant = "outline",
        controlSize = "sm",
        enabled = kbd.brightness < kbd.maxBrightness,
        onClick = function()
          request("keyboardBrightness", kbd.brightness + 1)
        end,
      }),
    }))
  end
  return rows
end

local function lightingSection(a, kbd, prefs)
  if a.aura == nil and kbd == nil and a.slash == nil then
    return nil
  end
  local children = { sectionTitle("section.lighting") }
  if a.aura ~= nil then
    for _, row in ipairs(auraRows(a.aura, prefs)) do
      table.insert(children, row)
    end
  elseif kbd ~= nil then
    for _, row in ipairs(upowerKbdRows(kbd)) do
      table.insert(children, row)
    end
  end
  if a.slash ~= nil then
    if a.aura ~= nil or kbd ~= nil then
      table.insert(children, ui.separator({ spacing = 4 }))
    end
    table.insert(children, settingRow(tr("lighting.slash"), ui.toggle({
      key = `slash:{snapshot.failures or 0}`,
      checked = a.slash.enabled == true,
      onChange = function(value)
        request("slash", value == "true")
      end,
    })))
    if a.slash.enabled == true then
      local names, values, selected = {}, {}, 0
      for i, m in ipairs(model.SLASH_MODES) do
        table.insert(names, m.name)
        table.insert(values, m.value)
        if m.value == a.slash.mode then
          selected = i - 1
        end
      end
      table.insert(children, settingRow(tr("lighting.animation"), ui.select({
        options = names,
        selectedIndex = selected,
        controlSize = "sm",
        width = 170,
        onChange = function(index)
          local v = values[(tonumber(index) or 0) + 1]
          if v ~= nil and v ~= a.slash.mode then
            request("slashMode", v)
          end
        end,
      })))
    end
  end
  return card(children)
end

local FAN_KEYS = { cpu_fan = "sensors.cpu_fan", gpu_fan = "sensors.gpu_fan", mid_fan = "sensors.mid_fan" }

local function stat(label, value)
  return ui.column({ gap = 2, flexGrow = 1 }, {
    ui.label({ text = label, fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    ui.label({ text = value, fontSize = 13, fontWeight = "medium", maxLines = 1 }),
  })
end

local function sensorsSection()
  local tempStats = {}
  if live.cpuTemp ~= nil then
    table.insert(tempStats, stat(tr(paths ~= nil and paths.cpuTempKey or "sensors.cpu"), `{live.cpuTemp} °C`))
  end
  if live.gpuTemp ~= nil then
    table.insert(tempStats, stat(tr("sensors.gpu"), `{live.gpuTemp} °C`))
  end
  if live.ssdTemp ~= nil then
    table.insert(tempStats, stat(tr("sensors.ssd"), `{live.ssdTemp} °C`))
  end

  local fanStats = {}
  for _, fan in ipairs(live.fans or {}) do
    local key = FAN_KEYS[fan.label]
    local value = fan.rpm ~= nil and (fan.rpm > 0 and tr("sensors.rpm", { rpm = fan.rpm }) or tr("sensors.idle")) or "—"
    table.insert(fanStats, stat(key ~= nil and tr(key) or fan.label, value))
  end

  if #tempStats == 0 and #fanStats == 0 then
    return nil
  end
  local children = { sectionTitle("section.sensors") }
  if #tempStats > 0 then
    table.insert(children, ui.row({ gap = 12 }, tempStats))
  end
  if #fanStats > 0 then
    table.insert(children, ui.row({ gap = 12 }, fanStats))
  end
  return card(children)
end

local function unavailable()
  return card({
    ui.row({ gap = 10, align = "center" }, {
      ui.glyph({ name = "alert-triangle", size = 20, color = "error" }),
      ui.label({ text = snapshot.error or tr("error.no_asusd"), fontSize = 13, flexGrow = 1, maxLines = 3 }),
    }),
    caption(tr("error.hint")),
  })
end

-- Render ------------------------------------------------------------------

local function render()
  if not isOpen then
    return
  end
  local children = { header() }
  local a = snapshot.asusd
  if snapshot.available ~= true or a == nil then
    table.insert(children, unavailable())
  else
    local function add(section)
      if section ~= nil then
        table.insert(children, section)
      end
    end
    add(performanceSection(a))
    add(graphicsSection(snapshot))
    add(batterySection(a, snapshot.charge))
    add(displaySection(a))
    add(lightingSection(a, snapshot.kbd, snapshot.prefs or {}))
    add(sensorsSection())
  end
  local body = {}
  for i = 2, #children do
    table.insert(body, children[i])
  end
  panel.render(ui.column({ flexGrow = 1, gap = 12, padding = 14, align = "stretch" }, {
    children[1],
    ui.scroll({ key = "sections", flexGrow = 1, gap = 12, align = "stretch" }, body),
  }))
end

local function liveSignature()
  local parts = {
    tostring(live.cpuTemp),
    tostring(live.gpuTemp),
    tostring(live.ssdTemp),
    tostring(live.gpu),
    tostring(live.pluggedIn),
    tostring(live.capacity),
    tostring(live.status),
  }
  for _, fan in ipairs(live.fans or {}) do
    table.insert(parts, tostring(fan.rpm ~= nil and math.round(fan.rpm / 50) or nil))
  end
  return table.concat(parts, "|")
end

function onOpen()
  isOpen = true
  sample()
  lastLiveSig = liveSignature()
  render()
end

function onClose()
  isOpen = false
end

function update()
  if not isOpen then
    return
  end
  sample()
  local sig = liveSignature()
  if sig ~= lastLiveSig then
    lastLiveSig = sig
    render()
  end
end

noctalia.state.watch(model.STATE, function(value)
  if type(value) == "table" then
    snapshot = value
    render()
  end
end)

panel.setWantsSecondTicks(true)
noctalia.setUpdateInterval(3600000)
snapshot = noctalia.state.get(model.STATE) or snapshot
