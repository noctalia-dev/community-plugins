--!nonstrict
-- Hyprland 0.56+/0.57 Lua & legacy dispatch helpers, window matching, and guard evaluators.

local Store = require("./store.luau")

local Hypr = {}

local COMMON_TERMINALS = {
  "kitty",
  "alacritty",
  "wezterm",
  "foot",
  "ghostty",
  "gnome-terminal",
  "konsole",
  "xfce4-terminal",
  "xterm",
}

local TERMINAL_SET = {}
for _, name in ipairs(COMMON_TERMINALS) do
  TERMINAL_SET[name] = true
end

function Hypr.luaEscape(s: string): string
  local out = s:gsub("\\", "\\\\")
  out = out:gsub('"', '\\"')
  out = out:gsub("\n", "\\n")
  out = out:gsub("\r", "\\r")
  return out
end

-- Hyprland 0.57+ Lua rule table format for hl.dsp.exec_cmd(cmd, rules?).
function Hypr.buildExecLua(cmd: string, workspace: string?, silent: boolean): string
  local escapedCmd = Hypr.luaEscape(cmd)
  local ws = Store.trim(workspace)
  if ws ~= "" and silent then
    return string.format(
      'hl.dsp.exec_cmd("%s", { workspace = "%s silent", no_initial_focus = true })',
      escapedCmd,
      Hypr.luaEscape(ws)
    )
  elseif ws ~= "" then
    return string.format('hl.dsp.exec_cmd("%s", { workspace = "%s" })', escapedCmd, Hypr.luaEscape(ws))
  elseif silent then
    return string.format('hl.dsp.exec_cmd("%s", { no_initial_focus = true })', escapedCmd)
  end
  return string.format('hl.dsp.exec_cmd("%s")', escapedCmd)
end

function Hypr.translateToLuaDispatch(cmd: string): string
  local clean = Store.trim(cmd)
  if clean:sub(1, 17) == "hyprctl dispatch " then
    clean = Store.trim(clean:sub(18))
  end
  if clean:sub(1, 7) == "hl.dsp." or clean:sub(1, 12) == "hl.dispatch(" then
    return clean
  end

  local lower = clean:lower()
  if lower == "killactive" then
    return "hl.dsp.window.close()"
  elseif lower == "fullscreen" then
    return 'hl.dsp.window.fullscreen({ action = "toggle" })'
  elseif lower == "togglefloating" then
    return 'hl.dsp.window.float({ action = "toggle" })'
  elseif lower == "reload" then
    return "hl.dsp.reload_config()"
  elseif clean:sub(1, 10) == "workspace " then
    return string.format('hl.dsp.focus({ workspace = "%s" })', Hypr.luaEscape(Store.trim(clean:sub(11))))
  elseif clean:sub(1, 22) == "movetoworkspacesilent " then
    return string.format(
      'hl.dsp.window.move({ workspace = "%s", silent = true })',
      Hypr.luaEscape(Store.trim(clean:sub(23)))
    )
  elseif clean:sub(1, 16) == "movetoworkspace " then
    return string.format(
      'hl.dsp.window.move({ workspace = "%s" })',
      Hypr.luaEscape(Store.trim(clean:sub(17)))
    )
  elseif lower == "togglespecialworkspace" then
    return "hl.dsp.workspace.toggle_special()"
  elseif clean:sub(1, 23) == "togglespecialworkspace " then
    local name = Store.trim(clean:sub(24))
    if name == "" then
      return "hl.dsp.workspace.toggle_special()"
    end
    return string.format('hl.dsp.workspace.toggle_special("%s")', Hypr.luaEscape(name))
  elseif clean:sub(1, 5) == "exec " then
    return string.format('hl.dsp.exec_cmd("%s")', Hypr.luaEscape(Store.trim(clean:sub(6))))
  end
  return clean
end

function Hypr.getActiveMonitors(): { string }
  local monitors = {}
  local outputs = noctalia.outputs()
  if type(outputs) == "table" then
    for _, out in ipairs(outputs) do
      if type(out.name) == "string" and out.name ~= "" then
        table.insert(monitors, out.name)
      end
    end
  end
  return monitors
end

function Hypr.resolveWorkspace(workspace: string?, monitorCond: string?, activeMonitors: { string }): string?
  if type(monitorCond) == "string" and monitorCond ~= "" then
    local mon, trueWs, falseWs = monitorCond:match("^([^?]+)%?([^:]*):(.*)$")
    if mon then
      local targetMon = Store.trim(mon)
      local connected = false
      for _, m in ipairs(activeMonitors) do
        if m == targetMon then
          connected = true
          break
        end
      end
      local chosen = Store.trim(connected and trueWs or falseWs)
      if chosen ~= "" then
        return chosen
      end
      return nil
    end
  end
  local ws = Store.trim(workspace)
  if ws ~= "" then
    return ws
  end
  return nil
end

function Hypr.getTerminalEmulator(): string?
  local configured = Store.trim(noctalia.getConfig("terminal_command"))
  if configured ~= "" then
    return configured
  end
  local envTerm = Store.trim(noctalia.getenv("TERMINAL"))
  if envTerm ~= "" then
    return envTerm
  end
  for _, term in ipairs(COMMON_TERMINALS) do
    if noctalia.commandExists(term) then
      return term
    end
  end
  return nil
end

function Hypr.shellQuoteArg(arg: string): string
  if arg:find("[ \"']") then
    return "'" .. arg:gsub("'", "'\\''") .. "'"
  end
  return arg
end

function Hypr.wrapInTerminal(cmd: string): string
  local term = Hypr.getTerminalEmulator()
  if term then
    return term .. ' -e sh -c "' .. cmd:gsub('"', '\\"') .. '"'
  end
  return cmd
end

function Hypr.getBinName(execArgs: { string }): string?
  if #execArgs == 0 then
    return nil
  end
  for _, arg in ipairs(execArgs) do
    local base = arg:match("([^/]+)$") or arg
    if base ~= "env" and base ~= "sh" and base ~= "bash" and base ~= "flatpak"
      and base:sub(1, 1) ~= "-" and not base:find("=", 1, true)
    then
      return base
    end
  end
  return execArgs[1]:match("([^/]+)$") or execArgs[1]
end

function Hypr.isTerminalApp(entry: any): boolean
  if entry.terminal then
    return true
  end
  local bin = Hypr.getBinName(entry.exec or {})
  if bin and TERMINAL_SET[bin:lower()] then
    return true
  end
  return false
end

function Hypr.classMatches(candidate: string?, expected: string?): boolean
  if type(candidate) ~= "string" or type(expected) ~= "string" then
    return false
  end
  local c = candidate:lower()
  local e = expected:lower()
  if c == "" or e == "" then
    return false
  end
  local tail = c:match("([^.]+)$") or c
  return c == e or tail == e
end

function Hypr.entryHasOpenWindow(entry: any, clients: { any }): boolean
  local wmClass = entry.startup_wm_class or ""
  local desktopId = (entry.filename or ""):match("^(.+)%.desktop$") or (entry.filename or "")
  local binName = Hypr.getBinName(entry.exec or {}) or ""

  local function tokenMatches(candidate: string?): boolean
    if type(candidate) ~= "string" or candidate == "" then
      return false
    end
    return (wmClass ~= "" and Hypr.classMatches(candidate, wmClass))
      or (desktopId ~= "" and Hypr.classMatches(candidate, desktopId))
      or (binName ~= "" and Hypr.classMatches(candidate, binName))
  end

  for _, client in ipairs(clients) do
    if client.mapped ~= false then
      if tokenMatches(client.class) or tokenMatches(client.initialClass) then
        return true
      end
    end
  end
  return false
end

function Hypr.queryClientsAsync(callback: (clients: { any }) -> ())
  noctalia.runAsync({ "hyprctl", "clients", "-j" }, function(res)
    if res.exitCode == 0 and res.stdout ~= "" then
      local decoded = noctalia.json.decode(res.stdout)
      if type(decoded) == "table" then
        callback(decoded)
        return
      end
    end
    callback({})
  end, 4000)
end

function Hypr.matchClientToDesktop(className: string, initialClass: string, apps: { any }): string
  local function matchesAny(candidate: string?): boolean
    if type(candidate) ~= "string" or candidate == "" then
      return false
    end
    return Hypr.classMatches(className, candidate) or Hypr.classMatches(initialClass, candidate)
  end

  for _, app in ipairs(apps) do
    local stem = app.filename:match("^(.+)%.desktop$") or app.filename
    local bin = Hypr.getBinName(app.exec or {})
    if matchesAny(app.startup_wm_class) or matchesAny(stem) or matchesAny(bin) then
      return app.filename
    end
  end
  if className ~= "" then
    return className
  end
  return initialClass
end

function Hypr.isOnBattery(): boolean
  local entries = noctalia.listDir("/sys/class/power_supply")
  if type(entries) ~= "table" then
    return false
  end
  for _, name in ipairs(entries) do
    if name:sub(1, 3) == "BAT" then
      local status = noctalia.readFile("/sys/class/power_supply/" .. name .. "/status")
      if type(status) == "string" and Store.trim(status):lower() == "discharging" then
        return true
      end
    end
  end
  return false
end

function Hypr.evaluateTimeCondition(timeCond: string): boolean
  local parsed = Store.parseTimeCondition(timeCond)
  if not parsed then
    return true
  end
  local currStr = noctalia.formatTime("%H:%M")
  local currMins = Store.parseHhmm(currStr)
  if not currMins then
    return true
  end
  if parsed.kind == "after" then
    return currMins >= parsed.mins
  elseif parsed.kind == "before" then
    return currMins <= parsed.mins
  elseif parsed.kind == "between" then
    if parsed.startMins <= parsed.endMins then
      return currMins >= parsed.startMins and currMins <= parsed.endMins
    end
    return currMins >= parsed.startMins or currMins <= parsed.endMins
  end
  return true
end

function Hypr.evaluateConditionAsync(cond: any, callback: (met: boolean) -> ())
  if type(cond) ~= "table" then
    callback(true)
    return
  end
  if cond.if_battery ~= nil then
    if Hypr.isOnBattery() ~= (cond.if_battery == true) then
      callback(false)
      return
    end
  end
  if type(cond.if_time) == "string" and cond.if_time ~= "" then
    if not Hypr.evaluateTimeCondition(cond.if_time) then
      callback(false)
      return
    end
  end
  if type(cond.if_process_not_running) == "string" and Store.trim(cond.if_process_not_running) ~= "" then
    noctalia.processMatches(function(matched)
      callback(not matched)
    end, Store.trim(cond.if_process_not_running))
    return
  end
  callback(true)
end

return Hypr
