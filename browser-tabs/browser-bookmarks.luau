--!strict
-- Browser Bookmarks launcher provider.
--
-- Usage from the launcher: `/bb <query>` - searches Chromium bookmarks by
-- title and URL. Press Enter on a result to open it in a new tab.
--
-- Firefox is out of scope: its places.sqlite currently only holds Firefox's
-- own default placeholder bookmarks (Floccus sync to Firefox isn't actually
-- populated on this machine) -- nothing real to read there yet.

local shared = require("./lib/browser_shared.luau")

local BOOKMARKS_PATH = (noctalia.getenv("HOME") or "") .. "/.config/chromium/Default/Bookmarks"

-- Recursively flattens a Chromium bookmarks JSON root into a list of
-- { title, url, folder } leaves, descending through "folder" nodes and
-- collecting "url" nodes. `folder` is the immediate parent folder's name,
-- used for the result subtitle.
local function walk(node, folderName, out)
  if type(node) ~= "table" then
    return
  end
  if node.type == "folder" then
    for _, child in node.children or {} do
      walk(child, node.name, out)
    end
  elseif node.type == "url" then
    table.insert(out, { title = node.name or "", url = node.url or "", folder = folderName })
  end
end

-- Reads and parses the bookmarks file. Returns (bookmarks, nil) on success,
-- or (nil, "missing"/"parse") on failure, so callers can show a distinct hint
-- for "file unreadable" vs. "no matches."
local function loadBookmarks()
  local text = noctalia.readFile(BOOKMARKS_PATH)
  if type(text) ~= "string" then
    return nil, "missing"
  end

  local ok, data = pcall(noctalia.json.decode, text)
  if not ok or type(data) ~= "table" or type(data.roots) ~= "table" then
    return nil, "parse"
  end

  local out = {}
  for _, root in data.roots do
    walk(root, nil, out)
  end
  return out, nil
end

-- Higher is a better match; nil means no match at all. Scores against both
-- title and URL since a query can match either (e.g. a domain name that
-- isn't in the bookmark's title).
local function matchScore(query, bookmark)
  local titleScore = noctalia.fuzzyScore(query, bookmark.title or "")
  local urlScore = noctalia.fuzzyScore(query, bookmark.url or "")
  local base
  if titleScore and urlScore then
    base = math.max(titleScore, urlScore)
  else
    base = titleScore or urlScore
  end
  if not base then
    return nil
  end
  return shared.applySubstringBonus(base, query, bookmark.title, bookmark.url)
end

local function filterBookmarks(bookmarks, query)
  if query == "" then
    return bookmarks, nil
  end

  local scored = {}
  for _, bookmark in bookmarks do
    local score = matchScore(query, bookmark)
    if score then
      table.insert(scored, { bookmark = bookmark, score = score })
    end
  end
  table.sort(scored, function(a, b)
    return a.score > b.score
  end)

  local filtered = {}
  local scores = {}
  for _, entry in scored do
    table.insert(filtered, entry.bookmark)
    scores[entry.bookmark] = entry.score
  end
  return filtered, scores
end

local function bookmarkRow(bookmark, query, refresh, score)
  local domain = shared.domainFromUrl(bookmark.url)
  local icon = shared.loadFavicon(domain, query, refresh)

  local subtitle = bookmark.url or ""
  if bookmark.folder and bookmark.folder ~= "" then
    subtitle = bookmark.folder .. " — " .. subtitle
  end

  local title = bookmark.title
  if not title or title == "" then
    title = bookmark.url or "(untitled)"
  end

  return {
    id = bookmark.url or "",
    title = title,
    subtitle = subtitle,
    glyph = icon and nil or "bookmark",
    icon = icon,
    score = score,
  }
end

local function buildResults(bookmarks, text, query, refresh)
  local filtered, scores = filterBookmarks(bookmarks, text)

  if #filtered == 0 then
    return {
      shared.hintRow("No matching bookmarks", "No bookmark matches \"" .. text .. "\"", "search"),
    }
  end

  local results = {}
  for _, bookmark in filtered do
    local score = scores and scores[bookmark] or nil
    table.insert(results, bookmarkRow(bookmark, query, refresh, score))
  end
  return results
end

-- Last query we received; used to discard stale favicon-refresh renders.
local currentQuery = ""

-- Cache the last successfully loaded bookmark list so favicon refreshes can
-- re-render without re-reading/re-parsing the file.
local lastBookmarks = nil

function onQuery(query)
  currentQuery = query

  local text = noctalia.string.trim(query)
  if text == "" then
    launcher.setResults(query, {
      shared.hintRow("Search bookmarks", "Type to search your Chromium bookmarks", "bookmark"),
    })
    return
  end

  local function refresh(activeQuery)
    if lastBookmarks and activeQuery == currentQuery then
      local freshText = noctalia.string.trim(activeQuery)
      launcher.setResults(activeQuery, buildResults(lastBookmarks, freshText, activeQuery, refresh))
    end
  end

  local bookmarks, err = loadBookmarks()
  if not bookmarks then
    if err == "missing" then
      launcher.setResults(query, {
        shared.hintRow("Could not read bookmarks", "Bookmarks file not found at " .. BOOKMARKS_PATH, "alert-triangle"),
      })
    else
      launcher.setResults(query, {
        shared.hintRow("Could not read bookmarks", "Bookmarks file is not valid JSON", "alert-triangle"),
      })
    end
    return
  end

  lastBookmarks = bookmarks
  launcher.setResults(query, buildResults(bookmarks, text, query, refresh))
end

function onActivate(id)
  if id == "" then
    return
  end

  -- Always opens a new tab -- a bookmark is not an open tab, so there is no
  -- "find the existing tab" step here (unlike the /bt tab provider).
  noctalia.runAsync({ "tabctl", "open", id }, function(res)
    if res.exitCode ~= 0 then
      local msg = "Could not open bookmark"
      local stderr = res.stderr
      if stderr and stderr ~= "" then
        msg = stderr:match("Error: (.+)") or msg
      end
      noctalia.notify("Browser Bookmarks", msg)
      return
    end

    -- tabctl open prints the new tab's id (same "browser.win.tab" scheme as
    -- tabctl list), e.g. "chromium.1.2" -- use it to bring the browser window
    -- into view, same as /bt does after activating an existing tab.
    local newId = noctalia.string.trim(res.stdout or "")
    local browserName = shared.browserFromTabctlId(newId)
    if browserName then
      shared.focusBrowserWindow(browserName)
    end
  end)
end
