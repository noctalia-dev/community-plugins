--!nonstrict
-- Loads Noctalia Tabler icons from tabler.json asynchronously via python3 (paginated/filtered
-- out-of-process so Luau callbacks stay well within the CPU budget), with instant builtin fallback.

local M = {}

local ICON_PATHS = {
  "/usr/share/noctalia/assets/fonts/tabler.json",
  "/usr/local/share/noctalia/assets/fonts/tabler.json",
}

local FALLBACK_ICONS = {
  { name = "activity", category = "System" },
  { name = "alarm", category = "System" },
  { name = "alert-triangle", category = "System" },
  { name = "battery-4", category = "Devices" },
  { name = "bell", category = "System" },
  { name = "bluetooth", category = "Devices" },
  { name = "bolt", category = "System" },
  { name = "calendar", category = "System" },
  { name = "camera", category = "Media" },
  { name = "check", category = "System" },
  { name = "clock", category = "System" },
  { name = "cloud", category = "Weather" },
  { name = "code", category = "Development" },
  { name = "compass", category = "Map" },
  { name = "cpu", category = "Devices" },
  { name = "database", category = "System" },
  { name = "device-desktop", category = "Devices" },
  { name = "device-laptop", category = "Devices" },
  { name = "download", category = "System" },
  { name = "eye", category = "System" },
  { name = "file", category = "Document" },
  { name = "flame", category = "System" },
  { name = "folder", category = "Document" },
  { name = "gauge", category = "System" },
  { name = "globe", category = "Map" },
  { name = "headphones", category = "Media" },
  { name = "heart", category = "Shapes" },
  { name = "home", category = "System" },
  { name = "info-circle", category = "System" },
  { name = "layout-grid", category = "Design" },
  { name = "layout-grid-add", category = "Design" },
  { name = "lock", category = "System" },
  { name = "map-pin", category = "Map" },
  { name = "moon", category = "Weather" },
  { name = "music", category = "Media" },
  { name = "palette", category = "Design" },
  { name = "photo", category = "Media" },
  { name = "player-pause", category = "Media" },
  { name = "player-play", category = "Media" },
  { name = "plus", category = "System" },
  { name = "power", category = "System" },
  { name = "refresh", category = "System" },
  { name = "search", category = "System" },
  { name = "settings", category = "System" },
  { name = "shield", category = "System" },
  { name = "sparkles", category = "Design" },
  { name = "star", category = "Shapes" },
  { name = "sun", category = "Weather" },
  { name = "terminal-2", category = "Development" },
  { name = "thermometer", category = "Weather" },
  { name = "trash", category = "System" },
  { name = "typography", category = "Text" },
  { name = "upload", category = "System" },
  { name = "user", category = "System" },
  { name = "volume", category = "Media" },
  { name = "wifi", category = "Devices" },
  { name = "wind", category = "Weather" },
}

local FALLBACK_CATEGORIES = nil
local resolvedPath = nil
local resolvedPathChecked = false
local hasPythonAsync = nil

local cachedCategories = nil
local cachedCatalogTotal = #FALLBACK_ICONS
local cachedSource = "builtin-fallback"
local cachedResult = nil
local lastCompletedKey = nil

local inFlight = false
local inFlightKey = nil
local pendingRequest = nil
local asyncFailed = false

local QUERY_SCRIPT = table.concat({
  "import json, sys",
  "path, q, cat = sys.argv[1], sys.argv[2].strip().lower(), sys.argv[3]",
  "page = max(1, int(sys.argv[4]))",
  "ps = max(12, int(sys.argv[5]))",
  "with open(path, 'r', encoding='utf-8') as f:",
  "    data = json.load(f)",
  "all_total = 0",
  "cats = set()",
  "matched = []",
  "for k, v in data.items():",
  "    if not isinstance(k, str):",
  "        continue",
  "    all_total += 1",
  "    c = v.get('category', '') if isinstance(v, dict) else ''",
  "    if not isinstance(c, str) or not c:",
  "        c = 'Other'",
  "    cats.add(c)",
  "    if cat not in ('', 'All') and c != cat:",
  "        continue",
  "    if q and q not in k.lower() and q not in c.lower():",
  "        continue",
  "    matched.append((k, c))",
  "matched.sort()",
  "total = len(matched)",
  "pages = max(1, (total + ps - 1) // ps)",
  "if page > pages:",
  "    page = pages",
  "s = (page - 1) * ps",
  "print(f'{total}\\t{all_total}\\t{page}\\t{pages}')",
  "print('All\\t' + '\\t'.join(sorted(cats)))",
  "for k, c in matched[s:s+ps]:",
  "    print(f'{k}\\t{c}')",
}, "\n")

local function getFallbackCategories()
  if FALLBACK_CATEGORIES ~= nil then
    return FALLBACK_CATEGORIES
  end
  local seen = {}
  local sorted = {}
  for _, item in ipairs(FALLBACK_ICONS) do
    if not seen[item.category] then
      seen[item.category] = true
      table.insert(sorted, item.category)
    end
  end
  table.sort(sorted)
  local cats = { "All" }
  for _, c in ipairs(sorted) do
    table.insert(cats, c)
  end
  FALLBACK_CATEGORIES = cats
  return FALLBACK_CATEGORIES
end

local function normalizeQuery(query)
  if type(query) ~= "string" then return "" end
  return (query:lower():gsub("^%s+", ""):gsub("%s+$", ""))
end

local function normalizeCategory(category)
  if type(category) ~= "string" or category == "" then return "All" end
  return category
end

local function findIconPath()
  if resolvedPathChecked then
    return resolvedPath
  end
  resolvedPathChecked = true
  for _, path in ipairs(ICON_PATHS) do
    local okExists, exists = pcall(function() return noctalia.fileExists(path) end)
    if okExists and exists then
      resolvedPath = path
      return resolvedPath
    end
  end
  resolvedPath = nil
  return nil
end

local function canRunAsyncPython()
  if hasPythonAsync ~= nil then
    return hasPythonAsync
  end
  local ok = type(noctalia.commandExists) == "function"
    and type(noctalia.runAsync) == "function"
    and noctalia.commandExists("python3")
  hasPythonAsync = ok
  return ok
end

local function searchFallback(query, category, page, pageSize)
  local q = normalizeQuery(query)
  local cat = normalizeCategory(category)
  page = math.max(1, math.floor(tonumber(page) or 1))
  pageSize = math.max(12, math.floor(tonumber(pageSize) or 48))

  local filtered = {}
  for _, item in ipairs(FALLBACK_ICONS) do
    local catOk = (cat == "All" or item.category == cat)
    if catOk and (q == "" or item.name:lower():find(q, 1, true) or item.category:lower():find(q, 1, true)) then
      table.insert(filtered, item)
    end
  end

  local total = #filtered
  local totalPages = math.max(1, math.ceil(total / pageSize))
  if page > totalPages then page = totalPages end
  local startIdx = (page - 1) * pageSize + 1
  local endIdx = math.min(total, startIdx + pageSize - 1)

  local pageItems = {}
  for i = startIdx, endIdx do
    table.insert(pageItems, filtered[i])
  end

  return {
    items = pageItems,
    total = total,
    catalogTotal = #FALLBACK_ICONS,
    page = page,
    totalPages = totalPages,
    categories = getFallbackCategories(),
    source = "builtin-fallback",
    loading = false,
  }
end

local function makeKey(q, cat, page, pageSize)
  return table.concat({ q, cat, tostring(page), tostring(pageSize) }, "\0")
end

local function parseResponse(stdout, fallbackPage)
  if type(stdout) ~= "string" or stdout == "" then
    return nil
  end
  local lineIdx = 0
  local total, allTotal, page, totalPages = 0, 0, fallbackPage or 1, 1
  local cats = nil
  local items = {}

  for line in stdout:gmatch("([^\r\n]+)") do
    lineIdx = lineIdx + 1
    if lineIdx == 1 then
      local t, a, p, tp = line:match("^(%d+)\t(%d+)\t(%d+)\t(%d+)$")
      if not t then return nil end
      total = tonumber(t) or 0
      allTotal = tonumber(a) or 0
      page = tonumber(p) or 1
      totalPages = tonumber(tp) or 1
    elseif lineIdx == 2 then
      cats = {}
      for c in line:gmatch("([^\t]+)") do
        table.insert(cats, c)
      end
      if #cats == 0 then cats = { "All" } end
    else
      local name, cat = line:match("^([^\t]+)\t(.*)$")
      if name then
        table.insert(items, { name = name, category = (cat ~= "" and cat or "Other") })
      end
    end
  end

  if lineIdx < 2 then return nil end
  return {
    items = items,
    total = total,
    catalogTotal = allTotal,
    page = page,
    totalPages = totalPages,
    categories = cats or { "All" },
    source = resolvedPath or "tabler.json",
    loading = false,
  }
end

local function dispatchAsync(req)
  local path = findIconPath()
  if not path or not canRunAsyncPython() then
    asyncFailed = true
    return
  end

  inFlight = true
  inFlightKey = req.key
  pendingRequest = nil

  local cmd = {
    "python3",
    "-c",
    QUERY_SCRIPT,
    path,
    req.q,
    req.cat,
    tostring(req.page),
    tostring(req.pageSize),
  }

  local okCall, accepted = pcall(function()
    return noctalia.runAsync(cmd, function(res)
      inFlight = false
      local completedKey = inFlightKey
      inFlightKey = nil

      local parsed = nil
      if res and res.exitCode == 0 and type(res.stdout) == "string" then
        parsed = parseResponse(res.stdout, req.page)
      end

      if parsed ~= nil then
        asyncFailed = false
        cachedResult = parsed
        cachedCategories = parsed.categories
        cachedCatalogTotal = parsed.catalogTotal
        cachedSource = parsed.source
        lastCompletedKey = completedKey
      else
        asyncFailed = true
        cachedResult = searchFallback(req.q, req.cat, req.page, req.pageSize)
        lastCompletedKey = completedKey
      end

      if pendingRequest ~= nil and pendingRequest.key ~= lastCompletedKey then
        local nextReq = pendingRequest
        pendingRequest = nil
        dispatchAsync(nextReq)
      else
        pendingRequest = nil
      end

      if type(req.onUpdate) == "function" then
        req.onUpdate()
      end
    end)
  end)

  if not okCall or accepted == false then
    inFlight = false
    inFlightKey = nil
    pendingRequest = nil
    asyncFailed = true
  end
end

-- Non-blocking metadata helper: never parses tabler.json synchronously.
function M.load()
  if cachedCategories ~= nil then
    return cachedResult and cachedResult.items or FALLBACK_ICONS, cachedCategories, cachedSource
  end
  return FALLBACK_ICONS, getFallbackCategories(), cachedSource
end

-- Synchronous fallback search (never reads/sorts tabler.json inside a UI callback).
function M.search(query, category, page, pageSize)
  return searchFallback(query, category, page, pageSize)
end

-- Async paginated search backed by python3 over tabler.json.
-- Returns immediately with cached (or fallback) page so UI callbacks stay fast.
function M.searchAsync(query, category, page, pageSize, onUpdate)
  local q = normalizeQuery(query)
  local cat = normalizeCategory(category)
  page = math.max(1, math.floor(tonumber(page) or 1))
  pageSize = math.max(12, math.floor(tonumber(pageSize) or 48))
  local key = makeKey(q, cat, page, pageSize)

  if lastCompletedKey == key and cachedResult ~= nil then
    return cachedResult
  end

  local path = findIconPath()
  if not path or not canRunAsyncPython() or asyncFailed then
    return searchFallback(q, cat, page, pageSize)
  end

  local req = {
    key = key,
    q = q,
    cat = cat,
    page = page,
    pageSize = pageSize,
    onUpdate = onUpdate,
  }

  if inFlight then
    if inFlightKey ~= key then
      pendingRequest = req
    end
  else
    dispatchAsync(req)
  end

  if cachedResult ~= nil then
    return {
      items = cachedResult.items,
      total = cachedResult.total,
      catalogTotal = cachedResult.catalogTotal,
      page = cachedResult.page,
      totalPages = cachedResult.totalPages,
      categories = cachedResult.categories,
      source = cachedResult.source,
      loading = true,
    }
  end

  local fb = searchFallback(q, cat, page, pageSize)
  fb.loading = true
  fb.source = path
  return fb
end

return M
