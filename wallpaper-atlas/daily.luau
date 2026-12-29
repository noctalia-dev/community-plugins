--!nonstrict
-- Daily Bing rotation is independent of the browser's view/selection/refresh.
local bing = require("./providers/bing.luau")
local root = noctalia.pluginDataDir()
local ledgerPath = root and (root .. "/daily.json")
local ledger = {}
if ledgerPath then
  local raw = noctalia.readFile(ledgerPath)
  local value = raw and noctalia.json.decode(raw)
  if type(value) == "table" then ledger = value end
end
local checking, generation, nextAttempt = false, 0, 0

local function enabled() return noctalia.getConfig("daily_enabled") ~= false end
local function today() return os.date("%Y-%m-%d") end
local function valid(path)
  local info = noctalia.fileInfo(path)
  return info and not info.isDir and info.size > 0
end
local function manualBusy()
  local value = noctalia.state.get("status") or {}
  return value.kind == "downloading" or value.kind == "deleting"
end
local function publish(kind, message)
  noctalia.state.set("daily", { kind = kind, message = message or "", day = ledger.day or "" })
end
local function finishError(message)
  checking = false
  nextAttempt = os.time() + 1800
  publish("error", message)
  noctalia.log("Daily wallpaper: " .. message)
end
local function mark(day, id)
  ledger = { day = day, id = id }
  local encoded = noctalia.json.encode(ledger)
  local ok = encoded and noctalia.writeFile(ledgerPath .. ".tmp", encoded)
  if ok then ok = noctalia.renameFile(ledgerPath .. ".tmp", ledgerPath) end
  if not ok then noctalia.log("Could not persist daily wallpaper marker; memory marker retained") end
  checking = false
  publish("ready", noctalia.tr("daily.done"))
end

local function check()
  if not enabled() or checking or not ledgerPath or manualBusy() then return end
  local day = today()
  if ledger.day == day or os.time() < nextAttempt then return end
  checking = true
  generation = generation + 1
  local token = generation
  nextAttempt = os.time() + 1800
  publish("checking", noctalia.tr("daily.checking"))
  local function current() return token == generation and enabled() end
  local accepted = noctalia.http({ url = bing.listUrl(noctalia.getConfig("market")) }, function(res)
    if not current() then return end
    if not res.ok or res.status < 200 or res.status >= 300 then finishError(noctalia.tr("error.list")); return end
    local data = noctalia.json.decode(res.body)
    local images, err = bing.parse(data)
    if not images then finishError(err); return end
    local item = images[1]
    -- If Bing has not published another image, do not reapply yesterday's one.
    if ledger.id == item.id then
      checking = false
      publish("ready", noctalia.tr("daily.done"))
      return -- Retry later: today's image may not have been published yet.
    end
    local configured = noctalia.getConfig("save_directory") or ""
    local directory = configured ~= "" and configured or noctalia.wallpaperDirectory()
    if type(directory) ~= "string" or directory == "" or
        (directory:sub(1, 1) ~= "/" and directory:sub(1, 2) ~= "~/") then
      finishError(noctalia.tr("error.directory")); return
    end
    directory = noctalia.expandPath(directory):gsub("/+$", "") .. "/"
    if not noctalia.mkdirAll(directory) then finishError(noctalia.tr("error.directory")); return end
    local path = directory .. item.source .. "-" .. item.id .. ".jpg"
    local part = path .. ".daily-" .. token .. ".part"
    local function apply()
      if not current() then return end
      if manualBusy() or today() ~= day then checking = false; return end
      noctalia.setWallpaper(path)
      mark(day, item.id)
      noctalia.log("Daily wallpaper applied: " .. item.id)
    end
    if valid(path) then apply(); return end
    publish("downloading", noctalia.tr("status.downloading"))
    local download
    download = function(url, fallback)
      local queued = noctalia.download(url, part, function(ok)
        if not current() then noctalia.removeFile(part); return end
        if ok and valid(part) and noctalia.renameFile(part, path) then apply()
        elseif fallback then noctalia.removeFile(part); download(item.fallbackUrl, false)
        else noctalia.removeFile(part); finishError(noctalia.tr("error.download")) end
      end)
      if not queued then finishError(noctalia.tr("error.download")) end
    end
    download(item.imageUrl, true)
  end)
  if not accepted then finishError(noctalia.tr("error.list")) end
end

function onConfigChanged()
  generation = generation + 1
  checking, nextAttempt = false, 0
  if enabled() then check() else publish("disabled", "") end
end
noctalia.setUpdateInterval(600000)
function update() check() end
if enabled() then check() else publish("disabled", "") end
