--!nonstrict

local function configString(key, fallback)
  local value = noctalia.getConfig(key)
  if type(value) == "string" and value ~= "" then
    return value
  end
  return fallback
end

local function configNumber(key, fallback)
  return tonumber(noctalia.getConfig(key)) or fallback
end

local function configBool(key, fallback)
  local value = noctalia.getConfig(key)
  if type(value) == "boolean" then
    return value
  end
  return fallback
end

local glyphs = {
  dwindle   = "binary-tree",
  master    = "layout-sidebar",
  monocle   = "square",
  scrolling = "columns-3",
  stacking  = "app-window",
}

local SLOT_MIN_WIDTH = 15
local SLOT_MAX_WIDTH = 40
local SLOT_CHAR_WIDTH = 8
local glyphSize = 14
local EMPTY_ALPHA = 0.55

local slots
local gap
local persistentWorkspaces
local focusedOutputOnly
local labelSource
local maxLabelChars
local colorActive
local colorOccupied
local colorEmpty
local colorUrgent

local function readConfig()
  slots = configNumber("slots", 5)
  gap = configNumber("gap", 4)
  persistentWorkspaces = configBool("persistent_workspaces", false)
  focusedOutputOnly = configBool("focused_output_only", false)
  labelSource = configString("label_source", "id")
  maxLabelChars = configNumber("max_label_chars", 2)
  colorActive = configString("color_active", "primary")
  colorOccupied = configString("color_occupied", "on_surface")
  colorEmpty = configString("color_empty", "on_surface")
  colorUrgent = configString("urgent_color", "error")
end

readConfig()

local function tint(color, opacity)
  if not color or color == "" then
    return color
  end
  if opacity >= 0.999 then
    return color
  end
  if string.find(color, "/", 1, true) then
    return color
  end
  if string.sub(color, 1, 1) == "#" then
    local hex = string.sub(color, 2)
    if #hex == 6 then
      local alpha = math.floor(opacity * 255 + 0.5)
      return string.format("#%s%02x", hex, alpha)
    end
    return color
  end
  return string.format("%s/%.2f", color, opacity)
end

local state = {
  backend = nil,
  compositor = nil,
  subscriptionId = nil,
  output = nil,
  focusedOutput = nil,
  vertical = false,
  active = nil,
  layout = "dwindle",
  workspaces = {},
  allWorkspaces = {},
  scoped = false,
  urgentWindows = {},
  urgentWorkspaces = {},
  umbrielSlotsOutput = nil,
  umbrielSlotsValue = nil,
  umbrielSlotsBusy = false,
  persistentSignature = nil,
  lastSignature = nil,
  hyprlandPolling = false,
  hyprlandDirty = false,
  lastFullPoll = 0,
}

local applyUmbrielSlots
local applyPersistentWorkspaces

local function captureWidgetContext()
  local changed = false
  local output = barWidget.outputName()
  if output ~= nil and output ~= state.output then
    state.output = output
    changed = true
  end
  local vertical = barWidget.isVertical() == true
  if vertical ~= state.vertical then
    state.vertical = vertical
    changed = true
  end
  return changed
end

local function keyLess(a, b)
  local ta, tb = type(a), type(b)
  if ta == tb then
    return a < b
  end
  return ta == "number"
end

local function workspaceKey(workspace)
  if type(workspace) ~= "table" then
    return nil
  end
  return tonumber(workspace.id) or workspace.name
end

local function focusWorkspace(key)
  if key == nil then
    return
  end

  if state.backend == "umbriel" then
    local index = tonumber(key)
    if index then
      noctalia.umbriel.action({
        action = "workspace-switch",
        workspace = index,
        output = state.output,
      })
    end
    return
  end

  local target = type(key) == "number" and tostring(key) or string.format("%q", key)
  noctalia.runAsync({ "hyprctl", "dispatch", "hl.dsp.focus({ workspace = " .. target .. " })" })
end

local function cycleWorkspace(delta)
  local keys = {}
  local seen = {}
  for _, workspace in ipairs(state.workspaces) do
    local key = workspace.key
    if key ~= nil and not seen[key] then
      seen[key] = true
      keys[#keys + 1] = key
    end
  end
  table.sort(keys, keyLess)

  local position = nil
  for index, key in ipairs(keys) do
    if key == state.active then
      position = index
      break
    end
  end
  if not position then
    return
  end

  local target = keys[((position - 1 + delta) % #keys) + 1]
  if target ~= state.active then
    focusWorkspace(target)
  end
end

function onScroll(axis, steps, startsGesture)
  if axis ~= "vertical" or not startsGesture or not steps or steps == 0 then
    return
  end
  cycleWorkspace(steps > 0 and 1 or -1)
end

local function layoutLabel(name)
  if not name or name == "" then
    return nil
  end
  local key = "layout." .. name
  local label = noctalia.tr(key)
  if label == key then
    return name
  end
  return label
end

local function isNumericLabel(label)
  return label ~= "" and string.match(label, "^%d+$") ~= nil
end

local function labelWidth(label)
  if not utf8.len(label) then
    return #label
  end
  local width = 0
  for _, code in utf8.codes(label) do
    if code >= 0x1100 and (code <= 0x115F or code >= 0x2E80) then
      width = width + 2
    else
      width = width + 1
    end
  end
  return width
end

local function truncateLabel(label, maxChars)
  if maxChars <= 0 or isNumericLabel(label) then
    return label
  end
  local stop = utf8.offset(label, maxChars + 1)
  if stop == nil then
    return label
  end
  return string.sub(label, 1, stop - 1)
end

local function workspaceLabel(workspace, key)
  local name = workspace and workspace.name
  if labelSource == "name" and name and name ~= "" then
    return truncateLabel(name, maxLabelChars)
  end
  if workspace and workspace.index and workspace.index > 0 then
    return tostring(workspace.index)
  end
  if name and name ~= "" then
    return truncateLabel(name, maxLabelChars)
  end
  return tostring(key)
end

local function render()
  if state.active == nil then
    return
  end

  local focusedHere = true
  if focusedOutputOnly and state.output ~= nil then
    if state.focusedOutput ~= nil then
      focusedHere = state.focusedOutput == state.output
    else
      for _, output in ipairs(noctalia.outputs()) do
        if output.name == state.output then
          focusedHere = output.focused == true
          break
        end
      end
    end
  end
  local elsewhere = {}
  if state.output ~= nil and state.scoped then
    for _, workspace in ipairs(state.allWorkspaces) do
      if workspace.output ~= state.output then
        elsewhere[workspace.key] = true
      end
    end
  end

  local byKey = {}
  local signature = {
    tostring(state.active),
    tostring(state.layout),
    tostring(state.output or ""),
    tostring(state.vertical),
    tostring(state.scoped),
    tostring(focusedHere),
  }

  local elsewhereKeys = {}
  for key in pairs(elsewhere) do
    elsewhereKeys[#elsewhereKeys + 1] = tostring(key)
  end
  table.sort(elsewhereKeys)
  table.insert(signature, "elsewhere:" .. table.concat(elsewhereKeys, ","))

  for _, workspace in ipairs(state.workspaces) do
    local key = workspace.key
    if key ~= nil then
      byKey[key] = workspace
      local urgent = workspace.urgent == true
        or (state.urgentWorkspaces[key] or 0) > 0
      table.insert(signature, table.concat({
        tostring(key),
        tostring(workspace.windows or 0),
        tostring(workspace.layout or ""),
        tostring(urgent),
        tostring(workspace.name or ""),
      }, ":"))
    end
  end

  local keys = {}
  local seen = {}
  if state.backend == "hyprland" then
    local fillTo = slots
    for key in pairs(byKey) do
      if type(key) == "number" and key > fillTo then
        fillTo = key
      end
    end
    for id = 1, fillTo do
      if not elsewhere[id] then
        keys[#keys + 1] = id
        seen[id] = true
      end
    end
  end

  local numericKeys = {}
  local namedKeys = {}
  for key in pairs(byKey) do
    if not seen[key] then
      seen[key] = true
      if type(key) == "number" and key >= 1 then
        numericKeys[#numericKeys + 1] = key
      else
        namedKeys[#namedKeys + 1] = key
      end
    end
  end
  table.sort(numericKeys)
  table.sort(namedKeys, keyLess)
  for _, key in ipairs(numericKeys) do
    keys[#keys + 1] = key
  end
  for _, key in ipairs(namedKeys) do
    keys[#keys + 1] = key
  end

  local labels = {}
  local maxLabelLen = 1
  for _, key in ipairs(keys) do
    local label = workspaceLabel(byKey[key], key)
    labels[key] = label
    local width = labelWidth(label)
    if width > maxLabelLen then
      maxLabelLen = width
    end
  end
  local slotWidth = math.min(
    SLOT_MAX_WIDTH,
    math.max(SLOT_MIN_WIDTH, maxLabelLen * SLOT_CHAR_WIDTH + 2)
  )

  table.sort(signature)
  local currentSignature = table.concat(signature, ",")
  if currentSignature == state.lastSignature then
    return
  end
  state.lastSignature = currentSignature

  local children = {}
  for _, key in ipairs(keys) do
    local workspace = byKey[key]
    local label = labels[key]
    local occupied = workspace and (tonumber(workspace.windows) or 0) > 0
    local urgent = (workspace and workspace.urgent == true)
      or (state.urgentWorkspaces[key] or 0) > 0
    local isActive = key == state.active

    local color
    if isActive then
      color = focusedHere and colorActive or colorOccupied
    elseif urgent then
      color = colorUrgent
    elseif occupied then
      color = colorOccupied
    else
      color = tint(colorEmpty, EMPTY_ALPHA)
    end

    local wsid = key
    local content
    if isActive then
      content = ui.glyph({
        name = glyphs[state.layout] or "square",
        size = glyphSize,
        color = color,
      })
    else
      content = ui.label({
        text = label,
        color = color,
        maxWidth = slotWidth,
        textAlign = "center",
      })
    end

    local tooltip = noctalia.tr("workspace.tooltip", { id = label })
    local workspaceName = workspace and workspace.name
    if workspaceName and workspaceName ~= "" and workspaceName ~= label then
      tooltip = tooltip .. " (" .. workspaceName .. ")"
    end
    local wsLayout = workspace and workspace.layout or (isActive and state.layout or nil)
    local wsLayoutLabel = layoutLabel(wsLayout)
    if wsLayoutLabel then
      tooltip = tooltip .. " · " .. wsLayoutLabel
    end

    children[#children + 1] = ui.row({
      key = "workspace-" .. tostring(key),
      width = slotWidth,
      align = "center",
      justify = "center",
      onClick = function() focusWorkspace(wsid) end,
      tooltip = tooltip,
    }, { content })
  end

  local container = state.vertical and ui.column or ui.row
  barWidget.render(container({ gap = gap, align = "center" }, children))
end

function onConfigChanged()
  readConfig()
  state.lastSignature = nil
  if applyUmbrielSlots then
    applyUmbrielSlots()
  end
  if applyPersistentWorkspaces then
    applyPersistentWorkspaces()
  end
  render()
end

local pollHyprland

local function endHyprlandPoll()
  state.hyprlandPolling = false
  render()
  if state.hyprlandDirty then
    pollHyprland()
  end
end

local function decodeJson(result)
  if not result or result.exitCode ~= 0 then
    return nil
  end
  return noctalia.json.decode(result.stdout)
end

local function persistentPath()
  local dir = noctalia.pluginDataDir()
  if not dir then
    return nil
  end
  return dir .. "/persistent-workspaces.json"
end

local function loadManagedPersistent()
  local path = persistentPath()
  if not path then
    return {}
  end
  local raw = noctalia.readFile(path)
  if not raw then
    return {}
  end
  local data = noctalia.json.decode(raw)
  if type(data) ~= "table" or type(data.ids) ~= "table" then
    return {}
  end
  return data.ids
end

local function saveManagedPersistent(ids)
  local path = persistentPath()
  if not path then
    return
  end
  noctalia.writeFile(path, noctalia.json.encode({ ids = ids }))
end

local function setPersistentWorkspace(id, enabled)
  noctalia.runAsync({
    "hyprctl", "eval",
    string.format('hl.workspace_rule({ workspace = "%d", persistent = %s })',
      id, enabled and "true" or "false"),
  })
end

applyPersistentWorkspaces = function()
  if state.compositor ~= "hyprland" then
    return
  end

  local outputCount = #noctalia.outputs()
  local signature = table.concat({
    tostring(persistentWorkspaces),
    tostring(slots),
    tostring(outputCount),
  }, ":")
  if state.persistentSignature == signature then
    return
  end
  state.persistentSignature = signature
  if outputCount ~= 1 then
    return
  end

  local managed = loadManagedPersistent()
  local wanted = {}
  if persistentWorkspaces then
    for id = 1, slots do
      wanted[id] = true
    end
  end

  for _, value in ipairs(managed) do
    local id = tonumber(value)
    if id and id >= 1 and not wanted[id] then
      setPersistentWorkspace(id, false)
    end
  end

  if persistentWorkspaces then
    local ids = {}
    for id = 1, slots do
      setPersistentWorkspace(id, true)
      ids[#ids + 1] = id
    end
    saveManagedPersistent(ids)
  elseif #managed > 0 then
    local path = persistentPath()
    if path then
      noctalia.removeFile(path)
    end
  end
end

local function applyHyprlandPoll(results, output)
  local monitors = decodeJson(results.monitors)
  local monitorActive = nil
  local focusedOutput = nil
  if type(monitors) == "table" then
    local fallback
    for _, monitor in ipairs(monitors) do
      if monitor.focused then
        focusedOutput = monitor.name
      end
    end
    for _, monitor in ipairs(monitors) do
      local activeKey = workspaceKey(monitor.activeWorkspace)
      if output ~= nil then
        if monitor.name == output then
          monitorActive = activeKey
          break
        end
      elseif monitor.focused then
        monitorActive = activeKey
        break
      elseif fallback == nil then
        fallback = activeKey
      end
    end
    if output == nil and monitorActive == nil then
      monitorActive = fallback
    end
  end

  if monitorActive == nil then
    return
  end

  local workspaces = decodeJson(results.workspaces)
  if type(workspaces) ~= "table" then
    return
  end

  local scoped = {}
  local all = {}
  for _, workspace in ipairs(workspaces) do
    local name = workspace.name
    local id = tonumber(workspace.id)
    local key = id or name
    if key ~= nil and key ~= "" and workspace["type"] ~= "special" then
      local entry = {
        key = key,
        id = id,
        index = id,
        name = name,
        windows = tonumber(workspace.windows) or 0,
        layout = workspace.tiledLayout,
        urgent = workspace.urgent == true,
        active = false,
        output = workspace.monitor,
      }
      all[#all + 1] = entry
      if output == nil or entry.output == output then
        scoped[#scoped + 1] = entry
      end
    end
  end

  local list = scoped
  local isScoped = output == nil or #scoped > 0
  if not isScoped then
    list = all
  end

  local nextLayout = nil
  for _, entry in ipairs(list) do
    entry.active = entry.key == monitorActive
    if entry.active then
      nextLayout = entry.layout
    end
  end

  state.backend = "hyprland"
  state.output = output
  state.focusedOutput = focusedOutput
  state.active = monitorActive
  state.layout = nextLayout or state.layout
  state.workspaces = list
  state.allWorkspaces = all
  state.scoped = isScoped
end

pollHyprland = function()
  if state.hyprlandPolling then
    state.hyprlandDirty = true
    return
  end

  state.hyprlandPolling = true
  state.hyprlandDirty = false
  state.lastFullPoll = noctalia.nowMs()

  local output = state.output
  local results = {}
  local pending = 2

  local function finish(name, result)
    results[name] = result
    pending = pending - 1
    if pending == 0 then
      applyHyprlandPoll(results, output)
      endHyprlandPoll()
    end
  end

  local function fetch(name, command)
    local accepted = noctalia.runAsync(command, function(result)
      finish(name, result)
    end)
    if not accepted then
      finish(name, nil)
    end
  end

  fetch("monitors", "hyprctl -j monitors")
  fetch("workspaces", "hyprctl -j workspaces")
end

local layoutCheckBusy = false

local function checkHyprlandLayout()
  if layoutCheckBusy or state.hyprlandPolling then
    return
  end

  layoutCheckBusy = true
  local active = state.active

  local started = noctalia.runAsync("hyprctl -j workspaces", function(result)
    layoutCheckBusy = false
    local workspaces = decodeJson(result)
    if type(workspaces) ~= "table" then
      return
    end

    for _, workspace in ipairs(workspaces) do
      if workspaceKey(workspace) == active then
        local layout = workspace.tiledLayout
        if layout and layout ~= state.layout then
          state.layout = layout
          render()
        end
        return
      end
    end

    pollHyprland()
  end)

  if not started then
    layoutCheckBusy = false
  end
end

local function normalizeUmbrielWorkspace(workspace)
  local index = tonumber(workspace.index)
  if not index or index <= 0 then
    return nil
  end
  return {
    key = index,
    id = index,
    index = index,
    name = workspace.name,
    windows = tonumber(workspace.window_count) or 0,
    layout = workspace.layout,
    urgent = workspace.urgent == true,
    active = workspace.active == true,
    focused = workspace.focused == true,
    output = workspace.output,
  }
end

local function applyUmbriel(data)
  if type(data) ~= "table" then
    return false
  end

  local output = state.output
  local scoped = {}
  local all = {}
  local nextActive = nil
  local nextLayout = state.layout
  local focusedActive = nil
  local focusedLayout = nil
  local focusedOutput = nil

  for _, workspace in ipairs(data) do
    local entry = normalizeUmbrielWorkspace(workspace)
    if entry then
      all[#all + 1] = entry
      if entry.focused then
        focusedActive = entry.id
        focusedLayout = entry.layout
        focusedOutput = entry.output
      end
      if output == nil or entry.output == output then
        scoped[#scoped + 1] = entry
        if entry.active then
          nextActive = entry.id
          nextLayout = entry.layout or nextLayout
        end
      end
    end
  end

  local list = scoped
  if output ~= nil and #scoped == 0 then
    list = all
    for _, entry in ipairs(all) do
      if entry.focused then
        nextActive = entry.id
        nextLayout = entry.layout or nextLayout
        break
      end
    end
    if nextActive == nil then
      for _, entry in ipairs(all) do
        if entry.active then
          nextActive = entry.id
          nextLayout = entry.layout or nextLayout
          break
        end
      end
    end
  end

  if output == nil and focusedActive ~= nil then
    nextActive = focusedActive
    nextLayout = focusedLayout or nextLayout
  end

  if nextActive == nil then
    return false
  end

  state.backend = "umbriel"
  state.output = output
  state.focusedOutput = focusedOutput
  state.active = nextActive
  state.layout = nextLayout
  state.workspaces = list
  state.allWorkspaces = all
  state.scoped = output == nil or #scoped > 0
  render()
  return true
end

local function pollUmbriel()
  noctalia.runAsync("umbriel workspaces --json", function(result)
    if result and result.exitCode == 0 then
      local data = noctalia.json.decode(result.stdout)
      if applyUmbriel(data) then
        return
      end
    end

    if state.compositor == "umbriel" then
      return
    end

    state.backend = nil
    pollHyprland()
  end)
end

applyUmbrielSlots = function()
  if state.compositor ~= "umbriel" or state.output == nil
      or state.umbrielSlotsBusy then
    return
  end
  if state.umbrielSlotsOutput == state.output
      and state.umbrielSlotsValue == slots then
    return
  end

  state.umbrielSlotsBusy = true
  local output = state.output

  local function finish()
    state.umbrielSlotsBusy = false
  end

  local function setMinimum()
    state.umbrielSlotsOutput = output
    state.umbrielSlotsValue = slots
    local accepted = noctalia.runAsync({
      "umbriel", "config", "set",
      "output." .. output .. ".min_workspaces", tostring(slots),
    }, function()
      finish()
      pollUmbriel()
    end)
    if not accepted then
      finish()
    end
  end

  local accepted = noctalia.runAsync({
    "umbriel", "config", "get", "output." .. output .. ".workspaces",
  }, function(result)
    if result and result.exitCode == 0 then
      local value = result.stdout or ""
      if value ~= "" and not string.find(value, "dynamic", 1, true) then
        finish()
        return
      end
    end
    setMinimum()
  end)
  if not accepted then
    setMinimum()
  end
end

local function poll()
  if state.backend == "umbriel" then
    pollUmbriel()
  elseif state.backend == "hyprland" then
    pollHyprland()
  elseif noctalia.commandExists("umbriel") then
    pollUmbriel()
  else
    pollHyprland()
  end
end

local function normalizeAddress(address)
  if type(address) ~= "string" then
    return nil
  end
  address = string.lower(address)
  if string.sub(address, 1, 2) == "0x" then
    address = string.sub(address, 3)
  end
  return address
end

local function addUrgentAddress(address, key)
  address = normalizeAddress(address)
  if not address or key == nil then
    return
  end

  local previous = state.urgentWindows[address]
  if previous == key then
    return
  end
  if previous ~= nil then
    local count = (state.urgentWorkspaces[previous] or 0) - 1
    if count > 0 then
      state.urgentWorkspaces[previous] = count
    else
      state.urgentWorkspaces[previous] = nil
    end
  end

  state.urgentWindows[address] = key
  state.urgentWorkspaces[key] = (state.urgentWorkspaces[key] or 0) + 1
  render()
end

local function clearUrgentAddress(address)
  address = normalizeAddress(address)
  if not address then
    return
  end

  local key = state.urgentWindows[address]
  if key == nil then
    return
  end

  state.urgentWindows[address] = nil
  local count = (state.urgentWorkspaces[key] or 0) - 1
  if count > 0 then
    state.urgentWorkspaces[key] = count
  else
    state.urgentWorkspaces[key] = nil
  end
  render()
end

local function markUrgentWindow(address)
  address = normalizeAddress(address)
  if not address then
    return
  end

  noctalia.runAsync("hyprctl -j clients", function(result)
    local clients = decodeJson(result)
    if type(clients) ~= "table" then
      return
    end
    for _, client in ipairs(clients) do
      if normalizeAddress(client.address) == address then
        addUrgentAddress(address, workspaceKey(client.workspace))
        return
      end
    end
  end)
end

local hyprlandRefreshEvents = {
  workspacev2 = true,
  focusedmonv2 = true,
  createworkspacev2 = true,
  destroyworkspacev2 = true,
  moveworkspacev2 = true,
  activespecialv2 = true,
  renameworkspace = true,
  changeworkspaceid = true,
  openwindow = true,
  monitoraddedv2 = true,
  monitorremovedv2 = true,
}

state.compositor = noctalia.compositor.name()
if state.compositor == "umbriel" then
  state.backend = "umbriel"
elseif state.compositor == "hyprland" then
  state.backend = "hyprland"
end

state.subscriptionId = noctalia.compositor.subscribe({ events = { "workspaces" } }, function(event, data)
  if event == "workspaces" and type(data) == "table" then
    applyUmbriel(data)
  elseif event == "reset" then
    poll()
  elseif state.compositor == "hyprland" then
    if event == "urgent" then
      markUrgentWindow(data)
    elseif event == "activewindowv2" then
      clearUrgentAddress(data)
    elseif event == "closewindow" or event == "kill" then
      clearUrgentAddress(data)
      pollHyprland()
    elseif event == "movewindowv2" then
      local address = string.match(data or "", "^([^,]+)")
      if address and state.urgentWindows[normalizeAddress(address)] then
        markUrgentWindow(address)
      end
      pollHyprland()
    elseif hyprlandRefreshEvents[event] then
      pollHyprland()
    end
  end
end)

local updateInterval = 1000
if state.subscriptionId and state.compositor == "hyprland" then
  updateInterval = 250
elseif state.subscriptionId and state.compositor == "umbriel" then
  updateInterval = 10000
end
noctalia.setUpdateInterval(updateInterval)

function update()
  if applyPersistentWorkspaces then
    applyPersistentWorkspaces()
  end
  if captureWidgetContext() then
    if applyUmbrielSlots then
      applyUmbrielSlots()
    end
    poll()
    return
  end
  if state.backend == "hyprland" and state.subscriptionId ~= nil
      and noctalia.nowMs() - state.lastFullPoll < 10000 then
    checkHyprlandLayout()
  else
    poll()
  end
end

captureWidgetContext()
applyUmbrielSlots()
applyPersistentWorkspaces()
poll()
