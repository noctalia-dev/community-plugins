local createIconManager = require("./lib/icon_manager.luau")
local iconTheme = require("./lib/icon_theme.luau")
local steamLibrary = require("./lib/steam_library.luau")

local REFRESH_SECONDS = 30
local MAX_RESULTS = 50
local apps = {}
local byId = {}
local lastScan = nil
local scanning = false
local currentQuery = nil
local displayed, displayedById = {}, {}
local publishHicolorIcons = noctalia.getConfig("publish_hicolor_icons") ~= false
local rescanAfterCurrent = false

-- Noctalia can recreate the provider on settings changes without calling onConfigChanged.
if not publishHicolorIcons then
  iconTheme.cleanup({})
end

local function excludedPrefixes()
  local values = {}
  for _, prefix in ipairs(noctalia.getConfig("excluded_name_prefixes") or {}) do
    if type(prefix) == "string" then
      local value = noctalia.string.trim(prefix):lower()
      if value ~= "" then
        values[#values + 1] = value
      end
    end
  end
  return values
end

local function excludedTypes()
  local values = {}
  for _, appType in ipairs(noctalia.getConfig("excluded_app_types") or { "Tool" }) do
    if type(appType) == "string" then
      local value = noctalia.string.trim(appType):lower()
      if value ~= "" then
        values[value] = true
      end
    end
  end
  return values
end

local function sameFilter(a, b)
  for key, value in pairs(a) do
    if b[key] ~= value then
      return false
    end
  end
  for key in pairs(b) do
    if a[key] == nil then
      return false
    end
  end
  return true
end

local prefixes, appTypes = excludedPrefixes(), excludedTypes()

local function isVisible(app)
  if app.appType and appTypes[app.appType:lower()] then
    return false
  end
  local lowerName = app.name:lower()
  for _, prefix in ipairs(prefixes) do
    if lowerName:sub(1, #prefix) == prefix then
      return false
    end
  end
  return true
end

local function publish(text)
  local results = {}
  local query = noctalia.string.trim(text)
  for _, app in ipairs(apps) do
    if isVisible(app) then
      local score = query == "" and 0 or noctalia.fuzzyScore(query, app.name)
      if score ~= nil then
        results[#results + 1] = {
          id = app.appid,
          title = app.name,
          subtitle = "Steam · " .. app.appid,
          icon = app.iconPath,
          glyph = "brand-steam",
          score = score,
        }
      end
    end
  end
  table.sort(results, function(a, b)
    if a.score == b.score then
      return a.title < b.title
    end
    return a.score > b.score
  end)
  while #results > MAX_RESULTS do
    results[#results] = nil
  end

  if #results == 0 and (#apps == 0 or query == "") then
    local key = #apps > 0 and "launcher.filtered" or "launcher.empty"
    results[1] = {
      id = "",
      title = noctalia.tr(scanning and #apps == 0 and "launcher.loading" or key),
      glyph = "brand-steam",
    }
  end
  displayed, displayedById = results, {}
  for _, result in ipairs(results) do
    displayedById[result.id] = result
  end
  launcher.setResults(text, results)
end

local updateIcons = createIconManager(isVisible, function(changed)
  local dirty = false
  for _, app in ipairs(changed) do
    local result = displayedById[app.appid]
    if result and byId[app.appid] == app and result.icon ~= app.iconPath then
      result.icon = app.iconPath
      dirty = true
    end
  end
  if dirty then
    launcher.setResults(currentQuery, displayed)
  end
end)

local function refresh()
  local now = os.time()
  if scanning or (lastScan and now - lastScan < REFRESH_SECONDS) then
    return
  end

  scanning = true
  steamLibrary.scanAsync(byId, function(found, errors)
    scanning = false
    lastScan = os.time()
    for _, err in ipairs(errors) do
      noctalia.log("Steam library: " .. err)
    end
    apps, byId = found, {}
    for _, app in ipairs(apps) do
      byId[app.appid] = app
    end
    updateIcons(apps, #errors == 0)
    if currentQuery ~= nil then
      publish(currentQuery)
    end
    if rescanAfterCurrent then
      rescanAfterCurrent = false
      lastScan = nil
      refresh()
    end
  end)
end

function onQuery(text)
  currentQuery = text
  local previous = displayed
  refresh()
  -- A fully cached scan can finish and publish synchronously.
  if displayed == previous then
    publish(text)
  end
end

function onConfigChanged()
  local newPrefixes, newTypes = excludedPrefixes(), excludedTypes()
  local enabled = noctalia.getConfig("publish_hicolor_icons") ~= false
  local needsRescan = not sameFilter(prefixes, newPrefixes)
    or not sameFilter(appTypes, newTypes)
    or (enabled and not publishHicolorIcons)
  if publishHicolorIcons and not enabled then
    iconTheme.cleanup({})
  end
  prefixes, appTypes, publishHicolorIcons = newPrefixes, newTypes, enabled
  if needsRescan then
    if scanning then
      rescanAfterCurrent = true
    else
      lastScan = nil
      refresh()
    end
  end
  if currentQuery ~= nil then
    publish(currentQuery)
  end
end

function onActivate(id)
  local app = byId[id]
  if not app or not isVisible(app) then
    return
  end

  local command
  if app.client == "flatpak" then
    if not noctalia.commandExists("flatpak") then
      noctalia.notifyError("Steam", noctalia.tr("launcher.unavailable", { command = "Flatpak" }))
      return
    end
    command = { "flatpak", "run", "com.valvesoftware.Steam", "-applaunch", app.appid }
  else
    if not noctalia.commandExists("steam") then
      noctalia.notifyError("Steam", noctalia.tr("launcher.unavailable", { command = "Steam" }))
      return
    end
    command = { "steam", "-applaunch", app.appid }
  end

  if not noctalia.runAsync(command) then
    noctalia.notifyError("Steam", noctalia.tr("launcher.launch_failed", { name = app.name }))
  end
end
