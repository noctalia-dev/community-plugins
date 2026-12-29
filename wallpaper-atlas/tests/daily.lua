-- Daily service tests run independently of manual browsing; all APIs are mocked.
local files, jsonValues, pendingHttp, pendingDownloads, applied = {}, {}, {}, {}, {}
local day, clock, enabled, busy = "2026-12-29", 100000, true, false
local latest = { images = { { urlbase = "/th?id=OHR.Daily_EN-US123", startdate = "20261229", title = "Daily" } } }
local encodedCount, interval = 0, nil
local state = {}
local function load()
  local env = setmetatable({}, { __index = _G })
  env.require = function(path) return assert(loadfile(path))() end
  env.os = { date = function() return day end, time = function() return clock end }
  env.noctalia = {
    pluginDataDir = function() return "/data" end,
    readFile = function(path) return files[path] end,
    writeFile = function(path, data) files[path] = data; return true end,
    renameFile = function(from, to) files[to], files[from] = files[from], nil; return true end,
    removeFile = function(path) files[path] = nil; return true end,
    fileInfo = function(path) return files[path] and { size = 100, isDir = false } end,
    wallpaperDirectory = function() return "/pictures" end,
    expandPath = function(path) return path end,
    mkdirAll = function() return true end,
    getConfig = function(key)
      if key == "daily_enabled" then return enabled end
      if key == "market" then return "en-US" end
      if key == "save_directory" then return "" end
    end,
    tr = function(key) return key end,
    log = function() end,
    state = {
      get = function() return { kind = busy and "downloading" or "ready" } end,
      set = function(key, value) state[key] = value end,
    },
    json = {
      decode = function(text) if text == "catalog" then return latest end; return jsonValues[text] end,
      encode = function(value)
        encodedCount = encodedCount + 1
        local key = "ledger" .. encodedCount
        jsonValues[key] = value
        return key
      end,
    },
    http = function(request, cb) pendingHttp[#pendingHttp + 1] = cb; return true end,
    download = function(url, path, cb) pendingDownloads[#pendingDownloads + 1] = { url = url, path = path, cb = cb }; return true end,
    setWallpaper = function(path) applied[#applied + 1] = path end,
    setUpdateInterval = function(ms) interval = ms end,
  }
  assert(loadfile("daily.luau", "t", env))()
  return env
end
local function resolve(ok)
  table.remove(pendingHttp, 1)({ ok = ok ~= false, status = ok == false and 500 or 200, body = "catalog" })
end
local function finish(ok)
  local d = table.remove(pendingDownloads, 1)
  if ok then files[d.path] = "image" end
  d.cb(ok)
end
local service = load()
assert(interval == 600000 and #pendingHttp == 1)
resolve()
assert(#pendingDownloads == 1 and #applied == 0)
finish(false)
assert(pendingDownloads[1].url:find("1920x1080"))
finish(true)
assert(#applied == 1 and files["/data/daily.json"])
service.update()
assert(#pendingHttp == 0)
service = load()
assert(#pendingHttp == 0 and #applied == 1)
print("PASS: daily default, startup download/fallback, once-per-day persisted restart protection")

day, clock = "2026-12-30", clock + 86400
service.update()
resolve()
assert(#applied == 1 and #pendingDownloads == 0)
-- The same Bing ID must not lock out an image published later in the day.
latest.images[1].urlbase = "/th?id=OHR.Next_EN-US456"
clock = clock + 1800
service.update()
resolve()
finish(true)
assert(#applied == 2)
print("PASS: next-day rotation, unchanged-image deduplication and delayed provider publication")

day, clock = "2026-12-31", clock + 86400
latest.images[1].urlbase = "/th?id=OHR.Disabled_EN-US789"
service.update()
resolve()
enabled = false
service.onConfigChanged()
finish(true)
assert(#applied == 2 and state.daily.kind == "disabled")
service.update()
assert(#pendingHttp == 0)
enabled, busy = true, true
service.onConfigChanged()
assert(#pendingHttp == 0)
busy = false
service.update()
resolve(false)
assert(state.daily.kind == "error")
service.update()
assert(#pendingHttp == 0)
clock = clock + 1800
service.update()
resolve()
finish(true)
assert(#applied == 3)
print("PASS: disabled-in-flight requests cannot apply, manual-operation guard, rate-limited failure retry")
