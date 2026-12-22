--!nonstrict
-- Unified still and video wallpaper gallery for Noctalia.

local PANEL_WIDTH = 920
local PANEL_PADDING = 28
local COLUMNS = 4
local COLUMN_GAP = 12
local GALLERY_OVERSCAN = 2
local GALLERY_VIEWPORT = 780
local PREVIEW_FRAMES = 8
local PREVIEW_FRAME_MS = 170
local THUMB_MAX_CONCURRENT = 2
local TILE_RADIUS = 12
local CACHE_DIR = (noctalia.getenv("XDG_CACHE_HOME") or ((noctalia.getenv("HOME") or "") .. "/.cache")) .. "/noctalia/better-wallpaper"

local closeButton = true

local videos = {}      -- { { path=, name=, ext= }, ... }
local scrollOffset, scrollMax = 0, nil
local scrollGeneration = 0
local galleryOpen = false
local hovered, previewStrip = nil, nil
local previewFrame, previewElapsed = 1, 0
local previewBusy = false
local hoverDelay = 0
local previewFailed
local visiblePaths = {}
local thumbWanted = {}
local outputsList = {}
local selectedConnectorName = "" -- empty = all outputs
local available = true
local cmdNonce = 0
local thumbPaths = {}   -- path -> relative cache path (ready)
local thumbPending = {} -- paths queued or being generated
local thumbFailed = {}
local thumbQueue = {}
local thumbActive = 0

local sortModes = { "name_asc", "name_desc", "date_desc", "date_asc", "random" }
local sortIndex = 1
local randomRanks = {}
local flatten = false
local browser = {}
local scanError
local nativeFavorites = {}
local setSetting
local query = ""
local filter = "all"
local catalog = {}
local favorites = {}
local favoritesPath = noctalia.pluginDataDir() .. "/favorites.json"
local savedFavorites = noctalia.readFile(favoritesPath)
if savedFavorites then
  local ok, data = pcall(noctalia.json.decode, savedFavorites)
  if ok and type(data) == "table" then favorites = data end
end
local view = "gallery"
local render

local function tr(key)
  return noctalia.tr(key)
end


local function videoDirectory()
  local dir = noctalia.getConfig("video_directory")
  if type(dir) == "string" and dir ~= "" then
    return noctalia.expandPath(dir)
  end
  return noctalia.wallpaperDirectory()
end

-- ── State ──────────────────────────────────────────────────────────────────

local function refreshAvailability()
  available = noctalia.state.get("available") ~= false
end

local function assignmentFor(connector)
  if noctalia.state.get("nativeEnabled") or noctalia.state.get("competingPlugin") then return nil end
  local playing = noctalia.state.get("playingPaths") or {}
  local assignments = noctalia.state.get("assignments") or {}
  return playing[connector] or assignments[connector]
end

-- Check if the selected output has an active video (including wildcard "*").
local function hasActiveVideo()
  if noctalia.state.get("nativeEnabled") or noctalia.state.get("competingPlugin") then return false end
  local assignments = noctalia.state.get("assignments")
  if type(assignments) ~= "table" then return false end

  if selectedConnectorName == "" then
    for _, v in pairs(assignments) do
      if v ~= nil then return true end
    end
    return false
  end
  return assignments[selectedConnectorName] ~= nil or assignments["*"] ~= nil
end

-- Check if the selected output is currently paused.
local function isPausedForSelection()
  local paused = noctalia.state.get("paused")
  if type(paused) ~= "table" then return false end

  if selectedConnectorName == "" then
    for _, v in pairs(paused) do
      if v == true then return true end
    end
    return false
  end
  return paused[selectedConnectorName] == true or paused["*"] == true
end

-- Returns true when the selected individual connector has no per-connector
-- assignment but inherits a video from the wildcard ("*") assignment.
-- In this case, pause/stop must be done via "All Outputs" instead.
local function isWildcardOnly()
  if selectedConnectorName == "" then return false end
  return assignmentFor(selectedConnectorName) == nil and assignmentFor("*") ~= nil
end

-- Sends a command to the service. Each payload includes a nonce so the service
-- can distinguish consecutive actions even if the payload values repeat.
local function sendCommand(action, connector, path)
  cmdNonce = cmdNonce + 1
  noctalia.state.set("command", { action = action, connector = connector, path = path, poster = action == "set" and thumbPaths[path] or nil, nonce = cmdNonce })
end

-- Applies a video (or slideshow playlist) to either all outputs ("*") or the
-- currently selected connector. The service decides whether to treat the path
-- as a single file or a playlist based on its slideshow interval.
local function applyVideo(path)
  local target = selectedConnectorName == "" and "*" or selectedConnectorName
  sendCommand("set", target, path)
  render()
end

local function stopSelected()
  if selectedConnectorName == "" then
    sendCommand("clear-all", nil, nil)
  else
    sendCommand("clear", selectedConnectorName, nil)
  end
  render()
end

local function toggleSelected()
  local action = isPausedForSelection() and "thaw" or "freeze"
  sendCommand(action, selectedConnectorName, nil)
  render()
end

-- ── Cached FFmpeg first frames ──────────

local posterPaths = {}
local posterTags = {}

local function pumpThumbQueue()
  while thumbActive < THUMB_MAX_CONCURRENT and #thumbQueue > 0 do
    local index = nil
    for i, candidate in ipairs(thumbQueue) do
      if thumbWanted[candidate] then index = i break end
    end
    if not index and thumbActive > 0 then return end
    local path = table.remove(thumbQueue, index or 1)
    if not posterPaths[path] then
      thumbPending[path] = nil
    elseif thumbPaths[path] == nil and not thumbFailed[path] then
      thumbActive = thumbActive + 1
      local dest = posterPaths[path]
      local cmd = { "python3", noctalia.pluginDir() .. "/video_frame.py", "tagged-poster", path, CACHE_DIR }
      noctalia.runAsync(cmd, function(result)
        thumbActive = thumbActive - 1
        thumbPending[path] = nil
        if result and result.exitCode == 0 and dest and noctalia.fileExists(dest) then
          thumbPaths[path] = dest
          posterTags[dest] = (result.stdout or ""):match("%a+")
          if galleryOpen and thumbWanted[path] then render() end
        else
          thumbFailed[path] = true
        end
        pumpThumbQueue()
      end, 20000)
    end
  end
end

local function queueThumb(video)
  if thumbPaths[video.path] ~= nil or thumbPending[video.path] or thumbFailed[video.path] then
    return
  end
  local cached = video.poster or CACHE_DIR .. "/" .. video.name .. ".jpg"
  posterPaths[video.path] = cached
  if noctalia.fileExists(cached) then thumbPaths[video.path] = cached return end
  thumbPending[video.path] = true
  table.insert(thumbQueue, video.path)
  pumpThumbQueue()
end

local function clearPreview()
  hovered, previewStrip, previewFailed = nil, nil, nil
  previewFrame, previewElapsed, hoverDelay = 1, 0, 0
  if panel.setNeedsFrameTick then panel.setNeedsFrameTick(false) end
end

local function startPreview()
  if not galleryOpen or view ~= "gallery" or not hovered or not visiblePaths[hovered]
    or hoverDelay > 0 or previewBusy or previewStrip or previewFailed == hovered
    or not noctalia.commandExists("ffmpeg") or not panel.setNeedsFrameTick then return end
  local path = hovered
  local poster = posterPaths[path]
  local cached = poster and poster:gsub("/first%-", "/strip-v1-first-")
  if cached and cached ~= poster and noctalia.fileExists(cached) then
    previewStrip = cached
    panel.setNeedsFrameTick(true)
    render()
    return
  end
  previewBusy = true
  noctalia.runAsync({ "python3", noctalia.pluginDir() .. "/video_frame.py", "preview", path, CACHE_DIR }, function(result)
    previewBusy = false
    if galleryOpen and view == "gallery" and hovered == path and visiblePaths[path] then
      local strip = result and result.exitCode == 0 and result.stdout:match("([^\r\n]+)")
      if strip and noctalia.fileExists(strip) then
        previewStrip = strip
        panel.setNeedsFrameTick(true)
        render()
      else
        previewFailed = path
      end
    end
    startPreview()
  end, 10000)
end

function onGalleryHover(state, key)
  if state == "true" and galleryOpen and view == "gallery" and visiblePaths[key] and hovered ~= key then
    clearPreview()
    hovered = key
    hoverDelay = 160
    if panel.setNeedsFrameTick then panel.setNeedsFrameTick(true) end
  elseif state == "false" and hovered == key then
    local redraw = previewStrip ~= nil
    clearPreview()
    if redraw then render() end
  end
end

function onFrameTick(deltaMs)
  if not galleryOpen then return end
  if hoverDelay > 0 then
    hoverDelay = math.max(0, hoverDelay - (tonumber(deltaMs) or 16))
    if hoverDelay == 0 then
      panel.setNeedsFrameTick(false)
      startPreview()
    end
    return
  end
  if not previewStrip then return end
  previewElapsed = previewElapsed + (tonumber(deltaMs) or 16)
  if previewElapsed >= PREVIEW_FRAME_MS then
    local steps = math.floor(previewElapsed / PREVIEW_FRAME_MS)
    previewElapsed = previewElapsed % PREVIEW_FRAME_MS
    previewFrame = (previewFrame - 1 + steps) % PREVIEW_FRAMES + 1
    render()
  end
end

local function resetGalleryScroll()
  scrollOffset, scrollMax = 0, nil
  scrollGeneration = scrollGeneration + 1
  clearPreview()
end

-- ── Loading ────────────────────────────────────────────────────────────────

local function filterCatalog(keepScroll)
  videos = {}
  local needle = query:lower()
  for _, item in ipairs(catalog) do
    local matchesType = filter == "all" or (item.folder and filter ~= "favorites")
      or (filter == "images" and not item.video)
      or (filter == "videos" and item.video) or (filter == "favorites" and (favorites[item.path] or nativeFavorites[item.path]))
    if matchesType and item.path:lower():find(needle, 1, true) then
      table.insert(videos, item)
    end
  end
  local sort = sortModes[sortIndex]
  table.sort(videos, function(a, b)
    if a.folder ~= b.folder then return a.folder end
    if (sort == "date_asc" or sort == "date_desc") and a.mtime ~= b.mtime then
      if sort == "date_asc" then return a.mtime < b.mtime end
      return a.mtime > b.mtime
    end
    if sort == "random" and randomRanks[a.path] ~= randomRanks[b.path] then
      return randomRanks[a.path] < randomRanks[b.path]
    end
    if a.name:lower() ~= b.name:lower() then
      if sort == "name_desc" then return a.name:lower() > b.name:lower() end
      return a.name:lower() < b.name:lower()
    end
    return a.path < b.path
  end)
  if not keepScroll then resetGalleryScroll() end
end

local function loadVideos()
  catalog = {}
  scanError = nil
  local seen = {}
  local function walk(dir, mode)
    if dir == nil or dir == "" then return end
    local generation = catalog
    noctalia.runAsync({ "python3", noctalia.pluginDir() .. "/catalog.py", dir, mode, tostring(flatten) }, function(result)
      if catalog ~= generation then return end
      local ok, entries = pcall(noctalia.json.decode, result and result.stdout or "")
      if not result or result.exitCode ~= 0 or not ok or type(entries) ~= "table" then
        scanError = tr("scan_error")
      else
        for _, item in ipairs(entries) do
          if not seen[item.path] then
            seen[item.path] = true
            if item.video and item.poster and thumbPaths[item.path] ~= item.poster then
              thumbPaths[item.path] = nil
            end
            item.random = math.random()
            randomRanks[item.path] = randomRanks[item.path] or item.random
            table.insert(catalog, item)
          end
        end
      end
      filterCatalog()
      render()
      if not ok or type(entries) ~= "table" then return end
      for _, item in ipairs(entries) do
        if not item.folder and ((not item.video and not item.thumbnail) or
          (not item.daylight and (not item.video or (item.poster and noctalia.fileExists(item.poster))))) then
          noctalia.runAsync({"python3", noctalia.pluginDir() .. "/catalog.py", dir, mode, tostring(flatten), "--tag"}, function(tags)
            if generation ~= catalog or not tags or tags.exitCode ~= 0 then return end
            local valid, values = pcall(noctalia.json.decode, tags.stdout)
            if not valid or type(values) ~= "table" then return end
            for _, entry in ipairs(entries) do
              local cached = values[entry.path] or {}
              entry.daylight = cached.daylight or entry.daylight
              entry.thumbnail = cached.thumbnail or entry.thumbnail
            end
            if galleryOpen then render() end
          end, 75000)
          break
        end
      end
      for _, item in ipairs(type(entries) == "table" and entries or {}) do
        if item.video and item.poster then queueThumb(item) end
      end
    end, 15000)
  end
  local root = noctalia.wallpaperDirectory()
  local output = selectedConnectorName
  if output == "" then output = noctalia.focusedOutputName() or "" end
  local wallpaper = noctalia.getSetting("wallpaper") or {}
  nativeFavorites = {}
  for _, favorite in ipairs(wallpaper.favorite or {}) do
    local path = noctalia.expandPath(favorite.path)
    nativeFavorites[path] = favorite
    if path:match("^color:#%x%x%x%x%x%x$") then
      table.insert(catalog, { path = path, name = path:sub(7), mtime = 0, color = true, folder = false })
      randomRanks[path] = randomRanks[path] or math.random()
    end
  end
  local monitors = wallpaper.monitor or {}
  local monitor = monitors[output] or {}
  local configuredMode = noctalia.state.get("themeMode")
  local mode = configuredMode == "light" and "directory_light" or "directory_dark"
  if wallpaper.per_monitor_directories then
    local folder = monitor[mode]
    if folder == nil or folder == "" then folder = monitor.directory end
    if folder and folder ~= "" then root = noctalia.expandPath(folder) end
  end
  local videoRoot = videoDirectory()
  local current = browser[#browser]
  if current then
    walk(current.path, current.mode)
  elseif videoRoot == root then
    walk(root, "all")
  else
    walk(root, "image")
    walk(videoRoot, "video")
  end
  filterCatalog()
end

local function refreshOutputs()
  outputsList = noctalia.outputs() or {}
  if selectedConnectorName ~= "" then
    for _, output in ipairs(outputsList) do
      if output.name == selectedConnectorName then
        return
      end
    end
    noctalia.log("mpvpaper: selected output is no longer available: " .. selectedConnectorName)
    selectedConnectorName = ""
  end
end

-- ── Rendering ──────────────────────────────────────────────────────────────

local function outputOptions()
  local options = { tr("all_outputs") }
  for _, output in ipairs(outputsList) do
    table.insert(options, output.name)
  end
  return options
end

local function selectedOutputIndex()
  if selectedConnectorName == "" then
    return 0
  end
  for i, output in ipairs(outputsList) do
    if output.name == selectedConnectorName then
      return i
    end
  end
  return 0
end

local function columnWidth()
  return math.floor(((PANEL_WIDTH - PANEL_PADDING) - COLUMN_GAP * (COLUMNS - 1)) / COLUMNS)
end

local function tileSize()
  local width = columnWidth()
  return width, math.floor(width * 9 / 16)
end

local function isAssignedToSelection(path)
  -- If this video is currently assigned as the wildcard ("*") wallpaper,
  -- it should show as selected regardless of which output the user is looking at.
  if assignmentFor("*") == path then
    return true
  end

  -- Otherwise, check if it's assigned to the currently selected output.
  if selectedConnectorName == "" then
    for _, output in ipairs(outputsList) do
      if assignmentFor(output.name) == path then
        return true
      end
    end
    return false
  end
  return assignmentFor(selectedConnectorName) == path
end

local function videoTile(video)
  local frameWidth, frameHeight = tileSize()
  if video.folder then
    return ui.button({ key = video.path, width = frameWidth, height = frameHeight,
      glyph = "folder", text = video.name, tooltip = video.path, onClick = function()
        table.insert(browser, video)
        loadVideos()
        render()
      end })
  end
  local path = video.path
  local selected = isAssignedToSelection(path)
  local thumb = video.video and thumbPaths[path] or (not video.video and (video.thumbnail or path) or nil)
  if not video.video then
    local function active(connector)
      return assignmentFor(connector) == nil and noctalia.wallpaperPath(connector) == path
    end
    if selectedConnectorName ~= "" then
      selected = active(selectedConnectorName)
    else
      for _, output in ipairs(outputsList) do
        if active(output.name) then selected = true break end
      end
    end
  end
  local onClick = function()
    if video.video then
      if available then applyVideo(path) else noctalia.notifyError(tr("title"), tr("not_installed")) end
    else
      sendCommand("image", selectedConnectorName, path)
    end
  end

  local preview
  if video.video then
    -- The poster and hover target stay mounted. Only the strip offset changes.
    local layers = {}
    if thumb then
      table.insert(layers, ui.image({ key = "poster:" .. path, path = thumb, fit = "cover",
        width = frameWidth, height = frameHeight, radius = TILE_RADIUS }))
    end
    if hovered == path and previewStrip then
      table.insert(layers, ui.image({ key = "strip:" .. path, path = previewStrip,
        width = frameWidth, height = frameHeight * PREVIEW_FRAMES, fit = "stretch",
        translateY = -frameHeight * (previewFrame - (thumb and 0 or 1)) }))
    end
    preview = ui.column({ key = path, width = frameWidth, height = frameHeight,
      clip = true, radius = TILE_RADIUS, fill = "surface_container",
      border = selected and "primary" or "outline_variant", borderWidth = selected and 3 or 1,
      onHover = "onGalleryHover", onClick = onClick }, layers)
  elseif video.color then
    preview = ui.box({ width = frameWidth, height = frameHeight, fill = path:sub(7),
      radius = TILE_RADIUS, border = selected and "primary" or "outline_variant",
      borderWidth = selected and 3 or 1, onClick = onClick })
  elseif thumb ~= nil then
    preview = ui.image({
      width = frameWidth,
      height = frameHeight,
      key = path,
      path = thumb,
      fit = "cover",
      radius = TILE_RADIUS,
      border = selected and "primary" or "outline_variant",
      borderWidth = selected and 3 or 1,
      onClick = onClick,
    })
  else
    preview = ui.box({
      width = frameWidth,
      height = frameHeight,
      key = path,
      fill = "surface_container",
      radius = TILE_RADIUS,
      border = selected and "primary" or "outline_variant",
      borderWidth = selected and 3 or 1,
      onClick = onClick,
    })
  end

  local daylight = video.daylight or posterTags[video.poster]
  if video.color then
    local hex = path:sub(8)
    local y = 0.2126 * tonumber(hex:sub(1,2),16) + 0.7152 * tonumber(hex:sub(3,4),16) + 0.0722 * tonumber(hex:sub(5,6),16)
    daylight = y < 116 and "night" or (y > 130 and "day" or "both")
  end
  return ui.column({ gap = 4, key = "tile:" .. video.path, flexGrow = 1, align = "center" }, {
    preview,
    ui.row({ align = "center", gap = 6 }, {
    ui.button({
      glyph = (favorites[path] or nativeFavorites[path]) and "star-filled" or "star",
      variant = "ghost",
      onClick = function()
        if video.video then
          favorites[path] = not favorites[path] or nil
          noctalia.writeFile(favoritesPath, noctalia.json.encode(favorites))
        else
          local entries = {}
          for existing, favorite in pairs(nativeFavorites) do
            if existing ~= path then table.insert(entries, favorite) end
          end
          if not nativeFavorites[path] then
            local theme = noctalia.getSetting("theme") or {}
            table.insert(entries, { path = path, theme_mode = theme.mode, palette_source = theme.source,
              builtin_palette = theme.builtin, community_palette = theme.community_palette,
              custom_palette = theme.custom_palette, wallpaper_scheme = theme.wallpaper_scheme })
          end
          setSetting("favorite", entries)
        end
        filterCatalog(true)
        render()
      end,
    }),
    ui.label({ text = daylight and tr("tag_" .. daylight) or tr("tag_unknown"),
      color = "on_surface_variant", fontSize = 11, maxLines = 1 }),
    }),
    ui.label({
      text = video.name,
      fontSize = 11,
      color = selected and "primary" or "on_surface_variant",
      maxLines = 1,
      maxWidth = frameWidth,
      textAlign = "center",
    }),
  })
end

local function rowHeight()
  local _, height = tileSize()
  return height + 76
end

local function galleryRange()
  local total = math.ceil(#videos / COLUMNS)
  if total == 0 then return 1, 0, 0 end
  local h = rowHeight()
  local offset = scrollMax and math.min(scrollOffset, scrollMax) or scrollOffset
  local viewport = scrollMax and math.min(GALLERY_VIEWPORT, math.max(h, total * h - scrollMax)) or GALLERY_VIEWPORT
  local first = math.min(total, math.floor(offset / h) + 1)
  local last = math.min(total, math.max(first, math.ceil((offset + viewport) / h)))
  return math.max(1, first - GALLERY_OVERSCAN), math.min(total, last + GALLERY_OVERSCAN), total, first, last
end

local function onGalleryScroll(offset, maxOffset)
  if view ~= "gallery" or not galleryOpen then return end
  local oldFirst, oldLast, _, oldVisibleFirst, oldVisibleLast = galleryRange()
  scrollOffset = math.max(0, tonumber(offset) or 0)
  scrollMax = math.max(0, tonumber(maxOffset) or 0)
  local first, last, _, visibleFirst, visibleLast = galleryRange()
  if first ~= oldFirst or last ~= oldLast or visibleFirst ~= oldVisibleFirst or visibleLast ~= oldVisibleLast then render() end
end

local function videoGrid()
  local first, last, total, visibleFirst, visibleLast = galleryRange()
  visiblePaths, thumbWanted = {}, {}
  if total == 0 then
    clearPreview()
    return ui.label({ text = tr("empty"), color = "on_surface_variant" })
  end
  for i = (first - 1) * COLUMNS + 1, math.min(last * COLUMNS, #videos) do
    local item = videos[i]
    if item.video then
      thumbWanted[item.path] = true
      local row = math.ceil(i / COLUMNS)
      if row >= visibleFirst and row <= visibleLast then visiblePaths[item.path] = true end
    end
  end
  if hovered and not visiblePaths[hovered] then clearPreview() end
  if galleryOpen and noctalia.commandExists("ffmpeg") then
    for i = (first - 1) * COLUMNS + 1, math.min(last * COLUMNS, #videos) do
      if videos[i].video then queueThumb(videos[i]) end
    end
  end
  local h, rows = rowHeight(), {}
  if first > 1 then table.insert(rows, ui.box({ key = "gallery-before", height = (first - 1) * h })) end
  for row = first, last do
    local tiles = {}
    for i = (row - 1) * COLUMNS + 1, math.min(row * COLUMNS, #videos) do
      table.insert(tiles, videoTile(videos[i]))
    end
    table.insert(rows, ui.row({ key = "gallery-row-" .. row, height = h, minHeight = h,
      gap = COLUMN_GAP, align = "start" }, tiles))
  end
  if last < total then table.insert(rows, ui.box({ key = "gallery-after", height = (total - last) * h })) end
  return ui.column({ gap = 0, align = "stretch" }, rows)
end

setSetting = function(key, value)
  if value == nil then
    noctalia.notifyError(tr("title"), tr("invalid_value"))
    return
  end
  noctalia.runAsync({ "python3", noctalia.pluginDir() .. "/settings.py", key,
    key == "favorite" and #value == 0 and "[]" or noctalia.json.encode(value) }, function(result)
    if not result or result.exitCode ~= 0 then
      noctalia.notifyError(tr("title"), result and result.stderr or tr("invalid_value"))
    end
    render()
  end)
end

local sections = { "general", "directories", "monitors", "transition", "theme", "automation", "video_options", "performance" }
local effects = { "fade", "wipe", "disc", "stripes", "zoom", "honeycomb", "vortex",
  "pixel", "diamond", "golden", "melt", "crt" }

local function renderSettings(children)
  local tabs = {}
  for _, section in ipairs(sections) do
    table.insert(tabs, ui.button({
      text = tr(section), variant = view == section and "primary" or "outline",
      onClick = function() view = section render() end,
    }))
  end
  table.insert(children, ui.row({ gap = 6 }, tabs))
  local config = noctalia.getSetting("wallpaper") or {}
  local rows = {}
  local function add(label, control)
    table.insert(rows, ui.row({ gap = 12, align = "center", justify = "space_between" }, {
      ui.label({ text = tr(label), width = 240 }), control,
    }))
  end
  local function toggle(key, label, value)
    add(label, ui.toggle({ key = key, checked = value == true, onChange = function(value)
      setSetting(key, value == true or value == "true")
    end }))
  end
  local function edit(key, label, value, convert)
    add(label, ui.input({ key = key, value = value == nil and "" or tostring(value),
      placeholder = tr("enter_to_save"), flexGrow = 1,
      onSubmit = function(text)
        if convert then setSetting(key, convert(text)) else setSetting(key, text) end
      end }))
  end
  local function select(key, label, value, options, labelPrefix)
    local selected = table.find(options, value) or 1
    local labels = {}
    for i, option in ipairs(options) do labels[i] = tr((labelPrefix or "") .. option) end
    add(label, ui.select({ key = key, options = labels, selectedIndex = selected - 1,
      onChange = function(index) setSetting(key, options[tonumber(index) + 1]) end }))
  end
  if view == "general" then
    toggle("better_enabled", "native_renderer", noctalia.getConfig("better_enabled") ~= false)
    select("fill_mode", "fill_mode", config.fill_mode, { "center", "crop", "fit", "stretch", "repeat", "span" })
    edit("fill_color", "fill_color", config.fill_color)
    table.insert(rows, ui.button({ text = tr("pick_fill_color"), onClick = function()
      local initial = (config.fill_color or ""):match("^#%x%x%x%x%x%x$") or "#000000"
      noctalia.openColorPicker(initial, function(color)
        if color then setSetting("fill_color", color) end
      end)
    end }))
  elseif view == "directories" then
    edit("directory", "directories", config.directory)
    edit("directory_light", "directory_light", config.directory_light)
    edit("directory_dark", "directory_dark", config.directory_dark)
    toggle("per_monitor_directories", "per_monitor_directories", config.per_monitor_directories)
  elseif view == "monitors" then
    for _, output in ipairs(outputsList) do
      local connector = output.name
      local monitor = (config.monitor or {})[connector] or {}
      local prefix = "monitor." .. connector .. "."
      table.insert(rows, ui.label({ key = connector, text = connector, fontWeight = "bold" }))
      edit(prefix .. "fill_color", "fill_color", monitor.fill_color)
      edit(prefix .. "directory", "directories", monitor.directory)
      edit(prefix .. "directory_light", "directory_light", monitor.directory_light)
      edit(prefix .. "directory_dark", "directory_dark", monitor.directory_dark)
    end
  elseif view == "transition" then
    local enabled = config.transition or effects
    local buttons = {}
    for _, effect in ipairs(effects) do
      local active = table.find(enabled, effect) ~= nil
      table.insert(buttons, ui.button({ key = effect, text = effect,
        variant = active and "primary" or "outline", onClick = function()
          local selected = {}
          for _, name in ipairs(effects) do
            if (table.find(enabled, name) ~= nil) ~= (name == effect) then
              table.insert(selected, name)
            end
          end
          setSetting("transition", selected)
        end }))
      if #buttons == 4 then
        table.insert(rows, ui.row({ gap = 6 }, buttons))
        buttons = {}
      end
    end
    edit("transition_duration", "duration", config.transition_duration, tonumber)
    edit("edge_smoothness", "edge_smoothness", config.edge_smoothness, tonumber)
    toggle("transition_on_startup", "transition_on_startup", config.transition_on_startup)
    toggle("sync_transitions", "sync_transitions", config.sync_transitions)
  elseif view == "theme" then
    local theme = noctalia.getSetting("theme") or {}
    local modes = { "dark", "light", "auto" }
    add("theme_mode", ui.select({ options = { tr("dark"), tr("light"), tr("auto") },
      selectedIndex = (table.find(modes, theme.mode) or 1) - 1,
      onChange = function(index)
        local mode = modes[tonumber(index) + 1]
        noctalia.runAsync({ "noctalia", "msg", "theme-mode-set", mode }, function(result)
          if not result or result.exitCode ~= 0 then
            noctalia.notifyError(tr("title"), result and result.stderr or tr("invalid_value"))
          end
          noctalia.runAsync({ "noctalia", "msg", "theme-mode-get" }, function(current)
            if current and current.exitCode == 0 then
              noctalia.state.set("themeMode", current.stdout:match("%a+"))
            end
            browser = {}
            loadVideos()
            render()
          end)
        end)
      end }))
    local sources = { "builtin", "wallpaper", "community", "custom" }
    local function setPalette(source, name)
      local command = { "noctalia", "msg", "color-scheme-set", source }
      if name and name ~= "" then table.insert(command, name) end
      noctalia.runAsync(command, function(result)
        if not result or result.exitCode ~= 0 then
          noctalia.notifyError(tr("title"), result and result.stderr or tr("invalid_value"))
        end
        render()
      end)
    end
    add("palette_source", ui.select({
      options = { tr("builtin"), tr("wallpaper"), tr("community"), tr("custom") },
      selectedIndex = (table.find(sources, theme.source) or 1) - 1,
      onChange = function(index)
        local source = sources[tonumber(index) + 1]
        setPalette(source, ({ builtin = theme.builtin, wallpaper = theme.wallpaper_scheme or "m3-tonal-spot",
          community = theme.community_palette, custom = theme.custom_palette })[source])
      end,
    }))
    local values = { builtin = theme.builtin, wallpaper = theme.wallpaper_scheme,
      community = theme.community_palette, custom = theme.custom_palette }
    local source = theme.source or "builtin"
    if source == "wallpaper" then
      -- Noctalia v5.8 theme.scheme names. Keep future schemes selectable.
      local schemes = { "m3-tonal-spot", "m3-content", "m3-fruit-salad", "m3-monochrome",
        "m3-rainbow", "faithful", "muted", "soft", "vibrant", "dysfunctional" }
      local labels = { "M3 Tonal Spot", "M3 Content", "M3 Fruit Salad", "M3 Monochrome",
        "M3 Rainbow", "Faithful", "Muted", "Soft", "Vibrant", "Dysfunctional" }
      local current = theme.wallpaper_scheme or ""
      if current ~= "" and not table.find(schemes, current) then
        table.insert(schemes, current)
        table.insert(labels, current)
      end
      add("palette_scheme", ui.select({
        options = labels, selectedIndex = (table.find(schemes, current) or 1) - 1,
        onChange = function(index)
          local scheme = schemes[tonumber(index) + 1]
          if scheme then setPalette("wallpaper", scheme) end
        end,
      }))
    else
      add("palette_name", ui.input({
        key = source, value = values[source] or "", flexGrow = 1, placeholder = tr("enter_to_save"),
        onSubmit = function(text) setPalette(source, text) end,
      }))
    end
    local palette = {}
    for _, role in ipairs({ "primary", "secondary", "tertiary", "surface", "on_surface" }) do
      table.insert(palette, ui.box({ fill = role, radius = 6, width = 42, height = 28 }))
    end
    table.insert(rows, ui.row({ gap = 6 }, palette))
  elseif view == "video_options" then
    local function videoLabel(key)
      return "settings." .. key .. ".label"
    end
    local function videoToggle(key)
      toggle("video." .. key, videoLabel(key), noctalia.getConfig(key))
    end
    local function videoEdit(key, convert)
      edit("video." .. key, videoLabel(key), noctalia.getConfig(key), convert)
    end
    videoEdit("video_directory")
    table.insert(rows, ui.label({ text = tr("settings.video_directory.description"), maxLines = 2 }))
    videoToggle("mute")
    videoEdit("mpv_options")
    videoToggle("extract_last_frame")
    videoToggle("run_as_systemd")
    if noctalia.getConfig("run_as_systemd") then
      videoEdit("cpu_quota", tonumber)
      videoEdit("allowed_cpus")
      videoEdit("memory_max")
      videoEdit("cpu_weight", tonumber)
      videoEdit("nice", tonumber)
    end
  elseif view == "performance" then
    local function choice(key, keys)
      select("video." .. key, key, noctalia.getConfig(key), keys, key .. "_")
    end
    local function switch(key)
      toggle("video." .. key, key, noctalia.getConfig(key))
    end
    local decoders = noctalia.state.get("decoders") or {}
    local status = {}
    for name, decoder in pairs(decoders) do table.insert(status, name .. " · " .. ((decoder == "software" or decoder == "released") and tr("decoder_" .. decoder) or decoder)) end
    add("decoder", ui.label({ text = #status > 0 and table.concat(status, ", ") or tr("no_video") }))
    choice("power_profile", {"balanced","saver","original"})
    table.insert(rows, ui.label({text=tr("eco_hint"), maxLines=3}))
    toggle("video.hardware_decode", "settings.hardware_decode.label", noctalia.getConfig("hardware_decode"))
    select("video.auto_pause", "settings.auto_pause.label", noctalia.getConfig("auto_pause"),
      { "off", "max", "full" }, "settings.auto_pause.options.")
    switch("pause_locked")
    switch("release_hidden")
    switch("eco_cache")
    if noctalia.getConfig("power_profile") == "balanced" and noctalia.getConfig("eco_cache") then
      choice("eco_size", {"display","720","1080","source"})
      choice("eco_fps", {"30","24","60","0"})
    end
    edit("video.eco_mib", "eco_mib", noctalia.getConfig("eco_mib"), tonumber)
    table.insert(rows, ui.button({text=tr("clear_eco"), onClick=function()
      noctalia.state.set("clearEnergy", os.time())
    end}))
  elseif view == "automation" then
    local automation = config.automation or {}
    table.insert(rows, ui.label({ text = tr("automation_explanation"), maxLines = 3 }))
    toggle("automation.enabled", "image_rotation", automation.enabled)
    select("video.rotation_media", "rotation_media", noctalia.getConfig("rotation_media"),
      { "image", "video", "mixed" }, "rotation_")
    toggle("video.daylight_rotation", "daylight_rotation", noctalia.getConfig("daylight_rotation") ~= false)
    if noctalia.getConfig("daylight_rotation") ~= false then
      table.insert(rows, ui.label({text=tr("daylight_hint"), maxLines=3}))
    end
    edit("automation.interval_seconds", "interval", automation.interval_seconds, tonumber)
    select("automation.order", "order", automation.order, { "random", "alphabetical" })
    toggle("automation.recursive", "recursive", automation.recursive)
    toggle("automation.pause_on_fullscreen", "pause_fullscreen", automation.pause_on_fullscreen)
  end
  table.insert(children, ui.scroll({ flexGrow = 1, gap = 10 }, {
    ui.column({ gap = 10, padding = 12, fill = "surface_container", radius = 12 }, rows),
  }))
end

render = function()
  refreshAvailability()
  refreshOutputs()
  local options = outputOptions()
  local selectedIndex = selectedOutputIndex()

  local paused = isPausedForSelection()
  local pauseBtnText = paused and tr("resume") or tr("pause")
  local pauseBtnGlyph = paused and "player-play" or "player-pause"
  local hasVideo = hasActiveVideo()
  local wildcardOnly = isWildcardOnly()
  local pauseEnabled = hasVideo and not wildcardOnly
  local stopEnabled = hasVideo and not wildcardOnly

  -- Lock the output selector if "All Outputs" (*) is currently playing a video.
  local selectEnabled = true

  local headerContent = {
    ui.label({ text = tr("title"), fontSize = 16, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
  }
  table.insert(headerContent, ui.button({
    text = tr(view == "gallery" and "wallpaper_settings" or "gallery"),
    onClick = function()
      view = view == "gallery" and "general" or "gallery"
      resetGalleryScroll()
      render()
    end,
  }))
  if closeButton then
    table.insert(headerContent, ui.button({ glyph = "close", onClick = function() onClose() panel.close() end }))
  end

  local mainChildren = {
    ui.row({ align = "center", justify = "space_between", gap = 8 }, headerContent),

    view == "gallery" and ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = tr("output"), fontSize = 12, color = "on_surface_variant" }),
      ui.select({
        key = "output",
        options = options,
        selectedIndex = selectedIndex,
        onChange = "onOutputChange",
        flexGrow = 1,
        enabled = selectEnabled,
      }),
      ui.button({ text = pauseBtnText, glyph = pauseBtnGlyph, variant = "outline", onClick = "onToggle", enabled = pauseEnabled }),
      ui.button({ text = tr("stop"), glyph = "player-stop", variant = "outline", onClick = "onStop", enabled = stopEnabled }),
    }) or nil,
  }

  if view ~= "gallery" then
    renderSettings(mainChildren)
    panel.render(ui.column({ flexGrow = 1, gap = 12, align = "stretch" }, mainChildren))
    return
  end

  if noctalia.state.get("competingPlugin") then
    table.insert(mainChildren, ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = tr("competing_plugin"), flexGrow = 1 }),
      ui.button({ text = tr("disable_competing_plugin"), onClick = function()
        noctalia.runAsync({ "noctalia", "msg", "plugins", "disable", "noctalia/mpvpaper" }, function(result)
          if not result or result.exitCode ~= 0 then
            noctalia.notifyError(tr("title"), result and result.stderr or tr("competing_plugin"))
          end
        end)
      end }),
    }))
  elseif noctalia.state.get("nativeEnabled") then
    table.insert(mainChildren, ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = tr("native_active"), flexGrow = 1 }),
      ui.button({ text = tr("take_over"), onClick = function()
        setSetting("enabled", false)
      end }),
    }))
  end
  table.insert(mainChildren, ui.row({ gap = 8 }, {
    ui.input({ key = "search", value = query, placeholder = tr("search"), flexGrow = 1,
      onChange = function(value) query = value filterCatalog() render() end }),
    ui.select({ options = { tr("all_media"), tr("images"), tr("videos"), tr("favorites") },
      selectedIndex = ({ all = 0, images = 1, videos = 2, favorites = 3 })[filter],
      onChange = function(index)
        filter = ({ "all", "images", "videos", "favorites" })[tonumber(index) + 1] or "all"
        filterCatalog()
        render()
      end }),
  }))
  table.insert(mainChildren, ui.row({ gap = 8, align = "center" }, {
    ui.button({ glyph = "arrow-left", enabled = #browser > 0, onClick = function()
      table.remove(browser)
      loadVideos()
      render()
    end }),
    ui.button({ glyph = "refresh", onClick = function() loadVideos() render() end }),
    ui.button({ glyph = "folders", text = tr("flatten"), selected = flatten, onClick = function()
      flatten = not flatten
      loadVideos()
      render()
    end }),
    ui.select({ key = "sort", options = { tr("name_asc"), tr("name_desc"), tr("date_desc"), tr("date_asc"), tr("random") },
      selectedIndex = sortIndex - 1, onChange = function(index)
        sortIndex = tonumber(index) + 1
        if sortModes[sortIndex] == "random" then
          for _, item in ipairs(catalog) do randomRanks[item.path] = math.random() end
        end
        filterCatalog()
        render()
      end }),
    ui.button({ glyph = "palette", text = tr("theme"), onClick = function() view = "theme" resetGalleryScroll() render() end }),
    ui.button({ glyph = "color-picker", tooltip = tr("solid_color"), onClick = function()
      local connector = selectedConnectorName
      noctalia.openColorPicker("#000000", function(color)
        if color then sendCommand("image", connector, "color:" .. color) end
      end)
    end }),
  }))
  if scanError then table.insert(mainChildren, ui.label({ text = scanError, color = "error" })) end
  table.insert(mainChildren, ui.scroll({ key = "wallpaper-gallery-" .. scrollGeneration,
    flexGrow = 1, gap = 0, onScroll = onGalleryScroll }, { videoGrid() }))

  panel.render(ui.column({ flexGrow = 1, gap = 12, align = "stretch" }, mainChildren))
end

-- ── Callbacks ──────────────────────────────────────────────────────────────

function onOpen(_context)
  galleryOpen = true
  resetGalleryScroll()
  thumbFailed = {}
  closeButton = noctalia.getSetting("shell.show_close_buttons") ~= false
  refreshOutputs()
  noctalia.mkdirAll(CACHE_DIR)
  noctalia.runAsync({ "noctalia", "msg", "theme-mode-get" }, function(result)
    if result and result.exitCode == 0 then
      noctalia.state.set("themeMode", result.stdout:match("%a+"))
      loadVideos()
    end
  end)
  loadVideos()
  render()
end

function onOutputChange(index, label)
  local optionIndex = tonumber(index)
  if optionIndex == nil then
    noctalia.log("mpvpaper: invalid output selection index: " .. tostring(index))
    return
  end
  if optionIndex == 0 then
    selectedConnectorName = ""
  elseif type(label) == "string" and label ~= "" then
    selectedConnectorName = label
  else
    noctalia.log("mpvpaper: invalid output selection label: " .. tostring(label))
    return
  end
  browser = {}
  loadVideos()
  render()
end

function onStop()
  stopSelected()
end

function onToggle()
  toggleSelected()
end

function onClose()
  galleryOpen = false
  thumbWanted = {}
  clearPreview()
end

-- Re-render when the service publishes new assignments (tile highlights).
-- This keeps the UI in sync when the slideshow advances and the service
-- updates the active file for a connector.
noctalia.state.watch("assignments", function(_)
  render()
end)

-- Re-render when the paused state changes (button text).
noctalia.state.watch("paused", function(_)
  render()
end)

noctalia.state.watch("imageChanged", function() render() end)

function onConfigChanged()
  if view == "gallery" then loadVideos() end
  render()
end

noctalia.state.watch("competingPlugin", function() render() end)
noctalia.state.watch("nativeEnabled", function() render() end)
noctalia.state.watch("playingPaths", function() render() end)

noctalia.state.watch("decoders", function() if galleryOpen and view == "performance" then render() end end)
