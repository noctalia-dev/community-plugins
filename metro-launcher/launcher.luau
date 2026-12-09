--!nonstrict

local apps = {}
local loaded = false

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

local function loadApps()
  if loaded then return end
  local path = cachePath()
  if not path then return end
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or raw == "" then return end
  local ok, data = pcall(function() return noctalia.json.decode(raw) end)
  if not ok or type(data) ~= "table" or type(data.apps) ~= "table" then return end
  apps = data.apps
  loaded = true
end

local function iconFor(appId)
  local ok, res = pcall(function() return noctalia.appIconPath(appId, 48) end)
  if ok and type(res) == "string" and res ~= "" then return res end
  return nil
end

local function launchApp(app)
  if not app then return end
  local id = tostring(app.id or "")
  if string.match(id, "^appimage:") then
    local path = string.sub(id, 10)
    pcall(function() noctalia.runAsync({path}) end)
  else
    pcall(function() noctalia.runAsync({"gtk-launch", id}) end)
  end
end

local function makeResults(query)
  loadApps()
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
        local icon = iconFor(a.id)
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

function onQuery(query)
  launcher.setResults(query, makeResults(query))
end

function onActivate(id)
  local appId = string.match(tostring(id), "^app:(.+)$")
  if not appId then return end
  launchApp({ id = appId })
end
