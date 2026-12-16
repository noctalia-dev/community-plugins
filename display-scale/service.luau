--!nonstrict
local Scale = require("./lib/scale.luau")
local Cursor = require("./lib/cursor.luau")
local KEY = "display-scale"
local monitors = {}
local preferences = {}
local pending = {}
local requested = {}
local unknown = {}
local pendingCursor = {}
local activeTarget = {}
local selectedMonitor = nil
local requestGeneration = 0
local queryGeneration = 0
local busy = false
local lastCommand = nil
local path = nil
local lastError = nil
local eventRefreshScheduled = false
local restoreAfterEvent = false
local lastApplyMs = 0
local delayScheduled = false
local uiScheduled = false
local alive = true

local function identity(m)
  if type(m.serial) == "string" and m.serial ~= "" then
    return (m.make or "") .. "|" .. (m.model or "") .. "|" .. m.serial
  end
  return (m.description or "") .. "|" .. m.name
end
local function find(name)
  for _, m in ipairs(monitors) do if m.name == name then return m end end
end
local function publish()
  local view = {}
  for _, m in ipairs(monitors) do
    local item = {}
    for key, value in pairs(m) do item[key] = value end
    item.appliedScale = not unknown[m.name] and m.scale or nil
    item.requestedScale = requested[m.name]
    item.pendingScale = pending[m.name] or activeTarget[m.name]
    table.insert(view, item)
  end
  local selected = nil
  for _, m in ipairs(view) do if m.name == selectedMonitor then selected = m end end
  if not selected then for _, m in ipairs(view) do if m.focused then selected = m break end end end
  if not selected then selected = view[1] end
  selectedMonitor = selected and selected.name or nil
  noctalia.state.set(KEY .. ".model", {
    monitors = view, requestedScale = selected and selected.requestedScale or nil,
    pendingScale = selected and selected.pendingScale or nil,
    appliedScale = selected and selected.appliedScale or nil,
    selectedMonitor = selectedMonitor, requestGeneration = requestGeneration, lastError = lastError,
  })
end
local function save()
  if not path then return end
  local encoded = noctalia.json.encode(preferences, true)
  if encoded and noctalia.writeFile(path .. ".tmp", encoded) then noctalia.renameFile(path .. ".tmp", path) end
end
local function nextApply() end
local function scheduleUi()
  if uiScheduled then return end
  uiScheduled = true
  if not noctalia.runAsync({ "sleep", "0.05" }, function()
    uiScheduled = false
    if alive then nextApply() end
  end, 2000) then
    uiScheduled = false
    lastError = "Could not defer the display change"
    publish()
  end
end
local function refresh(restore, invalidate)
  if not alive then return end
  if invalidate then
    for _, m in ipairs(monitors) do unknown[m.name] = true end
    publish()
  end
  if busy then return end
  queryGeneration += 1
  local generation = queryGeneration
  noctalia.runAsync({ "hyprctl", "monitors", "-j" }, function(result)
    if not alive or generation ~= queryGeneration then return end
    if result.exitCode == 0 then
      local decoded = noctalia.json.decode(result.stdout)
      if type(decoded) == "table" then
        monitors = {}
        for _, m in ipairs(decoded) do if type(m) == "table" and not m.disabled then table.insert(monitors, m) end end
        unknown = {}
        publish()
        if restore and noctalia.getConfig("persistent") then
          for _, m in ipairs(monitors) do
            local wanted = preferences[identity(m)]
            if type(wanted) == "number" and math.abs(wanted - m.scale) > 0.001 then
              local options = Scale.candidates(m.width, m.height, noctalia.getConfig("min_scale"), noctalia.getConfig("max_scale"), m.scale)
              for _, candidate in ipairs(options) do
                if math.abs(candidate - wanted) < 0.001 then
                  pending[m.name] = candidate
                  requested[m.name] = candidate
                  unknown[m.name] = true
                end
              end
            end
          end
          if next(pending) then requestGeneration += 1; publish(); nextApply() end
        end
      end
    else lastError = "Could not read Hyprland monitors" publish() end
  end, 10000)
end
nextApply = function()
  if busy or not alive then return end
  local name, wanted = next(pending)
  if not name then return end
  if noctalia.nowMs() - lastApplyMs < 500 then
    if not delayScheduled then
      delayScheduled = true
      local waitSeconds = math.max(0.1, (500 - (noctalia.nowMs() - lastApplyMs)) / 1000)
      noctalia.runAsync({ "sleep", string.format("%.3f", waitSeconds) }, function()
        delayScheduled = false
        nextApply()
      end, 2000)
    end
    return
  end
  pending[name] = nil
  local cursorRequest = pendingCursor[name]
  pendingCursor[name] = nil
  queryGeneration += 1 -- An older monitor read must not replace the result of this request.
  local m = find(name)
  if not m then nextApply() return end
  local options = Scale.candidates(m.width, m.height, noctalia.getConfig("min_scale"), noctalia.getConfig("max_scale"), m.scale)
  local valid = false
  for _, candidate in ipairs(options) do if math.abs(candidate - wanted) < 0.000001 then valid = true wanted = candidate break end end
  if not valid then lastError = "Scale is invalid for this monitor"; refresh(false, true); nextApply(); return end
  if math.abs(m.scale - wanted) < 0.001 then refresh(false, true); nextApply(); return end
  local previous = m.scale
  local previousCandidate = options[Scale.nearest(options, previous)]
  if previousCandidate and math.abs(previousCandidate - previous) < 0.000001 then previous = previousCandidate end
  local ok, request = pcall(Scale.request, m, wanted)
  if not ok then lastError = "Invalid monitor configuration"; refresh(false, true); nextApply(); return end
  busy = true
  activeTarget[name] = wanted
  unknown[name] = true
  publish()
  local function complete()
    if not alive then return end
    busy = false
    activeTarget[name] = nil
    publish()
    nextApply()
    if not busy then refresh(false, false) end
  end
  local function restoreCursor(anchor, verified)
    if not anchor then complete() return end
    local function moveIfStillOnTarget(layers)
      if not alive then return end
      if not noctalia.runAsync({ "hyprctl", "cursorpos", "-j" }, function(positionResult)
        if not alive then return end
        local position = positionResult.exitCode == 0 and noctalia.json.decode(positionResult.stdout)
        if not Cursor.stationary(anchor, position, verified) then complete() return end
        local x, y = Cursor.target(anchor, verified, layers)
        if not x then complete() return end
        local okMove, moveRequest = pcall(Cursor.moveRequest, x, y)
        if not okMove then complete() return end
        if not noctalia.runAsync({ "hyprctl", "eval", moveRequest }, function() complete() end, 10000) then complete() end
      end, 10000) then complete() end
    end
    local function readBar(attempt)
      if not alive then return end
      if not noctalia.runAsync({ "hyprctl", "layers", "-j" }, function(layerResult)
        if not alive then return end
        local layers = layerResult.exitCode == 0 and noctalia.json.decode(layerResult.stdout)
        if Cursor.barReady(anchor, verified, layers) then moveIfStillOnTarget(layers)
        elseif attempt < 4 then
          if not noctalia.runAsync({ "sleep", "0.05" }, function() readBar(attempt + 1) end, 2000) then complete() end
        else moveIfStillOnTarget(nil) end
      end, 10000) then complete() end
    end
    if not noctalia.runAsync({ "sleep", "0.05" }, function()
      if not alive then return end
      if not noctalia.runAsync({ "hyprctl", "cursorpos", "-j" }, function(positionResult)
        if not alive then return end
        local position = positionResult.exitCode == 0 and noctalia.json.decode(positionResult.stdout)
        if not Cursor.stationary(anchor, position, verified) then complete() return end
        if anchor.mode == "keep_widget" and anchor.bar then readBar(1)
        else moveIfStillOnTarget(nil) end
      end, 10000) then complete() end
    end, 2000) then complete() end
  end
  local function apply(anchor)
    lastApplyMs = noctalia.nowMs()
    noctalia.runAsync({ "hyprctl", "eval", request }, function(result)
    if not alive then return end
    local function verify(attempt)
      noctalia.runAsync({ "hyprctl", "monitors", "-j" }, function(check)
      if not alive then return end
      local data = check.exitCode == 0 and noctalia.json.decode(check.stdout) or nil
      local verified = nil
      if type(data) == "table" then
        for _, item in ipairs(data) do if item.name == name then verified = item end end
      end
      if result.exitCode == 0 and verified and math.abs(verified.scale - wanted) < 0.000001
        and verified.width == m.width and verified.height == m.height and verified.transform == m.transform
        and math.abs(verified.refreshRate - m.refreshRate) < 0.001
        and verified.x == m.x and verified.y == m.y and verified.vrr == m.vrr
        and verified.mirrorOf == m.mirrorOf and verified.currentFormat == m.currentFormat
        and verified.colorManagementPreset == m.colorManagementPreset
        and verified.sdrBrightness == m.sdrBrightness then
        lastError = nil
        monitors = {}
        for _, item in ipairs(data) do if not item.disabled then table.insert(monitors, item) end end
        unknown = {}
        if noctalia.getConfig("persistent") then preferences[identity(verified)] = wanted save() end
        restoreCursor(anchor, verified)
      elseif attempt < 4 then
        noctalia.runAsync({ "sleep", "0.25" }, function() verify(attempt + 1) end, 2000)
      else
        noctalia.log("display-scale apply rejected " .. name .. " wanted=" .. string.format("%.17g", wanted)
          .. " actual=" .. tostring(verified and verified.scale) .. " exit=" .. tostring(result.exitCode)
          .. " mode=" .. tostring(verified and verified.width) .. "x" .. tostring(verified and verified.height)
          .. " refresh=" .. tostring(verified and verified.refreshRate))
        lastError = "Scale change failed or changed the display mode. Restoring previous scale."
        publish()
        local rollback = Scale.request(m, previous)
        noctalia.runAsync({ "hyprctl", "eval", rollback }, function()
          if not alive then return end
          busy = false
          activeTarget[name] = nil
          refresh(false, true)
          nextApply()
        end, 10000)
      end
      end, 10000)
    end
    verify(1)
    end, 10000)
  end
  if cursorRequest and cursorRequest.mode ~= "disabled" then
    noctalia.runAsync({ "hyprctl", "cursorpos", "-j" }, function(positionResult)
      if not alive then return end
      local position = positionResult.exitCode == 0 and noctalia.json.decode(positionResult.stdout)
      if cursorRequest.mode == "keep_widget" then
        noctalia.runAsync({ "hyprctl", "layers", "-j" }, function(layerResult)
          if not alive then return end
          local layers = layerResult.exitCode == 0 and noctalia.json.decode(layerResult.stdout)
          apply(Cursor.capture(m, position, layers, cursorRequest.mode, cursorRequest.vertical))
        end, 10000)
      else apply(Cursor.capture(m, position, nil, cursorRequest.mode, cursorRequest.vertical)) end
    end, 10000)
  else apply(nil) end
end
noctalia.state.watch(KEY .. ".command", function(command)
  if type(command) ~= "table" or command.n == lastCommand then return end
  lastCommand = command.n
  if command.action == "refresh" then refresh(false, true) return end
  local m = find(command.output)
  if not m then return end
  selectedMonitor = m.name
  if command.action == "select" then publish() return end
  local options = Scale.candidates(m.width, m.height, noctalia.getConfig("min_scale"), noctalia.getConfig("max_scale"), m.scale)
  if #options == 0 then return end
  local target
  if command.action == "step" then
    local index = Scale.nearest(options, pending[m.name] or activeTarget[m.name] or m.scale)
    target = options[math.clamp(index + (tonumber(command.delta) or 0), 1, #options)]
  elseif command.action == "reset" then target = options[Scale.nearest(options, tonumber(noctalia.getConfig("default_scale")) or 1)]
  elseif command.action == "set_index" then target = options[tonumber(command.index)]
  elseif command.action == "set" then target = tonumber(command.scale) end
  if target then
    pending[m.name] = target
    requested[m.name] = target
    unknown[m.name] = true
    requestGeneration += 1
    if command.cursor_mode == "keep_widget" or command.cursor_mode == "relative" then
      pendingCursor[m.name] = { mode = command.cursor_mode, vertical = command.vertical == true }
    else pendingCursor[m.name] = nil end
    publish()
    scheduleUi()
  end
end)
function onIpc(event, payload)
  if event == "refresh" then refresh(false) return end
  if event == "candidates" then
    local key = tostring(payload)
    local monitor = find(key:match("^(.-)#%w+$") or key)
    local width, height, current
    if monitor then
      width, height, current = monitor.width, monitor.height, monitor.scale
    else
      width, height = key:match("^(%d+)x(%d+)#%w+$")
      if not width then width, height = key:match("^(%d+)x(%d+)$") end
      width, height = tonumber(width), tonumber(height)
      if not width or not height or width < 1 or height < 1 or width > 16384 or height > 16384 then return end
    end
    local values = Scale.candidates(width, height, noctalia.getConfig("min_scale"), noctalia.getConfig("max_scale"), current)
    local labels = {}
    for _, value in ipairs(values) do table.insert(labels, string.format("%.17g", value)) end
    noctalia.log("display-scale candidates " .. key .. " " .. table.concat(labels, ","))
    return
  end
  if event ~= "set" then return end
  local name, raw = tostring(payload):match("^([^:]+):([%d%.]+)$")
  local value = raw and tonumber(raw)
  if not name or not value or not find(name) then return end
  pending[name] = value
  requested[name] = value
  unknown[name] = true
  requestGeneration += 1
  pendingCursor[name] = nil
  publish()
  nextApply()
end
local function scheduleEventRefresh(restore)
  restoreAfterEvent = restoreAfterEvent or restore
  for _, m in ipairs(monitors) do unknown[m.name] = true end
  publish()
  if eventRefreshScheduled then return end
  eventRefreshScheduled = true
  if not noctalia.runAsync({ "sleep", "0.20" }, function()
    eventRefreshScheduled = false
    if not alive then return end
    local doRestore = restoreAfterEvent
    restoreAfterEvent = false
    refresh(doRestore, false)
  end, 2000) then
    eventRefreshScheduled = false
    local doRestore = restoreAfterEvent
    restoreAfterEvent = false
    refresh(doRestore, false)
  end
end
function onOutputsChanged() scheduleEventRefresh(true) end
function onExit() alive = false end
local saved = noctalia.pluginDataDir()
if saved then
  path = saved .. "/scales.json"
  local content = noctalia.readFile(path)
  local data = content and noctalia.json.decode(content)
  if type(data) == "table" then preferences = data end
end
noctalia.compositor.subscribe({}, function(event)
  if event == "monitoradded" or event == "monitorremoved" or event == "monitoraddedv2" or event == "monitorremovedv2" or event == "configreloaded" or event == "reset" then
    scheduleEventRefresh(true)
  elseif event == "monitorlayout" or event == "focusedmon" then
    scheduleEventRefresh(false)
  end
end)
refresh(true, true)
