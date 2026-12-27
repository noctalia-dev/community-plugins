--!nonstrict
-- Shared helpers for Plugins Tray.
--
-- Discovery runs in scan.py through noctalia.runAsync (off the plugin VM
-- thread) and is cached in plugin data. Entry callbacks only read the small
-- cache / pins files and parse the compact scan result, keeping them far
-- inside their CPU budget.
--
-- A pin is just an action id. Everything user-visible (title, icon, whether it
-- still exists) is rediscovered from enabled plugin manifests, so renamed
-- plugins update automatically and removed/disabled plugins prune themselves.

local M = {}

M.SELF_ID = "spont-427/plugins-tray"
M.PANEL_ID = "spont-427/plugins-tray:panel"
M.WIDGET_ID = "spont-427/plugins-tray:drawer"

local function sourceLabel(name)
  if name == "official" then
    return "Official"
  end
  if name == "community" then
    return "Community"
  end
  if name == nil or name == "" or name == "local" then
    return "Local"
  end
  return name:sub(1, 1):upper() .. name:sub(2)
end

function M.readEnabled()
  local ok, value = pcall(noctalia.getSetting, "plugins.enabled")
  if not ok or type(value) ~= "table" then
    return {}
  end
  local out = {}
  for _, id in ipairs(value) do
    if type(id) == "string" and id ~= "" then
      table.insert(out, id)
    end
  end
  return out
end

local function readPathRoots()
  local roots = {}
  local ok, value = pcall(noctalia.getSetting, "plugins.source")
  if not ok or type(value) ~= "table" then
    return roots
  end
  for _, source in ipairs(value) do
    if type(source) == "table" and source.kind == "path" and type(source.location) == "string" then
      table.insert(roots, { noctalia.expandPath(source.location), sourceLabel(source.name or "Custom") })
    end
  end
  return roots
end

local function builtinActions()
  return {
    {
      id = "builtin:clipboard",
      kind = "builtin",
      target = "clipboard",
      title = noctalia.tr("drawer.builtin_clipboard_title"),
      subtitle = noctalia.tr("drawer.builtin_clipboard_sub"),
      glyph = "clipboard",
      keywords = "clipboard history copy paste built-in",
    },
    {
      id = "builtin:control-center",
      kind = "builtin",
      target = "control-center",
      title = noctalia.tr("drawer.builtin_control_center_title"),
      subtitle = noctalia.tr("drawer.builtin_control_center_sub"),
      glyph = "adjustments",
      keywords = "control center quick settings toggles wifi bluetooth volume built-in",
    },
    {
      id = "builtin:wallpaper",
      kind = "builtin",
      target = "wallpaper",
      title = noctalia.tr("drawer.builtin_wallpaper_title"),
      subtitle = noctalia.tr("drawer.builtin_wallpaper_sub"),
      glyph = "wallpaper",
      keywords = "wallpaper theme background built-in",
    },
    {
      id = "builtin:session",
      kind = "builtin",
      target = "session",
      title = noctalia.tr("drawer.builtin_session_title"),
      subtitle = noctalia.tr("drawer.builtin_session_sub"),
      glyph = "power",
      keywords = "session power logout reboot shutdown lock built-in",
    },
  }
end

M.builtinActions = builtinActions

local function dataFile(name)
  local dir = noctalia.pluginDataDir()
  if not dir then
    return nil
  end
  return dir .. "/" .. name
end

local function decodeJson(raw)
  if type(raw) ~= "string" or raw == "" then
    return nil
  end
  local ok, data = pcall(noctalia.json.decode, raw)
  if ok and type(data) == "table" then
    return data
  end
  return nil
end

-- Turn the raw scan result into display-ready actions and append built-ins.
local function buildActions(rawActions)
  local actions = {}
  for _, raw in ipairs(rawActions) do
    if type(raw) == "table" and type(raw.id) == "string" then
      local source = type(raw.source) == "string" and raw.source or "Plugin"
      local description = type(raw.description) == "string" and raw.description or ""
      local kindLabel = raw.kind == "panel" and noctalia.tr("drawer.kind_panel") or noctalia.tr("drawer.kind_toggle")
      local subtitle = source .. " · " .. kindLabel
      if description ~= "" then
        subtitle = subtitle .. " · " .. description
      end
      table.insert(actions, {
        id = raw.id,
        kind = raw.kind,
        target = raw.target,
        event = raw.event,
        title = raw.title or raw.id,
        subtitle = subtitle,
        glyph = type(raw.glyph) == "string" and raw.glyph ~= "" and raw.glyph or "puzzle",
        pluginId = raw.pluginId,
        keywords = (raw.pluginId or "") .. " " .. description,
      })
    end
  end
  for _, action in ipairs(builtinActions()) do
    table.insert(actions, action)
  end
  return actions
end

-- Start an off-thread scan of all enabled plugin manifests.
-- callback(actions, err, enabledIds) is called asynchronously.
function M.requestActions(selfId, callback)
  local enabled = M.readEnabled()
  local roots = readPathRoots()
  local rootsJson = noctalia.json.encode(roots)
  if rootsJson == nil then
    rootsJson = "[]"
  end

  local scriptPath = noctalia.pluginDir() .. "/scan.py"
  local argv = {
    "python3",
    scriptPath,
    noctalia.expandPath("~"),
    selfId or M.SELF_ID,
    rootsJson,
  }
  for _, id in ipairs(enabled) do
    table.insert(argv, id)
  end

  local accepted = noctalia.runAsync(argv, function(result)
    if not result or result.exitCode ~= 0 then
      local detail = result and (result.stderr or result.stdout) or "no result"
      noctalia.log("plugins-tray: scan failed: " .. tostring(detail))
      callback(nil, "scan failed", enabled)
      return
    end
    local data = decodeJson(result.stdout)
    if not data or type(data.actions) ~= "table" then
      noctalia.log("plugins-tray: scan returned invalid output")
      callback(nil, "invalid scan output", enabled)
      return
    end
    callback(buildActions(data.actions), nil, enabled)
  end, 8000)

  if not accepted then
    noctalia.log("plugins-tray: could not start scan process")
  end
  return accepted
end

function M.actionMap(actions)
  local map = {}
  for _, action in ipairs(actions) do
    map[action.id] = action
  end
  return map
end

-- Keeps only actions whose plugin is still enabled, plus built-ins.
function M.filterActionsByEnabled(actions, enabledIds)
  local enabled = {}
  for _, id in ipairs(enabledIds) do
    enabled[id] = true
  end
  local out = {}
  for _, action in ipairs(actions) do
    if action.kind == "builtin" or (action.pluginId ~= nil and enabled[action.pluginId]) then
      table.insert(out, action)
    end
  end
  return out
end

-- Drops pins whose action is no longer available and removes duplicates.
function M.reconcile(pins, map)
  local out = {}
  local seen = {}
  local removed = 0
  for _, id in ipairs(pins) do
    if type(id) == "string" and not seen[id] then
      seen[id] = true
      if map[id] then
        table.insert(out, id)
      else
        removed += 1
      end
    end
  end
  return out, removed
end

-- Catalogue cache ---------------------------------------------------------

function M.loadCache()
  local path = dataFile("catalog.json")
  if not path then
    return nil, nil
  end
  local data = decodeJson(noctalia.readFile(path))
  if not data or type(data.actions) ~= "table" then
    return nil, nil
  end
  local cachedActions = {}
  for _, action in ipairs(data.actions) do
    if type(action) == "table" and type(action.id) == "string" then
      table.insert(cachedActions, action)
    end
  end
  if #cachedActions == 0 then
    return nil, nil
  end
  for _, builtin in ipairs(builtinActions()) do
    table.insert(cachedActions, builtin)
  end
  local enabled = {}
  if type(data.enabled) == "table" then
    for _, id in ipairs(data.enabled) do
      if type(id) == "string" then
        table.insert(enabled, id)
      end
    end
  end
  return cachedActions, enabled
end

function M.saveCache(actions, enabledIds)
  local path = dataFile("catalog.json")
  if not path then
    return false
  end
  local stored = {}
  for _, action in ipairs(actions) do
    if action.kind ~= "builtin" then
      table.insert(stored, {
        id = action.id,
        kind = action.kind,
        target = action.target,
        event = action.event,
        title = action.title,
        subtitle = action.subtitle,
        glyph = action.glyph,
        pluginId = action.pluginId,
        keywords = action.keywords,
      })
    end
  end
  local encoded = noctalia.json.encode({
    version = 1,
    enabled = enabledIds or {},
    actions = stored,
  })
  if not encoded then
    return false
  end
  return noctalia.writeFile(path, encoded)
end

-- Usage and sorting preferences -------------------------------------------

local function normalizeSort(value)
  if value == "usage" then
    return "usage"
  end
  return "default"
end

function M.loadUsage()
  local counts = {}
  local sort = "default"
  local path = dataFile("usage.json")
  if path then
    local data = decodeJson(noctalia.readFile(path))
    if data then
      sort = normalizeSort(data.sort)
      if type(data.counts) == "table" then
        for id, count in pairs(data.counts) do
          if type(id) == "string" and id ~= "" and type(count) == "number" and count > 0 then
            counts[id] = math.floor(count)
          end
        end
      end
    end
  end
  return counts, sort
end

function M.saveUsage(counts, sort)
  local path = dataFile("usage.json")
  if not path then
    return false
  end
  local encoded = noctalia.json.encode({
    version = 1,
    sort = normalizeSort(sort),
    counts = counts or {},
  })
  if not encoded then
    return false
  end
  return noctalia.writeFile(path, encoded)
end

-- Pins persistence --------------------------------------------------------

local function sanitizePins(list)
  local pins = {}
  if type(list) == "table" then
    for _, id in ipairs(list) do
      if type(id) == "string" and id ~= "" then
        table.insert(pins, id)
      end
    end
  end
  return pins
end

function M.savePins(pins)
  local path = dataFile("pins.json")
  if not path then
    return false
  end
  -- Store as a newline-joined string so an empty list stays distinguishable
  -- from an empty JSON object.
  local encoded = noctalia.json.encode({
    version = 2,
    pins = table.concat(pins, "\n"),
  })
  if not encoded then
    return false
  end
  return noctalia.writeFile(path, encoded)
end

local function readLegacyPins()
  local legacyPath = noctalia.expandPath("~/.local/state/noctalia/plugins/data/spont-427/plugin_menu/menu.json")
  local data = decodeJson(noctalia.readFile(legacyPath))
  if not data or type(data.items) ~= "table" then
    return nil
  end
  local pins = {}
  local seen = {}
  for _, item in ipairs(data.items) do
    if type(item) == "string" then
      local id = (item:match("^([^|]+)") or ""):gsub("^%s+", ""):gsub("%s+$", "")
      if id ~= "" and not seen[id] then
        seen[id] = true
        table.insert(pins, id)
      end
    end
  end
  return pins
end

function M.loadPins()
  local path = dataFile("pins.json")
  if path then
    local data = decodeJson(noctalia.readFile(path))
    if data then
      if type(data.pins) == "string" then
        local pins = {}
        for line in data.pins:gmatch("[^\r\n]+") do
          if line ~= "" then
            table.insert(pins, line)
          end
        end
        return pins
      end
      if type(data.pins) == "table" then
        return sanitizePins(data.pins)
      end
    end
  end

  -- First run: carry over the pinned list from the earlier plugin_menu plugin
  -- if the user had one, so the drawer opens with familiar shortcuts.
  local migrated = readLegacyPins()
  if migrated then
    M.savePins(migrated)
    return migrated
  end
  return {}
end

return M
