-- Metro Launcher (hybrid Win7 list + Win8.1 tiles) - fixed-slot grid
local apps = {}
local appsLoaded = false
local loading = false
local loadError = nil
local query = ""
local selectedIndex = 1
local openCount = 0
local scanRequested = false
local pendingRender = false
local iconCache = {}
local menuAppId = ""
local listSelectedAppId = ""
local listEditName = ""
local listEditIcon = ""
local listEditArgs = ""
local hiddenApps = {}
local showHidden = false
local listActionSize = 24

local pending = {}
local pendingIndex = 1
local seen = {}

-- Fixed-slot grid model
local gridCols = 4
local gridRows = 4
local cells = {} -- row-major: index = (r-1)*gridCols + c, value = nil or {kind="app",id,label,size} or {kind="separator",label}
local selectedCell = 0
local editingCell = 0
local renameText = ""
local editIconText = ""
local editArgsText = ""
local arrangeMode = false
local lastClickCell = 0
local lastClickMs = 0

local function configuredCols()
  local cols = 4
  local ok, v = pcall(function() return noctalia.getConfig("tile_columns") end)
  if ok and tonumber(v) then cols = tonumber(v) end
  if cols < 2 then cols = 2 end
  if cols > 8 then cols = 8 end
  return cols
end

local function trim(s)
  if s == nil then return "" end
  return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end
local function lower(s) return string.lower(s or "") end
local function contains(hay, needle)
  if needle == "" then return true end
  local ok, res = pcall(function() return string.find(lower(hay), lower(needle), 1, true) ~= nil end)
  return ok and res
end
local function splitLines(s)
  local t = {}
  for line in string.gmatch((s or "") .. "\n", "(.-)\n") do table.insert(t, line) end
  return t
end

local function cachePath()
  local dir = noctalia.pluginDataDir()
  if not dir then return nil end
  return dir .. "/apps-cache.json"
end
local function gridPath()
  local dir = noctalia.pluginDataDir()
  if not dir then return nil end
  return dir .. "/grid.json"
end

local function hiddenPath()
  local dir = noctalia.pluginDataDir()
  if not dir then return nil end
  return dir .. "/hidden.json"
end

local function saveHidden()
  local path = hiddenPath()
  if not path then return end
  local list = {}
  for k,v in pairs(hiddenApps) do if v then table.insert(list, k) end end
  table.sort(list)
  local ok, encoded = pcall(function() return noctalia.json.encode({ version = 1, hidden = list }) end)
  if ok and type(encoded) == "string" then pcall(function() noctalia.writeFile(path, encoded) end) end
end

local function loadHidden()
  local path = hiddenPath()
  if not path then return end
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or raw == "" then return end
  local ok, data = pcall(function() return noctalia.json.decode(raw) end)
  if not ok or type(data) ~= "table" or type(data.hidden) ~= "table" then return end
  hiddenApps = {}
  for _, id in ipairs(data.hidden) do
    if type(id) == "string" and id ~= "" then hiddenApps[id] = true end
  end
end

local function isHiddenApp(id)
  return hiddenApps[tostring(id or "")] == true
end

function toggleHideListApp()
  local id = listSelectedAppId
  if id == "" then return end
  if hiddenApps[id] then hiddenApps[id] = nil else hiddenApps[id] = true end
  pcall(function() saveHidden() end)
  render()
end

function toggleHideAppById(id)
  id = tostring(id or "")
  if id == "" then return end
  if hiddenApps[id] then hiddenApps[id] = nil else hiddenApps[id] = true end
  pcall(function() saveHidden() end)
  render()
end

function toggleShowHidden()
  showHidden = not showHidden
  render()
end

local function normalizeNameForDedupe(name)
  local s = lower(tostring(name or ""))
  s = string.gsub(s, "[^%w]", " ")
  s = string.gsub(s, "%s+", " ")
  return trim(s)
end

-- Lower wins: a Steam game entry is preferred over the same game from
-- another runner or as a plain desktop entry.
local function entryPriority(app)
  local id = tostring(app.id or "")
  if string.match(id, "^game:steam:") then return 1 end
  if string.match(id, "^game:lutris:") then return 2 end
  if string.match(id, "^game:") then return 3 end
  if string.match(id, "^appimage:") then return 5 end
  return 4
end

local function duplicateLosers()
  local groups = {}
  local order = {}
  for _, a in ipairs(apps) do
    if type(a) == "table" and type(a.id) == "string" and not isHiddenApp(a.id) then
      local key = normalizeNameForDedupe(a.name)
      if key ~= "" then
        if not groups[key] then
          groups[key] = {}
          table.insert(order, key)
        end
        table.insert(groups[key], a)
      end
    end
  end
  local losers = {}
  for _, key in ipairs(order) do
    local group = groups[key]
    if #group > 1 then
      local winner = group[1]
      for _, a in ipairs(group) do
        if entryPriority(a) < entryPriority(winner) then winner = a end
      end
      for _, a in ipairs(group) do
        if a ~= winner then table.insert(losers, a) end
      end
    end
  end
  return losers
end

local function removeDuplicates()
  local losers = duplicateLosers()
  if #losers == 0 then
    pcall(function() noctalia.notify("Metro", "No duplicate entries found") end)
    return
  end
  for _, a in ipairs(losers) do hiddenApps[a.id] = true end
  pcall(function() saveHidden() end)
  pcall(function() noctalia.notify("Metro", "Removed " .. tostring(#losers) .. " duplicate entries") end)
  -- Refresh on the next tick instead of rendering in this callback: a full
  -- render here can exceed the CPU budget, which discards the tree patch
  -- and leaves the stale list on screen until the next interaction.
  pendingRender = true
  pcall(function() panel.setWantsSecondTicks(true) end)
end

local function totalCells() return gridCols * gridRows end
local function cellIndex(row, col) return (row - 1) * gridCols + col end
local function cellRowCol(i)
  local r = math.floor((i - 1) / gridCols) + 1
  local c = ((i - 1) % gridCols) + 1
  return r, c
end

local function ensureCells()
  local n = totalCells()
  for i = 1, n do
    if cells[i] == nil then cells[i] = false end
  end
  for i = n + 1, #cells do cells[i] = nil end
end

local function normalizeCell(t)
  if type(t) ~= "table" then return false end
  local kind = t.kind or "app"
  if kind == "separator" then
    return { kind = "separator", label = tostring(t.label or "Group") }
  end
  if kind ~= "app" then return false end
  if type(t.id) ~= "string" or t.id == "" then return false end
  local size = t.size or "medium"
  if size ~= "small" and size ~= "medium" and size ~= "wide" then size = "medium" end
  return { kind = "app", id = t.id, label = tostring(t.label or ""), size = size, icon = tostring(t.icon or ""), args = tostring(t.args or "") }
end

local function saveGrid()
  local path = gridPath()
  if not path then return end
  local out = { version = 2, cols = gridCols, rows = gridRows, cells = {} }
  for i = 1, totalCells() do
    local v = cells[i]
    if type(v) == "table" then out.cells[i] = v else out.cells[i] = false end
  end
  local ok, encoded = pcall(function() return noctalia.json.encode(out) end)
  if ok and type(encoded) == "string" then pcall(function() noctalia.writeFile(path, encoded) end) end
end

local function loadGrid()
  local path = gridPath()
  if path then
    local raw = noctalia.readFile(path)
    if type(raw) == "string" and raw ~= "" then
      local ok, data = pcall(function() return noctalia.json.decode(raw) end)
      if ok and type(data) == "table" and type(data.cells) == "table" then
        gridCols = tonumber(data.cols) or configuredCols()
        gridRows = tonumber(data.rows) or 4
        if gridCols < 2 then gridCols = 2 end
        if gridCols > 8 then gridCols = 8 end
        if gridRows < 1 then gridRows = 1 end
        if gridRows > 20 then gridRows = 20 end
        cells = {}
        for i = 1, totalCells() do
          cells[i] = normalizeCell(data.cells[i])
        end
        ensureCells()
        return
      end
    end
  end
  -- migrate old tiles.json (list) into fixed grid
  local oldPath = noctalia.pluginDataDir()
  if oldPath then oldPath = oldPath .. "/tiles.json" end
  cells = {}
  gridCols = configuredCols()
  gridRows = 4
  ensureCells()
  if oldPath then
    local raw = noctalia.readFile(oldPath)
    if type(raw) == "string" and raw ~= "" then
      local ok, data = pcall(function() return noctalia.json.decode(raw) end)
      if ok and type(data) == "table" and type(data.tiles) == "table" then
        local r, c = 1, 1
        for _, t in ipairs(data.tiles) do
          local nt = normalizeCell(t)
          if nt then
            if nt.kind == "separator" then
              -- place separator at start of next row
              if c ~= 1 then r = r + 1; c = 1 end
              if r > gridRows then gridRows = r; ensureCells() end
              cells[cellIndex(r, c)] = nt
              r = r + 1; c = 1
              if r > gridRows then gridRows = r; ensureCells() end
            else
              local span = (nt.size == "wide") and 2 or 1
              if c + span - 1 > gridCols then r = r + 1; c = 1 end
              if r > gridRows then gridRows = r; ensureCells() end
              cells[cellIndex(r, c)] = nt
              c = c + span
              if c > gridCols then r = r + 1; c = 1 end
              if r > gridRows then gridRows = r; ensureCells() end
            end
          end
        end
        pcall(function() saveGrid() end)
        return
      end
    end
  end
  -- migrate pinned setting
  local okp, pinnedIds = pcall(function() return noctalia.getConfig("pinned") end)
  if okp and type(pinnedIds) == "table" then
    local i = 1
    for _, id in ipairs(pinnedIds) do
      if type(id) == "string" and id ~= "" and i <= totalCells() then
        cells[i] = { kind = "app", id = id, label = "", size = "medium" }
        i = i + 1
      end
    end
  end
  pcall(function() saveGrid() end)
end

local function parseDesktop(content, desktopId)
  local inDesktop = false
  local name, generic, exec, nodisplay, hidden = nil, nil, nil, false, false
  for _, line in ipairs(splitLines(content)) do
    line = trim(line)
    if line == "[Desktop Entry]" then inDesktop = true
    elseif string.match(line, "^%[") then
      if inDesktop then break end
      inDesktop = false
    elseif inDesktop and line ~= "" and not string.match(line, "^#") then
      local eq = string.find(line, "=", 1, true)
      if eq then
        local k = string.sub(line, 1, eq - 1)
        local v = trim(string.sub(line, eq + 1))
        if k == "Name" and not name then name = v
        elseif k == "GenericName" and not generic then generic = v
        elseif k == "Exec" and not exec then exec = v
        elseif k == "NoDisplay" then nodisplay = (lower(v) == "true")
        elseif k == "Hidden" then hidden = (lower(v) == "true") end
      end
    end
  end
  if not name or name == "" or not exec or exec == "" then return nil end
  if nodisplay or hidden then return nil end
  return { id = desktopId, name = name, generic = generic or "" }
end

local function buildPending()
  pending = {}
  pendingIndex = 1
  seen = {}
  local home = noctalia.getenv("HOME") or ""
  local dirs = { "/usr/share/applications", "/usr/local/share/applications", home .. "/.local/share/applications", home .. "/Applications", home .. "/.local/share/flatpak/exports/share/applications", "/var/lib/flatpak/exports/share/applications", "/var/lib/snapd/desktop/applications" }
  for _, dir in ipairs(dirs) do
    if dir ~= "" then
      local ok, files = pcall(function() return noctalia.listDir(dir) end)
      if ok and type(files) == "table" then
        for _, f in ipairs(files) do
          if type(f) == "string" and string.match(f, "%.desktop$") then
            table.insert(pending, { dir = dir, file = f })
          end
        end
      end
    end
  end
end

local function loadCache()
  local path = cachePath()
  if not path then return false end
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or raw == "" then return false end
  local ok, data = pcall(function() return noctalia.json.decode(raw) end)
  if not ok or type(data) ~= "table" or type(data.apps) ~= "table" then return false end
  apps = data.apps
  pendingIndex = tonumber(data.pendingIndex) or 1
  buildPending()
  appsLoaded = true
  seen = {}
  for _, a in ipairs(apps) do
    if type(a) == "table" and type(a.id) == "string" then seen[a.id] = true end
  end
  return #apps > 0
end

local function saveCache()
  local path = cachePath()
  if not path then return end
  local payload = { version = 1, pendingIndex = pendingIndex, pendingTotal = #pending, apps = apps }
  local ok, encoded = pcall(function() return noctalia.json.encode(payload) end)
  if ok and type(encoded) == "string" then pcall(function() noctalia.writeFile(path, encoded) end) end
end

local function stepLoad(batch)
  local n = 0
  while pendingIndex <= #pending and n < batch do
    local item = pending[pendingIndex]
    pendingIndex = pendingIndex + 1
    n = n + 1
    local f = item.file
    local id = string.gsub(f, "%.desktop$", "")
    if not seen[id] then
      local ok, content = pcall(function() return noctalia.readFile(item.dir .. "/" .. f) end)
      if ok and type(content) == "string" then
        local ok2, app = pcall(function() return parseDesktop(content, id) end)
        if ok2 and app then seen[id] = true; table.insert(apps, app) end
      end
    end
  end
end

local function startBackgroundScan()
  if scanRequested then return end
  local path = cachePath()
  if not path then return end
  local okDir, dir = pcall(function() return noctalia.pluginDir() end)
  if not okDir or type(dir) ~= "string" or dir == "" then return end
  scanRequested = true
  -- The scan itself (scan_apps.py, shared with the /m launcher provider)
  -- runs outside Luau so it does not count against the script CPU budget.
  noctalia.runAsync({"python3", dir .. "/scan_apps.py", path}, function(result)
    scanRequested = false
    if result and result.exitCode == 0 then
      local cached = false
      pcall(function() cached = loadCache() end)
      if cached then
        appsLoaded = true
        loading = false
        pendingIndex = #pending + 1
        -- Defer the render to the next tick: doing loadCache() and a full
        -- render in this one callback can exceed the 25ms CPU budget and,
        -- repeated, gets the plugin auto-disabled.
        pendingRender = true
        pcall(function() panel.setWantsSecondTicks(true) end)
      end
    else
      pcall(function() render() end)
    end
  end)
end

local function startLoading()
  if appsLoaded or loading then return end
  loading = true
  loadError = nil
  apps = {}
  buildPending()
  for i = 1, 4 do
    if pendingIndex > #pending then break end
    pcall(function() stepLoad(5) end)
  end
  table.sort(apps, function(a, b) return lower(a.name) < lower(b.name) end)
  startBackgroundScan()
end

local RESCAN_COOLDOWN_MS = 4000
local rescanReadyAtMs = 0

local function metroNowMs()
  local t = 0
  local ok, v = pcall(function() return noctalia.nowMs() end)
  if ok and tonumber(v) then t = tonumber(v) end
  return t
end

local function rescanCooldownLeftMs()
  local now = metroNowMs()
  if now <= 0 then return 0 end
  local left = rescanReadyAtMs - now
  if left < 0 then return 0 end
  return left
end

function rescanApps()
  if rescanCooldownLeftMs() > 0 then
    render()
    return
  end
  local now = metroNowMs()
  if now > 0 then rescanReadyAtMs = now + RESCAN_COOLDOWN_MS end
  pcall(function() panel.setWantsSecondTicks(true) end)
  pcall(function() noctalia.setUpdateInterval(250) end)
  apps = {}
  appsLoaded = false
  loading = false
  scanRequested = false
  pending = {}
  pendingIndex = 1
  seen = {}
  -- Keep iconCache: it is keyed by app id, and clearing it forces ~120
  -- appIconPath() resolutions into the scan-completion render, which
  -- blows the per-callback CPU budget and auto-disables the plugin.
  local path = cachePath()
  if path then pcall(function() noctalia.removeFile(path) end) end
  startLoading()
  render()
end

-- Optional alexander/game-launcher integration: detect its installed
-- (materialized) copy and, on request, build/run its scanner so the
-- games cache Metro reads actually exists. Detection is cached per
-- panel session and reset on open.
local gameLauncherDirCache = nil
local gameLauncherChecked = false
local gameScanRequested = false

local function detectGameLauncher()
  if gameLauncherChecked then return gameLauncherDirCache end
  gameLauncherChecked = true
  gameLauncherDirCache = nil
  local home = noctalia.getenv("HOME") or ""
  if home == "" then return nil end
  local root = home .. "/.local/state/noctalia/plugins/materialized"
  local ok, subs = pcall(function() return noctalia.listDir(root) end)
  if not ok or type(subs) ~= "table" then return nil end
  for _, sub in ipairs(subs) do
    local dir = root .. "/" .. tostring(sub) .. "/game-launcher"
    if noctalia.fileExists(dir .. "/gamelauncher.c") then
      gameLauncherDirCache = dir
      return dir
    end
  end
  return nil
end

local function runGameScanner(dir)
  local binary = dir .. "/gamelauncher"
  local function doScan()
    noctalia.runAsync({binary, "--steam", "--lutris", "--heroic", "--force"}, function(result)
      gameScanRequested = false
      if result and result.exitCode == 0 then
        -- Refresh Metro bypassing the rescan cooldown: the user explicitly
        -- asked for a game scan, so surface the fresh cache right away.
        rescanReadyAtMs = 0
        rescanApps()
      else
        pcall(function() noctalia.notify("Metro", "Game scan failed") end)
        render()
      end
    end)
  end
  if noctalia.fileExists(binary) then
    doScan()
  else
    noctalia.runAsync({"cc", "-O2", "-o", binary, dir .. "/gamelauncher.c", dir .. "/sqlite_reader.c"}, function(result)
      if result and result.exitCode == 0 then
        doScan()
      else
        gameScanRequested = false
        pcall(function() noctalia.notify("Metro", "Failed to build game scanner (cc)") end)
        render()
      end
    end)
  end
end

local function onScanGamesClick()
  if gameScanRequested or scanRequested then
    pcall(function() noctalia.notify("Metro", "A scan is already in progress") end)
    return
  end
  local dir = detectGameLauncher()
  if not dir then
    pcall(function() noctalia.notify("Metro", "Game Launcher plugin not found") end)
    return
  end
  gameScanRequested = true
  pcall(function() panel.setWantsSecondTicks(true) end)
  pcall(function() noctalia.setUpdateInterval(250) end)
  render()
  runGameScanner(dir)
end

local function onScanAppsClick()
  if gameScanRequested or scanRequested then
    pcall(function() noctalia.notify("Metro", "A scan is already in progress") end)
    return
  end
  if detectGameLauncher() then
    onScanGamesClick()
  else
    rescanApps()
  end
end

local function appById(id)
  for _, a in ipairs(apps) do if a.id == id then return a end end
  return nil
end

local function iconFor(appId, size)
  local key = tostring(appId) .. "@" .. tostring(size)
  if iconCache[key] ~= nil then
    if iconCache[key] == false then return nil end
    return iconCache[key]
  end
  local p = nil
  local ok, res = pcall(function() return noctalia.appIconPath(appId, size) end)
  if ok and type(res) == "string" and res ~= "" then p = res end
  iconCache[key] = p or false
  return p
end

local function displayNameForCell(t)
  if not t then return "" end
  if t.kind == "separator" then return t.label or "Group" end
  if t.label and t.label ~= "" then return t.label end
  local a = appById(t.id)
  return a and a.name or t.id
end

local function filteredApps()
  local q = trim(query)
  local maxResults = 10
  local ok, mr = pcall(function() return noctalia.getConfig("max_results") end)
  if ok and tonumber(mr) then maxResults = tonumber(mr) end
  local limit = (q == "") and 120 or maxResults
  if q == "" then
    local out = {}
    for _, a in ipairs(apps) do
      if showHidden or not isHiddenApp(a.id) then
        table.insert(out, a)
        if #out >= limit then break end
      end
    end
    return out
  end
  -- Rank name matches above id/generic matches so e.g. searching "steam"
  -- surfaces the Steam app itself instead of being flooded by every
  -- "Steam game" generic match within the result limit.
  local lq = lower(q)
  local scored = {}
  for idx, a in ipairs(apps) do
    if showHidden or not isHiddenApp(a.id) then
      local nameL = lower(a.name or "")
      local score = nil
      if nameL == lq then
        score = 100
      elseif string.sub(nameL, 1, #lq) == lq then
        score = 80
      elseif contains(a.name, q) then
        score = 60
      elseif contains(a.id, q) then
        score = 40
      elseif contains(a.generic, q) then
        score = 20
      end
      if score then table.insert(scored, { app = a, score = score, idx = idx }) end
    end
  end
  table.sort(scored, function(x, y)
    if x.score ~= y.score then return x.score > y.score end
    return x.idx < y.idx
  end)
  local out = {}
  for _, s in ipairs(scored) do
    table.insert(out, s.app)
    if #out >= limit then break end
  end
  return out
end

local function appPath(app)
  if not app then return nil end
  local id = tostring(app.id or "")
  if string.match(id, "^appimage:") then return string.sub(id, 10) end
  local home = noctalia.getenv("HOME") or ""
  local candidates = {
    home .. "/.local/share/applications/" .. id .. ".desktop",
    "/usr/share/applications/" .. id .. ".desktop",
    "/usr/local/share/applications/" .. id .. ".desktop",
    home .. "/.local/share/flatpak/exports/share/applications/" .. id .. ".desktop",
    "/var/lib/flatpak/exports/share/applications/" .. id .. ".desktop",
  }
  for _, p in ipairs(candidates) do
    if noctalia.fileExists(p) then return p end
  end
  return nil
end

-- Split an argument string into argv tokens. Single/double quotes group
-- words and backslash escapes the next character (outside single quotes).
-- No shell expansion is performed: $, ;, |, >, ` etc. stay literal.
local function splitArgs(text)
  local tokens = {}
  local buf = {}
  local inToken = false
  local quote = nil
  local s = tostring(text or "")
  local i = 1
  while i <= #s do
    local ch = string.sub(s, i, i)
    if quote == "'" then
      if ch == "'" then
        quote = nil
      else
        table.insert(buf, ch)
      end
    elseif quote == '"' then
      if ch == '"' then
        quote = nil
      elseif ch == "\\" and i < #s then
        i = i + 1
        table.insert(buf, string.sub(s, i, i))
      else
        table.insert(buf, ch)
      end
    elseif ch == "'" or ch == '"' then
      quote = ch
      inToken = true
    elseif ch == "\\" and i < #s then
      i = i + 1
      table.insert(buf, string.sub(s, i, i))
      inToken = true
    elseif ch == " " or ch == "\t" then
      if inToken then
        table.insert(tokens, table.concat(buf))
        buf = {}
        inToken = false
      end
    else
      table.insert(buf, ch)
      inToken = true
    end
    i = i + 1
  end
  if inToken then table.insert(tokens, table.concat(buf)) end
  return tokens
end

-- Expand a desktop Exec= token list for a plain launch (no files/URLs):
-- drop %f/%F/%u/%U, expand %i/%c/%k, and turn %% into %.
local function expandExecTokens(tokens, appName, iconName, desktopPath)
  local out = {}
  local sentinel = "METROPERCENTMARKER"
  for _, token in ipairs(tokens) do
    if token == "%f" or token == "%F" or token == "%u" or token == "%U" then
      -- No files/URLs are being passed, so drop the placeholder.
    elseif token == "%i" then
      if iconName and iconName ~= "" then
        table.insert(out, "--icon")
        table.insert(out, iconName)
      end
    elseif token == "%c" then
      if appName and appName ~= "" then table.insert(out, appName) end
    elseif token == "%k" then
      if desktopPath and desktopPath ~= "" then table.insert(out, desktopPath) end
    else
      local t = string.gsub(token, "%%%%", sentinel)
      t = string.gsub(t, "%%[fFuUi]", "")
      t = string.gsub(t, "%%c", function() return appName or "" end)
      t = string.gsub(t, "%%k", function() return desktopPath or "" end)
      t = string.gsub(t, sentinel, "%%")
      table.insert(out, t)
    end
  end
  return out
end

-- Read Exec=/Terminal=/Icon= from a .desktop file.
-- Returns argv tokens (or nil), whether Terminal=true, and the icon name.
local function parseDesktopExec(path)
  local ok, content = pcall(function() return noctalia.readFile(path) end)
  if not ok or type(content) ~= "string" then return nil, false, "" end
  local inDesktop = false
  local execLine = nil
  local terminal = false
  local iconName = ""
  for _, line in ipairs(splitLines(content)) do
    line = trim(line)
    if line == "[Desktop Entry]" then
      inDesktop = true
    elseif string.match(line, "^%[") then
      if inDesktop then break end
      inDesktop = false
    elseif inDesktop and line ~= "" and not string.match(line, "^#") then
      local eq = string.find(line, "=", 1, true)
      if eq then
        local k = string.sub(line, 1, eq - 1)
        local v = trim(string.sub(line, eq + 1))
        if k == "Exec" and not execLine then
          execLine = v
        elseif k == "Terminal" then
          terminal = (lower(v) == "true")
        elseif k == "Icon" and iconName == "" then
          iconName = v
        end
      end
    end
  end
  if not execLine or execLine == "" then return nil, terminal, iconName end
  return splitArgs(execLine), terminal, iconName
end

-- Validate a game launch URL from the game-launcher cache before handing
-- it to xdg-open: only the known runner protocols with a conservative
-- character allowlist (mirrors alexander/game-launcher's own checks).
local function validGameUrl(url)
  url = tostring(url or "")
  if string.find(url, "..", 1, true) then return false end
  if string.match(url, "^steam://rungameid/%d+$") then return true end
  if string.match(url, "^lutris:rungame/[%w_%-%.%/]+$") then return true end
  if string.match(url, "^heroic://launch/[%w_%-%.%/]+$") then return true end
  return false
end

local function coverIconFor(appId)
  local a = appById(appId)
  if a and type(a.icon) == "string" and a.icon ~= "" then
    local ok, exists = pcall(function() return noctalia.fileExists(a.icon) end)
    if ok and exists then return a.icon end
  end
  return ""
end

-- Launch an app. argsText is the tile's saved launch arguments (nil for
-- list/search launches, whose discovered records carry no arguments of
-- their own). It is split into an argv vector and passed as arguments,
-- never through a shell.
local function launchApp(app, argsText)
  if not app then return end
  local id = tostring(app.id or "")
  local extraArgs = splitArgs(argsText or "")
  if string.match(id, "^game:") then
    -- Game from alexander/game-launcher's cache: launch its protocol URL
    -- directly (custom tile args do not apply to protocol launches).
    local url = tostring(app.url or "")
    if url == "" then
      local rec = appById(id)
      if rec then url = tostring(rec.url or "") end
    end
    if validGameUrl(url) then
      pcall(function() noctalia.runAsync({"xdg-open", url}) end)
    else
      pcall(function() noctalia.notify("Metro", "Invalid game launch URL for " .. id) end)
    end
  elseif string.match(id, "^appimage:") then
    local path = string.sub(id, 10)
    local argv = {path}
    for _, a in ipairs(extraArgs) do table.insert(argv, a) end
    pcall(function() noctalia.runAsync(argv) end)
  elseif #extraArgs == 0 then
    pcall(function() noctalia.runAsync({"gtk-launch", id}) end)
  else
    -- gtk-launch treats extra words as URIs for %f/%u substitution, so it
    -- cannot carry arbitrary flags. Resolve the desktop file's Exec=
    -- ourselves and run that argv directly instead.
    local path = appPath(app)
    local argv = nil
    if path then
      local execTokens, isTerminal, iconName = parseDesktopExec(path)
      if execTokens and #execTokens > 0 and not isTerminal then
        argv = expandExecTokens(execTokens, app.name or app.generic or id, iconName, path)
      end
    end
    if argv and #argv > 0 then
      -- Env assignments at the front of Exec= need `env` to take effect
      -- when running argv directly (no shell).
      if string.match(argv[1], "^[A-Za-z_][A-Za-z0-9_]*=") then
        table.insert(argv, 1, "env")
      end
      for _, a in ipairs(extraArgs) do table.insert(argv, a) end
      pcall(function() noctalia.runAsync(argv) end)
    else
      pcall(function() noctalia.runAsync({"gtk-launch", id}) end)
      pcall(function() noctalia.notify("Metro", "Launch args could not be applied for " .. id) end)
    end
  end
  panel.close()
end

local function canPlaceAppAt(index, size)
  local r, c = cellRowCol(index)
  local span = (size == "wide") and 2 or 1
  if c + span - 1 > gridCols then return false end
  for i = 0, span - 1 do
    local idx = index + i
    if idx < 1 or idx > totalCells() then return false end
  end
  return true
end

local function placeAppAt(index, appId, size)
  size = size or "medium"
  if not canPlaceAppAt(index, size) then return false end
  local span = (size == "wide") and 2 or 1
  -- clear target slots (including wide second slot occupant)
  for i = 0, span - 1 do
    local idx = index + i
    local ex = cells[idx]
    if type(ex) == "table" and ex.kind == "app" and ex.size == "wide" and i == 0 then
      -- handled
    end
    cells[idx] = false
  end
  -- if placing into second half of a wide tile, clear its origin
  local prev = cells[index]
  cells[index] = { kind = "app", id = appId, label = "", size = size }
  if span == 2 then
    cells[index + 1] = { kind = "wide_skip" }
  end
  return true
end

local function findFirstFreeSlot(size)
  local span = (size == "wide") and 2 or 1
  for i = 1, totalCells() do
    local r, c = cellRowCol(i)
    if c + span - 1 <= gridCols then
      local ok = true
      for j = 0, span - 1 do
        local v = cells[i + j]
        if type(v) == "table" then ok = false; break end
      end
      if ok then return i end
    end
  end
  return nil
end

local function clearWideSkipOrOrigin(index)
  local v = cells[index]
  if type(v) == "table" and v.kind == "wide_skip" then
    -- find origin to left
    if index > 1 then
      local left = cells[index - 1]
      if type(left) == "table" and left.kind == "app" and left.size == "wide" then
        cells[index - 1] = false
      end
    end
    cells[index] = false
    return
  end
  if type(v) == "table" and v.kind == "app" and v.size == "wide" then
    local r, c = cellRowCol(index)
    if c < gridCols then cells[index + 1] = false end
  end
  cells[index] = false
end

local function addAppTile(appId)
  local idx = findFirstFreeSlot("medium")
  if not idx then
    -- add a row
    gridRows = gridRows + 1
    ensureCells()
    idx = findFirstFreeSlot("medium")
  end
  if idx then
    placeAppAt(idx, appId, "medium")
    cells[idx].icon = coverIconFor(appId)
    selectedCell = idx
    editingCell = 0
    pcall(function() saveGrid() end)
  end
  render()
end

local function setSelectedCellSize(size)
  local idx = selectedCell
  if idx < 1 or idx > totalCells() then return end
  local v = cells[idx]
  if type(v) ~= "table" or v.kind ~= "app" then return end
  local id = v.id
  local label = v.label or ""
  local icon = v.icon or ""
  local args = v.args or ""
  clearWideSkipOrOrigin(idx)
  if not canPlaceAppAt(idx, size) then
    -- try to place nearby (left) for wide
    local placed = false
    if size == "wide" then
      local r,c = cellRowCol(idx)
      if c > 1 and canPlaceAppAt(idx - 1, "wide") then
        idx = idx - 1
        clearWideSkipOrOrigin(idx)
        placed = canPlaceAppAt(idx, "wide")
      end
    end
    if not placed then
      -- fallback
      cells[idx] = { kind="app", id=id, label=label, size="medium", icon=icon, args=args }
      pcall(function() saveGrid() end)
      render()
      return
    end
  end
  cells[idx] = { kind="app", id=id, label=label, size=size, icon=icon, args=args }
  if size == "wide" then cells[idx + 1] = { kind="wide_skip" } end
  selectedCell = idx
  pcall(function() saveGrid() end)
  render()
end

local function renameSelectedCell()
  local idx = selectedCell
  if idx < 1 or idx > totalCells() then return end
  local v = cells[idx]
  if type(v) ~= "table" then return end
  if v.kind == "app" then v.label = trim(renameText)
  elseif v.kind == "separator" then v.label = trim(renameText) end
  pcall(function() saveGrid() end)
  render()
end

local function applySelectedIconArgs()
  local idx = selectedCell
  if idx < 1 or idx > totalCells() then return end
  local v = cells[idx]
  if type(v) ~= "table" or v.kind ~= "app" then return end
  v.icon = trim(editIconText)
  v.args = trim(editArgsText)
  -- clear icon cache for this id so new icon can be picked up
  for k,_ in pairs(iconCache) do
    if string.find(k, tostring(v.id) .. "@", 1, true) == 1 then iconCache[k] = nil end
  end
  pcall(function() saveGrid() end)
  render()
end

local function openSelectedLocation()
  local idx = selectedCell
  if idx < 1 or idx > totalCells() then return end
  local v = cells[idx]
  if type(v) ~= "table" or v.kind ~= "app" then return end
  local p = appPath({ id = v.id })
  if p then
    pcall(function() noctalia.revealPath(p) end)
  end
end

local function removeSelectedCell()
  local idx = selectedCell
  if idx < 1 or idx > totalCells() then return end
  clearWideSkipOrOrigin(idx)
  editingCell = 0
  pcall(function() saveGrid() end)
  render()
end

local function addSeparatorRow()
  gridRows = gridRows + 1
  ensureCells()
  local first = cellIndex(gridRows, 1)
  cells[first] = { kind="separator", label="New group" }
  selectedCell = first
  editingCell = first
  renameText = "New group"
  pcall(function() saveGrid() end)
  render()
end

function onTileDrop(payload, value, dragType)
  if type(payload) ~= "string" or payload == "" then return end
  local to = tonumber(tostring(value or ""))
  if not to or to < 1 or to > totalCells() then return end
  local dt = tostring(dragType or "")

  if dt == "tile" or string.match(payload, "^tile:") then
    local from = tonumber(string.match(payload, "^tile:(%d+)$")) or tonumber(string.match(payload, "^(%d+)$"))
    if not from or from < 1 or from > totalCells() then return end
    if from == to then return end
    local src = cells[from]
    if type(src) ~= "table" or src.kind == "wide_skip" then return end
    -- remove source
    clearWideSkipOrOrigin(from)
    local size = (src.kind == "app" and src.size) or "medium"
    if src.kind == "separator" then
      -- separators occupy one cell; place into target
      clearWideSkipOrOrigin(to)
      cells[to] = src
    else
      if not canPlaceAppAt(to, size) then
        -- put back
        placeAppAt(from, src.id, size)
        cells[from].label = src.label or ""
        cells[from].icon = src.icon or ""
        cells[from].args = src.args or ""
        render(); return
      end
      clearWideSkipOrOrigin(to)
      cells[to] = { kind="app", id=src.id, label=src.label or "", size=size, icon=src.icon or "", args=src.args or "" }
      if size == "wide" then cells[to+1] = { kind="wide_skip" } end
    end
    selectedCell = to
    editingCell = 0
    pcall(function() saveGrid() end)
    render()
    return
  end

  -- app from list
  local size = "medium"
  if not canPlaceAppAt(to, size) then
    local free = findFirstFreeSlot(size)
    if not free then
      gridRows = gridRows + 1; ensureCells(); free = findFirstFreeSlot(size)
    end
    to = free or to
  end
  if to and canPlaceAppAt(to, size) then
    clearWideSkipOrOrigin(to)
    cells[to] = { kind="app", id=payload, label="", size="medium", icon=coverIconFor(payload) }
    selectedCell = to
    editingCell = 0
    pcall(function() saveGrid() end)
  end
  render()
end

function onTileRenameChange(v)
  renameText = tostring(v or "")
end
function onTileIconChange(v)
  editIconText = tostring(v or "")
end
function onTileArgsChange(v)
  editArgsText = tostring(v or "")
end

function onAppMenuAction(actionId, appId)
  local id = tostring(appId or menuAppId or "")
  if id == "" then return end
  if actionId == "add" then
    addAppTile(id)
  elseif actionId == "open_location" then
    local p = appPath({ id = id })
    if p then
      pcall(function() noctalia.revealPath(p) end)
    else
      pcall(function() noctalia.notify("Metro", "No file path found for " .. id) end)
    end
  elseif actionId == "copy_path" then
    local p = appPath({ id = id }) or id
    pcall(function() noctalia.copyToClipboard(p, "text/plain") end)
    noctalia.notify("Metro", "Copied path")
  end
end

function selectListApp(appId)
  listSelectedAppId = tostring(appId or "")
  local a = appById(listSelectedAppId)
  listEditName = a and (a.name or "") or ""
  listEditIcon = ""
  listEditArgs = ""
  render()
end

function onListNameChange(v) listEditName = tostring(v or "") end
function onListIconChange(v) listEditIcon = tostring(v or "") end
function onListArgsChange(v) listEditArgs = tostring(v or "") end

function openListAppLocation()
  local id = listSelectedAppId
  if id == "" then return end
  local p = appPath({ id = id })
  if p then
    pcall(function() noctalia.revealPath(p) end)
  else
    pcall(function() noctalia.notify("Metro", "No file path found for " .. id) end)
  end
end

function copyListAppPath()
  local id = listSelectedAppId
  if id == "" then return end
  local p = appPath({ id = id }) or id
  pcall(function() noctalia.copyToClipboard(p, "text/plain") end)
  pcall(function() noctalia.notify("Metro", "Copied: " .. p) end)
end

function addListAppToTiles()
  if listSelectedAppId == "" then return end
  local id = listSelectedAppId
  local idx = findFirstFreeSlot("medium")
  if not idx then
    gridRows = gridRows + 1
    ensureCells()
    idx = findFirstFreeSlot("medium")
  end
  if idx then
    placeAppAt(idx, id, "medium")
    cells[idx].label = trim(listEditName)
    cells[idx].icon = trim(listEditIcon)
    if cells[idx].icon == "" then cells[idx].icon = coverIconFor(id) end
    cells[idx].args = trim(listEditArgs)
    if cells[idx].label == (appById(id) and appById(id).name or "") then cells[idx].label = "" end
    selectedCell = idx
    editingCell = 0
    pcall(function() saveGrid() end)
  end
  render()
end

function openAppMenu(appId)
  -- Select app and show inline editor (reliable). Also try context menu (needs pointer context).
  selectListApp(appId)
  menuAppId = tostring(appId or "")
  pcall(function()
    panel.openContextMenu({
      items = {
        { id = "add", label = "Add to tiles" },
        { id = "open_location", label = "Open file location" },
        { id = "copy_path", label = "Copy path" },
      },
      onActivate = "onAppMenuAction",
      context = menuAppId,
    })
  end)
end

local function makeAppRow(app, index)
  local selected = (index == selectedIndex)
  local props = { key = "app-" .. tostring(app.id), gap = 8, align = "center", paddingH = 10, paddingV = 8, radius = 8 }
  if selected then props.fill = "primary/0.18" end
  local iconPath = nil
  if type(app.icon) == "string" and app.icon ~= "" then
    local okFile, exists = pcall(function() return noctalia.fileExists(app.icon) end)
    if okFile and exists then iconPath = app.icon end
  end
  if not iconPath then iconPath = iconFor(app.id, 32) end
  local iconNode
  if iconPath then
    iconNode = ui.image({ path = iconPath, width = 22, height = 22, radius = 4, fit = "contain" })
  else
    iconNode = ui.glyph({ name = "app-window", size = 18, color = "on_surface/0.8" })
  end
  local hidden = isHiddenApp(app.id)
  local nameText = app.name .. (hidden and " (hidden)" or "")
  local actionSize = listActionSize or 24
  local actionGlyph = math.max(10, math.floor(actionSize * 0.55))
  return ui.row(props, {
    ui.dragSource({ dragType = "app", payload = app.id, gap = 8, align = "center", flexGrow = 1, onClick = function() launchApp(app) end }, {
      iconNode,
      ui.column({ gap = 2, flexGrow = 1 }, {
        ui.label({ text = nameText, fontSize = 13, fontWeight = selected and "bold" or "normal", maxLines = 1, color = hidden and "on_surface/0.45" or nil }),
        ui.label({ text = (app.generic ~= "" and app.generic or app.id), fontSize = 10, color = "on_surface/0.6", maxLines = 1 }),
      }),
    }),
    ui.row({ gap = 2, align = "center" }, {
      ui.button({ glyph = hidden and "eye" or "eye-off", variant = "ghost", glyphSize = actionGlyph, height = actionSize, width = actionSize, tooltip = hidden and "Unhide" or "Hide", onClick = function() toggleHideAppById(app.id) end }),
      ui.button({ glyph = "dots", variant = "ghost", glyphSize = actionGlyph, height = actionSize, width = actionSize, tooltip = "Details / edit", onClick = function() selectListApp(app.id) end }),
    }),
  })
end

local function selectCellForEdit(index, cell)
  selectedCell = index
  editingCell = index
  renameText = cell.label or ""
  editIconText = cell.icon or ""
  editArgsText = cell.args or ""
  render()
end

local function makeDotsButton(index, cell, translateX, translateY)
  local actionSize = listActionSize or 24
  local actionGlyph = math.max(10, math.floor(actionSize * 0.55))
  local props = { glyph = "dots", variant = "ghost", glyphSize = actionGlyph, height = actionSize, width = actionSize, tooltip = "Edit tile", onClick = function()
    if editingCell == index then
      editingCell = 0
      render()
    else
      selectCellForEdit(index, cell)
    end
  end }
  if translateX ~= nil then props.translateX = translateX end
  if translateY ~= nil then props.translateY = translateY end
  return ui.button(props)
end

local function makeCell(index)
  local v = cells[index]
  if type(v) == "table" and v.kind == "wide_skip" then
    return nil -- rendered as part of wide tile
  end

  local isSel = (index == selectedCell)
  if type(v) == "table" and v.kind == "separator" then
    local sepProps = { key = "sep-" .. tostring(index), gap = 8, align = "center", paddingH = 6, paddingV = 4, radius = 6 }
    if isSel then sepProps.fill = "primary/0.12" end
    local sepRow = ui.row(sepProps, {
      ui.dragSource({ dragType = "tile", payload = "tile:" .. tostring(index), flexGrow = 1, tooltip = "Edit group", onClick = function() selectedCell = index; editingCell = 0; render() end }, {
        ui.row({ gap = 8, align = "center", flexGrow = 1 }, {
          ui.label({ text = (v.label ~= "" and v.label or "Group"), fontSize = 12, fontWeight = "bold", color = "on_surface/0.8" }),
          ui.separator({ thickness = 1, color = "outline_variant/0.5", flexGrow = 1 }),
        }),
      }),
      makeDotsButton(index, v),
    })
    return ui.dropZone({ accepts = {"app","tile"}, value = tostring(index), onDrop = "onTileDrop", direction = "row", flexGrow = 1 }, { sepRow })
  end

  if type(v) == "table" and v.kind == "app" then
    local w, h = 120, 110
    if v.size == "small" then h = 84 end
    if v.size == "wide" then w = 250 end
    local name = displayNameForCell(v)
    local iconPath = nil
    if v.icon and v.icon ~= "" then
      local okFile, exists = pcall(function() return noctalia.fileExists(v.icon) end)
      if okFile and exists then iconPath = v.icon end
    end
    if not iconPath then iconPath = iconFor(v.id, 64) end
    local iconNode
    if iconPath then
      iconNode = ui.image({ path = iconPath, width = (v.size == "small" and 28 or 40), height = (v.size == "small" and 28 or 40), radius = 8, fit = "contain" })
    else
      iconNode = ui.glyph({ name = "app-window", size = (v.size == "small" and 24 or 30), color = "primary" })
    end
    local actionSize = listActionSize or 24
    local props = {
      key = "tile-" .. tostring(index) .. "-" .. tostring(v.id),
      width = w, height = h, radius = 10,
      fill = isSel and "primary/0.18" or "surface_container/0.55",
      border = isSel and "primary/0.8" or "outline_variant/0.35",
      borderWidth = 1,
    }
    local tileContent = ui.column({ gap = 8, align = "center", justify = "center", flexGrow = 1, height = h, padding = 10 }, {
      iconNode,
      ui.label({ text = name, fontSize = 11, maxLines = 2, textAlign = "center", maxWidth = w - 16 }),
    })
    -- The menu button floats over the tile's bottom-right corner: it sits
    -- in a zero-height overlay row after the (full-size) content, and
    -- paint-only translate props (plugin API 52) inset it 6px from the
    -- corner without taking any layout space from the tile.
    local tile = ui.column(props, {
      ui.dragSource({ dragType = "tile", payload = "tile:" .. tostring(index), flexGrow = 1, tooltip = name .. " (click to select, double-click to launch)", onClick = function()
        local now = 0
        pcall(function() now = noctalia.nowMs() or 0 end)
        local isDouble = (selectedCell == index and lastClickCell == index and now > 0 and (now - lastClickMs) <= 450)
        lastClickCell = index
        lastClickMs = now
        if isDouble then
          launchApp({ id = v.id, name = displayNameForCell(v) }, v.args or "")
          return
        end
        selectedCell = index
        editingCell = 0
        render()
      end }, { tileContent }),
      ui.row({ height = 0, justify = "end" }, {
        makeDotsButton(index, v, -6, -6),
      }),
    })
    return ui.dropZone({ accepts = {"app","tile"}, value = tostring(index), onDrop = "onTileDrop", direction = "column" }, { tile })
  end

  -- empty slot
  local showSlot = arrangeMode
  local box = ui.box({
    width = 120, height = 110, radius = 10,
    fill = showSlot and "surface_container/0.12" or "surface_container/0.01",
    border = showSlot and "outline_variant/0.15" or "outline_variant/0.01",
    borderWidth = 1,
  })
  return ui.dropZone({ accepts = {"app","tile"}, value = tostring(index), onDrop = "onTileDrop", direction = "column" }, {
    ui.dragSource({ dragType = "tile", payload = "tile:" .. tostring(index), onClick = function() selectedCell = index; editingCell = 0; render() end }, { box })
  })
end

function render()
  local okAs, as = pcall(function() return noctalia.getConfig("list_action_size") end)
  if okAs and tonumber(as) then listActionSize = tonumber(as) else listActionSize = 24 end
  local results = filteredApps()
  if selectedIndex > #results then selectedIndex = 1 end
  if selectedIndex < 1 then selectedIndex = 1 end

  local listChildren = {}
  if loading or scanRequested or gameScanRequested then
    table.insert(listChildren, ui.label({ text = "Scanning apps in background... " .. tostring(#apps) .. " found so far", color = "on_surface/0.7", fontSize = 12 }))
  end
  if #results == 0 and not loading and not scanRequested then
    table.insert(listChildren, ui.label({ text = "No apps found", color = "on_surface/0.6", fontSize = 13 }))
  else
    for i, app in ipairs(results) do table.insert(listChildren, makeAppRow(app, i)) end
  end

  local leftChildren = {
    ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "search", size = 16, color = "on_surface/0.7" }),
      ui.input({ key = "search-" .. tostring(openCount), value = "", placeholder = "Search programs and files...", flexGrow = 1, focus = true,
        onChange = function(v) query = tostring(v or ""); selectedIndex = 1; render() end,
        onSubmit = function() local r = filteredApps(); if #r >= 1 then launchApp(r[selectedIndex] or r[1]) end end,
      }),
    }),
    ui.separator({ thickness = 1, color = "outline_variant/0.5" }),
    ui.label({ text = (trim(query) == "" and "All apps" or "Search results") .. " (drag or + to place)", fontSize = 11, color = "on_surface/0.6" }),
  }

  if listSelectedAppId ~= "" then
    local a = appById(listSelectedAppId)
    local p = appPath({ id = listSelectedAppId }) or listSelectedAppId
    table.insert(leftChildren, ui.column({ gap = 6, padding = 8, radius = 8, fill = "surface_container/0.35", border = "outline_variant/0.3", borderWidth = 1 }, {
      ui.row({ gap = 6, align = "center" }, {
        ui.label({ text = (a and a.name or listSelectedAppId), fontSize = 12, fontWeight = "bold", flexGrow = 1, maxLines = 1 }),
        ui.button({ text = "Add to tiles", variant = "ghost", onClick = function() addListAppToTiles() end }),
        ui.button({ text = "X", variant = "ghost", onClick = function() listSelectedAppId = ""; render() end }),
      }),
      ui.label({ text = p, fontSize = 10, color = "on_surface/0.6", maxLines = 2 }),
      ui.input({ key = "lname-" .. tostring(openCount), value = listEditName, placeholder = "Tile name override", onChange = "onListNameChange" }),
      ui.input({ key = "licon-" .. tostring(openCount), value = listEditIcon, placeholder = "Icon path (optional)", onChange = "onListIconChange" }),
      ui.input({ key = "largs-" .. tostring(openCount), value = listEditArgs, placeholder = "Launch args", onChange = "onListArgsChange" }),
      ui.row({ gap = 6, align = "center" }, {
        ui.button({ text = "Open location", variant = "ghost", onClick = "openListAppLocation" }),
        ui.button({ text = "Copy path", variant = "ghost", onClick = "copyListAppPath" }),
        ui.button({ text = (isHiddenApp(listSelectedAppId) and "Unhide" or "Hide"), variant = "ghost", onClick = "toggleHideListApp" }),
      }),
    }))
  end

  table.insert(leftChildren, ui.scroll({ flexGrow = 1 }, listChildren))

  local left = ui.column({ gap = 10, flexGrow = 1, minWidth = 340, padding = 14 }, leftChildren)

  -- grid
  local gridChildren = {}
  for r = 1, gridRows do
    local rowChildren = {}
    local c = 1
    while c <= gridCols do
      local idx = cellIndex(r, c)
      local v = cells[idx]
      if type(v) == "table" and v.kind == "separator" then
        if #rowChildren > 0 then
          -- flush partial row before separator
          while #rowChildren < gridCols do
            local fillIdx = cellIndex(r, #rowChildren + 1)
            local cell = makeCell(fillIdx)
            if cell then table.insert(rowChildren, cell) end
            break
          end
        end
        -- separator takes full row
        if #rowChildren > 0 then
          table.insert(gridChildren, ui.row({ gap = 10, align = "start" }, rowChildren))
          rowChildren = {}
        end
        table.insert(gridChildren, makeCell(idx))
        c = gridCols + 1
      else
        local cell = makeCell(idx)
        if cell then table.insert(rowChildren, cell) end
        if type(v) == "table" and v.kind == "app" and v.size == "wide" then
          c = c + 2
        else
          c = c + 1
        end
      end
    end
    if #rowChildren > 0 then
      table.insert(gridChildren, ui.row({ gap = 10, align = "start" }, rowChildren))
    end
  end

  local editRow1 = {
    ui.label({ text = arrangeMode and "Arrange mode" or "Tiles", fontSize = 12, color = "on_surface/0.7", flexGrow = 1 }),
    ui.button({ text = "+ Sep row", variant = "ghost", onClick = function() addSeparatorRow() end }),
  }
  table.insert(editRow1, ui.button({ text = (arrangeMode and "Done" or "Arrange"), variant = arrangeMode and "primary" or "ghost", onClick = function() arrangeMode = not arrangeMode; render() end }))
  local editRow2 = nil
  local editRow3 = nil
  if editingCell >= 1 and editingCell == selectedCell and editingCell <= totalCells() then
    local v = cells[editingCell]
    if type(v) == "table" and (v.kind == "app" or v.kind == "separator") then
      editRow2 = {
        ui.input({ key = "rename-" .. tostring(selectedCell) .. "-" .. tostring(openCount), value = v.label or "", placeholder = "Name", width = 140, onChange = "onTileRenameChange" }),
        ui.button({ text = "Rename", variant = "ghost", onClick = function() renameSelectedCell() end }),
      }
      if v.kind == "app" then
        table.insert(editRow2, ui.button({ text = "S", variant = "ghost", onClick = function() setSelectedCellSize("small") end }))
        table.insert(editRow2, ui.button({ text = "M", variant = "ghost", onClick = function() setSelectedCellSize("medium") end }))
        table.insert(editRow2, ui.button({ text = "W", variant = "ghost", onClick = function() setSelectedCellSize("wide") end }))
      end
      table.insert(editRow2, ui.button({ text = "Remove", variant = "ghost", onClick = function() removeSelectedCell() end }))
    end
    if type(v) == "table" and v.kind == "app" then
      local p = appPath({ id = v.id }) or tostring(v.id)
      editRow3 = {
        ui.input({ key = "icon-" .. tostring(selectedCell) .. "-" .. tostring(openCount), value = v.icon or "", placeholder = "Icon path (optional)", width = 170, onChange = "onTileIconChange" }),
        ui.input({ key = "args-" .. tostring(selectedCell) .. "-" .. tostring(openCount), value = v.args or "", placeholder = "Launch args", width = 120, onChange = "onTileArgsChange" }),
        ui.button({ text = "Apply", variant = "ghost", onClick = function() applySelectedIconArgs() end }),
        ui.button({ text = "Open location", variant = "ghost", onClick = function() openSelectedLocation() end }),
      }
    end
  end

  local rightChildren = {
    ui.row({ gap = 8, align = "center", justify = "space_between" }, {
      ui.label({ text = "Start", fontSize = 28, fontWeight = "light" }),
      ui.label({ text = "Tiles", fontSize = 12, color = "on_surface/0.7" }),
    }),
    ui.row({ gap = 6, align = "center" }, editRow1),
  }
  if editRow2 then table.insert(rightChildren, ui.row({ gap = 6, align = "center" }, editRow2)) end
  if editRow3 then table.insert(rightChildren, ui.row({ gap = 6, align = "center" }, editRow3)) end
  table.insert(rightChildren, ui.scroll({ flexGrow = 1 }, { ui.column({ gap = 10 }, gridChildren) }))

  local right = ui.column({ gap = 10, width = 560, padding = 14 }, rightChildren)

  -- One shared footer across the apps and tiles panes.
  local cooldownLeft = rescanCooldownLeftMs()
  local scanAppsText = "Scan apps"
  if gameScanRequested then
    scanAppsText = "Scanning..."
  elseif cooldownLeft > 0 then
    scanAppsText = "Scan apps (" .. tostring(math.ceil(cooldownLeft / 1000)) .. "s)"
  end
  local scanAppsEnabled = not gameScanRequested and not scanRequested and (detectGameLauncher() ~= nil or cooldownLeft <= 0)
  local footerChildren = {
    ui.label({ text = tostring(#apps) .. " apps", fontSize = 10, color = "on_surface/0.5", flexGrow = 1 }),
    ui.button({ text = (showHidden and "Hide hidden" or "Show hidden"), variant = "ghost", onClick = "toggleShowHidden" }),
  }
  table.insert(footerChildren, ui.button({ text = scanAppsText, variant = "ghost", enabled = scanAppsEnabled, tooltip = "Scan apps (and games via Game Launcher, if installed)", onClick = function() onScanAppsClick() end }))
  local dupeCount = #duplicateLosers()
  local dupeText = "Remove duplicates"
  if dupeCount > 0 then dupeText = "Remove duplicates (" .. tostring(dupeCount) .. ")" end
  table.insert(footerChildren, ui.button({ text = dupeText, variant = "ghost", tooltip = "Hide duplicate entries, preferring Steam games", onClick = function() removeDuplicates() end }))
  table.insert(footerChildren, ui.button({ text = "Close", variant = "ghost", onClick = function() panel.close() end }))
  table.insert(footerChildren, ui.button({ glyph = "settings", variant = "ghost", tooltip = "Settings", onClick = function() panel.close(); pcall(function() noctalia.runAsync({"noctalia","msg","settings-open"}) end) end }))
  table.insert(footerChildren, ui.button({ glyph = "power", variant = "ghost", tooltip = "Power", onClick = function() pcall(function() noctalia.togglePanel("session") end); panel.close() end }))

  panel.render(ui.column({ padding = 6, flexGrow = 1 }, {
    ui.row({ gap = 0, flexGrow = 1 }, {
      left,
      ui.separator({ orientation = "vertical", thickness = 1, color = "outline_variant/0.4", spacing = 4 }),
      right,
    }),
    ui.separator({ thickness = 1, color = "outline_variant/0.4", spacing = 4 }),
    ui.row({ gap = 8, align = "center", justify = "space_between", paddingH = 8, paddingV = 4 }, footerChildren),
  }))
end

function onOpen(context)
  pcall(function() panel.setWantsSecondTicks(true) end)
  -- The runtime throttles update() to this interval; it must stay well
  -- below the 1s tick or the rescan countdown would never refresh.
  pcall(function() noctalia.setUpdateInterval(250) end)
  query = ""
  selectedIndex = 1
  selectedCell = 0
  editingCell = 0
  pendingRender = false
  gameLauncherChecked = false
  gameLauncherDirCache = nil
  gameScanRequested = false
  renameText = ""
  editIconText = ""
  editArgsText = ""
  openCount = openCount + 1
  pcall(function() loadGrid() end)
  pcall(function() loadHidden() end)
  if not appsLoaded and not loading then
    local cached = false
    pcall(function() cached = loadCache() end)
    if cached then
      pcall(function() noctalia.setUpdateInterval(250) end)
    else
      startLoading()
      for i = 1, 5 do
        if pendingIndex > #pending then break end
        pcall(function() stepLoad(5) end)
      end
      appsLoaded = true
      loading = false
      pcall(function() noctalia.setUpdateInterval(250) end)
      table.sort(apps, function(a, b) return lower(a.name) < lower(b.name) end)
      pcall(function() saveCache() end)
    end
  end
  render()
end

function onClose()
  pcall(function() panel.setWantsSecondTicks(false) end)
  pcall(function() saveGrid() end)
  pcall(function() saveCache() end)
end

function update()
  if pendingRender then
    pendingRender = false
    render()
    return
  end
  if rescanCooldownLeftMs() > 0 then
    render()
  elseif rescanReadyAtMs ~= 0 then
    -- Cooldown just expired: clear it and render once so the button
    -- switches back from the countdown label to plain "Rescan".
    rescanReadyAtMs = 0
    render()
  end
end
