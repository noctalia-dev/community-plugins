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

-- Map tabctl browser names to Wayland app_id patterns.
-- Used by compositor-aware focus to find the right window.
local BROWSER_APP_IDS = {
  firefox = "firefox",
  zen = "zen",
  chromium = "chromium-browser",
  chrome = "google-chrome",
  brave = "brave-browser",
  edge = "microsoft-edge",
  vivaldi = "vivaldi",
  helium = "helium",
}

-- Detect the running compositor once at load time via env vars.
-- Returns "niri", "hyprland", "sway", or nil (unknown/unsupported).
local function detectCompositor()
  -- niri sets NIRI_SOCKET
  if noctalia.getenv("NIRI_SOCKET") then
    return "niri"
  end
  -- Hyprland sets HYPRLAND_INSTANCE_SIGNATURE
  if noctalia.getenv("HYPRLAND_INSTANCE_SIGNATURE") then
    return "hyprland"
  end
  -- sway sets SWAYSOCK
  if noctalia.getenv("SWAYSOCK") then
    return "sway"
  end
  return nil
end

local compositor = detectCompositor()

-- Focus the browser window in the compositor (switches workspace).
-- Supports niri, Hyprland, and sway. Falls back gracefully to no-op
-- on unsupported compositors (tabctl's own window focus still works).
-- Used after both `tabctl activate` (/bt) and `tabctl open` (/bb) so a newly
-- focused/opened tab actually brings the browser into view, not just selects
-- the tab inside a window that stays behind everything else.
function M.focusBrowserWindow(browserName: string)
  local appId = BROWSER_APP_IDS[browserName:lower()]
  if not appId then
    return
  end

  if compositor == "niri" then
    -- niri: list windows as JSON, find by app_id, focus by id
    noctalia.runAsync({ "niri", "msg", "--json", "windows" }, function(res)
      if res.exitCode ~= 0 or not res.stdout or res.stdout == "" then
        return
      end
      local ok, windows = pcall(noctalia.json.decode, res.stdout)
      if not ok or type(windows) ~= "table" then
        return
      end
      for _, win in windows do
        if win.app_id and win.app_id:lower():find(appId, 1, true) then
          noctalia.runAsync({ "niri", "msg", "action", "focus-window", "--id", tostring(win.id) }, function() end)
          return
        end
      end
    end)

  elseif compositor == "hyprland" then
    -- Hyprland: hyprctl dispatch focuswindow address: by class
    noctalia.runAsync({ "hyprctl", "dispatch", "focuswindow", appId }, function() end)

  elseif compositor == "sway" then
    -- sway: swaymsg [app_id="..."] focus
    local criteria = '[app_id="' .. appId .. '"]'
    noctalia.runAsync({ "swaymsg", criteria, "focus" }, function() end)
  end

  -- Unknown compositor: no-op — tabctl's own chrome.windows.update({focused:true})
  -- is the best we can do, which works if the window is on the current workspace.
end

-- Extracts the browser name from a tabctl id, e.g. "firefox" from
-- "firefox.1.2" (tabctl list ids) or "chromium.720086386.720086401"
-- (tabctl open's printed new-tab id -- same id scheme).
function M.browserFromTabctlId(id: string): string?
  return id:match("^([^.]+)")
end

return M
