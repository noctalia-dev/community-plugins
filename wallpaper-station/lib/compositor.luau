--!nonstrict
local util = require("./util.luau")

local M = {}

-- Hyprland socket2 events after which the fullscreen picture may have changed. The
-- `fullscreen` event alone does not say which workspace it belongs to, so every one of
-- these triggers a re-query through hyprctl.
M.HYPR_EVENTS = {
  fullscreen = true,
  workspace = true,
  workspacev2 = true,
  focusedmon = true,
  focusedmonv2 = true,
  activespecial = true,
  activespecialv2 = true,
  openwindow = true,
  closewindow = true,
  movewindow = true,
  movewindowv2 = true,
  monitoradded = true,
  monitoraddedv2 = true,
  monitorremoved = true,
  monitorremovedv2 = true,
  destroyworkspace = true,
  destroyworkspacev2 = true,
}

-- Pure: per-output fullscreen from `hyprctl -j monitors` and `hyprctl -j workspaces`.
function M.parseHyprland(monitorsText, workspacesText)
  local monitors = noctalia.json.decode(monitorsText or "")
  local workspaces = noctalia.json.decode(workspacesText or "")
  if type(monitors) ~= "table" or type(workspaces) ~= "table" then
    return nil
  end
  local fullscreenById = {}
  for _, ws in ipairs(workspaces) do
    if type(ws) == "table" and ws.id ~= nil then
      fullscreenById[ws.id] = ws.hasfullscreen == true
    end
  end
  local perOutput, any = {}, false
  for _, mon in ipairs(monitors) do
    if type(mon) == "table" and type(mon.name) == "string" then
      local active = type(mon.activeWorkspace) == "table" and fullscreenById[mon.activeWorkspace.id] == true
      local special = type(mon.specialWorkspace) == "table" and mon.specialWorkspace.id ~= 0
        and fullscreenById[mon.specialWorkspace.id] == true
      perOutput[mon.name] = active or special or false
      if perOutput[mon.name] then
        any = true
      end
    end
  end
  return { any = any, perOutput = perOutput }
end

local backends = {}

backends.hyprland = function(self)
  local api = {}

  function api.query(cb)
    local monitorsOut = nil
    util.run({ "hyprctl", "-j", "monitors" }, function(res)
      if res == nil or res.exitCode ~= 0 then
        cb(nil)
        return
      end
      monitorsOut = res.stdout
      util.run({ "hyprctl", "-j", "workspaces" }, function(res2)
        if res2 == nil or res2.exitCode ~= 0 then
          cb(nil)
          return
        end
        cb(M.parseHyprland(monitorsOut, res2.stdout))
      end, 3000)
    end, 3000)
  end

  function api.onEvent(name, _data)
    if name == "reset" then
      self.setState({ any = false, perOutput = {} })
      self.requery()
    elseif name == "fullscreen" and _data == "1" then
      -- Fast path while the confirming query runs: a fullscreen window just appeared.
      self.setState({ any = true, perOutput = self.state.perOutput })
      self.requery()
    elseif M.HYPR_EVENTS[name] then
      self.requery()
    end
  end

  return api
end

-- niri and others: no backend yet. A niri backend would read `WindowsChanged` /
-- `WindowOpenedOrChanged` events (is_fullscreen is not reported there today) and fall back
-- to `niri msg -j windows`.
backends.niri = nil

function M.new(opts)
  opts = opts or {}
  local self = {
    name = noctalia.compositor.name(),
    state = { any = false, perOutput = {} },
    subscribed = false,
    supported = false,
    onChange = opts.onChange,
    timers = opts.timers,
    canQuery = opts.canQuery ~= false,
    subscription = nil,
  }

  function self.setState(s)
    local changed = s.any ~= self.state.any
    for name, v in pairs(s.perOutput or {}) do
      if (self.state.perOutput or {})[name] ~= v then
        changed = true
      end
    end
    for name, v in pairs(self.state.perOutput or {}) do
      if (s.perOutput or {})[name] ~= v then
        changed = true
      end
    end
    self.state = s
    if changed and self.onChange then
      self.onChange(s.any, s)
    end
  end

  local backend = backends[self.name]
  self.backend = backend and backend(self) or nil
  self.supported = self.backend ~= nil

  local requeryPending = false
  function self.requery()
    if self.backend == nil or not self.canQuery or requeryPending then
      return
    end
    requeryPending = true
    local run = function()
      requeryPending = false
      self.backend.query(function(s)
        if s ~= nil then
          self.setState(s)
        end
      end)
    end
    if self.timers then
      self.timers.after(250, run, "compositor-requery")
    else
      run()
    end
  end

  function self.start()
    if self.backend == nil then
      util.debug("compositor " .. tostring(self.name) .. ": no fullscreen backend")
      return false
    end
    self.subscription = noctalia.compositor.subscribe(nil, function(event, data)
      self.backend.onEvent(event, data)
    end)
    self.subscribed = self.subscription ~= nil
    self.requery()
    return self.subscribed
  end

  -- One-off check before a scheduled change; `cb(anyFullscreen)`. Falls back to the
  -- event-derived state when no query tool is available.
  function self.checkNow(cb)
    if self.backend == nil then
      cb(false)
      return
    end
    if not self.canQuery then
      cb(self.state.any)
      return
    end
    self.backend.query(function(s)
      if s ~= nil then
        self.setState(s)
        cb(s.any)
      else
        cb(self.state.any)
      end
    end)
  end

  function self.isFullscreen()
    return self.state.any == true
  end

  return self
end

return M
