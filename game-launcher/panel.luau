local games = {}
local filtered = {}
local searchText = ""
local loading = false
local errorMsg = ""
local scanCounter = 0
local building = false
local initOk = true
local selectedIndex = 0

local recent = require("./recent.luau")
local sort = require("./sort.luau")

local COVER_W = 56
local COVER_H = 80

local steamCoverDir = ""
local heroicCoverDir = ""
local ok1, err1 = pcall(function()
  local xdgCache = noctalia.getenv("XDG_CACHE_HOME")
  local home = noctalia.getenv("HOME")
  local cacheBase
  if xdgCache and #xdgCache > 0 then
    cacheBase = xdgCache .. "/gamelauncher"
  elseif home and #home > 0 then
    cacheBase = home .. "/.cache/gamelauncher"
  else
    cacheBase = "/tmp/gamelauncher"
  end
  steamCoverDir = cacheBase .. "/steam"
  heroicCoverDir = cacheBase .. "/heroic"
  local ok, err = noctalia.mkdirAll(steamCoverDir)
  if not ok then noctalia.log("failed to create steam cover dir: " .. (err or "unknown")) end
  ok, err = noctalia.mkdirAll(heroicCoverDir)
  if not ok then noctalia.log("failed to create heroic cover dir: " .. (err or "unknown")) end
end)
if not ok1 then
  initOk = false
  noctalia.log("init error: " .. tostring(err1))
end

local binary = noctalia.pluginDir() .. "/gamelauncher"
local cSource = noctalia.pluginDir() .. "/gamelauncher.c"
local cReaderSource = noctalia.pluginDir() .. "/sqlite_reader.c"

local function buildCommand()
  return "cc -O2 -o " .. binary .. " " .. cSource .. " " .. cReaderSource
end

-- The build tag also covers the sources, so editing the C files rebuilds the
-- scanner instead of silently reusing the old binary.
-- Whole seconds only: fractional mtimes never round-trip identically
-- through every copy and runtime, and any mismatch used to delete the
-- binary and force a recompile on every single open.
local function sourceStamp()
  local parts = {}
  local sources = { cSource, cReaderSource, noctalia.pluginDir() .. "/sqlite_reader.h" }
  for _, path in ipairs(sources) do
    local info = noctalia.fileInfo(path)
    if type(info) == "table" then
      table.insert(parts, tostring(math.floor(tonumber(info.size) or 0)) .. ":" .. tostring(math.floor(tonumber(info.mtime) or 0)))
    else
      table.insert(parts, "0:0")
    end
  end
  return table.concat(parts, "-")
end

local function buildTag()
  return buildCommand() .. "|" .. sourceStamp()
end

local buildTagFile
do
  local ok, dir = pcall(noctalia.pluginDataDir)
  if ok and dir then buildTagFile = dir .. "/build_command" end
end

local function binaryReady()
  if not noctalia.fileExists(binary) then return false end
  if not buildTagFile then return true end
  -- A stale tag only means "rebuild over it": never delete a working
  -- binary, or one failed check leaves you with nothing until cc finishes.
  return noctalia.readFile(buildTagFile) == buildTag()
end

local function markBuilt()
  if buildTagFile then noctalia.writeFile(buildTagFile, buildTag()) end
end

-- Background refresh state: `loading` blocks the panel (first run with no
-- data), `scanning` means the cached list is on screen and a quiet refresh
-- is in flight. Never wipe a visible list for a refresh.
local scanning = false

-- Memoized cover checks: positives are cached, negatives re-stat so a
-- cover that lands on disk after the first render still shows up.
local coverOk = {}
local function coverShown(path)
  if coverOk[path] then return true end
  local ok = noctalia.fileExists(path)
  if ok then coverOk[path] = true end
  return ok
end

-- Per-game cover fetch throttle: a missing cover retries at most every
-- 5 minutes, so reopening the panel never stacks network requests.
local fetchAt = {}

-- Instant first paint: shared state first, then the scanner's cache file.
local function loadCachedGames()
  local ok, shared = pcall(noctalia.state.get, "games")
  if ok and type(shared) == "table" and #shared > 0 then
    games = shared
    return true
  end
  local base = noctalia.getenv("XDG_CACHE_HOME")
  if type(base) ~= "string" or #base == 0 then
    base = (noctalia.getenv("HOME") or "") .. "/.cache"
  end
  local raw = noctalia.readFile(base .. "/gamelauncher/games.json")
  if type(raw) == "string" and #raw > 0 then
    local okd, parsed = pcall(noctalia.json.decode, raw)
    if okd and type(parsed) == "table" and #parsed > 0 then
      games = parsed
      return true
    end
  end
  return false
end

-- Cheap change test so a no-op refresh skips re-sort and re-render.
local function listSig(list)
  if type(list) ~= "table" or #list == 0 then return "0" end
  local parts = { tostring(#list) }
  for _, g in ipairs(list) do
    parts[#parts + 1] = tostring(g.id) .. ":" .. tostring(g.last_played or 0) .. ":" .. tostring(g.cover or "")
  end
  return table.concat(parts, "|")
end

local function isValidProtocol(cmd)
  local protocols = { "steam://", "lutris:", "heroic://" }
  for _, p in ipairs(protocols) do
    if cmd:sub(1, #p) == p then
      local rest = cmd:sub(#p + 1)
      if rest:match("^[%w_%-%.%/]+$") then return true end
    end
  end
  return false
end

local function isRunnerEnabled(runner)
  local ok, val = pcall(noctalia.getConfig, runner .. "_enabled")
  if ok then return val == true or val == "true" end
  return true
end

local function filterByRunner(g)
  return isRunnerEnabled(g.runner)
end

local function launchGame(id)
  for _, g in ipairs(filtered) do
    if g.id == id and g.run_command and #g.run_command > 0 and isValidProtocol(g.run_command) then
      recent.record(id)
      noctalia.runAsync('xdg-open "' .. g.run_command .. '"')
      onClose()
      return
    end
  end
end

local function filterGames(text)
  local pool = {}
  for _, g in ipairs(games) do
    if filterByRunner(g) then table.insert(pool, g) end
  end
  if text == "" then
    filtered = sort.apply(pool)
    return
  end
  local lower = text:lower()
  local result = {}
  for _, g in ipairs(pool) do
    if g.name:lower():find(lower, 1, true) or g.runner:lower():find(lower, 1, true) then
      table.insert(result, g)
    end
  end
  filtered = sort.apply(result)
end

-- Initial highlight: the most recently played game, whatever the sort order.
local function selectLastPlayed()
  local newest = sort.newest(filtered)
  if newest ~= nil then
    for i, g in ipairs(filtered) do
      if g.id == newest.id then
        selectedIndex = i - 1
        return
      end
    end
  end
  selectedIndex = 0
end

local function clampNum(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

-- Key of the selected row; the scroll container reveals it on keyboard moves.
local function selRowKey()
  if #filtered == 0 or selectedIndex < 0 or selectedIndex >= #filtered then return nil end
  return filtered[selectedIndex + 1].id .. "_" .. (selectedIndex + 1)
end

local function launchSelected()
  if #filtered > 0 and selectedIndex >= 0 and selectedIndex < #filtered then
    launchGame(filtered[selectedIndex + 1].id)
  end
end

local function isImageFile(path)
  return noctalia.fileExists(path)
end

local function fetchSteamStoreCover(g, dest, cb)
  noctalia.http({ url = "https://store.steampowered.com/api/appdetails?appids=" .. g.id }, function(res2)
    pcall(function()
      if res2.ok and res2.status == 200 then
        local ok2, data2 = pcall(noctalia.json.decode, res2.body)
        if ok2 and data2 then
          local appData = data2[g.id]
          if appData and appData.data and appData.data.header_image then
            noctalia.download(appData.data.header_image, dest, function(ok3)
              pcall(function() if ok3 then g.cover = dest; coverOk[dest] = true; render() end end)
            end)
            return
        end
      end
      end
    end)
  end)
end

local function fetchSteampoacherCover(g, dest, fallback)
  noctalia.http({ url = "https://steam-asset-proxy.steampoacher.workers.dev?appid=" .. g.id }, function(res)
    pcall(function()
      if res.ok and res.status == 200 then
        local ok, data = pcall(noctalia.json.decode, res.body)
        if ok and data and data.response and data.response.store_items then
          local item = data.response.store_items[1]
          if item and item.assets then
            local assets = item.assets
            local filename = assets.library_capsule_2x or assets.library_capsule or assets.header
            local fmt = assets.asset_url_format
            if filename and fmt then
              local placeholder = "${FILENAME}"
              local pos = fmt:find(placeholder, 1, true)
              local cdnUrl
              if pos then
                local prefix = fmt:sub(1, pos - 1)
                local suffix = fmt:sub(pos + #placeholder)
                cdnUrl = "https://shared.steamstatic.com/store_item_assets/" .. prefix .. filename .. suffix
              else
                cdnUrl = "https://shared.steamstatic.com/store_item_assets/" .. fmt .. "/" .. filename
              end
              noctalia.download(cdnUrl, dest, function(ok2)
                pcall(function()
                  if ok2 then g.cover = dest; coverOk[dest] = true; render() return end
                  fallback()
                end)
              end)
              return
            end
          end
        end
      end
      pcall(function() fallback() end)
    end)
  end)
end

local function downloadSteamCover(g)
  local ok, err = pcall(function()
    if g.cover and #g.cover > 0 then return end
    local dest = steamCoverDir .. "/" .. g.id .. ".jpg"
    if isImageFile(dest) then
      g.cover = dest
      coverOk[dest] = true
      return
    end
    if fetchAt[g.id] and os.time() - fetchAt[g.id] < 300 then return end
    fetchAt[g.id] = os.time()
    local steampoacherEnabled = false
    local okc, val = pcall(noctalia.getConfig, "steampoacher_enabled")
    if okc then
      steampoacherEnabled = val == true or val == "true"
    end
    if steampoacherEnabled then
      fetchSteampoacherCover(g, dest, function()
        fetchSteamStoreCover(g, dest)
      end)
    else
      fetchSteamStoreCover(g, dest)
    end
  end)
  if not ok then
    noctalia.log("downloadSteamCover error: " .. tostring(err))
  end
end

local function downloadHeroicCover(g)
  local ok, err = pcall(function()
    if g.cover and #g.cover > 0 then return end
    if not g.cover_url or #g.cover_url == 0 then return end
    local dest = heroicCoverDir .. "/" .. g.id .. ".jpg"
    if isImageFile(dest) then
      g.cover = dest
      coverOk[dest] = true
      return
    end
    if fetchAt[g.id] and os.time() - fetchAt[g.id] < 300 then return end
    fetchAt[g.id] = os.time()
    noctalia.download(g.cover_url, dest, function(ok2)
      pcall(function()
        if ok2 then g.cover = dest; coverOk[dest] = true; render() end
      end)
    end)
  end)
  if not ok then
    noctalia.log("downloadHeroicCover error: " .. tostring(err))
  end
end

local lutrisCoverExts = { ".jpg", ".png", ".jpeg" }

local function downloadLutrisCover(g)
  local ok, err = pcall(function()
    if g.cover and #g.cover > 0 then return end
    if not g.slug or #g.slug == 0 then return end
    local home = noctalia.getenv("HOME") or ""
    if #home == 0 then return end
    local dirs = {
      home .. "/.local/share/lutris/coverart",
      home .. "/.var/app/net.lutris.Lutris/data/lutris/coverart",
      home .. "/.cache/lutris/coverart",
    }
    for _, d in ipairs(dirs) do
      for _, e in ipairs(lutrisCoverExts) do
        local p = d .. "/" .. g.slug .. e
        if isImageFile(p) then
          g.cover = p
          coverOk[p] = true
          return
        end
      end
    end
  end)
  if not ok then
    noctalia.log("downloadLutrisCover error: " .. tostring(err))
  end
end

local function fetchMissingCovers()
  -- Only the visible rows can need art right now; the rest waits.
  local src = (#filtered > 0) and filtered or games
  for _, g in ipairs(src) do
    if g.runner == "steam" then
      downloadSteamCover(g)
    elseif g.runner == "heroic" then
      downloadHeroicCover(g)
    elseif g.runner == "lutris" then
      downloadLutrisCover(g)
    end
  end
end

local runnerMeta = {
  steam = { glyph = "brand-steam", color = "#66c0f4" },
  lutris = { glyph = "device-gamepad", color = "#ff6600" },
  heroic = { glyph = "app-window", color = "#a78bfa" },
}

local CONTROL_H = 32

local function renderSearchBar()
  return ui.row({ align = "center", gap = 8 }, {
    ui.input({ key = "search_" .. scanCounter, placeholder = "Search games…", onChange = "onSearch", onSubmit = "onSubmitSearch", value = searchText, flexGrow = 1, height = CONTROL_H, focus = true }),
    ui.button({ glyph = "arrows-sort", variant = "ghost", onClick = "onCycleSort", tooltip = "Sort: " .. sort.label(), width = CONTROL_H, height = CONTROL_H }),
    ui.button({ glyph = "reload", variant = "ghost", onClick = "onRescan", tooltip = "Rescan", width = CONTROL_H, height = CONTROL_H }),
  })
end

local function renderStatus()
  if loading then
    return ui.row({ align = "center", justify = "center", flexGrow = 1 }, {
      ui.label({ text = "Scanning for games…", color = "on_surface_variant" }),
    })
  end
  if errorMsg ~= "" then
    return ui.column({ align = "center", justify = "center", flexGrow = 1, gap = 12 }, {
      ui.glyph({ name = "alert-circle", size = 40, color = "error" }),
      ui.label({ text = errorMsg, color = "error", maxWidth = 400, textAlign = "center" }),
      ui.button({ text = "Retry", variant = "primary", onClick = "onRescan" }),
    })
  end
  if #filtered == 0 then
    return ui.row({ align = "center", justify = "center", flexGrow = 1 }, {
      ui.label({
        text = #games == 0 and "No games found. Click the reload button to scan." or "No games match your search.",
        color = "on_surface_variant",
      }),
    })
  end
  return nil
end

local function relativeTime(ts)
  if not ts or ts <= 0 then return "" end
  local diff = os.time() - ts
  if diff < 86400 then return "today" end
  local days = math.floor(diff / 86400)
  if days == 1 then return "1 day ago" end
  if days < 30 then return days .. " days ago" end
  local months = math.floor(days / 30)
  if months < 12 then
    return months == 1 and "1 month ago" or (months .. " months ago")
  end
  local years = math.floor(days / 365)
  return years == 1 and "1 year ago" or (years .. " years ago")
end

local function renderGameRow(g, index, isLastPlayed, lastTs)
  local meta = runnerMeta[g.runner] or { glyph = "app-window", color = "on_surface_variant" }
  local isSelected = (index - 1) == selectedIndex
  local cp = (g.cover and #g.cover > 0) and g.cover or nil
  if not cp then
    if g.runner == "steam" then
      cp = steamCoverDir .. "/" .. g.id .. ".jpg"
    elseif g.runner == "heroic" then
      cp = heroicCoverDir .. "/" .. g.id .. ".jpg"
    end
  end
  local coverWidget
  if cp and coverShown(cp) then
    coverWidget = ui.image({ path = cp, width = COVER_W, height = COVER_H, radius = 8, fit = "cover" })
  else
    coverWidget = ui.box({ width = COVER_W, height = COVER_H, radius = 8, fill = "surface_container" })
  end
  local infoColumn = {
    ui.label({ text = g.name, fontWeight = "bold", fontSize = 14, maxLines = 1 }),
    ui.row({ align = "center", gap = 6 }, {
      ui.glyph({ name = meta.glyph, size = 12, color = meta.color }),
      ui.label({ text = g.runner, fontSize = 11, color = "on_surface_variant" }),
    }),
  }
  if isLastPlayed then
    local when = relativeTime(lastTs)
    table.insert(infoColumn, ui.row({ align = "center", gap = 4 }, {
      ui.glyph({ name = "clock", size = 11, color = "primary" }),
      ui.label({
        text = when ~= "" and ("Last played · " .. when) or "Last played",
        fontSize = 11,
        color = "primary",
      }),
    }))
  end
  local children = {
    coverWidget,
    ui.column({ flexGrow = 1, gap = 4 }, infoColumn),
    ui.button({
      text = "Launch",
      glyph = "player-play",
      variant = "primary",
      onClick = function() launchGame(g.id) end,
    }),
  }
  if isSelected then
    table.insert(children, 1, ui.box({ width = 2, height = COVER_H - 8, radius = 1, fill = "primary" }))
  end
  local gap, padH, padV = 8, 4, 4
  return ui.row({
    key = g.id .. "_" .. index,
    align = "center",
    gap = gap,
    paddingH = padH,
    paddingV = padV,
    radius = 8,
  }, children)
end

local function renderGameList()
  local rows = {}
  local lastId, lastTs = nil, 0
  if searchText == "" then
    local newest, ts = sort.newest(filtered)
    if newest then lastId, lastTs = newest.id, ts end
  end
  for i = 1, #filtered do
    table.insert(rows, renderGameRow(filtered[i], i, lastId ~= nil and filtered[i].id == lastId, lastTs))
  end
  return rows
end

local function renderBody(content)
  if loading then
    return ui.label({ text = "Scanning for games…", color = "on_surface_variant" })
  end
  if errorMsg ~= "" then
    return ui.column({ align = "center", justify = "center", gap = 12 }, {
      ui.glyph({ name = "alert-circle", size = 40, color = "error" }),
      ui.label({ text = errorMsg, color = "error", maxWidth = 400, textAlign = "center" }),
      ui.button({ text = "Retry", variant = "primary", onClick = "onRescan" }),
    })
  end
  if #filtered == 0 then
    return ui.label({
      text = #games == 0 and "No games found. Click the reload button to scan." or "No games match your search.",
      color = "on_surface_variant",
    })
  end
  return content
end

local computeLayout

local function render()
  local ok, err = pcall(function()
    -- Router guard: in original mode this entry must never stay open.
    -- onOpen hands off to the original panel, this catches any desync.
    local okm, modem = pcall(noctalia.getConfig, "panel_mode")
    if okm and modem == "original" then
      panel.close()
      return
    end
    computeLayout()
    local body = renderBody(renderGameList())
    local bodyWidget
    if loading or errorMsg ~= "" or #filtered == 0 then
      bodyWidget = ui.column({ flexGrow = 1, gap = 6, padding = 8 }, body)
    else
      bodyWidget = ui.scroll({ flexGrow = 1, gap = 8, paddingH = 4, paddingV = 2, revealKey = selRowKey() }, body)
    end
    panel.render(ui.column({ flexGrow = 1, gap = 0, align = "stretch" }, {
      ui.column({ gap = 8, paddingH = 8, paddingV = 8 }, {
        renderSearchBar(),
      }),
      ui.separator({ thickness = 1, color = "surface_container" }),
      bodyWidget,
    }))
  end)
  if not ok then
    noctalia.log("render error: " .. tostring(err))
  end
end

local scanGames
local queuedForce = false

local function buildBinary(force)
  if building then queuedForce = queuedForce or (force == true); return end
  building = true
  if #games == 0 then
    loading = true
    errorMsg = ""
    render()
  end
  local cmd = buildCommand()
  local ok = noctalia.runAsync(cmd, function(res)
    building = false
    if res.exitCode == 0 then
      markBuilt()
      loading = false
      local f = queuedForce or (force == true)
      queuedForce = false
      scanGames(f)
    else
      noctalia.log("build failed (cmd: " .. cmd .. "): " .. (res.stderr or "no stderr"))
      if #games == 0 then
        loading = false
        errorMsg = "Failed to build gamelauncher. Install gcc. (exit " .. (res.exitCode or "?") .. ")"
        render()
      end
    end
  end)
  if not ok then
    building = false
    if #games == 0 then
      loading = false
      errorMsg = "Failed to start build process"
      render()
    end
  end
end

function scanGames(force)
  if building then queuedForce = queuedForce or (force == true); return end
  if (loading or scanning) and not force then return end
  -- A manual rescan always runs, even mid-refresh: the scan takes
  -- milliseconds, so a second run is cheaper than dropping the press.
  if not binaryReady() then
    buildBinary(force)
    return
  end
  errorMsg = ""
  local hasList = #games > 0
  if hasList then
    -- List is already on screen: refresh quietly in the background.
    scanning = true
  else
    loading = true
    render()
  end
  local flags = ""
  if isRunnerEnabled("steam") then flags = flags .. " --steam" end
  if isRunnerEnabled("lutris") then flags = flags .. " --lutris" end
  if isRunnerEnabled("heroic") then flags = flags .. " --heroic" end
  if force then flags = flags .. " --force" end
  -- The scan takes milliseconds: run at normal priority so the button answers now.
  local ok = noctalia.runAsync(binary .. flags, function(res)
    local ok3, err3 = pcall(function()
      loading = false
      scanning = false
      if res.exitCode == 0 and res.stdout and #res.stdout > 0 then
        local parsed, err2 = noctalia.json.decode(res.stdout)
        if parsed and type(parsed) == "table" then
          if listSig(parsed) ~= listSig(games) then
            local keepId = nil
            if filtered[selectedIndex + 1] then keepId = filtered[selectedIndex + 1].id end
            games = parsed
            pcall(noctalia.state.set, "games", parsed)
            filterGames(searchText)
            local kept = false
            if keepId ~= nil then
              for i, g in ipairs(filtered) do
                if g.id == keepId then
                  selectedIndex = i - 1
                  kept = true
                  break
                end
              end
            end
            if not kept then selectLastPlayed() end
            fetchMissingCovers()
            render()
          else
            -- Same ids, but art may have landed since: retry missing covers.
            fetchMissingCovers()
            render()
          end
        elseif not hasList then
          errorMsg = "Failed to parse game list: " .. (err2 or "unknown error")
          noctalia.log("parse error on stdout: " .. res.stdout:sub(1, 200))
          games = {}
          filterGames(searchText)
          selectedIndex = 0
          render()
        else
          noctalia.log("background refresh: parse error, keeping cached list")
        end
      elseif not hasList then
        errorMsg = "Game scan failed (exit " .. (res.exitCode or "?") .. ")"
        if res.stderr and #res.stderr > 0 then
          errorMsg = errorMsg .. ": " .. res.stderr:sub(1, 200)
        end
        games = {}
        filterGames(searchText)
        selectedIndex = 0
        render()
      else
        noctalia.log("background refresh failed, keeping cached list")
      end
    end)
    if not ok3 then
      loading = false
      scanning = false
      noctalia.log("scan callback error: " .. tostring(err3))
      if not hasList then
        errorMsg = "Scan error: " .. tostring(err3)
        games = {}
        filtered = games
        selectedIndex = 0
        render()
      end
    end
  end)
  if not ok then
    loading = false
    scanning = false
    if not hasList then
      errorMsg = "Failed to start game scan"
      render()
    end
  end
end


local function outputLogicalHeight()
  local ok, outs = pcall(noctalia.outputs)
  if not (ok and type(outs) == "table" and #outs > 0) then return nil end
  local target = outs[1]
  local okf, focused = pcall(noctalia.focusedOutputName)
  if okf and focused then
    for _, o in ipairs(outs) do
      if type(o) == "table" and o.name == focused then
        target = o
        break
      end
    end
  end
  if type(target) ~= "table" or type(target.height) ~= "number" then return nil end
  local scale = (type(target.scale) == "number" and target.scale > 0) and target.scale or 1
  return target.height / scale
end

function computeLayout()
  COVER_W, COVER_H = 56, 80
  local h = outputLogicalHeight()
  if h then
    local covH = clampNum(math.floor((h - 190) / 8 - 14), 48, 160) + 4.5
    COVER_H = covH
    COVER_W = math.floor(covH * 0.7)
  end
end

function onOpen(context)
  -- Single-command routing: the keybind always toggles the sidebar panel.
  -- The host shows one panel at a time, so opening sidebar already
  -- closed :original when it was open. The flag tells whether this
  -- press must reopen it (was closed) or stay closed (was open).
  local ok, mode = pcall(noctalia.getConfig, "panel_mode")
  if ok and mode == "original" then
    if noctalia.state.get("o_open") == true then
      noctalia.state.set("o_open", false)
      panel.close()
      return
    end
    panel.close()
    noctalia.togglePanel("alexander/game-launcher:original")
    return
  end
  noctalia.state.set("o_open", false)
  if #games == 0 then loadCachedGames() end
  computeLayout()
  filterGames(searchText)
  selectLastPlayed()
  render()
  scanGames(false)
end

function onClose()
  panel.close()
end

function onRescan()
  -- Manual rescan retries covers immediately instead of waiting out the throttle.
  fetchAt = {}
  errorMsg = ""
  if #games == 0 and not loading then
    loading = true
    render()
  end
  scanGames(true)
end

function onCycleSort()
  sort.cycle()
  filterGames(searchText)
  selectLastPlayed()
  render()
end

function onSearch(value)
  searchText = value or ""
  filterGames(searchText)
  if searchText == "" then
    selectLastPlayed()
  else
    selectedIndex = 0
  end
  fetchMissingCovers()
  render()
end

function onKey(chord, pressed)
  if not pressed then return end
  if chord == "Up" then
    if #filtered > 0 then
      selectedIndex = selectedIndex - 1
      if selectedIndex < 0 then selectedIndex = #filtered - 1 end
      render()
    end
  elseif chord == "Down" then
    if #filtered > 0 then
      selectedIndex = selectedIndex + 1
      if selectedIndex >= #filtered then selectedIndex = 0 end
      render()
    end
  elseif chord == "Return" then
    launchSelected()
  end
end

function onSubmitSearch()
  launchSelected()
end
