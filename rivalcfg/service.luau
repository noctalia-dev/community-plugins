--!nonstrict
-- A single service serializes all HID access, including across multiple bar instances.
local colors = require("./colors.luau")
local helper = noctalia.pluginDir() .. "/backend.py"
local data = noctalia.pluginDataDir()
local preferences = { selected = "auto", lighting = {}, resume = {}, click = {}, follow = {}, dpi = {}, polling = {} }
local busy = false
local refreshPending = false
local notified = {}
local status = { phase = "loading", devices = {} }
local refresh
local applyTheme
local following = false
local lastTheme = nil
local lastPoll = nil
local themePending = false
local themeDevice = nil
local lightingConfirmed = false
local reactivePending = false
local reactiveDevice = nil
local appliedReactive = {}
local applyReactive

if data then
  local raw = noctalia.readFile(data .. "/preferences.json")
  local saved = if raw then noctalia.json.decode(raw) else nil
  if type(saved) == "table" then
    if type(saved.selected) == "string" then preferences.selected = saved.selected end
    if type(saved.lighting) == "table" then preferences.lighting = saved.lighting end
    if type(saved.resume) == "table" then preferences.resume = saved.resume end
    if type(saved.click) == "table" then preferences.click = saved.click end
    if type(saved.follow) == "table" then preferences.follow = saved.follow end
    if type(saved.dpi) == "table" then preferences.dpi = saved.dpi end
    if type(saved.polling) == "table" then preferences.polling = saved.polling end
  end
end

local function publishPreferences()
  noctalia.state.set("preferences", preferences)
end

local function persist()
  publishPreferences()
  if not data then return end
  local path = data .. "/preferences.json"
  local ok, err = noctalia.writeFile(path .. ".tmp", noctalia.json.encode(preferences))
  if ok then ok, err = noctalia.renameFile(path .. ".tmp", path) end
  if not ok then noctalia.log("Cannot save mouse preferences: " .. (err or "unknown error")) end
end

local function configureFollow()
  local id = if status.device then status.device.id else nil
  local selected = if id then preferences.follow[id] else nil
  local enabled = if type(selected) == "boolean" then selected else noctalia.getConfig("follow_wallpaper") == true
  if enabled ~= following then lastTheme = nil end
  following = enabled
  if not following then themePending, themeDevice = false, nil end
  noctalia.setUpdateInterval(if following then 1000 else (noctalia.getConfig("poll_interval") or 30) * 1000)
end

local function publish(value)
  local previousDevice = if status.device then status.device.id else nil
  local previousPhase = status.phase
  status = value
  configureFollow()
  noctalia.state.set("status", status)
  local battery = status.battery or {}
  local id = if status.device then status.device.id else nil
  if previousDevice and previousDevice ~= id then appliedReactive[previousDevice] = nil end
  if id and (id ~= previousDevice or (previousPhase == "unavailable" and status.phase == "connected")) then
    lightingConfirmed = false
    appliedReactive[id] = nil
    reactivePending, reactiveDevice = true, id
    if following then themePending, themeDevice = true, id end
  end
  local threshold = noctalia.getConfig("low_battery_threshold") or 20
  if not id or battery.level == nil then return end
  if battery.charging == true or battery.level > threshold + 5 then notified[id] = nil end
  if noctalia.getConfig("notify_low_battery") ~= false and battery.charging ~= true and battery.level <= threshold and not notified[id] then
    notified[id] = true
    noctalia.notify(noctalia.tr("notifications.low_title"), noctalia.tr("notifications.low_body", { name = status.device.name, level = battery.level }))
  end
end

local function setBusy(value)
  busy = value
  noctalia.state.set("busy", value)
end

local function run(action, arguments, callback)
  if not noctalia.commandExists("python3") then
    callback({ ok = false, error = "errors.missing_python" })
    return
  end
  local argv = { "python3", "-B", helper, action, "--rivalcfg", noctalia.getConfig("rivalcfg_path") or "rivalcfg" }
  for _, argument in arguments do table.insert(argv, argument) end
  setBusy(true)
  local function finish(value)
    setBusy(false)
    callback(value)
    if themePending then applyTheme() end
    if not busy and reactivePending then applyReactive() end
    if not busy and refreshPending then
      refreshPending = false
      refresh()
    end
  end
  local started = noctalia.runAsync(argv, function(result)
    local value = noctalia.json.decode(result.stdout or "")
    if result.timedOut then
      value = { ok = false, error = "errors.timeout" }
    elseif type(value) ~= "table" or type(value.ok) ~= "boolean" then
      value = { ok = false, error = "errors.bridge", detail = string.sub(result.stderr or "", 1, 500) }
    end
    finish(value)
  end, 12000)
  if not started then finish({ ok = false, error = "errors.bridge" }) end
end

local function clickColor(baseColor, brightness)
  if not status.reactive then return nil end
  local selected = if status.device then preferences.click[status.device.id] else nil
  local mode = if selected then selected.mode else noctalia.getConfig("click_lighting") or "device"
  if mode == "device" then return nil end
  if mode == "off" or brightness <= 0 then return "off" end
  if mode == "match" then return baseColor end
  if mode ~= "custom" then return nil end
  local color = if selected then selected.color else noctalia.getConfig("click_color") or "primary"
  return colors.resolve(color)
end

local function rememberReactive(id, color, brightness)
  if color then appliedReactive[id] = { color = color, brightness = if color == "off" then 0 else brightness } end
end

refresh = function()
  if busy then refreshPending = true; return end
  lastPoll = noctalia.nowMs()
  run("status", { "--device", preferences.selected }, function(result)
    if result.ok and type(result.value) == "table" then
      publish(result.value)
    else
      publish({ phase = "error", devices = {}, error_key = result.error or "errors.device", error_detail = result.detail })
    end
  end)
end

local function apply(request, resume, automatic, scope)
  if busy then
    noctalia.state.set("operation", { phase = "error", error_key = "errors.busy", scope = scope })
    return
  end
  if not status.device or status.device.id ~= request.device or (status.phase ~= "connected" and status.phase ~= "unavailable") then
    noctalia.state.set("operation", { phase = "error", error_key = "errors.device_changed", scope = scope })
    refresh()
    return
  end
  if type(request.color) ~= "string" or type(request.brightness) ~= "number" or type(request.zone) ~= "string" or type(request.effect) ~= "string" then return end
  -- Preserve the provided output exactly. Wallpaper following computes its
  -- calibrated output before calling apply; manual colors and power restores
  -- must not be recalibrated from their cached source color.
  local source = request.source_color
  if type(source) ~= "string" or not string.match(source, "^#%x%x%x%x%x%x$") then source = nil end
  local args = { "--device", request.device, "--color", request.color, "--brightness", tostring(math.floor(request.brightness)), "--zone", request.zone, "--effect", request.effect }
  local reactive = clickColor(request.color, request.brightness)
  if reactive then table.insert(args, "--reactive"); table.insert(args, reactive) end
  if noctalia.getConfig("save_to_device") == true and not automatic then table.insert(args, "--save") end
  noctalia.state.set("operation", { phase = "applying", scope = scope })
  run("apply", args, function(result)
    if result.ok then
      lightingConfirmed = true
      local warning = result.value.warning_key
      result.value.warning_key = nil
      result.value.source_color = source
      rememberReactive(request.device, reactive, request.brightness)
      local previous = preferences.lighting[request.device]
      if result.value.brightness > 0 then
        preferences.resume[request.device] = table.clone(result.value)
      elseif resume then
        preferences.resume[request.device] = table.clone(resume)
      elseif previous and previous.brightness > 0 then
        preferences.resume[request.device] = table.clone(previous)
      end
      preferences.lighting[request.device] = result.value
      persist()
      noctalia.state.set("operation", { phase = "success", device = request.device, scope = scope, warning_key = warning })
    else
      noctalia.state.set("operation", { phase = "error", error_key = result.error or "errors.device", detail = result.detail, scope = scope })
    end
    refreshPending = true
  end)
end

local function applyDpi(request)
  local function fail(key)
    noctalia.state.set("dpi_operation", { phase = "error", device = request.device, setting = request.setting, error_key = key })
  end
  if busy then fail("errors.busy"); return end
  if not status.device or request.device ~= status.device.id or (status.phase ~= "connected" and status.phase ~= "unavailable") then
    fail("errors.device_changed"); return
  end
  local bank
  for _, setting in status.dpi or {} do
    if setting.id == request.setting then bank = setting; break end
  end
  if not bank then fail("errors.unsupported_dpi"); return end
  if type(request.values) ~= "string" or type(request.preset) ~= "number" or request.preset ~= math.floor(request.preset) then
    fail("errors.invalid_dpi"); return
  end
  local args = { "--device", request.device, "--setting", request.setting, "--dpi", request.values, "--preset", tostring(request.preset) }
  if bank.readback then
    if not bank.current then fail("errors.dpi_read"); return end
    if request.expected_values ~= bank.current.values or request.expected_preset ~= bank.current.preset then
      fail("errors.dpi_changed"); return
    end
    table.insert(args, "--expected-dpi"); table.insert(args, request.expected_values)
    table.insert(args, "--expected-preset"); table.insert(args, tostring(request.expected_preset))
  end
  if noctalia.getConfig("save_to_device") == true then table.insert(args, "--save") end
  noctalia.state.set("dpi_operation", { phase = "applying", device = request.device, setting = request.setting })
  run("dpi", args, function(result)
    local value = result.value
    if result.ok and type(value) == "table" and type(value.values) == "string" and type(value.preset) == "number" then
      preferences.dpi[request.device] = preferences.dpi[request.device] or {}
      preferences.dpi[request.device][request.setting] = { values = value.values, preset = value.preset }
      persist()
      noctalia.state.set("dpi_operation", { phase = "success", device = request.device, setting = request.setting,
        values = value.values, preset = value.preset, warning_key = value.warning_key })
    else
      fail(result.error or "errors.bridge")
    end
    refreshPending = true
  end)
end

local function applyPolling(request)
  local function publishResult(phase, key)
    noctalia.state.set("polling_operation", { phase = phase, device = request.device, message_key = key })
  end
  if busy then publishResult("error", "errors.busy"); return end
  if not status.device or request.device ~= status.device.id then
    publishResult("error", "errors.device_changed"); return
  end
  if not table.find(status.polling_rates or {}, request.rate) then
    publishResult("error", "errors.invalid_polling"); return
  end
  local args = { "--device", request.device, "--rate", tostring(request.rate) }
  if noctalia.getConfig("save_to_device") == true then table.insert(args, "--save") end
  publishResult("applying")
  run("polling", args, function(result)
    if result.ok and type(result.value) == "table" and result.value.rate == request.rate and result.value.device == request.device then
      if status.polling_readback == false then
        preferences.polling[request.device] = request.rate
        persist()
      end
      publishResult("success", result.value.warning_key or "ui.polling_applied")
    else
      publishResult("error", result.error or "errors.bridge")
    end
    refreshPending = true
  end)
end

applyReactive = function()
  if busy then return end
  local expectedDevice = reactiveDevice
  reactivePending, reactiveDevice = false, nil
  if not status.device or (expectedDevice and expectedDevice ~= status.device.id) then return end
  local id = status.device.id
  local saved = preferences.lighting[id] or {}
  local brightness = if type(saved.brightness) == "number" then saved.brightness else 100
  local color = clickColor(saved.color or colors.source("primary"), brightness)
  if not color then appliedReactive[id] = nil; return end
  local previous = appliedReactive[id]
  local level = if color == "off" then 0 else brightness
  if previous and previous.color == color and previous.brightness == level then return end
  noctalia.state.set("operation", { phase = "applying", scope = "click" })
  run("reactive", { "--device", id, "--reactive", color, "--brightness", tostring(math.floor(brightness)) }, function(result)
    if result.ok then
      rememberReactive(id, color, brightness)
      noctalia.state.set("operation", { phase = "success", device = id, scope = "click" })
    else
      noctalia.state.set("operation", { phase = "error", error_key = result.error or "errors.device", detail = result.detail, scope = "click" })
    end
  end)
end

local function setClick(request)
  if not status.device or status.device.id ~= request.device or not status.reactive then return end
  if not table.find({ "device", "off", "match", "custom" }, request.mode) then return end
  if type(request.color) ~= "string" then return end
  local hex = string.match(request.color, "^#%x%x%x%x%x%x$") or string.match(request.color, "^#%x%x%x%x%x%x%x%x$")
  if not hex and not noctalia.getColor(request.color) then return end
  preferences.click[request.device] = { mode = request.mode, color = request.color }
  if request.mode == "device" then appliedReactive[request.device] = nil end
  noctalia.state.set("operation", nil)
  persist()
  reactivePending, reactiveDevice = true, request.device
  applyReactive()
end

applyTheme = function()
  if busy then return end
  local expectedDevice = themeDevice
  themePending, themeDevice = false, nil
  if not following or not status.device or #((status.zones) or {}) == 0 then return end
  local id = status.device.id
  if expectedDevice and expectedDevice ~= id then return end
  local source = colors.source("primary")
  local color = colors.theme(source)
  if type(color) ~= "string" or not string.match(color, "^#%x%x%x%x%x%x$") then return end
  local saved = preferences.lighting[id] or {}
  if saved.brightness == 0 then
    -- Remember the new wallpaper color without switching the LEDs back on.
    local resume = table.clone(preferences.resume[id] or {})
    if resume.color == color and resume.effect == "static" and saved.color == color then return end
    resume.device, resume.color, resume.effect, resume.zone = id, color, "static", "all"
    resume.source_color = source
    if type(resume.brightness) ~= "number" or resume.brightness <= 0 then resume.brightness = 100 end
    preferences.resume[id] = resume
    preferences.lighting[id] = { device = id, color = color, source_color = source, brightness = 0, zone = "all", effect = "static" }
    persist()
    return
  end
  local brightness = if type(saved.brightness) == "number" then saved.brightness else 100
  if lightingConfirmed and saved.color == color and saved.brightness == brightness and saved.zone == "all" and saved.effect == "static" then
    if saved.source_color ~= source then
      saved.source_color = source
      local resume = preferences.resume[id]
      if resume and resume.color == color then resume.source_color = source end
      persist()
    end
    return
  end
  apply({ device = id, color = color, source_color = source, brightness = brightness, zone = "all", effect = "static" }, nil, true, "theme")
end

local function requestTheme()
  if not following then return end
  themePending = true
  themeDevice = if status.device then status.device.id else nil
  applyTheme()
end

local function checkTheme()
  if not following then return end
  local color = noctalia.getColor("primary")
  if color and color ~= lastTheme then
    lastTheme = color
    requestTheme()
  end
end

local function toggleLighting(request)
  if not status.device or status.device.id ~= request.device then
    noctalia.state.set("operation", { phase = "error", error_key = "errors.device_changed" })
    return
  end
  local saved = preferences.lighting[request.device] or {}
  if saved.brightness == 0 then
    local resume = preferences.resume[request.device] or {}
    apply({ device = request.device,
      color = resume.color or request.color or saved.color or colors.resolve("primary"),
      source_color = if resume.color then resume.source_color else if request.color then request.source_color else if saved.color then saved.source_color else colors.source("primary"),
      brightness = if type(resume.brightness) == "number" and resume.brightness > 0 then resume.brightness else 100,
      zone = "all", effect = resume.effect or "static" }, nil, nil, "power")
  else
    local resume = {
      color = saved.color or request.color or colors.resolve("primary"),
      source_color = if saved.color then saved.source_color else if request.color then request.source_color else colors.source("primary"),
      brightness = saved.brightness or (if type(request.brightness) == "number" and request.brightness > 0 then request.brightness else 100),
      zone = "all", effect = saved.effect or request.effect or "static",
    }
    apply({ device = request.device, color = resume.color, source_color = resume.source_color, brightness = 0, zone = "all", effect = "static" }, resume, nil, "power")
  end
end

noctalia.state.watch("command", function(request)
  if type(request) ~= "table" then return end
  noctalia.state.set("command", nil)
  if request.action == "refresh" then
    refresh()
  elseif request.action == "select" and not busy and type(request.device) == "string" then
    themePending, themeDevice = false, nil
    reactivePending, reactiveDevice = false, nil
    preferences.selected = request.device
    persist()
    noctalia.state.set("operation", nil)
    noctalia.state.set("dpi_operation", nil)
    noctalia.state.set("polling_operation", nil)
    publish({ phase = "loading", devices = status.devices or {} })
    refresh()
  elseif request.action == "apply" then
    themePending, themeDevice = false, nil
    apply(request)
  elseif request.action == "toggle_lighting" then
    themePending, themeDevice = false, nil
    toggleLighting(request)
  elseif request.action == "set_click" then
    setClick(request)
  elseif request.action == "dpi" then
    applyDpi(request)
  elseif request.action == "polling" then
    applyPolling(request)
  elseif request.action == "set_follow" and status.device and request.device == status.device.id and type(request.enabled) == "boolean" then
    preferences.follow[request.device] = request.enabled
    persist()
    configureFollow()
    checkTheme()
  end
end)

function update()
  checkTheme()
  local now = noctalia.nowMs()
  if not lastPoll or now < lastPoll or now - lastPoll >= (noctalia.getConfig("poll_interval") or 30) * 1000 then refresh() end
end
function onConfigChanged()
  configureFollow()
  reactivePending = true
  reactiveDevice = if status.device then status.device.id else nil
  refresh()
  checkTheme()
end
function onIpc(event)
  if event == "refresh" then refresh()
  elseif event == "toggle" then noctalia.togglePanel("demencia89/rivalcfg:panel")
  elseif event == "sync-theme" then requestTheme()
  elseif event == "toggle-lights" and status.device then
    themePending, themeDevice = false, nil
    toggleLighting({ device = status.device.id })
  elseif event == "vivid" and status.device then
    themePending, themeDevice = false, nil
    local saved = preferences.lighting[status.device.id] or {}
    apply({ device = status.device.id,
      color = saved.color or colors.resolve("primary"),
      source_color = if saved.color then saved.source_color else colors.source("primary"),
      brightness = saved.brightness or 100, zone = saved.zone or "all", effect = saved.effect or "static" })
  end
end

publishPreferences()
noctalia.state.set("operation", nil)
noctalia.state.set("dpi_operation", nil)
noctalia.state.set("polling_operation", nil)
publish(status)
onConfigChanged()
