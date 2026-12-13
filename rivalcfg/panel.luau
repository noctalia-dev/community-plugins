--!nonstrict
local statusUi = require("./status.luau")
local colors = require("./colors.luau")
local function themeColor() return colors.source("primary") end
local status = noctalia.state.get("status") or { phase = "loading", devices = {} }
local preferences = noctalia.state.get("preferences") or { selected = "auto", lighting = {} }
local draft = { color = themeColor(), brightness = 100, zone = "all", effect = "static" }
local clickDraft = { mode = "device", color = "primary" }
local draftDevice = nil
local lightingEdited = false
local open = false
local picker = nil
local tab, pollingDraft, pollingDevice = nil, nil, nil
local pendingPower = nil
local dpiDrafts, dpiDevice, dpiSetting = {}, nil, nil
local dpiProfile = nil
local dpiRevision = 0
local render

local function send(request)
  noctalia.state.set("command", request)
end

local function seedClick()
  local id = if status.device then status.device.id else nil
  local saved = if id then (preferences.click or {})[id] else nil
  clickDraft = {
    mode = if saved then saved.mode else noctalia.getConfig("click_lighting") or "device",
    color = if saved then saved.color else noctalia.getConfig("click_color") or "primary",
  }
end

local function dpiValues(draft)
  local values = {}
  for _, stage in draft.stages do
    local x = string.match(stage.x, "^0*(%d+)$") or stage.x
    local y = string.match(stage.y, "^0*(%d+)$") or stage.y
    table.insert(values, if draft.separate and x ~= y then x .. ":" .. y else x)
  end
  return table.concat(values, ",")
end

local function setDpiValues(draft, values, preset)
  draft.stages = {}
  draft.separate = false
  for stage in string.gmatch(values, "[^,]+") do
    local x, y = string.match(stage, "^%s*(%d+)%s*:%s*(%d+)%s*$")
    x = x or string.match(stage, "^%s*(%d+)%s*$") or ""
    y = y or x
    table.insert(draft.stages, { x = x, y = y })
    draft.separate = draft.separate or x ~= y
  end
  draft.preset = math.clamp(preset, 0, math.max(0, #draft.stages - 1))
  draft.original, draft.originalPreset = dpiValues(draft), draft.preset
end

local function dpiDraft(setting, id)
  local bank = (preferences.dpi or {})[id]
  local saved = if type(bank) == "table" then bank[setting.id] else nil
  local value = setting.current or (if type(saved) == "table" then saved else {})
  local values = if type(value.values) == "string" and string.find(value.values, "%d") then value.values else setting.default
  local preset = if type(value.preset) == "number" then math.floor(value.preset) else 0
  local draft = { readback = setting.readback }
  setDpiValues(draft, values or "", preset)
  return draft
end

local function seedDpi(force)
  local id = if status.device then status.device.id else nil
  local ids = {}
  for _, setting in status.dpi or {} do table.insert(ids, setting.id) end
  local profile = table.concat(ids, ",")
  if id == dpiDevice and profile == dpiProfile and not force then
    for _, setting in status.dpi or {} do
      local draft = dpiDrafts[setting.id]
      local current = setting.current
      if draft and current and not draft.edited
          and (draft.original ~= current.values or draft.preset ~= current.preset) then
        setDpiValues(draft, current.values, current.preset)
        dpiRevision += 1
      end
    end
    return
  end
  local previous = if id == dpiDevice then dpiSetting else nil
  dpiProfile = profile
  dpiDevice, dpiSetting = id, nil
  dpiDrafts = {}
  dpiRevision += 1 -- ui.input seeds text only once; a new identity resets it.
  for _, setting in status.dpi or {} do
    dpiDrafts[setting.id] = dpiDraft(setting, id)
    if not dpiSetting then dpiSetting = setting.id end
  end
  if previous and dpiDrafts[previous] then dpiSetting = previous end
end

local function changeDpi(draft)
  draft.edited = draft.original ~= dpiValues(draft) or draft.originalPreset ~= draft.preset
  if not draft.edited then seedDpi(false) end
  noctalia.state.set("dpi_operation", nil)
  render()
end

local function applyDpi(draft)
  send({
    action = "dpi", device = status.device.id, setting = dpiSetting, values = dpiValues(draft), preset = draft.preset,
    expected_values = if draft.readback then draft.original else nil,
    expected_preset = if draft.readback then draft.originalPreset else nil,
  })
end

local function seedDraft(force)
  local id = if status.device then status.device.id else nil
  if id == draftDevice and not force then return end
  local deviceChanged = draftDevice ~= id
  draftDevice = id
  lightingEdited = false
  local saved = if id then (preferences.lighting or {})[id] else nil
  local source = if type(saved) == "table" then saved.source_color else nil
  if not source and (not saved or not saved.color or string.lower(saved.color) == string.lower(themeColor())) then source = colors.source("primary") end
  draft = {
    color = if type(saved) == "table" and type(saved.color) == "string" then saved.color else themeColor(),
    source_color = source,
    brightness = if type(saved) == "table" and type(saved.brightness) == "number" then saved.brightness else 100,
    zone = if type(saved) == "table" and type(saved.zone) == "string" then saved.zone else "all",
    effect = if type(saved) == "table" and type(saved.effect) == "string" then saved.effect else "static",
  }
  if deviceChanged then seedClick(); pendingPower = nil end
end

local function clearResult()
  noctalia.state.set("operation", nil)
end

local function changeLighting()
  lightingEdited = true
  clearResult()
  render()
end

local function apply()
  if not status.device then return end
  picker = nil
  send({ action = "apply", device = status.device.id, color = draft.color, source_color = draft.source_color, brightness = draft.brightness, zone = draft.zone, effect = draft.effect })
end

local function applyClick()
  if status.device then send({ action = "set_click", device = status.device.id, mode = clickDraft.mode, color = clickDraft.color }) end
end

local function themeSwatches()
  local result = {}
  for _, role in { "primary", "secondary", "tertiary", "error", "on_surface" } do
    local color = noctalia.getColor(role)
    if color then table.insert(result, color) end
  end
  return result
end

local function heading(text)
  return ui.label({ text = text, fontSize = 13, fontWeight = "semibold", color = "on_surface" })
end

local function muted(text)
  return ui.label({ text = text, fontSize = 12, color = "on_surface/0.6", maxLines = 3 })
end

local function options(items, selected, first, labels)
  local names = if first then { first } else {}
  local ids = if first then { "all" } else {}
  local index = 0
  for _, item in items do
    table.insert(names, if labels and labels[item.id] then noctalia.tr(labels[item.id]) else item.label)
    table.insert(ids, item.id)
    if item.id == selected then index = #names - 1 end
  end
  return names, ids, index
end

local function feedback(result, key)
  if not key then return nil end
  return ui.label({
    text = noctalia.tr(key), fontSize = 12, maxLines = 3,
    color = if result.phase == "error" then "error" else "on_surface/0.75",
  })
end

local function field(label, control)
  return ui.column({ gap = 5, flexGrow = 1 }, { muted(noctalia.tr(label)), control })
end

local function devicePortrait(device)
  if not device then
    return ui.column({ padding = 9, radius = 11, fill = "primary/0.13" }, {
      ui.glyph({ name = "mouse-off", size = 22, color = "primary" }),
    })
  end
  local name = statusUi.name(device)
  local style = "classic"
  if string.match(name, "^Aerox") then
    local finishes = { ghost = "aerox-ghost", magenta = "aerox-magenta", fortnite = "aerox-violet" }
    style = finishes[device.color_variant] or "aerox"
  elseif string.match(name, "^Prime") then style = "prime"
  elseif string.match(name, "^Rival") then style = "rival"
  elseif string.match(name, "^Kinzu") or string.match(name, "^Kana") then style = "compact" end
  return ui.column({ padding = 2, radius = 11, fill = "primary/0.13" }, {
    ui.image({ key = "mouse-image", path = noctalia.pluginDir() .. "/portraits/" .. style .. ".png",
      width = 42, height = 50, fit = "contain" }),
  })
end

local function renderDpi(device, ready, body, footer)
  local settings = status.dpi or {}
  local setting
  for _, item in settings do
    if item.id == dpiSetting then setting = item; break end
  end
  local draft = dpiDrafts[dpiSetting]
  if not setting or not draft then
    table.insert(body, muted(noctalia.tr("ui.dpi_unsupported")))
    return
  end

  if #settings > 1 then
    local names, ids, index = options(settings, dpiSetting)
    table.insert(body, field("ui.dpi_bank", ui.select({ key = "dpi-setting", options = names, selectedIndex = index, enabled = ready, onChange = function(value)
      dpiSetting = ids[(tonumber(value) or -1) + 1] or dpiSetting
      noctalia.state.set("dpi_operation", nil); render()
    end })))
  end

  if setting.readback and not setting.current and not draft.edited then
    table.insert(body, muted(noctalia.tr("errors.dpi_read")))
    return
  end
  local current = setting.current
  local stale = draft.edited and current and (draft.original ~= current.values or draft.originalPreset ~= current.preset)
  local editable = ready and (not setting.readback or current ~= nil)
  local choices = setting.choices or {}
  local sliderLimit = math.min(8000, setting.max)
  local sliderMax = setting.min + math.floor((sliderLimit - setting.min) / setting.step) * setting.step
  if sliderMax <= setting.min then sliderMax = setting.max end
  local bounds = if #choices > 0 then nil else noctalia.tr("ui.dpi_range", { min = setting.min, max = setting.max, step = setting.step })
  local toolbar = { if bounds then muted(bounds) else heading(noctalia.tr("ui.dpi")) }
  if setting.xy then
    table.insert(toolbar, ui.row({ gap = 7, align = "center" }, {
      muted(noctalia.tr("ui.dpi_separate_axes")),
      ui.toggle({ key = "dpi-separate", checked = draft.separate, enabled = editable, onChange = function(value)
        draft.separate = value == "true"
        changeDpi(draft)
      end }),
    }))
  end
  table.insert(body, ui.row({ gap = 8, align = "center", justify = "space_between" }, toolbar))

  local function axisControl(stage, axis, index)
    local key = `dpi-{axis}-{device.id}-{dpiSetting}-{index}-{dpiRevision}`
    local label = if draft.separate then (if axis == "x" then "ui.dpi_x" else "ui.dpi_y") else "ui.dpi"
    if #choices > 0 then
      local labels = {}
      for _, choice in choices do table.insert(labels, tostring(choice)) end
      return ui.select({ key = key, options = labels, selectedIndex = (table.find(choices, tonumber(stage[axis])) or 1) - 1,
        controlSize = "sm", enabled = editable, onChange = function(value)
          local choice = choices[(tonumber(value) or -1) + 1]
          if choice then stage[axis] = tostring(choice); changeDpi(draft) end
        end })
    end

    local function update(value)
      stage[axis] = value
      if axis == "x" and not draft.separate then stage.y = value end
      changeDpi(draft)
    end
    local revisionKey = axis .. "Revision"
    local exactKey = `dpi-{axis}-{device.id}-{dpiSetting}-{stage[revisionKey] or 0}-{index}-{dpiRevision}`
    local row = {}
    if draft.separate then
      table.insert(row, ui.label({ text = string.upper(axis), width = 13, fontSize = 12, color = "on_surface/0.75" }))
    end
    table.insert(row, ui.slider({
      key = "slider-" .. key, flexGrow = 1, controlSize = "sm", enabled = editable,
      min = setting.min, max = sliderMax, step = setting.step,
      value = math.clamp(tonumber(stage[axis]) or setting.min, setting.min, sliderMax),
      onChange = function(value)
        local number = tonumber(value)
        if not number then return end
        local snapped = setting.min + math.round((number - setting.min) / setting.step) * setting.step
        local text = tostring(math.clamp(snapped, setting.min, sliderMax))
        if text == stage[axis] then return end
        stage[revisionKey] = (stage[revisionKey] or 0) + 1
        update(text)
      end,
    }))
    table.insert(row, ui.input({ key = exactKey, value = stage[axis], placeholder = noctalia.tr(label),
      width = 67, controlSize = "sm", enabled = editable, onChange = update }))
    return ui.row({ gap = 8, align = "center" }, row)
  end

  if setting.multi then
    local labels = { ui.label({ text = noctalia.tr("ui.dpi_active"), width = 53, fontSize = 11, color = "on_surface/0.65" }) }
    table.insert(labels, ui.label({ text = noctalia.tr("ui.dpi"), fontSize = 11, color = "on_surface/0.65", flexGrow = 1 }))
    table.insert(labels, ui.spacer({ width = 32 }))
    table.insert(body, ui.row({ gap = 8, align = "center", paddingH = 8 }, labels))
  end

  local function legal(text)
    local value = if string.match(text, "^%d+$") then tonumber(text) else nil
    if not value then return false end
    if #choices > 0 then return table.find(choices, value) ~= nil end
    return value >= setting.min and value <= setting.max and (value - setting.min) % setting.step == 0
  end

  local valid = #draft.stages > 0 and #draft.stages <= setting.max_presets
  for index, stage in draft.stages do
    valid = valid and legal(stage.x) and (not draft.separate or legal(stage.y))
    local active = index == draft.preset + 1
    local controls = {}
    if setting.multi then
      table.insert(controls, ui.button({ key = "dpi-active-" .. index, text = tostring(index), width = 53,
        glyph = if active then "check" else nil, selected = active, tooltip = noctalia.tr("ui.dpi_activate", { index = index }),
        variant = if active then "secondary" else "ghost", controlSize = "sm", enabled = editable, onClick = function()
          draft.preset = index - 1; changeDpi(draft)
        end }))
    end
    local axes = { axisControl(stage, "x", index) }
    if draft.separate then table.insert(axes, axisControl(stage, "y", index)) end
    table.insert(controls, ui.column({ gap = 4, flexGrow = 1 }, axes))
    if setting.multi then
      table.insert(controls, ui.button({ key = "dpi-remove-" .. index, glyph = "x", width = 32,
        variant = "ghost", controlSize = "sm", enabled = editable and #draft.stages > 1,
        tooltip = noctalia.tr("ui.dpi_remove", { index = index }), onClick = function()
          table.remove(draft.stages, index)
          if draft.preset >= index then draft.preset -= 1 end
          draft.preset = math.min(draft.preset, #draft.stages - 1)
          dpiRevision += 1
          changeDpi(draft)
        end }))
    end
    table.insert(body, ui.row({ gap = 8, align = "center", padding = 8, radius = 10,
      fill = if setting.multi and active then "primary/0.10" else "on_surface/0.04" }, controls))
  end

  if setting.multi then
    table.insert(body, ui.row({ align = "center", justify = "space_between" }, {
      ui.button({ key = "dpi-add", glyph = "plus", text = noctalia.tr("ui.dpi_add"), variant = "ghost", controlSize = "sm",
        enabled = editable and #draft.stages < setting.max_presets, onClick = function()
          local last = draft.stages[#draft.stages] or { x = tostring(setting.min), y = tostring(setting.min) }
          table.insert(draft.stages, { x = last.x, y = last.y })
          changeDpi(draft)
        end }),
      muted(noctalia.tr("ui.dpi_count", { count = #draft.stages, max = setting.max_presets })),
    }))
  end

  local result = noctalia.state.get("dpi_operation") or {}
  local ownResult = result.device == device.id and result.setting == setting.id
  local message
  if stale then message = "errors.dpi_changed"
  elseif ownResult and result.phase == "error" then message = result.error_key
  elseif ownResult and result.phase == "success" then message = result.warning_key or "ui.dpi_applied"
  elseif setting.readback and not setting.current then message = "errors.dpi_read"
  elseif draft.edited and not valid then message = "errors.invalid_dpi"
  elseif not setting.readback and not draft.edited then
    local saved = ((preferences.dpi or {})[device.id] or {})[dpiSetting]
    message = if saved then "ui.dpi_last_applied" else "ui.dpi_defaults"
  end
  table.insert(footer, ui.row({ gap = 8 }, {
    ui.button({ key = "dpi-revert", text = noctalia.tr("ui.revert"), variant = "ghost",
      enabled = editable and draft.edited == true, onClick = function()
        dpiDrafts[setting.id] = dpiDraft(setting, device.id)
        dpiRevision += 1
        noctalia.state.set("dpi_operation", nil)
      end }),
    ui.button({ key = "dpi-apply", text = noctalia.tr(if ownResult and result.phase == "applying" then "ui.applying" else "ui.dpi_apply"),
      glyph = "check", variant = "primary", flexGrow = 1, enabled = editable and valid and draft.edited == true and not stale, onClick = function() applyDpi(draft) end }),
  }))
  if message then table.insert(footer, feedback(result, message)) end
  local rowHeight = if draft.separate then 92 else 54
  local toolbarHeight = 32 + (if setting.multi then 64 else 0) + (if #settings > 1 then 65 else 0)
  return math.min(390, toolbarHeight + rowHeight * #draft.stages)
end

local function renderPolling(device, ready, body, footer)
  local rates = status.polling_rates or {}
  if #rates == 0 then
    table.insert(body, muted(noctalia.tr("ui.polling_unsupported")))
    return
  end
  local current = status.polling_rate_hz
  local live = status.polling_readback ~= false
  local remembered = (preferences.polling or {})[device.id]
  local displayed = if live then current else if table.find(rates, remembered) then remembered else nil
  local editable = ready and (not live or current ~= nil)
  local result = noctalia.state.get("polling_operation") or {}
  table.insert(body, ui.row({ align = "center", justify = "space_between" }, {
    heading(noctalia.tr(if live then "ui.polling_current" else "ui.polling_last")),
    ui.label({ text = if displayed then noctalia.tr("status.polling_rate", { rate = displayed }) else "—", color = "primary", fontSize = 16, fontWeight = "semibold" }),
  }))
  local buttons = {}
  local perRow = if #rates == 4 then 2 else 3
  for _, rate in rates do
    local selected = rate == (pollingDraft or displayed)
    table.insert(buttons, ui.button({ key = "polling-" .. rate, flexGrow = 1, selected = selected,
      text = noctalia.tr("status.polling_rate", { rate = rate }), variant = if selected then "secondary" else "outline",
      enabled = editable, onClick = function()
        pollingDraft = rate
        noctalia.state.set("polling_operation", nil); render()
      end }))
    if #buttons == perRow or rate == rates[#rates] then
      table.insert(body, ui.row({ gap = 8 }, buttons))
      buttons = {}
    end
  end
  table.insert(footer, ui.button({ key = "polling-apply", glyph = "check", variant = "primary",
    text = noctalia.tr(if result.phase == "applying" then "ui.applying" else "ui.polling_apply"),
    enabled = editable and pollingDraft ~= nil and pollingDraft ~= current and table.find(rates, pollingDraft) ~= nil,
    onClick = function() send({ action = "polling", device = device.id, rate = pollingDraft }) end }))
  local message = if result.device == device.id then result.message_key else nil
  if not message then
    if not live then message = "ui.polling_write_only"
    elseif not current then message = "errors.polling_read" end
  end
  if message then table.insert(footer, feedback(result, message)) end
end

render = function()
  if not open then return end
  local busy = noctalia.state.get("busy") == true
  local operation = noctalia.state.get("operation") or {}
  local battery = status.battery or {}
  local device = status.device
  local zones = status.zones or {}
  local effects = status.effects or {}
  local ready = device ~= nil and (status.phase == "connected" or status.phase == "unavailable") and not busy
  local low = statusUi.low(battery)
  local accent = if low then "error" else "primary"
  local footer = {}
  local children = {
    ui.row({ gap = 10, align = "center" }, {
      devicePortrait(device),
      ui.column({ gap = 2, flexGrow = 1 }, {
        ui.label({ text = if device then statusUi.name(device) else noctalia.tr("title"), fontSize = 16, fontWeight = "semibold", maxLines = 2 }),
        muted(if device and device.connection ~= "unknown" then (
          noctalia.tr("connection." .. device.connection) .. (if status.polling_rate_hz then " · " .. noctalia.tr("status.polling_rate", { rate = status.polling_rate_hz }) else "")
        ) else statusUi.text(status)),
      }),
      ui.button({ glyph = "refresh", variant = "ghost", controlSize = "sm", tooltip = noctalia.tr("ui.refresh"), enabled = not busy,
        onClick = function() send({ action = "refresh" }) end }),
      ui.button({ glyph = "settings", variant = "ghost", controlSize = "sm", tooltip = noctalia.tr("ui.settings"), onClick = function() noctalia.openSettings() end }),
    }),
  }
  local devices = status.devices or {}
  if #devices > 1 or preferences.selected ~= "auto" then
    local deviceNames = { noctalia.tr("ui.automatic") }
    local deviceIds = { "auto" }
    local index = 0
    for _, item in devices do
      local label = statusUi.name(item)
      if item.connection == "wired" or item.connection == "wireless" then
        label ..= " · " .. noctalia.tr("connection." .. item.connection)
      end
      table.insert(deviceNames, label)
      table.insert(deviceIds, item.id)
      if item.id == preferences.selected then index = #deviceIds - 1 end
    end
    if preferences.selected ~= "auto" and index == 0 then
      table.insert(deviceNames, preferences.selected .. " · " .. noctalia.tr("status.disconnected"))
      table.insert(deviceIds, preferences.selected)
      index = #deviceIds - 1
    end
    table.insert(children, ui.select({ key = "device", options = deviceNames, selectedIndex = index, enabled = not busy, onChange = function(value)
      local id = deviceIds[(tonumber(value) or -1) + 1]
      if id then send({ action = "select", device = id }) end
    end }))
  end

  if device and battery.supported then
    local meter = {
      ui.glyph({ name = statusUi.glyph(battery), size = 17, color = accent }),
      muted(statusUi.text(status)),
    }
    if battery.level ~= nil then
      table.insert(meter, ui.column({ flexGrow = 1 }, {
        ui.progress({ progress = battery.level / 100, height = 4, fill = accent, track = accent .. "/0.16", radius = 2 }),
      }))
      table.insert(meter, ui.label({ text = `{battery.level}%`, color = accent, fontSize = 13, fontWeight = "semibold" }))
    end
    table.insert(children, ui.row({ gap = 10, align = "center", padding = 10, radius = 10, fill = "on_surface/0.05" }, meter))
  end

  if status.error_key then
    table.insert(children, ui.label({ text = noctalia.tr(status.error_key), fontSize = 13, color = "error", maxLines = 5 }))
    if status.error_detail and status.error_detail ~= "" then table.insert(children, muted(string.sub(status.error_detail, 1, 300))) end
  elseif not device and status.phase ~= "loading" then
    table.insert(children, muted(noctalia.tr("ui.connect_mouse")))
  end

  local navigation, dpiHeight
  local body = {}
  if device then
    if not tab then tab = if #(status.dpi or {}) > 0 then "dpi" else "lighting" end
    if tab == "click" and not status.reactive then tab = "lighting" end
    local tabs = {}
    for _, item in { "dpi", "polling", "lighting", "click" } do
      if item ~= "click" or status.reactive then
        local selected = tab == item
        table.insert(tabs, ui.button({ key = "tab-" .. item, text = noctalia.tr("tabs." .. item), flexGrow = 1,
          tooltip = if item == "lighting" or item == "click" then noctalia.tr("tabs." .. item .. "_tooltip") else nil,
          variant = if selected then "secondary" else "ghost", controlSize = "sm", selected = selected,
          onClick = function() tab = item; picker = nil; render() end }))
      end
    end
    navigation = ui.row({ gap = 4, padding = 4, fill = "on_surface/0.05", radius = 12 }, tabs)
    if tab == "dpi" then dpiHeight = renderDpi(device, ready, body, footer)
    elseif tab == "polling" then renderPolling(device, ready, body, footer) end
  end

  if device and tab == "lighting" and #zones > 0 then
    if picker ~= "main" then
      local savedLighting = (preferences.lighting or {})[device.id] or {}
      local lightsOff = if pendingPower ~= nil then pendingPower else savedLighting.brightness == 0
      table.insert(body, ui.row({ align = "center", justify = "space_between" }, {
        heading(noctalia.tr(if lightsOff then "ui.lighting_off" else "ui.lighting_on")),
        ui.button({ key = "lighting-power", text = noctalia.tr(if lightsOff then "ui.on" else "ui.off"), glyph = if lightsOff then "bulb" else "bulb-off", variant = "ghost", controlSize = "sm", enabled = ready, onClick = function()
          pendingPower = not lightsOff
          send({ action = "toggle_lighting", device = device.id, color = draft.color, source_color = draft.source_color, brightness = draft.brightness, effect = draft.effect })
          render()
        end }),
      }))

      local follow = (preferences.follow or {})[device.id]
      if type(follow) ~= "boolean" then follow = noctalia.getConfig("follow_wallpaper") == true end
      table.insert(body, ui.row({ gap = 12, align = "center", justify = "space_between" }, {
        ui.label({ text = noctalia.tr("ui.follow_wallpaper"), fontSize = 13, flexGrow = 1 }),
        ui.toggle({ key = "follow-wallpaper", checked = follow, enabled = ready, onChange = function(value)
          send({ action = "set_follow", device = device.id, enabled = value == "true" })
        end }),
      }))

    end

    local zoneNames, zoneIds, zoneIndex = options(zones, draft.zone, noctalia.tr("ui.all_zones"))
    local effectNames, effectIds, effectIndex = options(effects, draft.effect, nil, { static = "effects.static", rainbow = "effects.rainbow" })
    -- Aerox's native rainbow is global and manages its own brightness.
    local nativeRainbow = draft.effect == "rainbow" and status.native_rainbow == true
    local selectors = {}
    if #zones > 1 then
      table.insert(selectors, field("ui.zone", ui.select({ key = "zone", options = zoneNames, selectedIndex = zoneIndex, enabled = ready and not nativeRainbow, onChange = function(value)
        draft.zone = zoneIds[(tonumber(value) or -1) + 1] or "all"; changeLighting()
      end })))
    end
    if #effects > 1 then
      table.insert(selectors, field("ui.effect", ui.select({ key = "effect", options = effectNames, selectedIndex = effectIndex, enabled = ready, onChange = function(value)
        draft.effect = effectIds[(tonumber(value) or -1) + 1] or "static"
        if draft.effect == "rainbow" and status.native_rainbow == true then
          draft.zone, draft.brightness, picker = "all", 100, nil
        end
        changeLighting()
      end })))
    end
    if #selectors > 0 then table.insert(body, ui.row({ gap = 8 }, selectors)) end

    local swatches = themeSwatches()
    table.insert(body, ui.row({ gap = 10, align = "center" }, {
      ui.box({ key = "main-color-preview", width = 40, height = 38, radius = 9, fill = draft.color }),
      ui.column({ gap = 3, flexGrow = 1 }, {
        muted(noctalia.tr("ui.color")),
        ui.label({ text = string.upper(draft.color), fontSize = 13 }),
      }),
      ui.button({ key = "edit-color", text = noctalia.tr(if picker == "main" then "ui.done" else "ui.edit"), glyph = "palette", variant = "secondary", controlSize = "sm", enabled = ready and not nativeRainbow, onClick = function()
        picker = if picker == "main" then nil else "main"; render()
      end }),
    }))
    if picker == "main" then
      table.insert(body, ui.colorPicker({ key = "color-" .. device.id, value = draft.source_color or draft.color, inputs = "hex", swatches = swatches, alpha = false, enabled = ready and not nativeRainbow, onChange = function(value)
        draft.source_color = colors.source(value); draft.color = colors.resolve(draft.source_color); changeLighting()
      end }))
    end
    table.insert(body, ui.column({ gap = 8 }, {
      ui.row({ justify = "space_between" }, {
        muted(noctalia.tr("ui.brightness")),
        muted(if nativeRainbow then noctalia.tr("ui.mouse_controlled") else `{draft.brightness}%`),
      }),
      ui.slider({ key = "brightness", min = 0, max = 100, step = 1, value = draft.brightness, enabled = ready and not nativeRainbow, onChange = function(value)
        draft.brightness = math.clamp(math.floor(tonumber(value) or 100), 0, 100); changeLighting()
      end }),
    }))
    local showOperation = operation.scope ~= "click" and (operation.scope ~= "theme" or not lightingEdited)
    table.insert(footer, ui.button({ text = noctalia.tr(if operation.phase == "applying" and showOperation then "ui.applying" else "ui.apply"), glyph = "check", variant = "primary", enabled = ready, onClick = apply }))
    if operation.phase == "success" and operation.device == device.id and showOperation then
      table.insert(footer, muted(noctalia.tr(operation.warning_key or "ui.applied")))
    elseif operation.phase == "error" and operation.scope ~= "click" then
      table.insert(footer, ui.label({ text = noctalia.tr(operation.error_key or "errors.device"), fontSize = 12, color = "error", maxLines = 4 }))
    end
  elseif device and tab == "lighting" and status.phase ~= "loading" then
    table.insert(body, muted(noctalia.tr("ui.no_rgb")))
  end

  if device and tab == "click" and status.reactive then
    local modes = { "device", "off", "match", "custom" }
    local labels = { noctalia.tr("settings.click_device"), noctalia.tr("settings.click_off"), noctalia.tr("settings.click_match"), noctalia.tr("settings.click_custom") }
    local index = (table.find(modes, clickDraft.mode) or 1) - 1
    local clickChildren = {
      field("ui.click_effect", ui.select({ key = "click-mode", options = labels, selectedIndex = index, enabled = ready, onChange = function(value)
        local mode = modes[(tonumber(value) or -1) + 1]
        if not mode then return end
        clickDraft.mode = mode
        if mode ~= "custom" and picker == "click" then picker = nil end
        applyClick(); render()
      end })),
    }
    if clickDraft.mode == "custom" then
      local color = colors.resolve(clickDraft.color)
      table.insert(clickChildren, ui.row({ gap = 10, align = "center" }, {
        ui.box({ key = "click-color-preview", width = 40, height = 38, radius = 9, fill = color }),
        ui.column({ gap = 3, flexGrow = 1 }, {
          muted(noctalia.tr("ui.click_color")),
          ui.label({ text = string.upper(color), fontSize = 13 }),
        }),
        ui.button({ key = "edit-click-color", text = noctalia.tr(if picker == "click" then "ui.done" else "ui.edit"), glyph = "palette", variant = "secondary", controlSize = "sm", enabled = ready, onClick = function()
          picker = if picker == "click" then nil else "click"; render()
        end }),
      }))
      if picker == "click" then
        table.insert(clickChildren, ui.colorPicker({ key = "click-color-" .. device.id, value = colors.source(clickDraft.color), inputs = "hex", swatches = themeSwatches(), alpha = false, enabled = ready,
          onChange = function(value) clickDraft.color = value; render() end,
          onChangeEnd = function(value) clickDraft.color = value; applyClick(); render() end,
        }))
      end
    end
    local message = if operation.scope ~= "click" then "ui.click_hint"
      elseif operation.phase == "success" then operation.warning_key or "ui.click_applied"
      elseif operation.phase == "error" then operation.error_key or "errors.device"
      else "ui.applying"
    table.insert(clickChildren, feedback(operation, message))
    table.insert(body, ui.column({ gap = 10, paddingV = 4 }, clickChildren))
  end

  if navigation then
    table.insert(children, navigation)
    if tab == "dpi" and dpiHeight == 390 then
      table.insert(children, ui.column({ key = "dpi-viewport", height = dpiHeight }, {
        ui.scroll({ key = "dpi-controls", flexGrow = 1, gap = 8 }, body),
      }))
    else
      table.insert(children, ui.column({ key = "controls-" .. tab, gap = 8 }, body))
    end
    if #footer > 0 then table.insert(children, ui.column({ gap = 6 }, footer)) end
  end
  panel.render(ui.column({ padding = 4, gap = 12 }, children))
end

noctalia.state.watch("status", function(value)
  status = value or { phase = "loading", devices = {} }
  local id = if status.device then status.device.id else nil
  if pollingDevice ~= id then pollingDevice, pollingDraft = id, nil end
  if pollingDraft == status.polling_rate_hz then pollingDraft = nil end
  seedDraft(false); seedDpi(false); render()
end)
noctalia.state.watch("preferences", function(value)
  local id = if status.device then status.device.id else nil
  local previous = if id then (preferences.lighting or {})[id] else nil
  local previousClick = if id then (preferences.click or {})[id] else nil
  preferences = value or { selected = "auto", lighting = {} }
  local saved = if id then (preferences.lighting or {})[id] else nil
  local savedClick = if id then (preferences.click or {})[id] else nil
  if not lightingEdited and saved and (not previous or previous.color ~= saved.color or previous.source_color ~= saved.source_color or previous.brightness ~= saved.brightness or previous.zone ~= saved.zone or previous.effect ~= saved.effect) then seedDraft(true) end
  if savedClick and (not previousClick or savedClick.mode ~= previousClick.mode or savedClick.color ~= previousClick.color) then seedClick() end
  render()
end)
noctalia.state.watch("busy", function() render() end)
noctalia.state.watch("polling_operation", function(value)
  if value and value.phase == "success" and value.device == pollingDevice then pollingDraft = nil end
  render()
end)
noctalia.state.watch("dpi_operation", function(value)
  if value and value.phase == "success" and status.device and value.device == status.device.id then
    local draft = dpiDrafts[value.setting]
    if draft then
      local separate = draft.separate
      setDpiValues(draft, value.values, value.preset)
      draft.separate = separate or draft.separate
      draft.edited = false
      dpiRevision += 1
    end
  end
  render()
end)
noctalia.state.watch("operation", function(value)
  if value and value.scope == "power" and value.phase ~= "applying" then pendingPower = nil end
  if value and value.phase == "success" and value.scope ~= "click" and status.device and value.device == status.device.id then
    if value.scope ~= "theme" or not lightingEdited then seedDraft(true) end
  end
  render()
end)

function onOpen()
  open = true
  picker, pendingPower, pollingDraft = nil, nil, nil
  status = noctalia.state.get("status") or status
  preferences = noctalia.state.get("preferences") or preferences
  seedDraft(true)
  seedClick()
  seedDpi(true)
  noctalia.state.set("dpi_operation", nil)
  noctalia.state.set("polling_operation", nil)
  clearResult()
  render()
  send({ action = "refresh" })
end

function onClose() open = false end
function onConfigChanged() seedClick(); render() end
