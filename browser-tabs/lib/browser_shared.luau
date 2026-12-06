--!strict
-- Shared helpers for the browser-tabs plugin's launcher providers (tabs,
-- bookmarks): favicon download/cache and the substring-match priority bonus.
-- Each entry that requires this module gets its own copy of the module-level
-- state below (require caches are per-entry), but all instances read/write
-- the same on-disk favicon cache directory, so a favicon downloaded by one
-- provider benefits the other too.

local M = {}

-- Favicon cache: download website icons for result rows.
-- Uses the same Google Favicon API as the web-search community plugin.
-- pluginDataDir() is the writable, per-plugin state dir meant for exactly
-- this kind of durable cache (shared across this plugin's providers).
local faviconCacheDir: string? = (function(): string?
  local dir = noctalia.pluginDataDir()
  if not dir then return nil end
  return dir .. "/favicons"
end)()
local faviconPendingRefresh = false

function M.domainFromUrl(url)
  if not url then return nil end
  local domain = url:match("^https?://([^/:]+)")
  return domain and domain:gsub("^www%.", "") or nil
end

local function faviconPath(domain: string, cacheDir: string)
  local safe = domain:gsub("[^%w%.%-]", "_")
  return cacheDir .. "/" .. safe .. ".png"
end

-- Returns the local icon path if cached, or nil and starts an async download.
-- On download completion, calls refresh() to re-render results.
function M.loadFavicon(domain, query, refresh)
  if not domain or not faviconCacheDir then return nil end
  local cacheDir = faviconCacheDir

  local path = faviconPath(domain, cacheDir)
  if noctalia.fileExists(path) then
    return path
  end

  -- Don't re-trigger refresh storms: one download per query batch is enough.
  noctalia.mkdirAll(cacheDir)
  local url = "https://www.google.com/s2/favicons?sz=64&domain=" .. noctalia.string.urlEncode(domain)
  noctalia.download(url, path, function(ok)
    if ok and not faviconPendingRefresh then
      faviconPendingRefresh = true
      refresh(query)
      faviconPendingRefresh = false
    end
  end)
  return nil
end

function M.hintRow(title, subtitle, glyph)
  return { id = title, title = title, subtitle = subtitle, glyph = glyph or "globe" }
end

-- app_provider.cpp gives any application-name match a flat +3000 priority
-- bonus regardless of match quality, so in the merged "All" view a weak
-- subsequence hit in some app's name (or one of its many translations)
-- outranks a real substring match here (see noctalia-dev/noctalia#5428).
-- Mirror that bonus for a literal (non-fuzzy) substring hit, so an exact
-- title/URL match isn't buried under those. Shared by every provider in this
-- plugin so they never rank inconsistently with each other.
M.SUBSTRING_MATCH_PRIORITY = 3000

-- Boosts a base fuzzy score if `query` is a literal substring of `title` or
-- `url`. Returns `base` unchanged otherwise. `base` must already be a match
-- (non-nil); callers only boost scores that already matched.
function M.applySubstringBonus(base: number, query: string, title: string?, url: string?): number
  local lowerQuery = query:lower()
  local t = (title or ""):lower()
  local u = (url or ""):lower()
  if t:find(lowerQuery, 1, true) or u:find(lowerQuery, 1, true) then
    return base + M.SUBSTRING_MATCH_PRIORITY
  end
  return base
end

return M
