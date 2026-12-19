--!nonstrict
-- Daily Wallpaper service for Noctalia 5.
-- Fetches one Bing or NASA image per day, caches it locally, and applies it via
-- the native Noctalia wallpaper API. Also captures each source's caption and
-- publishes it as "today" state for widget.luau/panel.luau/desktop_widget.luau.

local CHECK_INTERVAL_MS = 60 * 60 * 1000
local RETENTION_SECONDS = 5 * 24 * 60 * 60
local PLUGIN_CACHE_DIR = "daily-wallpaper"

local checking = false
local refreshPending = false
local lastCheckedKey = ""
local lastErrorNotificationDate = ""

local fetchAndApply

noctalia.setUpdateInterval(CHECK_INTERVAL_MS)

local function todayString()
  return os.date("%Y-%m-%d")
end

local function normalizeLocale(value)
  if type(value) ~= "string" then
    return "en-us"
  end

  local locale = noctalia.string.trim(value):lower():gsub("_", "-")
  if locale == "" or locale:find("[^%w%-]") then
    return "en-us"
  end
  return locale
end

local function source()
  local configured = noctalia.getConfig("source")
  if configured == "nasa" then
    return "nasa"
  end
  return "bing"
end

local function downloadDir()
  return noctalia.expandPath(`{noctalia.wallpaperDirectory()}/{PLUGIN_CACHE_DIR}`)
end

local function findCachedWallpaper(dir, stem)
  local legacyName = stem .. ".jpg"
  local revisionPrefix = stem .. "-r"
  local cachedName
  local latestRevision = 0
  for _, name in ipairs(noctalia.listDir(dir) or {}) do
    if name == legacyName and cachedName == nil then
      cachedName = name
    elseif name:sub(1, #revisionPrefix) == revisionPrefix then
      local revision = tonumber(name:sub(#revisionPrefix + 1):match("^(%d+)%.jpg$"))
      if revision and revision > latestRevision then
        cachedName = name
        latestRevision = revision
      end
    end
  end
  return cachedName and `{dir}/{cachedName}`, latestRevision
end

local function decodeHtml(value)
  local decoded = value:gsub("&amp;", "&")
  decoded = decoded:gsub("&quot;", '"')
  -- Numeric entities, e.g. &#39; or &#039;.
  decoded = decoded:gsub("&#(%d+);", function(n)
    local code = tonumber(n)
    return (code and code < 256) and string.char(code) or ""
  end)
  return decoded
end

-- Bing's `copyright` field is "Caption text (© Photographer/Source)"; split
-- off the trailing credit so title and credit can be shown separately.
local function splitCopyright(copyright)
  local body, credit = copyright:match("^(.-)%s*%(([^()]*)%)%s*$")
  if body and credit then
    return decodeHtml(body), decodeHtml(credit)
  end
  return decodeHtml(copyright), ""
end

-- Publishes today's caption/credit/link for the bar widget, panel, and
-- desktop widget to read via noctalia.state.
local function publishToday(selectedSource, date, info)
  if type(info) ~= "table" then
    return
  end
  noctalia.state.set("today", {
    date = date,
    source = selectedSource,
    title = info.title or "",
    credit = info.credit or "",
    link = info.link or "",
  })
  noctalia.log(`Daily Wallpaper caption: {info.title or ""}`)
end

local function absoluteNasaUrl(url)
  if url == nil or url == "" then
    return ""
  end
  url = decodeHtml(url)
  if url:match("^https?://") then
    return url
  end
  if url:match("^//") then
    return `https:{url}`
  end
  if url:sub(1, 1) == "/" then
    return `https://www.nasa.gov{url}`
  end
  return `https://www.nasa.gov/{url}`
end

local function applyWallpaper(path, key, downloaded)
  noctalia.setWallpaper(path)
  lastCheckedKey = key
  noctalia.state.set("status", {
    state = "applied",
    path = path,
    downloaded = downloaded,
  })
  noctalia.log(`Daily Wallpaper applied: {path}`)
end

local function cleanupOldWallpapers(dir, keepPath)
  local entries = noctalia.listDir(dir)
  if type(entries) ~= "table" then
    return
  end

  local cutoff = os.time() - RETENTION_SECONDS
  for _, name in ipairs(entries) do
    local baseName = name:gsub("%-r%d+%.jpg$", ".jpg")
    local path = `{dir}/{name}`
    if path ~= keepPath and (baseName:match("^bing%-.+%-%d%d%d%d%-%d%d%-%d%d%.jpg$")
        or baseName:match("^nasa%-%d%d%d%d%-%d%d%-%d%d%.jpg$")) then
      local info = noctalia.fileInfo(path)
      if type(info) == "table" and type(info.mtime) == "number" and info.mtime < cutoff then
        noctalia.removeFile(path)
      end
    end
  end
end

local function finishCheck()
  checking = false
  if refreshPending then
    refreshPending = false
    fetchAndApply(true)
  end
end

local function fail(message)
  noctalia.state.set("status", {
    state = "error",
    message = message,
  })
  local date = todayString()
  if lastErrorNotificationDate ~= date then
    lastErrorNotificationDate = date
    noctalia.notifyError(noctalia.tr("notify.failed"), message)
  end
  noctalia.log(`Daily Wallpaper failed: {message}`)
  finishCheck()
end

local function downloadAndApply(primaryUrl, fallbackUrl, dir, dest, key)
  local function tryDownload(url, fallback)
    if type(url) ~= "string" or url == "" then
      if fallback ~= "" then
        tryDownload(fallback, "")
      else
        fail("No wallpaper URL found")
      end
      return
    end

    local started = noctalia.download(url, dest, function(ok)
      if ok then
        cleanupOldWallpapers(dir, dest)
        applyWallpaper(dest, key, true)
        noctalia.notify(noctalia.tr("notify.applied"), dest)
        finishCheck()
        return
      end

      if fallback ~= "" then
        tryDownload(fallback, "")
      else
        fail("Download failed")
      end
    end)

    if not started then
      fail("Could not start wallpaper download")
    end
  end

  tryDownload(primaryUrl, fallbackUrl or "")
end

local function resolveBing(locale, done)
  local url = `https://www.bing.com/HPImageArchive.aspx?format=js&idx=0&n=1&mkt={noctalia.string.urlEncode(locale)}`
  local started = noctalia.http({ url = url }, function(res)
    if not res.ok or res.status < 200 or res.status >= 300 then
      fail(`Bing request failed: HTTP {res.status}`)
      return
    end

    local parsed, err = noctalia.json.decode(res.body)
    if parsed == nil then
      fail(`Bing response parse failed: {err or "invalid JSON"}`)
      return
    end

    local first = parsed.images and parsed.images[1]
    local urlBase = first and first.urlbase
    if type(urlBase) ~= "string" or urlBase == "" then
      fail("Bing response did not include an image URL")
      return
    end

    local title, credit = splitCopyright(first.copyright or "")
    local link = (type(first.copyrightlink) == "string" and first.copyrightlink ~= "")
        and first.copyrightlink or ""

    done(`https://www.bing.com{urlBase}_UHD.jpg`, `https://www.bing.com{urlBase}_1920x1080.jpg`,
      { title = title, credit = credit, link = link })
  end)

  if not started then
    fail("Could not start Bing request")
  end
end

-- A small window of markup around the first gallery item, so later matches
-- run against a bounded string instead of the whole page.
local function firstNasaGalleryItem(page)
  local s = page:find("hds-gallery-item-single hds-gallery-image", 1, true)
  if not s then
    return nil
  end
  return page:sub(s, s + 4000)
end

local function resolveNasa(done)
  local started = noctalia.http({ url = "https://www.nasa.gov/image-of-the-day/" }, function(res)
    if not res.ok or res.status < 200 or res.status >= 300 then
      fail(`NASA request failed: HTTP {res.status}`)
      return
    end

    local page = res.body
    local item = firstNasaGalleryItem(page)

    local primary, caption, link
    if item then
      primary = item:match('<img[^>]-src="([^"]+)"')
      -- NASA has no separate credit line (unlike Bing), so the whole
      -- caption becomes the title and credit stays empty.
      caption = item:match('class="hds%-gallery%-item%-caption[^"]*">([^<]*)</div>')
      link = item:match('class="hds%-gallery%-item%-link[^"]*"%s+href="([^"]+)"')
    end

    local fallback = page:match('<meta%s+property="og:image"%s+content="([^"]+)"')
      or page:match('<meta%s+name="twitter:image"%s+content="([^"]+)"')

    primary = absoluteNasaUrl(primary or "")
    fallback = absoluteNasaUrl(fallback or "")

    if primary == "" and fallback == "" then
      fail("NASA page did not include an image URL")
      return
    end

    done(primary, fallback,
      { title = decodeHtml(caption or ""), credit = "", link = link or "" })
  end)

  if not started then
    fail("Could not start NASA request")
  end
end

fetchAndApply = function(force)
  if checking then
    refreshPending = refreshPending or force
    return
  end

  local selectedSource = source()
  local date = todayString()
  local locale = normalizeLocale(noctalia.getConfig("locale"))
  local cachePrefix = selectedSource == "bing" and `bing-{locale}` or selectedSource
  local stem = `{cachePrefix}-{date}`
  local dir = downloadDir()
  local key = `{dir}/{stem}`
  if not force and key == lastCheckedKey then
    return
  end
  lastCheckedKey = ""
  local ok, err = noctalia.mkdirAll(dir)
  if not ok then
    fail(`Could not create download directory: {err or dir}`)
    return
  end

  checking = true
  noctalia.state.set("status", {
    state = "checking",
    source = selectedSource,
  })

  local cachedPath, latestRevision = findCachedWallpaper(dir, stem)
  local useCache = cachedPath ~= nil and not force
  if useCache then
    cleanupOldWallpapers(dir, cachedPath)
    applyWallpaper(cachedPath, key, false)
  end

  local function onResolved(primaryUrl, fallbackUrl, info)
    publishToday(selectedSource, date, info)
    if useCache then
      finishCheck()
      return
    end

    -- GLUE: Noctalia skips reloading the active wallpaper path. Keep downloaded
    -- images at distinct paths until the host can reload an overwritten file.
    local revision = math.max(os.time(), latestRevision + 1)
    local dest = `{dir}/{stem}-r{revision}.jpg`
    downloadAndApply(primaryUrl, fallbackUrl, dir, dest, key)
  end

  if selectedSource == "nasa" then
    resolveNasa(onResolved)
  else
    resolveBing(locale, onResolved)
  end
end

function update()
  fetchAndApply(false)
end

function onConfigChanged()
  fetchAndApply(true)
end

function onIpc(event, _payload)
  if event == "refresh" then
    fetchAndApply(true)
  end
end

fetchAndApply(false)
