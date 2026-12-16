--!nonstrict
-- Workspace Slices compositor service.
-- Maintains one shared compositor event stream (Umbriel or niri) across all
-- bar widget instances and executes workspace-switch / window-focus actions.

local compositor = noctalia.compositor.name()
local available = false
local workspaces = {}
local windows = {}
local outputWidths = {}

local function refreshShellOutputs()
  local outs = noctalia.outputs()
  if type(outs) ~= "table" then
    return
  end
  for _, out in ipairs(outs) do
    if type(out) == "table" and type(out.name) == "string" and type(out.width) == "number" and out.width > 0 then
      outputWidths[out.name] = out.width
    end
  end
end

local function publish()
  noctalia.state.set("workspace_slices.state", {
    compositor = compositor,
    available = available,
    workspaces = workspaces,
    windows = windows,
    outputWidths = outputWidths,
  })
end

-- ── Umbriel event stream ─────────────────────────────────────────────────────

local function onUmbrielEvent(event, data)
  if event == "reset" then
    available = false
    workspaces = {}
    windows = {}
    publish()
    return
  end
  if event == "error" then
    noctalia.log("workspace-slices: umbriel stream error: " .. tostring(data))
    return
  end

  if event == "workspaces" and type(data) == "table" then
    workspaces = data
    available = true
    publish()
  elseif event == "windows" and type(data) == "table" then
    windows = data
    available = true
    publish()
  elseif event == "outputs" and type(data) == "table" then
    for _, out in ipairs(data) do
      if type(out) == "table" and type(out.name) == "string" then
        local ls = out.logical_size
        if type(ls) == "table" and type(ls.width) == "number" and ls.width > 0 then
          outputWidths[out.name] = ls.width
        end
      end
    end
    if available then
      publish()
    end
  end
end

-- ── niri event stream ────────────────────────────────────────────────────────

local niriWorkspacesById = {}
local niriWindowsById = {}

local function rebuildNiriLists()
  local wsList = {}
  for _, ws in pairs(niriWorkspacesById) do
    table.insert(wsList, ws)
  end
  local winList = {}
  for _, win in pairs(niriWindowsById) do
    table.insert(winList, win)
  end
  workspaces = wsList
  windows = winList
end

local function onNiriEvent(event, data)
  if event == "reset" then
    available = false
    niriWorkspacesById = {}
    niriWindowsById = {}
    workspaces = {}
    windows = {}
    publish()
    return
  end
  if type(data) ~= "table" then
    return
  end

  if event == "WorkspacesChanged" and type(data.workspaces) == "table" then
    niriWorkspacesById = {}
    for _, ws in ipairs(data.workspaces) do
      if type(ws) == "table" and ws.id ~= nil then
        niriWorkspacesById[ws.id] = ws
      end
    end
    available = true
  elseif event == "WorkspaceActivated" and data.id ~= nil then
    local target = niriWorkspacesById[data.id]
    if target ~= nil then
      local out = target.output
      for _, ws in pairs(niriWorkspacesById) do
        if ws.output == out then
          ws.is_active = (ws.id == data.id)
        end
        if data.focused == true then
          ws.is_focused = (ws.id == data.id)
        end
      end
    end
  elseif event == "WorkspaceActiveWindowChanged" and data.workspace_id ~= nil then
    local ws = niriWorkspacesById[data.workspace_id]
    if ws ~= nil then
      ws.active_window_id = data.active_window_id
    end
  elseif event == "WorkspaceUrgencyChanged" and data.id ~= nil then
    local ws = niriWorkspacesById[data.id]
    if ws ~= nil then
      ws.is_urgent = data.urgent == true
    end
  elseif event == "WindowsChanged" and type(data.windows) == "table" then
    niriWindowsById = {}
    for _, w in ipairs(data.windows) do
      if type(w) == "table" and w.id ~= nil then
        niriWindowsById[w.id] = w
      end
    end
    available = true
  elseif event == "WindowOpenedOrChanged" and type(data.window) == "table" and data.window.id ~= nil then
    local w = data.window
    if w.is_focused == true then
      for _, existing in pairs(niriWindowsById) do
        existing.is_focused = false
      end
    end
    niriWindowsById[w.id] = w
  elseif event == "WindowClosed" and data.id ~= nil then
    niriWindowsById[data.id] = nil
  elseif event == "WindowFocusChanged" then
    for id, w in pairs(niriWindowsById) do
      w.is_focused = (data.id ~= nil and id == data.id)
    end
  elseif event == "WindowLayoutsChanged" and type(data.changes) == "table" then
    for _, change in ipairs(data.changes) do
      if type(change) == "table" and change[1] ~= nil and change[2] ~= nil then
        local w = niriWindowsById[change[1]]
        if w ~= nil then
          w.layout = change[2]
        end
      end
    end
  elseif event == "WindowUrgencyChanged" and data.id ~= nil then
    local w = niriWindowsById[data.id]
    if w ~= nil then
      w.is_urgent = data.urgent == true
    end
  else
    return
  end

  rebuildNiriLists()
  publish()
end

-- ── Action dispatch ──────────────────────────────────────────────────────────

local function handleAction(req)
  if type(req) ~= "table" or not available then
    return
  end

  if compositor == "umbriel" then
    if req.kind == "switch_workspace" and type(req.workspace) == "table" then
      local ws = req.workspace
      local payload
      if ws.named == true and type(ws.name) == "string" and ws.name ~= "" then
        payload = { action = "workspace-switch", workspace = ws.name }
      elseif type(ws.index) == "number" then
        payload = { action = "workspace-switch", workspace = ws.index, output = ws.output }
      end
      if payload ~= nil then
        noctalia.umbriel.action(payload)
      end
    elseif req.kind == "focus_window" and type(req.windowId) == "string" and req.windowId ~= "" then
      noctalia.umbriel.action({ action = "window-focus", window = req.windowId })
    end
  elseif compositor == "niri" then
    if req.kind == "switch_workspace" and type(req.workspace) == "table" then
      local ws = req.workspace
      local ref = if type(ws.idx) == "number" then tostring(ws.idx) else tostring(ws.name or "")
      if ref ~= "" then
        noctalia.runAsync({ "niri", "msg", "action", "focus-workspace", ref })
      end
    elseif req.kind == "focus_window" and req.windowId ~= nil then
      noctalia.runAsync({ "niri", "msg", "action", "focus-window", "--id", tostring(req.windowId) })
    end
  end
end

noctalia.state.watch("workspace_slices.action", handleAction)

function onOutputsChanged()
  refreshShellOutputs()
  publish()
end

refreshShellOutputs()
publish()

if compositor == "umbriel" then
  noctalia.compositor.subscribe({ events = { "workspaces", "windows", "outputs" } }, onUmbrielEvent)
elseif compositor == "niri" then
  noctalia.compositor.subscribe(nil, onNiriEvent)
end
