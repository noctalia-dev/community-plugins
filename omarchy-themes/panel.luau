--!nonstrict
-- Theme browser: a grid of Omarchy themes. Click a card to apply it.

local themes = require("./lib/themes.luau")
local community = require("./lib/community.luau")

local COLUMNS = 3
local CARD_W, CARD_H = 288, 162
local THUMB_JOBS = 4

local list = {}
local query = ""
local filterIndex = 0 -- 0 all, 1 dark, 2 light, 3 starred
local FILTERS = { "All themes", "Dark", "Light", "Starred" }
local starred = {} -- theme id -> true
local status = nil -- { text, error }
local busy = false
local activeId = nil
local thumbs = {} -- theme id -> image path
local thumbQueue = {}
local thumbRunning = 0
local installKey = 0

-- Wallpaper view: the backgrounds of one theme.
local wallTheme = nil
local wallList = {}
local wallThumbs = {} -- background path -> thumbnail path
local wallLoading = false
local openWallsAfterScan = false

-- "installed" or "community" (the themes.omarchy.org catalog).
local tab = "installed"
local market = nil -- catalog items, once loaded
local marketLoading = false
local marketError = nil
local cQuery = ""
local cMode = 0 -- 0 all, 1 dark, 2 light
local cHue = "" -- "" for any color
local cSort = 0 -- index into community.SORT_KEYS, 0-based
local cAnimated = false -- only themes with videos, intros or loops
local preview = nil -- community item whose wallpapers are being previewed
local previewThumbs = {} -- file -> path, false (failed) or "pending"
local PAGE = 24
local cShown = PAGE
local marketThumbs = {} -- slug -> path, false (none), or "pending"
local installing = nil -- slug being installed

local function setStatus(text, isError)
  status = if text then { text = text, error = isError == true } else nil
end

-- Thumbnails finish in bursts. Render once per burst, in a callback of its
-- own: a full render per thumbnail can run three callbacks over the CPU
-- budget in a row, and Noctalia then disables the panel until a reload.
local renderQueued = false
local function renderSoon()
  if renderQueued then return end
  renderQueued = true
  themes.defer(function()
    renderQueued = false
    render()
  end)
end

-- Thumbnail jobs, a few at a time. Each job is function(done).
local function pumpThumbs()
  while thumbRunning < THUMB_JOBS and #thumbQueue > 0 do
    local job = table.remove(thumbQueue, 1)
    thumbRunning += 1
    job(function()
      thumbRunning -= 1
      renderSoon()
      pumpThumbs()
    end)
  end
end

local scanning = false
local function rescan()
  scanning = true
  themes.scanAllAsync(function(l)
    scanning = false
    list = l
    afterScan()
    render()
    if openWallsAfterScan then
      openWallsAfterScan = false
      -- In its own callback: the scan above already used much of this one.
      themes.defer(function()
        local t = findById(activeId or "")
        if t then openWallpapers(t) end
      end)
    end
  end)
end

function afterScan()
  activeId = themes.activeId(list)
  thumbQueue = {}
  for _, t in ipairs(list) do
    -- The panel runtime outlives a close, so thumbs found earlier are kept.
    local fresh = thumbs[t.id] or themes.thumbIfFresh(t)
    if fresh then
      thumbs[t.id] = fresh
    elseif t.preview and thumbs[t.id] == nil then
      table.insert(thumbQueue, function(done)
        themes.makeThumb(t, function(ok)
          thumbs[t.id] = if ok then themes.thumbPath(t) else t.preview
          done()
        end)
      end)
    end
  end
  pumpThumbs()
end

local function visible()
  local out = {}
  for _, t in ipairs(list) do
    local modeOk = filterIndex == 0 or (filterIndex == 1 and t.mode == "dark") or (filterIndex == 2 and t.mode == "light")
      or (filterIndex == 3 and starred[t.id] == true)
    local textOk = query == "" or noctalia.fuzzyScore(query, t.title .. " " .. t.source) ~= nil
    if modeOk and textOk then table.insert(out, t) end
  end
  return out
end

function findById(id)
  for _, t in ipairs(list) do
    if t.id == id then return t end
  end
  return nil
end

---------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------

local function applyTheme(theme)
  if busy then return end
  busy = true
  setStatus("Applying " .. theme.title .. "…")
  render()
  local function finish(ok, msg)
    busy = false
    if ok then
      activeId = theme.id
      setStatus(theme.title .. " applied")
      noctalia.osd.show("palette", theme.title)
    else
      setStatus(msg, true)
    end
    render()
  end
  -- Convert and apply in a callback of its own: on a cold start, the click
  -- handler's render plus the palette conversion can exceed the CPU budget.
  -- If it fails anyway, don't stay busy (that would ignore every later click).
  themes.defer(function()
    local ok, err = pcall(themes.apply, theme, finish)
    if not ok then finish(false, "Couldn't apply " .. theme.title .. ": " .. tostring(err)) end
  end)
end

local function downloadBuiltin()
  if busy then return end
  busy = true
  setStatus(if themes.builtinThemesPresent()
    then "Finishing the download of Omarchy's wallpapers, intros and loops…"
    else "Downloading Omarchy's themes (about 12 MB)…")
  render()
  themes.downloadBuiltin(function(ok, err)
    busy = false
    if ok then
      setStatus(nil)
      rescan()
    else
      setStatus("Download failed: " .. tostring(err), true)
    end
    render()
  end)
end

local function updateAll()
  if busy then return end
  busy = true
  setStatus("Updating themes…")
  render()
  themes.updateAll(function(ok, failed, count)
    busy = false
    thumbs = {}
    rescan()
    if ok then
      setStatus(`Updated {count} theme source{if count == 1 then "" else "s"}`)
    else
      setStatus(if count == 0 then failed else "Some updates failed: " .. failed, true)
    end
    render()
  end)
end

local pendingUrl = ""

local function install()
  if busy or pendingUrl == "" then return end
  busy = true
  setStatus("Installing " .. pendingUrl .. "…")
  render()
  themes.installCommunity(pendingUrl, function(ok, result)
    busy = false
    if ok then
      pendingUrl = ""
      installKey += 1
      rescan()
      setStatus("Installed " .. themes.titleize(result) .. ". Click it to apply.")
    else
      setStatus(tostring(result), true)
    end
    render()
  end)
end

local function removeTheme(theme)
  if busy then return end
  busy = true
  themes.removeCommunity(theme, function()
    busy = false
    thumbs[theme.id] = nil
    rescan()
    setStatus("Removed " .. theme.title)
    render()
  end)
end

-- "01-united-in-severance" -> "United In Severance"; "aetheria-1-4k@" ->
-- "Aetheria 1": drops leading order numbers and resolution tags.
local labelCache = {}

function wallLabel(name)
  local cached = labelCache[name]
  if cached then return cached end
  local n = name:gsub("^%d+[%-_]", "")
  n = n:gsub("@%d*x?$", "")
  n = n:gsub("[%-_ ]+%d*[kK]$", "")
  n = n:gsub("[%-_ ]+%d%d%d%d?[pP]$", "")
  if n == "" then n = name end
  labelCache[name] = themes.titleize(n)
  return labelCache[name]
end

function openWallpapers(theme)
  wallTheme = theme
  wallList = {}
  wallLoading = true
  setStatus(nil)
  render()
  -- Built-in themes fetch their backgrounds (and intros/loops) on first use.
  themes.ensureMedia(theme, themes.animations() ~= "off", function()
    if wallTheme ~= theme then return end
    wallLoading = false
    wallList = themes.backgrounds(theme)
    for _, entry in ipairs(wallList) do
      local fresh = themes.bgThumbIfFresh(theme, entry)
      if fresh then
        wallThumbs[entry.path] = fresh
      elseif wallThumbs[entry.path] == nil then
        table.insert(thumbQueue, 1, function(done)
          themes.makeBgThumb(theme, entry, function(ok)
            wallThumbs[entry.path] = if ok then themes.bgThumbPath(theme, entry) else false
            done()
          end)
        end)
      end
    end
    pumpThumbs()
    render()
  end)
end

local function closeWallpapers()
  wallTheme = nil
  wallList = {}
  setStatus(nil)
  render()
end

local function pickWallpaper(theme, entry)
  if busy then return end
  busy = true
  local label = wallLabel(entry.name)
  setStatus("Setting " .. label .. "…")
  render()
  local function done(ok, msg)
    busy = false
    if ok then
      activeId = theme.id
      setStatus(label .. (if entry.intro and themes.animations() ~= "off" then " (playing intro)" else ""))
    else
      setStatus(msg, true)
    end
    render()
  end
  -- In its own callback, and never left busy (see applyTheme).
  themes.defer(function()
    local ok, err = pcall(function()
      if theme.id == activeId then
        themes.setBackground(theme, entry.name, done)
      else
        themes.apply(theme, done, entry.name)
      end
    end)
    if not ok then done(false, "Couldn't set " .. label .. ": " .. tostring(err)) end
  end)
end

---------------------------------------------------------------------------
-- Rendering
---------------------------------------------------------------------------

---------------------------------------------------------------------------
-- Community tab
---------------------------------------------------------------------------

local marketAttempt = 0

local function loadMarket()
  if market or marketLoading then return end
  marketLoading = true
  marketError = nil
  marketAttempt += 1
  local attempt = marketAttempt
  local function finish(items, err)
    if attempt ~= marketAttempt or not marketLoading then return end
    marketLoading = false
    market = items
    marketError = if items then nil else (err or "Couldn't load themes.omarchy.org")
    render()
  end
  community.load(finish)
  -- If loading dies partway (network stall, a script error), don't leave
  -- the tab on "Loading" forever: give up after a minute and offer a retry.
  noctalia.runStream("sleep 60; echo timeout", function(line)
    if line == "timeout" then
      finish(nil, "Loading themes.omarchy.org took too long")
      marketAttempt += 1
    end
  end)
end

local function marketResults()
  local mode = if cMode == 1 then "dark" elseif cMode == 2 then "light" else "all"
  return community.query(market or {}, cQuery, mode, cHue, community.SORT_KEYS[cSort + 1], cAnimated)
end

local function resetPage()
  cShown = PAGE
end

local function queueMarketThumbs(items)
  local added = false
  for i = 1, math.min(#items, cShown) do
    local it = items[i]
    if marketThumbs[it.slug] == nil then
      local have = community.thumbIfPresent(it)
      if have then
        marketThumbs[it.slug] = have
      else
        marketThumbs[it.slug] = "pending"
        added = true
        table.insert(thumbQueue, function(done)
          community.fetchThumb(it, function(ok)
            marketThumbs[it.slug] = if ok then community.thumbPath(it) else false
            done()
          end)
        end)
      end
    end
  end
  if added then
    -- Defer, so a thumbnail that finishes at once doesn't re-render inside this render.
    themes.defer(function() pumpThumbs() end)
  end
end

local function installedTheme(item)
  return findById("community:" .. item.slug)
end

local function installMarket(item)
  if busy then return end
  busy = true
  installing = item.slug
  local size = if item.bytes > 0 then " (" .. community.sizeText(item.bytes) .. " with wallpapers)" else ""
  setStatus("Installing " .. item.name .. size .. "…")
  render()
  themes.installCommunity(item.slug, function(ok, result)
    busy = false
    installing = nil
    if ok then
      setStatus("Installed " .. item.name .. ". Click it to apply.")
      rescan()
    else
      setStatus(tostring(result), true)
    end
    render()
  end)
end

local function swatchStrip(theme)
  local boxes = {}
  for i, hex in ipairs(theme.swatches) do
    table.insert(boxes, ui.box({ key = "sw" .. i, fill = hex, height = 10, flexGrow = 1, radius = 3 }))
  end
  return ui.row({ gap = 3 }, boxes)
end

local function cardImage(theme)
  local path = thumbs[theme.id]
  if path then
    return ui.image({ path = path, width = CARD_W, height = CARD_H, fit = "cover", radius = 10 })
  end
  -- No preview yet (or none at all): a stand-in drawn from the theme itself.
  local c = theme.colors
  return ui.column({
    width = CARD_W, height = CARD_H, radius = 10, fill = theme.swatches[1],
    padding = 14, gap = 6, justify = "center",
  }, {
    ui.label({ text = theme.title, fontSize = 18, fontWeight = "bold", color = theme.swatches[2] }),
    ui.label({ text = "The quick brown fox", fontSize = 12, color = theme.swatches[9] }),
    ui.row({ gap = 4 }, {
      ui.box({ fill = theme.swatches[3], width = 18, height = 18, radius = 9 }),
      ui.box({ fill = theme.swatches[4], width = 18, height = 18, radius = 9 }),
      ui.box({ fill = theme.swatches[5], width = 18, height = 18, radius = 9 }),
      ui.box({ fill = theme.swatches[6], width = 18, height = 18, radius = 9 }),
      ui.box({ fill = theme.swatches[7], width = 18, height = 18, radius = 9 }),
      ui.box({ fill = theme.swatches[8], width = 18, height = 18, radius = 9 }),
    }),
  })
end

local function card(theme)
  local active = theme.id == activeId
  local footer = {
    ui.glyph({ name = if theme.mode == "light" then "sun" else "moon", size = 14, color = "on_surface_variant" }),
    ui.label({ text = theme.title, fontWeight = if active then "bold" else "normal", maxLines = 1, flexGrow = 1 }),
  }
  if theme.source ~= "omarchy" then
    table.insert(footer, ui.label({ text = theme.source, fontSize = 11, color = "on_surface_variant" }))
  end
  local isStarred = starred[theme.id] == true
  table.insert(footer, ui.button({
    glyph = if isStarred then "star-filled" else "star", variant = "ghost", controlSize = "sm",
    tooltip = if isStarred then "Unstar (leave the starred rotation)" else "Star (add to the starred rotation)",
    onClick = function()
      themes.setStarred(theme.id, not isStarred)
      starred[theme.id] = if isStarred then nil else true
      render()
    end,
  }))
  table.insert(footer, ui.button({
    glyph = "photo", variant = "ghost", controlSize = "sm", tooltip = "Wallpapers",
    onClick = function() openWallpapers(theme) end,
  }))
  if theme.source == "community" then
    table.insert(footer, ui.button({
      glyph = "trash", variant = "ghost", controlSize = "sm", tooltip = "Remove this theme",
      onClick = function() removeTheme(theme) end,
    }))
  end

  return ui.column({
    key = theme.id,
    gap = 6,
    padding = 6,
    radius = 14,
    width = CARD_W + 12,
    fill = if active then "primary/0.18" else "surface_container",
    border = if active then "primary" else "outline_variant/0.4",
    borderWidth = if active then 2 else 1,
    tooltip = theme.paletteName,
  }, {
    ui.column({ onClick = function() applyTheme(theme) end }, { cardImage(theme) }),
    swatchStrip(theme),
    ui.row({ gap = 6, align = "center", paddingH = 2 }, footer),
  })
end

local function grid(items)
  local rows = {}
  local row = {}
  for i, t in ipairs(items) do
    table.insert(row, card(t))
    if #row == COLUMNS or i == #items then
      while #row < COLUMNS do
        table.insert(row, ui.box({ width = CARD_W + 12, height = 1 }))
      end
      table.insert(rows, ui.row({ key = "row" .. #rows, gap = 12, justify = "start" }, row))
      row = {}
    end
  end
  return rows
end

local function wallTile(theme, entry, current)
  local thumb = wallThumbs[entry.path]
  local isVideo = themes.isVideo(entry.path)
  local image
  if thumb then
    image = ui.image({ path = thumb, width = CARD_W, height = CARD_H, fit = "cover", radius = 10 })
  elseif thumb == false and not isVideo then
    -- No thumbnail could be made (no tool installed): show the still itself.
    image = ui.image({ path = entry.path, width = CARD_W, height = CARD_H, fit = "cover", radius = 10 })
  else
    image = ui.column({
      width = CARD_W, height = CARD_H, radius = 10, fill = theme.swatches[1], align = "center", justify = "center",
    }, {
      ui.glyph({ name = if isVideo then "movie" else "photo", size = 32, color = theme.swatches[2] }),
    })
  end
  local badges = {
    ui.label({ text = wallLabel(entry.name), maxLines = 1, flexGrow = 1,
      fontWeight = if current then "bold" else "normal" }),
  }
  if isVideo then
    table.insert(badges, ui.row({ tooltip = "Video wallpaper" }, { ui.glyph({ name = "movie", size = 14, color = "on_surface_variant" }) }))
  end
  if entry.intro then
    table.insert(badges, ui.row({ tooltip = "Plays an intro when shown" }, { ui.glyph({ name = "player-play", size = 14, color = "on_surface_variant" }) }))
  end
  if entry.loop then
    table.insert(badges, ui.row({ tooltip = "Has a live loop" }, { ui.glyph({ name = "repeat", size = 14, color = "on_surface_variant" }) }))
  end
  return ui.column({
    key = entry.path,
    gap = 6,
    padding = 6,
    radius = 14,
    width = CARD_W + 12,
    fill = if current then "primary/0.18" else "surface_container",
    border = if current then "primary" else "outline_variant/0.4",
    borderWidth = if current then 2 else 1,
  }, {
    ui.column({ onClick = function() pickWallpaper(theme, entry) end }, { image }),
    ui.row({ gap = 6, align = "center", paddingH = 2 }, badges),
  })
end

local function wallpaperView()
  local theme = wallTheme
  local currentName = if theme.id == activeId then themes.currentBackground(theme) else nil
  local hasIntro, hasLoop = false, false
  for _, e in ipairs(wallList) do
    hasIntro = hasIntro or e.intro ~= nil
    hasLoop = hasLoop or e.loop ~= nil or themes.isVideo(e.path)
  end
  local top = ui.row({ gap = 8, align = "center" }, {
    ui.button({ glyph = "arrow-left", text = "Themes", variant = "ghost", controlSize = "sm", onClick = closeWallpapers }),
    ui.label({ text = theme.title .. " wallpapers", fontSize = 15, fontWeight = "bold", flexGrow = 1 }),
    ui.label({ text = if wallLoading then "" else `{#wallList}`, color = "on_surface_variant" }),
  })
  local note = nil
  if theme.id ~= activeId then
    note = "Picking one also applies " .. theme.title .. "."
  elseif (hasIntro or hasLoop) and themes.animations() == "off" then
    note = if noctalia.getConfig("animations") == "off"
      then "Intros and loops are turned off in this plugin's settings."
      else "Install mpvpaper to play intros and loops."
  end
  local body
  if wallLoading then
    body = ui.column({ flexGrow = 1, align = "center", justify = "center" }, {
      ui.label({ text = "Fetching " .. theme.title .. "'s wallpapers…", color = "on_surface_variant" }),
    })
  elseif #wallList == 0 then
    body = ui.column({ flexGrow = 1, align = "center", justify = "center" }, {
      ui.label({ text = theme.title .. " has no wallpapers. Applying it fills the background with its color.", color = "on_surface_variant" }),
    })
  else
    local rows, row = {}, {}
    for i, e in ipairs(wallList) do
      table.insert(row, wallTile(theme, e, e.name == currentName))
      if #row == COLUMNS or i == #wallList then
        while #row < COLUMNS do
          table.insert(row, ui.box({ width = CARD_W + 12, height = 1 }))
        end
        table.insert(rows, ui.row({ key = "wrow" .. #rows, gap = 12 }, row))
        row = {}
      end
    end
    body = ui.scroll({ flexGrow = 1, gap = 12 }, rows)
  end
  local children = { top }
  if note then table.insert(children, ui.label({ text = note, color = "on_surface_variant" })) end
  return children, body
end

local function openPreview(item)
  preview = item
  previewThumbs = {}
  setStatus(nil)
  -- Keep only this theme's previews on disk.
  community.prunePreviews(item)
  local jobs = {}
  for _, file in ipairs(item.stills) do table.insert(jobs, { file = file, fetch = community.fetchPreview }) end
  if community.canPreviewVideo() then
    for _, file in ipairs(item.videoFiles) do table.insert(jobs, { file = file, fetch = community.fetchVideoFrame }) end
  end
  for _, job in ipairs(jobs) do
    local have = community.previewPath(item, job.file)
    previewThumbs[job.file] = if noctalia.fileExists(have) then have else "pending"
  end
  -- Last first, each to the front of the shared queue: previews jump ahead of
  -- card thumbnails and still load in order.
  for i = #jobs, 1, -1 do
    local job = jobs[i]
    if previewThumbs[job.file] == "pending" then
      table.insert(thumbQueue, 1, function(done)
        if preview ~= item then
          done() -- closed before its turn: skip the download
          return
        end
        job.fetch(item, job.file, function(path)
          if preview == item then previewThumbs[job.file] = path or false end
          done()
        end)
      end)
    end
  end
  render()
  themes.defer(function() pumpThumbs() end)
end

local function closePreview()
  preview = nil
  previewThumbs = {}
  render()
end

local function marketCard(item)
  local installed = installedTheme(item)
  local active = installed ~= nil and installed.id == activeId
  local thumb = marketThumbs[item.slug]
  local image
  if type(thumb) == "string" and thumb ~= "pending" then
    image = ui.image({ path = thumb, width = CARD_W, height = CARD_H, fit = "cover", radius = 10 })
  else
    image = ui.column({
      width = CARD_W, height = CARD_H, radius = 10, fill = item.placeholder, padding = 14, justify = "center",
    }, {
      ui.label({ text = item.name, fontSize = 18, fontWeight = "bold", color = item.swatches[2] }),
    })
  end
  local footer = {
    ui.glyph({ name = if item.mode == "light" then "sun" else "moon", size = 14, color = "on_surface_variant" }),
    ui.column({ flexGrow = 1, gap = 0 }, {
      ui.label({ text = item.name, fontWeight = if active then "bold" else "normal", maxLines = 1 }),
      ui.label({ text = if item.author ~= "" then "by " .. item.author else " ", fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    }),
  }
  if item.animated then
    table.insert(footer, ui.row({ tooltip = "Has animated wallpapers" }, { ui.glyph({ name = "movie", size = 14, color = "on_surface_variant" }) }))
  end
  table.insert(footer, ui.row({ gap = 2, align = "center", tooltip = "GitHub stars" }, {
    ui.glyph({ name = "star", size = 13, color = "on_surface_variant" }),
    ui.label({ text = tostring(item.stars), fontSize = 12, color = "on_surface_variant" }),
  }))
  if community.canPreview(item) then
    table.insert(footer, ui.button({
      glyph = "photo", variant = "ghost", controlSize = "sm", tooltip = "Preview wallpapers",
      onClick = function() openPreview(item) end,
    }))
  end
  table.insert(footer, ui.button({
    glyph = "external-link", variant = "ghost", controlSize = "sm", tooltip = "Open on themes.omarchy.org",
    onClick = function() community.openPage(item) end,
  }))
  if installed then
    table.insert(footer, ui.button({
      glyph = "check", text = if active then "Active" else "Apply", variant = "ghost", controlSize = "sm",
      enabled = not busy and not active, onClick = function() applyTheme(installed) end,
    }))
  else
    local size = if item.bytes > 0 then " (" .. community.sizeText(item.bytes) .. ")" else ""
    table.insert(footer, ui.button({
      glyph = "download", text = if installing == item.slug then "…" else "Install", controlSize = "sm",
      tooltip = "Download " .. item.name .. size, enabled = not busy, onClick = function() installMarket(item) end,
    }))
  end
  local tip = item.description
  if item.wallpapers > 0 then
    tip = tip .. (if tip ~= "" then "\n" else "") .. item.wallpapers .. " wallpapers"
  end
  return ui.column({
    key = "m:" .. item.slug,
    gap = 6,
    padding = 6,
    radius = 14,
    width = CARD_W + 12,
    fill = if active then "primary/0.18" else "surface_container",
    border = if active then "primary" elseif item.featured then "tertiary/0.6" else "outline_variant/0.4",
    borderWidth = if active then 2 else 1,
    tooltip = if tip ~= "" then tip else nil,
  }, {
    ui.column(if installed then { onClick = function() applyTheme(installed) end } else {}, { image }),
    swatchStrip({ swatches = item.swatches }),
    ui.row({ gap = 6, align = "center", paddingH = 2 }, footer),
  })
end

local function hueChips()
  local chips = {
    ui.button({
      text = "Any color", controlSize = "sm", variant = if cHue == "" then "primary" else "ghost",
      onClick = function()
        cHue = ""
        resetPage()
        render()
      end,
    }),
  }
  for _, hue in ipairs(community.HUES) do
    local on = cHue == hue
    table.insert(chips, ui.row({ key = "hue-" .. hue, tooltip = hue:sub(1, 1):upper() .. hue:sub(2) }, {
      ui.box({
        width = if on then 30 else 22, height = if on then 30 else 22, radius = if on then 15 else 11,
        fill = community.HUE_SWATCH[hue],
        border = if on then "primary" else "outline_variant/0.5", borderWidth = if on then 3 else 1,
        onClick = function()
          cHue = if on then "" else hue
          resetPage()
          render()
        end,
      }),
    }))
  end
  table.insert(chips, ui.box({ width = 8, height = 1 }))
  table.insert(chips, ui.button({
    text = "Animated", glyph = "movie", controlSize = "sm", variant = if cAnimated then "primary" else "ghost",
    tooltip = "Only themes with video wallpapers, intros or loops",
    onClick = function()
      cAnimated = not cAnimated
      resetPage()
      render()
    end,
  }))
  return ui.row({ gap = 6, align = "center" }, chips)
end

local function communityView()
  local controls = {
    ui.row({ gap = 8, align = "center" }, {
      ui.input({
        key = "csearch", placeholder = "Search name, author or tag", value = cQuery, flexGrow = 1,
        controlSize = "sm", focus = true,
        onChange = function(v)
          cQuery = v
          resetPage()
          render()
        end,
      }),
      ui.select({
        options = { "Dark and light", "Dark", "Light" }, selectedIndex = cMode, width = 150, controlSize = "sm",
        onChange = function(v)
          cMode = tonumber(v) or 0
          resetPage()
          render()
        end,
      }),
      ui.select({
        options = community.SORT_LABELS, selectedIndex = cSort, width = 170, controlSize = "sm",
        onChange = function(v)
          cSort = tonumber(v) or 0
          resetPage()
          render()
        end,
      }),
    }),
    hueChips(),
  }
  local body
  if marketLoading or (not market and not marketError) then
    body = ui.column({ flexGrow = 1, align = "center", justify = "center" }, {
      ui.label({ text = "Loading themes.omarchy.org…", color = "on_surface_variant" }),
    })
    return controls, body, nil
  elseif not market then
    body = ui.column({ flexGrow = 1, gap = 10, align = "center", justify = "center" }, {
      ui.label({ text = marketError, color = "error" }),
      ui.button({ text = "Try again", glyph = "refresh", controlSize = "sm", onClick = function()
        marketError = nil
        loadMarket()
        render()
      end }),
    })
    return controls, body, nil
  end
  local results = marketResults()
  queueMarketThumbs(results)
  if #results == 0 then
    body = ui.column({ flexGrow = 1, align = "center", justify = "center" }, {
      ui.label({ text = "No community themes match.", color = "on_surface_variant" }),
    })
  else
    local rows, row = {}, {}
    local n = math.min(#results, cShown)
    for i = 1, n do
      table.insert(row, marketCard(results[i]))
      if #row == COLUMNS or i == n then
        while #row < COLUMNS do
          table.insert(row, ui.box({ width = CARD_W + 12, height = 1 }))
        end
        table.insert(rows, ui.row({ key = "mrow" .. #rows, gap = 12 }, row))
        row = {}
      end
    end
    if n < #results then
      table.insert(rows, ui.row({ key = "more", justify = "center" }, {
        ui.button({
          text = `Show more ({#results - n} left)`, glyph = "chevron-down", controlSize = "sm", variant = "ghost",
          onClick = function()
            cShown += PAGE
            render()
          end,
        }),
      }))
    end
    body = ui.scroll({ flexGrow = 1, gap = 12 }, rows)
  end
  return controls, body, `{#results} of {#market}`
end

local function previewView()
  local item = preview
  local installed = installedTheme(item)
  local active = installed ~= nil and installed.id == activeId
  local action
  if installed then
    action = ui.button({
      glyph = "check", text = if active then "Active" else "Apply", controlSize = "sm",
      enabled = not busy and not active, onClick = function() applyTheme(installed) end,
    })
  else
    local size = if item.bytes > 0 then " (" .. community.sizeText(item.bytes) .. ")" else ""
    action = ui.button({
      glyph = "download", text = if installing == item.slug then "Installing…" else "Install" .. size,
      controlSize = "sm", variant = "primary", enabled = not busy, onClick = function() installMarket(item) end,
    })
  end
  local done, total = 0, 0
  for _, t in pairs(previewThumbs) do
    total += 1
    if t ~= "pending" then done += 1 end
  end
  local top = ui.row({ gap = 8, align = "center" }, {
    ui.button({ glyph = "arrow-left", text = "Community", variant = "ghost", controlSize = "sm", onClick = closePreview }),
    ui.label({ text = item.name .. " wallpapers", fontSize = 15, fontWeight = "bold", flexGrow = 1, maxLines = 1 }),
    ui.label({
      text = if done < total then `Fetching {done}/{total}` else `{#item.stills + #item.videoFiles}`,
      color = "on_surface_variant",
    }),
    action,
  })
  local note = "Previews from the theme's GitHub repo."
  if item.animated then
    note ..= if community.canPreviewVideo()
      then " Badges mark wallpapers with an intro, a live loop or video; videos show their first frame."
      else " Badges mark wallpapers with an intro, a live loop or video. Install ffmpeg to see video frames."
  end

  local tiles = {}
  for _, file in ipairs(item.stills) do table.insert(tiles, { file = file }) end
  for _, file in ipairs(item.videoFiles) do table.insert(tiles, { file = file, video = true }) end
  local function badge(glyph, tip)
    return ui.row({ tooltip = tip }, { ui.glyph({ name = glyph, size = 14, color = "on_surface_variant" }) })
  end

  local rows, row = {}, {}
  for i, tile in ipairs(tiles) do
    local file = tile.file
    local thumb = previewThumbs[file]
    local image
    if type(thumb) == "string" and thumb ~= "pending" then
      image = ui.image({ path = thumb, width = CARD_W, height = CARD_H, fit = "cover", radius = 10 })
    else
      image = ui.column({
        width = CARD_W, height = CARD_H, radius = 10, fill = item.swatches[1], align = "center", justify = "center",
      }, {
        if thumb == false
          then ui.label({ text = "Couldn't load", color = item.swatches[2] })
          else ui.glyph({ name = if tile.video then "movie" else "photo", size = 32, color = item.swatches[2] }),
      })
    end
    local footer = { ui.label({ text = wallLabel(file), maxLines = 1, flexGrow = 1 }) }
    if tile.video then
      table.insert(footer, badge("movie", "Video wallpaper"))
    else
      local intro, loop = community.stillExtras(item, file)
      if intro then table.insert(footer, badge("player-play", "Plays an intro when shown")) end
      if loop then table.insert(footer, badge("repeat", "Has a live loop")) end
    end
    table.insert(row, ui.column({
      key = "p:" .. file, gap = 6, padding = 6, radius = 14, width = CARD_W + 12,
      fill = "surface_container", border = "outline_variant/0.4", borderWidth = 1,
    }, {
      image,
      ui.row({ gap = 6, align = "center", paddingH = 2 }, footer),
    }))
    if #row == COLUMNS or i == #tiles then
      while #row < COLUMNS do
        table.insert(row, ui.box({ width = CARD_W + 12, height = 1 }))
      end
      table.insert(rows, ui.row({ key = "prow" .. #rows, gap = 12 }, row))
      row = {}
    end
  end
  return { top, ui.label({ text = note, color = "on_surface_variant", maxLines = 2 }) }, ui.scroll({ flexGrow = 1, gap = 12 }, rows)
end

local function tabButtons()
  local function tabButton(id, text, glyph)
    return ui.button({
      text = text, glyph = glyph, controlSize = "sm", variant = if tab == id then "primary" else "ghost",
      onClick = function()
        if tab == id then return end
        tab = id
        setStatus(nil)
        if id == "community" then loadMarket() end
        render()
      end,
    })
  end
  return ui.row({ gap = 4 }, {
    tabButton("installed", "Installed", "palette"),
    tabButton("community", "Community", "world"),
  })
end

function render()
  if preview and tab == "community" then
    local header = ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "palette", size = 20, color = "primary" }),
      ui.label({ text = "Omarchy Themes", fontSize = 17, fontWeight = "bold", flexGrow = 1 }),
      ui.button({ glyph = "x", variant = "ghost", tooltip = "Close", onClick = function() panel.close() end }),
    })
    local children, body = previewView()
    table.insert(children, 1, header)
    if status then
      table.insert(children, ui.label({ text = status.text, color = if status.error then "error" else "on_surface_variant", maxLines = 2 }))
    end
    table.insert(children, body)
    panel.render(ui.column({ gap = 10, flexGrow = 1 }, children))
    return
  end
  if wallTheme then
    local header = ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "palette", size = 20, color = "primary" }),
      ui.label({ text = "Omarchy Themes", fontSize = 17, fontWeight = "bold", flexGrow = 1 }),
      ui.button({ glyph = "x", variant = "ghost", tooltip = "Close", onClick = function() panel.close() end }),
    })
    local children, body = wallpaperView()
    table.insert(children, 1, header)
    if status then
      table.insert(children, ui.label({ text = status.text, color = if status.error then "error" else "on_surface_variant", maxLines = 2 }))
    end
    table.insert(children, body)
    panel.render(ui.column({ gap = 10, flexGrow = 1 }, children))
    return
  end
  if tab == "community" then
    local controls, cbody, count = communityView()
    local header = ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "palette", size = 20, color = "primary" }),
      ui.label({ text = "Omarchy Themes", fontSize = 17, fontWeight = "bold" }),
      tabButtons(),
      ui.label({ text = count or "", color = "on_surface_variant", flexGrow = 1 }),
      ui.button({
        glyph = "external-link", variant = "ghost", tooltip = "Open themes.omarchy.org",
        onClick = function()
          themes.openMarketplace()
          panel.close()
        end,
      }),
      ui.button({ glyph = "x", variant = "ghost", tooltip = "Close", onClick = function() panel.close() end }),
    })
    local pasteRow = ui.row({ gap = 8, align = "center" }, {
      ui.input({
        key = "install" .. installKey, placeholder = "Or install from a link: themes.omarchy.org page, theme name, or GitHub URL",
        flexGrow = 1, controlSize = "sm",
        onChange = function(v) pendingUrl = noctalia.string.trim(v) end,
        onSubmit = function(v)
          pendingUrl = noctalia.string.trim(v)
          install()
        end,
      }),
      ui.button({ text = "Install", glyph = "download", controlSize = "sm", enabled = not busy, onClick = install }),
    })
    local children = { header }
    for _, c in ipairs(controls) do table.insert(children, c) end
    if status then
      table.insert(children, ui.label({ text = status.text, color = if status.error then "error" else "on_surface_variant", maxLines = 2 }))
    end
    table.insert(children, cbody)
    table.insert(children, pasteRow)
    panel.render(ui.column({ gap = 10, flexGrow = 1 }, children))
    return
  end


  -- Only the Installed tab needs its grid; building it on the Community tab
  -- doubled every render there.
  local items = visible()
  local body
  if scanning and #list == 0 then
    body = ui.column({ flexGrow = 1, align = "center", justify = "center" }, {
      ui.label({ text = "Reading themes…", color = "on_surface_variant" }),
    })
  elseif not themes.builtinInstalled() and #list == 0 then
    body = ui.column({ flexGrow = 1, gap = 12, align = "center", justify = "center" }, {
      ui.glyph({ name = "palette", size = 48, color = "primary" }),
      ui.label({ text = "Omarchy's themes aren't downloaded yet.", fontSize = 15 }),
      ui.label({
        text = "This fetches the colors and previews of Omarchy's built-in themes from GitHub (about 12 MB). "
          .. "Wallpapers are fetched when you apply a theme.",
        color = "on_surface_variant", maxWidth = 520, textAlign = "center",
      }),
      ui.button({ text = "Download themes", glyph = "download", variant = "primary", enabled = not busy, onClick = downloadBuiltin }),
    })
  elseif #items == 0 then
    body = ui.column({ flexGrow = 1, align = "center", justify = "center" }, {
      ui.label({ text = "No themes match.", color = "on_surface_variant" }),
    })
  else
    body = ui.scroll({ flexGrow = 1, gap = 12, revealKey = activeId }, grid(items))
  end

  local header = ui.row({ gap = 8, align = "center" }, {
    ui.glyph({ name = "palette", size = 20, color = "primary" }),
    ui.label({ text = "Omarchy Themes", fontSize = 17, fontWeight = "bold" }),
    tabButtons(),
    ui.label({ text = `{#list}`, color = "on_surface_variant", flexGrow = 1 }),
    ui.button({
      glyph = "arrows-shuffle", variant = "ghost", enabled = not busy and #list > 1,
      tooltip = if noctalia.getConfig("theme_rotation") == "starred"
        then "Switch to another starred theme"
        else "Switch to another theme",
      -- The video service owns rotation (it also runs the timer), so ask it,
      -- exactly as a keybind would.
      onClick = function()
        noctalia.runAsync({ "noctalia", "msg", "plugin", "iwasironman/omarchy-themes:video", "all", "rotate", "theme" })
      end,
    }),
    ui.button({ glyph = "settings", variant = "ghost", tooltip = "Settings", onClick = function() noctalia.openSettings() end }),
    ui.button({
      glyph = "refresh", variant = "ghost", tooltip = "Update all themes from git",
      enabled = not busy and (themes.builtinThemesPresent() or #list > 0), onClick = updateAll,
    }),
    ui.button({ glyph = "x", variant = "ghost", tooltip = "Close", onClick = function() panel.close() end }),
  })

  local toolbar = ui.row({ gap = 8, align = "center" }, {
    ui.input({
      key = "search", placeholder = "Search themes", value = query, flexGrow = 1, controlSize = "sm", focus = true,
      onChange = function(v)
        query = v
        render()
      end,
    }),
    ui.select({
      options = FILTERS, selectedIndex = filterIndex, width = 140, controlSize = "sm",
      onChange = function(v)
        filterIndex = tonumber(v) or 0
        render()
      end,
    }),
  })

  local children = { header, toolbar }
  if status then
    table.insert(children, ui.label({ text = status.text, color = if status.error then "error" else "on_surface_variant", maxLines = 2 }))
  end
  -- The themes came down but a media repo didn't: offer to finish.
  if not busy and themes.builtinThemesPresent() and not themes.builtinInstalled() then
    table.insert(children, ui.row({ gap = 8, align = "center" }, {
      ui.label({
        text = "The download of Omarchy's wallpapers, intros and loops didn't finish.",
        color = "on_surface_variant", flexGrow = 1, maxLines = 2,
      }),
      ui.button({ text = "Finish download", glyph = "download", controlSize = "sm", onClick = downloadBuiltin }),
    }))
  end
  table.insert(children, body)
  panel.render(ui.column({ gap = 10, flexGrow = 1 }, children))
end

-- `noctalia msg panel-open iwasironman/omarchy-themes:browser wallpapers`
-- opens straight on the active theme's wallpapers.
-- Contexts: "themes" (or none), "wallpapers", "community".
function onOpen(context)
  wallTheme = nil
  starred = themes.starred()
  preview = nil
  previewThumbs = {}
  if not busy then setStatus(nil) end -- don't greet with an old message
  openWallsAfterScan = context == "wallpapers"
  tab = if context == "community" then "community" else "installed"
  if tab == "community" then loadMarket() end
  rescan()
  render()
  if not themes.builtinInstalled() and noctalia.getConfig("auto_download") ~= false
    and noctalia.getSetting("shell.offline_mode") ~= true then
    downloadBuiltin()
    return
  end
  render()
end

function onConfigChanged()
  activeId = themes.activeId(list)
  render()
end

noctalia.state.watch("current", function(id)
  if id and findById(id) then
    activeId = id
    render()
  end
end)
