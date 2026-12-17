--!nonstrict
-- Config persistence, .desktop scanning, presets, and health validation for Hyprlaunch.

local Store = {}

local EXEC_PLACEHOLDERS = {
  ["%f"] = true,
  ["%F"] = true,
  ["%u"] = true,
  ["%U"] = true,
  ["%d"] = true,
  ["%D"] = true,
  ["%n"] = true,
  ["%N"] = true,
  ["%i"] = true,
  ["%c"] = true,
  ["%k"] = true,
}

function Store.deepCopy(val: any): any
  if type(val) ~= "table" then
    return val
  end
  local copy = {}
  for k, v in pairs(val) do
    copy[k] = Store.deepCopy(v)
  end
  return copy
end

function Store.trim(s: string?): string
  if type(s) ~= "string" then
    return ""
  end
  return noctalia.string.trim(s)
end

function Store.getConfigPath(): string
  local configured = noctalia.getConfig("config_path")
  if type(configured) == "string" and Store.trim(configured) ~= "" then
    return noctalia.expandPath(Store.trim(configured))
  end
  local dataDir = noctalia.pluginDataDir()
  if type(dataDir) == "string" and dataDir ~= "" then
    return dataDir .. "/config.json"
  end
  return noctalia.expandPath("~/.local/state/noctalia/plugins/data/lehkost16/hyprlaunch/config.json")
end

function Store.defaultConfig(): any
  return {
    active_workflow = "default",
    workflows = {
      default = {
        name = "default",
        description = "Default developer workstation startup",
        on_error = "continue",
        steps = {
          {
            type = "notify",
            title = "Hyprlaunch",
            body = "Launching default workspace...",
          },
          {
            type = "launch",
            desktop = "firefox.desktop",
            workspace = "1",
            silent = false,
            parallel = true,
          },
          {
            type = "launch",
            desktop = "kitty.desktop",
            workspace = "2",
            silent = true,
            parallel = true,
          },
        },
      },
    },
  }
end

function Store.presetNames(): { string }
  return {
    "Deep Coding",
    "Gaming Mode",
    "Content Creation",
  }
end

function Store.presetWorkflow(name: string): any
  if name == "Deep Coding" then
    return {
      name = "Deep Coding",
      description = "Editor and browser startup workflow",
      on_error = "continue",
      steps = {
        { type = "notify", title = "Deep Coding", body = "Entering development workspace..." },
        { type = "launch", desktop = "firefox.desktop", workspace = "1", silent = false, parallel = true },
        { type = "launch", desktop = "kitty.desktop", workspace = "2", silent = true, parallel = true },
        { type = "wait", ms = 500 },
        { type = "dispatch", command = 'hl.dsp.focus({ workspace = "2" })' },
      },
    }
  elseif name == "Gaming Mode" then
    return {
      name = "Gaming Mode",
      description = "Disable heavy effects and launch Steam",
      on_error = "continue",
      steps = {
        { type = "notify", title = "Gaming Mode", body = "Preparing gaming session..." },
        { type = "script", command = "hyprctl keyword decoration:blur:enabled false" },
        { type = "script", command = "hyprctl keyword decoration:shadow:enabled false" },
        { type = "launch", desktop = "steam.desktop", workspace = "4", silent = false, parallel = false },
      },
    }
  elseif name == "Content Creation" then
    return {
      name = "Content Creation",
      description = "Notes and recording studio setup",
      on_error = "continue",
      steps = {
        { type = "notify", title = "Media Studio", body = "Booting content workspace..." },
        { type = "launch", desktop = "obsidian.desktop", workspace = "3", silent = false, parallel = true },
        { type = "launch", desktop = "obs.desktop", workspace = "3", silent = true, parallel = true },
      },
    }
  end
  return nil
end

local function normalizeConfig(cfg: any): any
  local firstKey = nil
  for name, wf in pairs(cfg.workflows) do
    if type(wf) == "table" then
      if firstKey == nil or name < firstKey then
        firstKey = name
      end
      wf.name = wf.name or name
      if wf.on_error ~= "stop" then
        wf.on_error = "continue"
      end
      if type(wf.steps) ~= "table" then
        wf.steps = {}
      end
      for _, step in ipairs(wf.steps) do
        if step.type == "launch" and step.parallel == nil then
          step.parallel = false
        end
      end
    end
  end
  if type(cfg.active_workflow) ~= "string" or not cfg.workflows[cfg.active_workflow] then
    cfg.active_workflow = firstKey or ""
  end
  return cfg
end

function Store.loadConfig(): (any, string?)
  local path = Store.getConfigPath()
  if not noctalia.fileExists(path) and not noctalia.fileInfo(path) then
    local cfg = Store.defaultConfig()
    local ok, saveErr = Store.saveConfig(cfg)
    if not ok then
      return nil, saveErr or ("Failed to initialize config file: " .. path)
    end
    return cfg, nil
  end

  local raw, readErr = noctalia.readFile(path)
  if type(raw) ~= "string" then
    return nil, string.format("Failed to read config '%s': %s", path, tostring(readErr or "unknown error"))
  end
  if Store.trim(raw) == "" then
    return nil, string.format("Config file '%s' is empty.", path)
  end

  local decoded, decodeErr = noctalia.json.decode(raw)
  if type(decoded) ~= "table" or type(decoded.workflows) ~= "table" then
    local detail = decodeErr and (": " .. tostring(decodeErr)) or ": missing 'workflows' object"
    return nil, string.format("Malformed config '%s'%s", path, detail)
  end

  return normalizeConfig(decoded), nil
end

function Store.saveConfig(cfg: any): (boolean, string?)
  local path = Store.getConfigPath()
  local parent = path:match("^(.*)/[^/]+$")
  if parent and parent ~= "" then
    noctalia.mkdirAll(parent)
  end
  local encoded, encErr = noctalia.json.encode(cfg, true)
  if not encoded then
    return false, encErr or "Failed to encode config JSON"
  end
  local tmpPath = path .. "." .. tostring(noctalia.nowMs()) .. ".tmp"
  local ok, writeErr = noctalia.writeFile(tmpPath, encoded .. "\n")
  if not ok then
    return false, writeErr or "Failed to write temporary config file"
  end
  local renamed, renErr = noctalia.renameFile(tmpPath, path)
  if not renamed then
    noctalia.removeFile(tmpPath)
    return false, renErr or "Failed to replace config file"
  end
  noctalia.state.set("config_rev", noctalia.nowMs())
  return true, nil
end

function Store.sortedWorkflowNames(cfg: any): { string }
  local names = {}
  if type(cfg) == "table" and type(cfg.workflows) == "table" then
    for name in pairs(cfg.workflows) do
      table.insert(names, name)
    end
  end
  table.sort(names)
  return names
end

function Store.friendlyAppName(desktop: string): string
  local base = desktop:match("([^/]+)$") or desktop
  local stem = base:match("^(.+)%.desktop$")
  if stem then
    local short = stem:match("([^.]+)$")
    if short and short ~= "" then
      return short
    end
    return stem
  end
  return base
end

function Store.formatDurationMs(ms: number): string
  if ms >= 1000 and ms % 100 == 0 then
    return string.format("%.1fs", ms / 1000)
  end
  return tostring(math.floor(ms)) .. "ms"
end

-- ── Desktop Entry Scanning & Parsing ─────────────────────────────────────────

function Store.getDesktopSearchPaths(): { string }
  local paths = {}
  local seen = {}
  local function addDir(dir: string)
    local clean = dir:gsub("/+$", "")
    if clean ~= "" and not seen[clean] then
      seen[clean] = true
      table.insert(paths, clean)
    end
  end

  local dataHome = noctalia.getenv("XDG_DATA_HOME")
  if type(dataHome) == "string" and dataHome ~= "" then
    addDir(dataHome .. "/applications")
  else
    addDir(noctalia.expandPath("~/.local/share/applications"))
  end

  local dataDirs = noctalia.getenv("XDG_DATA_DIRS")
  if type(dataDirs) == "string" and dataDirs ~= "" then
    for dir in string.gmatch(dataDirs, "[^:]+") do
      if dir ~= "" then
        addDir(dir .. "/applications")
      end
    end
  else
    addDir("/usr/local/share/applications")
    addDir("/usr/share/applications")
  end

  addDir(noctalia.expandPath("~/.local/share/flatpak/exports/share/applications"))
  addDir("/var/lib/flatpak/exports/share/applications")
  return paths
end

function Store.parseExecLine(cmdLine: string): { string }?
  local args = {}
  local current = ""
  local inDouble = false
  local inSingle = false
  local escaped = false

  for i = 1, #cmdLine do
    local c = cmdLine:sub(i, i)
    if escaped then
      current ..= c
      escaped = false
    elseif c == "\\" then
      escaped = true
    elseif c == '"' and not inSingle then
      inDouble = not inDouble
    elseif c == "'" and not inDouble then
      inSingle = not inSingle
    elseif c:match("%s") and not inDouble and not inSingle then
      if current ~= "" then
        if not EXEC_PLACEHOLDERS[current] then
          table.insert(args, current)
        end
        current = ""
      end
    else
      current ..= c
    end
  end

  if current ~= "" and not EXEC_PLACEHOLDERS[current] then
    table.insert(args, current)
  end

  if #args == 0 then
    return nil
  end
  return args
end

function Store.parseDesktopContent(content: string, filePath: string): any
  if type(content) ~= "string" or content == "" then
    return nil
  end
  local startPos = content:find("[Desktop Entry]", 1, true)
  if not startPos then
    return nil
  end
  local bodyStart = content:find("\n", startPos, true)
  if not bodyStart then
    return nil
  end
  local nextSection = content:find("\n[", bodyStart, true)
  local section = nextSection and content:sub(bodyStart, nextSection) or (content:sub(bodyStart) .. "\n")

  local function readField(key: string): string?
    local needle = "\n" .. key .. "="
    local s, e = section:find(needle, 1, true)
    if not s or not e then
      return nil
    end
    local lineEnd = section:find("\n", e + 1, true)
    local raw = lineEnd and section:sub(e + 1, lineEnd - 1) or section:sub(e + 1)
    if raw:sub(-1) == "\r" then
      raw = raw:sub(1, -2)
    end
    local trimmed = raw:match("^%s*(.-)%s*$")
    if not trimmed or trimmed == "" then
      return nil
    end
    return trimmed
  end

  local entryType = readField("Type")
  if entryType and entryType ~= "Application" then
    return nil
  end

  local execStr = readField("Exec")
  if not execStr then
    return nil
  end
  local execArgs = Store.parseExecLine(execStr)
  if not execArgs then
    return nil
  end

  local filename = filePath:match("([^/]+)$") or filePath
  local noDisplay = (readField("NoDisplay") or ""):lower() == "true"
  local hidden = (readField("Hidden") or ""):lower() == "true"
  local terminal = (readField("Terminal") or ""):lower() == "true"

  return {
    filename = filename,
    file_path = filePath,
    name = readField("Name") or (filename:match("^(.+)%.desktop$") or filename),
    exec = execArgs,
    path = readField("Path"),
    icon = readField("Icon"),
    hidden = noDisplay or hidden,
    terminal = terminal,
    startup_wm_class = readField("StartupWMClass"),
  }
end

function Store.parseDesktopFile(filePath: string): any
  local content = noctalia.readFile(filePath)
  if type(content) ~= "string" then
    return nil
  end
  return Store.parseDesktopContent(content, filePath)
end

function Store.findDesktopFile(name: string): string?
  if type(name) ~= "string" or name == "" or name:find("%s") then
    return nil
  end
  if name:sub(1, 1) == "/" then
    if name:sub(-8) == ".desktop" and noctalia.fileExists(name) then
      return name
    end
    return nil
  end
  if name:find("/", 1, true) then
    return nil
  end
  local target = name:sub(-8) == ".desktop" and name or (name .. ".desktop")
  for _, dir in ipairs(Store.getDesktopSearchPaths()) do
    local full = dir .. "/" .. target
    if noctalia.fileExists(full) then
      return full
    end
  end
  return nil
end

function Store.scanDesktopEntriesAsync(onDone: (entries: { any }) -> ())
  local queue = {}
  local seen = {}
  for _, dir in ipairs(Store.getDesktopSearchPaths()) do
    local files = noctalia.listDir(dir)
    if type(files) == "table" then
      for _, fname in ipairs(files) do
        if type(fname) == "string" and fname:sub(-8) == ".desktop" and not seen[fname] then
          seen[fname] = true
          table.insert(queue, dir .. "/" .. fname)
        end
      end
    end
  end

  if #queue == 0 then
    onDone({})
    return
  end

  local entries = {}
  local nextIdx = 1
  local inFlight = 0
  local completed = false
  -- Noctalia caps concurrent readFileAsync calls per runtime at 4.
  local MAX_IN_FLIGHT = 4

  local function finish()
    if completed then
      return
    end
    completed = true
    table.sort(entries, function(a, b)
      return a.name:lower() < b.name:lower()
    end)
    onDone(entries)
  end

  local function pump()
    while inFlight < MAX_IN_FLIGHT and nextIdx <= #queue do
      local path = queue[nextIdx]
      nextIdx = nextIdx + 1
      inFlight = inFlight + 1
      local accepted = noctalia.readFileAsync(path, function(content, _)
        inFlight = inFlight - 1
        if type(content) == "string" then
          local parsed = Store.parseDesktopContent(content, path)
          if parsed and not parsed.hidden then
            table.insert(entries, parsed)
          end
        end
        if nextIdx <= #queue then
          pump()
        elseif inFlight == 0 then
          finish()
        end
      end)
      if not accepted then
        inFlight = inFlight - 1
        nextIdx = nextIdx - 1
        if inFlight == 0 then
          -- Fallback if async queue is unavailable.
          local parsed = Store.parseDesktopFile(path)
          if parsed and not parsed.hidden then
            table.insert(entries, parsed)
          end
          nextIdx = nextIdx + 1
        else
          break
        end
      end
    end
    if nextIdx > #queue and inFlight == 0 then
      finish()
    end
  end

  pump()
end

function Store.scanDesktopEntries(): { any }
  local entries = {}
  local seen = {}
  for _, dir in ipairs(Store.getDesktopSearchPaths()) do
    local files = noctalia.listDir(dir)
    if type(files) == "table" then
      for _, fname in ipairs(files) do
        if type(fname) == "string" and fname:sub(-8) == ".desktop" and not seen[fname] then
          seen[fname] = true
          local parsed = Store.parseDesktopFile(dir .. "/" .. fname)
          if parsed and not parsed.hidden then
            table.insert(entries, parsed)
          end
        end
      end
    end
  end
  table.sort(entries, function(a, b)
    return a.name:lower() < b.name:lower()
  end)
  return entries
end

-- ── Time Condition & Workflow Health Validation ──────────────────────────────

function Store.parseHhmm(s: string): number?
  local hStr, mStr = Store.trim(s):match("^(%d+):(%d+)$")
  if not hStr then
    return nil
  end
  local h = tonumber(hStr)
  local m = tonumber(mStr)
  if h and m and h < 24 and m < 60 then
    return h * 60 + m
  end
  return nil
end

function Store.parseTimeCondition(cond: string): any
  local t = Store.trim(cond)
  if t:sub(1, 6) == "after " then
    local mins = Store.parseHhmm(t:sub(7))
    if mins then
      return { kind = "after", mins = mins }
    end
  elseif t:sub(1, 7) == "before " then
    local mins = Store.parseHhmm(t:sub(8))
    if mins then
      return { kind = "before", mins = mins }
    end
  elseif t:sub(1, 8) == "between " then
    local a, b = t:sub(9):match("^([^-]+)-(.+)$")
    if a and b then
      local sMins = Store.parseHhmm(a)
      local eMins = Store.parseHhmm(b)
      if sMins and eMins then
        return { kind = "between", startMins = sMins, endMins = eMins }
      end
    end
  end
  return nil
end

function Store.validateWorkflowSteps(steps: { any }): { string }
  local reports = {}
  for i, step in ipairs(steps) do
    local cond = step.condition
    if type(cond) == "table" then
      if type(cond.if_time) == "string" and cond.if_time ~= "" then
        if not Store.parseTimeCondition(cond.if_time) then
          table.insert(
            reports,
            string.format(
              "Step %d: Invalid time guard '%s' (use 'after HH:MM', 'before HH:MM', or 'between HH:MM-HH:MM').",
              i,
              cond.if_time
            )
          )
        end
      end
      if type(cond.if_process_not_running) == "string" and Store.trim(cond.if_process_not_running) == "" then
        table.insert(reports, string.format("Step %d: Process guard name is empty.", i))
      end
    end

    if step.type == "launch" then
      local desktop = step.desktop or ""
      if desktop:sub(-8) == ".desktop" then
        if not Store.findDesktopFile(desktop) then
          table.insert(reports, string.format("Step %d: Desktop file '%s' not found.", i, desktop))
        end
      else
        local bin = desktop:match("^%S+") or desktop
        if bin == "" or (bin:sub(1, 1) == "/" and not noctalia.fileExists(bin)) then
          table.insert(reports, string.format("Step %d: Executable '%s' not found.", i, bin))
        elseif bin:sub(1, 1) ~= "/" and not noctalia.commandExists(bin) then
          table.insert(reports, string.format("Step %d: Command '%s' not found on PATH.", i, bin))
        end
      end
    elseif step.type == "script" then
      if type(step.dir) == "string" and step.dir ~= "" then
        local info = noctalia.fileInfo(noctalia.expandPath(step.dir))
        if not info then
          table.insert(reports, string.format("Step %d: Working directory '%s' does not exist.", i, step.dir))
        elseif not info.isDir then
          table.insert(reports, string.format("Step %d: Working path '%s' is not a directory.", i, step.dir))
        end
      end
      if Store.trim(step.command) == "" then
        table.insert(reports, string.format("Step %d: Script command is empty.", i))
      end
    elseif step.type == "wait" then
      local ms = tonumber(step.ms) or 0
      if ms > 10000 then
        table.insert(
          reports,
          string.format("Step %d: Wait delay of %dms is long (consider Wait for Window instead).", i, ms)
        )
      end
    elseif step.type == "wait_window" then
      if Store.trim(step.class) == "" then
        table.insert(reports, string.format("Step %d: Wait for Window class is empty.", i))
      end
      if (tonumber(step.timeout_ms) or 0) <= 0 then
        table.insert(reports, string.format("Step %d: Wait for Window timeout must be positive.", i))
      end
    elseif step.type == "notify" then
      if Store.trim(step.title) == "" and Store.trim(step.body) == "" then
        table.insert(reports, string.format("Step %d: Notification has empty title and body.", i))
      end
    elseif step.type == "dispatch" then
      if Store.trim(step.command) == "" then
        table.insert(reports, string.format("Step %d: Hyprland dispatch command is empty.", i))
      end
    end
  end
  return reports
end

return Store
