--!nonstrict

local apps = {}
local cacheSig = nil
local scanRequested = false
local lastQuery = ""

local function trim(s)
  if s == nil then return "" end
  return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

local function lower(s) return string.lower(s or "") end

local function cachePath()
  local dir = noctalia.pluginDataDir()
  if not dir then return nil end
  return dir .. "/apps-cache.json"
end

-- Reload the app cache when it has changed on disk (size/mtime), so a
-- panel Rescan is picked up without reloading the provider. The stat
-- itself is cheap; the JSON is only decoded when the signature differs.
local function loadAppsIfChanged(force)
  local path = cachePath()
  if not path then return false end
  local info = nil
  local okInfo, res = pcall(function() return noctalia.fileInfo(path) end)
  if okInfo then info = res end
  local sig = nil
  if type(info) == "table" then
    sig = tostring(info.size) .. ":" .. tostring(info.mtime)
  end
  if not force and sig ~= nil and sig == cacheSig and #apps > 0 then
    return true
  end
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or raw == "" then return false end
  local ok, data = pcall(function() return noctalia.json.decode(raw) end)
  if not ok or type(data) ~= "table" or type(data.apps) ~= "table" then return false end
  apps = data.apps
  cacheSig = sig
  return true
end

local function iconFor(appId)
  local ok, res = pcall(function() return noctalia.appIconPath(appId, 48) end)
  if ok and type(res) == "string" and res ~= "" then return res end
  return nil
end

local function validGameUrl(url)
  url = tostring(url or "")
  if string.find(url, "..", 1, true) then return false end
  if string.match(url, "^steam://rungameid/%d+$") then return true end
  if string.match(url, "^lutris:rungame/[%w_%-%.%/]+$") then return true end
  if string.match(url, "^heroic://launch/[%w_%-%.%/]+$") then return true end
  return false
end

local function findApp(appId)
  for _, a in ipairs(apps) do
    if a.id == appId then return a end
  end
  return nil
end

local function launchApp(app)
  if not app then return end
  local id = tostring(app.id or "")
  if string.match(id, "^game:") then
    local rec = findApp(id)
    local url = tostring(app.url or (rec and rec.url) or "")
    if validGameUrl(url) then
      pcall(function() noctalia.runAsync({"xdg-open", url}) end)
    end
  elseif string.match(id, "^appimage:") then
    local path = string.sub(id, 10)
    pcall(function() noctalia.runAsync({path}) end)
  else
    pcall(function() noctalia.runAsync({"gtk-launch", id}) end)
  end
end

local function buildResults(query)
  local q = trim(query)
  local out = {}
  for _, a in ipairs(apps) do
    if type(a) == "table" and type(a.id) == "string" and type(a.name) == "string" then
      local score = 0
      if q == "" then
        score = 0
      else
        local s = noctalia.fuzzyScore(q, a.name)
        if s == nil then
          local hay = lower(a.name .. " " .. tostring(a.generic or "") .. " " .. a.id)
          if string.find(hay, lower(q), 1, true) then s = 50 else s = nil end
        end
        score = s
      end
      if score ~= nil then
        local icon = nil
        if type(a.icon) == "string" and a.icon ~= "" then
          local okFile, exists = pcall(function() return noctalia.fileExists(a.icon) end)
          if okFile and exists then icon = a.icon end
        end
        if not icon then icon = iconFor(a.id) end
        table.insert(out, {
          id = "app:" .. a.id,
          title = a.name,
          subtitle = (a.generic and a.generic ~= "" and a.generic) or a.id,
          glyph = icon and nil or "app-window",
          icon = icon,
          score = score,
        })
      end
    end
  end
  table.sort(out, function(a,b) return (a.score or 0) > (b.score or 0) end)
  local limited = {}
  local maxN = (q == "") and 20 or 30
  for i = 1, math.min(#out, maxN) do limited[i] = out[i] end
  return limited
end

-- Start the shared background scan (scan_apps.py) when there is no usable
-- cache yet, e.g. on a fresh install before the panel was ever opened.
-- Results are refreshed for the current query once it finishes.
local function ensureScan()
  if scanRequested then return end
  local path = cachePath()
  if not path then return end
  local okDir, dir = pcall(function() return noctalia.pluginDir() end)
  if not okDir or type(dir) ~= "string" or dir == "" then return end
  scanRequested = true
  noctalia.runAsync({"python3", dir .. "/scan_apps.py", path}, function(result)
    scanRequested = false
    if result and result.exitCode == 0 then
      pcall(function() loadAppsIfChanged(true) end)
    end
    launcher.setResults(lastQuery, buildResults(lastQuery))
  end)
end

function onQuery(query)
  lastQuery = tostring(query or "")
  pcall(function() loadAppsIfChanged(false) end)
  if #apps == 0 then ensureScan() end
  launcher.setResults(query, buildResults(query))
end

function onActivate(id)
  local appId = string.match(tostring(id), "^app:(.+)$")
  if not appId then return end
  launchApp({ id = appId })
end
