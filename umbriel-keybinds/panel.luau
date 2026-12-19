--!nonstrict
-- Read-only panel: every Umbriel keybinding, grouped like Umbriel Settings.
-- Nothing here writes to the config; the only write is the optional cache in
-- Noctalia's plugin data directory. Refresh bypasses that cache.

local config = require("./lib/config.luau")
local cache = require("./lib/cache.luau")
local format = require("./lib/format.luau")
local desktop = require("./lib/desktop.luau")
local plugins = require("./lib/plugins.luau")

-- ---------- state ----------
local configPath = ""
local scanIncludes = false
local cardColumns = 2
local rowColumns = 1
local optimizeColumnHeights = true
local wrapText = true       -- wrap action text and split long key chords
local compactEntries = true -- tight spacing; false adds a little padding between entries

-- When wrap_text is on, key chords with more than 3 pills (or more than one
-- pill and a scroll-wheel input) split onto two lines. Noctalia can't measure
-- rendered width, so this is a fixed heuristic.
local WHEEL_KEYS = {
  wheelup = true, wheeldown = true, wheelleft = true, wheelright = true,
  scrollup = true, scrolldown = true, scrollleft = true, scrollright = true,
}

local function isWheelKey(text)
  return WHEEL_KEYS[(text or ""):gsub("%s+", ""):lower()] == true
end

local result          -- config.load result, or nil
local loadError       -- why loading failed, or nil
local query = ""
local collapsed = {}  -- group key -> true
local searchRev = 0   -- fresh input key after opening or clearing
local listRev = 0     -- fresh scroll key whenever the list should start at the top
local buildJob        -- in-progress incremental render, or nil

local renderPending = false
local reloadPending = false
local desktopPending = false
local panelOpen = false
local generation = 0

-- The last successful read, reused while its files are unchanged. The disk
-- copy in pluginDataDir covers plugin reloads and shell restarts.
local memoryCache
local cacheSavePending = false
local forceReload = false

-- Reading the config and building the tree are both close to a callback's CPU
-- budget, so onOpen and input handlers only set flags. onFrameTick reads on one
-- frame and renders on the next, giving each step a fresh budget.
local function scheduleRender()
  buildJob = nil
  renderPending = true
  panel.setNeedsFrameTick(true)
end

local function scheduleReload(force)
  buildJob = nil
  reloadPending = true
  renderPending = true
  forceReload = forceReload or force == true
  panel.setNeedsFrameTick(true)
end

-- ---------- settings ----------
local function readSettings()
  local path = noctalia.getConfig("config_path")
  configPath = type(path) == "string" and path or ""

  local scan = noctalia.getConfig("scan_includes")
  scanIncludes = scan == true or scan == "true"

  local cards = tonumber(noctalia.getConfig("card_columns")) or 2
  cardColumns = math.max(1, math.min(3, math.floor(cards)))

  local optimize = noctalia.getConfig("optimize_column_heights")
  optimizeColumnHeights = not (optimize == false or optimize == "false")

  local rows = tonumber(noctalia.getConfig("row_columns")) or 1
  rowColumns = math.max(1, math.min(2, math.floor(rows)))

  local wrap = noctalia.getConfig("wrap_text")
  wrapText = not (wrap == false or wrap == "false")

  local compact = noctalia.getConfig("compact_entries")
  compactEntries = not (compact == false or compact == "false")
end

-- ---------- cache ----------
local function cacheSettings()
  return { path = configPath, scanIncludes = scanIncludes }
end

-- A hit skips reading every config/include file and skips TOML parsing. The
-- memory copy makes repeated panel opens within one runtime file-read free;
-- the disk copy is only consulted after a plugin reload or shell restart.
local function cachedResult(mainPath)
  if forceReload or not mainPath then return nil end

  local settings = cacheSettings()

  if memoryCache and cache.matches(memoryCache, settings, mainPath) then
    return memoryCache.result
  end

  local record = cache.read()
  if record and cache.matches(record, settings, mainPath) then
    memoryCache = record
    return record.result
  end

  return nil
end

-- ---------- list helpers ----------
-- Split a list into contiguous chunks, one per column, filled top to bottom.
local function chunk(list, columns)
  local count = #list
  if count == 0 then
    return {}
  end
  columns = math.max(1, math.min(columns, count))
  local size = math.ceil(count / columns)
  local out = {}
  for index = 1, columns do
    local part = {}
    for item = (index - 1) * size + 1, math.min(index * size, count) do
      part[#part + 1] = list[item]
    end
    if #part > 0 then
      out[#out + 1] = part
    end
  end
  return out
end

local function isCollapsed(key)
  return collapsed[key] == true
end

local function toggle(key)
  if isCollapsed(key) then
    collapsed[key] = nil
  else
    collapsed[key] = true
  end
end

-- A row matches when the query appears in its chord, action, detail, submap or group.
-- Row text is cached: config loads create fresh row tables, and weak keys let the
-- old ones go. Icons and pills are filled lazily only when a row is rendered.
local rowCache = setmetatable({}, { __mode = "k" })

local function rowText(row)
  local view = rowCache[row]
  if not view then
    view = {}
    rowCache[row] = view
  end
  if view.search == nil then
    local label, detail = format.action(row)
    view.label = label
    view.detail = detail
    view.search = table.concat({
      row.chord or "", label or "", detail or "", row.submap or "",
      row.submap_transition or "", row.action or "", row.release or "",
    }, "\0"):lower()
  end
  return view
end

local function rowPills(row)
  local view = rowText(row)
  if view.pills == nil then
    local pills = format.pills(row)
    local wheel = false
    for _, part in ipairs(pills) do
      if isWheelKey(part.text) then
        wheel = true
        break
      end
    end
    view.pills = pills
    view.wheel = wheel
  end
  return view.pills, view.wheel
end

local function rowIcon(row)
  local view = rowText(row)
  if view.icon == nil then
    view.icon = format.icon(row, desktop.glyphForProgram, plugins.glyphFor)
  end
  return view.icon
end

local function clearRowCache()
  rowCache = setmetatable({}, { __mode = "k" })
end

local function matchRow(needle, nameLower, row)
  local view = rowText(row)
  if needle == "" or nameLower:find(needle, 1, true) or view.search:find(needle, 1, true) then
    return { row = row, label = view.label, detail = view.detail }
  end
  return nil
end

-- ---------- UI pieces ----------
local function pill(text, fill, color)
  return ui.row({ fill = fill, radius = 5, paddingH = 5, paddingV = 1, align = "center" }, {
    ui.label({ text = text, fontSize = 11, fontWeight = "medium", color = color }),
  })
end

local FLAG_BADGES = {
  { field = "allow_when_locked", glyph = "lock", key = "flags.locked" },
  { field = "allow_when_inhibited", glyph = "shield", key = "flags.inhibited" },
  { field = "release", glyph = "arrow-up", key = "flags.release" },
}

local function flags(row)
  local out = {}
  for _, badge in ipairs(FLAG_BADGES) do
    if row[badge.field] then
      out[#out + 1] = ui.row({ tooltip = noctalia.tr(badge.key), align = "center" }, {
        ui.glyph({ name = badge.glyph, size = 12, color = "on_surface_variant" }),
      })
    end
  end
  if type(row.submap_transition) == "string" and row.submap_transition ~= "" then
    out[#out + 1] = ui.row({
      tooltip = noctalia.tr("flags.submap", { name = row.submap_transition }),
      align = "center",
    }, {
      ui.glyph({ name = "arrow-badge-right", size = 12, color = "on_surface_variant" }),
    })
  end
  return out
end

local function bindRow(entry)
  local row = entry.row
  local chord = {}
  if row.submap then
    chord[#chord + 1] = pill(row.submap, "secondary/0.16", "secondary")
  end
  local hasWheel = false
  local pills
  pills, hasWheel = rowPills(row)
  for _, part in ipairs(pills) do
    if part.mod then
      local role = part.role or "primary"
      chord[#chord + 1] = pill(part.text, role .. "/0.16", role)
    else
      chord[#chord + 1] = pill(part.text, "surface_container_high", "on_surface")
    end
  end

  local actionText = entry.label
  if entry.detail and entry.detail ~= "" then
    actionText = actionText .. " · " .. entry.detail
  end

  -- Noctalia rows can't wrap children, so split pills onto two lines ourselves.
  local splitChord = wrapText and (#chord > 3 or (#chord > 1 and hasWheel))

  local chordNode
  if splitChord then
    local half = math.ceil(#chord / 2)
    local first, second = {}, {}
    for index, part in ipairs(chord) do
      if index <= half then first[#first + 1] = part else second[#second + 1] = part end
    end
    chordNode = ui.column({ gap = 3, align = "start" }, {
      ui.row({ gap = 3, align = "center" }, first),
      ui.row({ gap = 3, align = "center" }, second),
    })
  else
    chordNode = ui.row({ gap = 3, align = "center" }, chord)
  end

  -- Eye-catching keybind glyph; secondary icons (flags, header) stay muted.
  -- wrap_text also lets the action label use up to three lines.
  local items = {
    ui.glyph({ name = rowIcon(entry.source or row), size = 14, color = "on_surface" }),
    chordNode,
    ui.label({ text = actionText, fontSize = 12, flexGrow = 1, maxLines = wrapText and 3 or 1 }),
  }
  for _, badge in ipairs(flags(row)) do
    items[#items + 1] = badge
  end

  return ui.row({
    key = entry.key or ("bind:" .. row.chord),
    gap = 8,
    align = "center",
    paddingV = compactEntries and 2 or 4,
    tooltip = row.action or row.release,
  }, items)
end

local function rowColumnsForNodes(nodes)
  local columns = {}
  for _, part in ipairs(chunk(nodes, rowColumns)) do
    columns[#columns + 1] = ui.column({ gap = compactEntries and 4 or 8, flexGrow = 1 }, part)
  end
  return ui.row({ gap = 12, align = "start" }, columns)
end

local function cardLineCount(entry)
  if isCollapsed(entry.group.key) and query == "" then return 1 end
  local rows = #entry.rows
  if rowColumns > 1 then rows = math.ceil(rows / rowColumns) end
  return 1 + rows
end

local function slice(list, first, last)
  local out = {}
  for index = first, last do out[#out + 1] = list[index] end
  return out
end

local function betterColumns(a, b)
  if b == nil then return true end
  if a.range ~= b.range then return a.range < b.range end
  if a.max ~= b.max then return a.max < b.max end
  return a.sumSquares < b.sumSquares
end

-- Contiguous order. Balance estimated line heights across columns without
-- reordering any cards.
local function packCards(groups, columns)
  local count = #groups
  if count == 0 then return {} end
  columns = math.max(1, math.min(columns, count))
  if columns == 1 then return { slice(groups, 1, count) } end

  local heights, prefix = {}, { [0] = 0 }
  for index, entry in ipairs(groups) do
    heights[index] = cardLineCount(entry)
    prefix[index] = prefix[index - 1] + heights[index]
  end

  local dp = { [0] = { [0] = { max = 0, min = math.huge, range = 0, sumSquares = 0 } } }

  for columnCount = 1, columns do
    dp[columnCount] = {}
    local first = columnCount
    local lastLimit = count - (columns - columnCount)
    for last = first, lastLimit do
      local best
      local splitFirst = columnCount - 1
      for split = splitFirst, last - 1 do
        local previous = dp[columnCount - 1][split]
        if previous then
          local height = prefix[last] - prefix[split]
          local maxHeight = math.max(previous.max, height)
          local minHeight = math.min(previous.min, height)
          local candidate = {
            max = maxHeight,
            min = minHeight,
            range = maxHeight - minHeight,
            sumSquares = previous.sumSquares + height * height,
            split = split,
          }
          if best == nil or betterColumns(candidate, best) then best = candidate end
        end
      end
      dp[columnCount][last] = best
    end
  end

  local cuts = { 0 }
  local last = count
  local columnCount = columns
  while columnCount > 1 do
    local split = dp[columnCount][last].split
    cuts[#cuts + 1] = split
    last = split
    columnCount = columnCount - 1
  end
  cuts[#cuts + 1] = count
  table.sort(cuts)

  local out = {}
  for index = 1, #cuts - 1 do
    out[#out + 1] = slice(groups, cuts[index] + 1, cuts[index + 1])
  end
  return out
end

local CARD_PROPS = {
  fill = "surface_container/0.55",
  radius = 10,
  border = "outline_variant/0.5",
  borderWidth = 1,
  padding = 8,
  gap = 8,
}

local function cardHeader(entry)
  local key = entry.group.key
  local hidden = isCollapsed(key) and query == ""
  local color = format.groupColor(entry.index)
  return ui.row({
    align = "center",
    gap = 8,
    onClick = function() toggle(key); scheduleRender() end,
    tooltip = hidden and noctalia.tr("panel.expand") or noctalia.tr("panel.collapse"),
  }, {
    ui.glyph({ name = hidden and "chevron-right" or "chevron-down", size = 14, color = "on_surface_variant" }),
    ui.box({ width = 3, height = 16, radius = 2, fill = color }),
    ui.label({ text = entry.name, fontSize = 13, fontWeight = "semibold", flexGrow = 1 }),
    ui.label({ text = tostring(entry.count or #entry.rows), fontSize = 11, color = "on_surface_variant" }),
  })
end

local function cardProps(entry)
  local props = {}
  for key, value in pairs(CARD_PROPS) do props[key] = value end
  props.key = entry.group.key
  return props
end

-- ---------- status ----------
local function warningLines()
  local items = {}
  local optional = 0
  local rest = {}
  for _, warning in ipairs(result.warnings or {}) do
    if warning.kind == "missing_optional" then
      optional = optional + 1
    else
      rest[#rest + 1] = warning
    end
  end

  local function add(text, isError)
    items[#items + 1] = ui.row({ gap = 6, align = "start", paddingV = 2 }, {
      ui.glyph({ name = "alert-triangle", size = 13, color = isError and "error" or "tertiary" }),
      ui.label({ text = text, fontSize = 11, maxLines = 2, flexGrow = 1,
        color = isError and "error" or "on_surface_variant" }),
    })
  end

  if optional > 0 then
    add(noctalia.tr("notice.optional_missing", { count = optional }), false)
  end

  local shown, extra = 0, 0
  for _, warning in ipairs(rest) do
    if shown >= 3 then
      extra = extra + 1
    else
      shown = shown + 1
      if warning.kind == "parse" then
        add(noctalia.tr("notice.parse_error", {
          path = warning.path or "", line = warning.line or 1, col = warning.col or 1,
          message = warning.message or "",
        }), true)
      elseif warning.kind == "missing_required" then
        add(noctalia.tr("notice.required_missing", { path = warning.path or "" }), true)
      elseif warning.kind == "cycle" then
        add(noctalia.tr("notice.cycle", { path = warning.path or "" }), false)
      elseif warning.kind == "limit" then
        add(noctalia.tr("notice.limit", { path = warning.path or "" }), true)
      elseif warning.kind == "budget" then
        add(noctalia.tr("notice.budget", {
          path = warning.path or "", from = warning.from or "",
        }), true)
      elseif warning.kind == "marker" then
        add(noctalia.tr("notice.marker", { message = warning.message or "" }), false)
      elseif warning.kind == "used_fallback" then
        add(noctalia.tr("notice.used_fallback", { path = warning.path or "" }), false)
      end
    end
  end
  if extra > 0 then
    add(noctalia.tr("notice.more", { count = extra }), false)
  end

  return items
end

local function nothing()
  local items
  if loadError then
    items = {
      ui.glyph({ name = loadError.kind == "parse" and "alert-triangle" or "search",
        size = 30, color = loadError.kind == "parse" and "error" or "on_surface_variant" }),
      ui.label({
        text = loadError.kind == "parse" and noctalia.tr("empty.parse_title") or noctalia.tr("empty.no_config_title"),
        fontSize = 15, fontWeight = "semibold", textAlign = "center",
      }),
      ui.label({
        text = loadError.kind == "parse"
          and noctalia.tr("notice.parse_error", {
            path = loadError.path or "", line = loadError.line or 1,
            col = loadError.col or 1, message = loadError.message or "",
          })
          or noctalia.tr("empty.no_config_body"),
        fontSize = 12, color = "on_surface_variant", textAlign = "center", maxLines = 3,
      }),
    }

    local tried = loadError.tried or {}
    if #tried > 0 then
      items[#items + 1] = ui.label({ text = noctalia.tr("empty.paths"), fontSize = 11,
        fontWeight = "medium", color = "on_surface_variant" })
      for index = 1, math.min(#tried, 5) do
        items[#items + 1] = ui.label({ text = tried[index], fontSize = 10,
          color = "on_surface_variant", maxLines = 1 })
      end
    end

    items[#items + 1] = ui.button({
      key = "settings", text = noctalia.tr("empty.open_settings"), variant = "secondary",
      onClick = function() noctalia.openSettings() end,
    })
  else
    items = {
      ui.glyph({ name = "keyboard", size = 28, color = "on_surface_variant" }),
      ui.label({ text = noctalia.tr("panel.no_binds"), fontSize = 12,
        color = "on_surface_variant", textAlign = "center" }),
    }
  end

  return ui.column({ flexGrow = 1, align = "center", justify = "center",
    gap = 8, paddingV = 40 }, items)
end

-- ---------- layout ----------
local function header(shown)
  local subtitle = noctalia.tr("panel.read_only")
  local path
  if result then
    path = result.path
    if query ~= "" then
      subtitle = noctalia.tr("panel.matches", { shown = shown, total = result.rows })
    else
      subtitle = noctalia.tr("panel.subtitle", {
        count = result.rows, groups = #result.groups, files = #result.files,
      })
    end
  end

  return ui.row({ align = "center", gap = 10 }, {
    ui.row({ width = 36, height = 36, fill = "primary/0.14", radius = 10,
      align = "center", justify = "center" }, {
      ui.glyph({ name = "keyboard", size = 20, color = "primary" }),
    }),
    ui.column({ flexGrow = 1, gap = 1 }, {
      ui.label({ text = noctalia.tr("panel.title"), fontSize = 16, fontWeight = "bold" }),
      ui.row({ gap = 0, tooltip = path }, {
        ui.label({ text = subtitle, fontSize = 11, color = "on_surface_variant",
          maxLines = 1 }),
      }),
    }),
    ui.button({ key = "refresh", glyph = "refresh", variant = "ghost",
      tooltip = noctalia.tr("panel.refresh"), onClick = function() scheduleReload(true) end }),
    ui.button({ key = "close", glyph = "close", variant = "ghost",
      tooltip = noctalia.tr("panel.close"), onClick = function() panel.close() end }),
  })
end

local function search()
  local items = {
    ui.glyph({ name = "search", size = 16, color = "on_surface_variant" }),
    ui.input({
      key = "search_" .. searchRev,
      value = query,
      placeholder = noctalia.tr("panel.search"),
      flexGrow = 1,
      controlSize = "md",
      focus = true,
      onChange = function(value)
        query = value
        listRev = listRev + 1
        scheduleRender()
      end,
    }),
  }
  if query ~= "" then
    items[#items + 1] = ui.button({ key = "clear", glyph = "x", variant = "ghost",
      tooltip = noctalia.tr("panel.clear"),
      onClick = function()
        query = ""
        searchRev = searchRev + 1
        listRev = listRev + 1
        scheduleRender()
      end })
  end
  return ui.row({ gap = 8, align = "center" }, items)
end

local function body(groups, cardsNode)
  local items = {}
  if result then
    local warnings = warningLines()
    if #warnings > 0 then
      items[#items + 1] = ui.column({ gap = 2 }, warnings)
    end
  end

  if not result then
    items[#items + 1] = nothing()
  elseif #groups == 0 then
    items[#items + 1] = ui.column({ flexGrow = 1, align = "center", justify = "center",
      gap = 8, paddingV = 32 }, {
      ui.glyph({ name = "search", size = 26, color = "on_surface_variant" }),
      ui.label({
        text = query ~= "" and noctalia.tr("panel.no_matches") or noctalia.tr("panel.no_binds"),
        fontSize = 12, color = "on_surface_variant", textAlign = "center",
      }),
    })
  else
    items[#items + 1] = ui.scroll({ key = "scroll_" .. listRev, flexGrow = 1 },
      { cardsNode })
  end

  return items
end

-- Building every row in one callback can cross the host's 25 ms script budget
-- once a config has enough binds. Build the tree over frames: filter a few
-- rows, then add rows to the current card, until the per-frame row budget is
-- spent. The finished tree is still submitted with one panel.render().
local BUILD_ROWS_PER_FRAME = 16

local function makeCardsJob(groups, shown)
  local parts
  if optimizeColumnHeights then
    parts = packCards(groups, cardColumns)
  else
    parts = chunk(groups, cardColumns)
  end
  local columns = {}
  for index = 1, #parts do columns[index] = {} end
  return {
    phase = "cards",
    groups = groups,
    shown = shown,
    parts = parts,
    columns = columns,
    partIndex = 1,
    entryIndex = 1,
    card = nil,
  }
end

local function newBuildJob()
  if not result then return makeCardsJob({}, 0) end
  return {
    phase = "filter",
    needle = query:gsub("^%s+", ""):gsub("%s+$", ""):lower(),
    groupIndex = 1,
    rowIndex = 1,
    groups = {},
    shown = 0,
    current = nil,
  }
end

-- Returns true when filtering is complete.
local function advanceFilter(job)
  local built = 0
  while job.groupIndex <= #result.groups do
    local group = result.groups[job.groupIndex]
    if job.current == nil then
      local name = group.ungrouped and noctalia.tr("panel.ungrouped") or group.name
      job.current = {
        group = group,
        name = name,
        nameLower = name:lower(),
        index = job.groupIndex,
        rows = {},
      }
    end
    local current = job.current

    while job.rowIndex <= #group.rows and built < BUILD_ROWS_PER_FRAME do
      local entry = matchRow(job.needle, current.nameLower, group.rows[job.rowIndex])
      if entry then current.rows[#current.rows + 1] = entry end
      job.rowIndex = job.rowIndex + 1
      built = built + 1
    end
    if job.rowIndex <= #group.rows then return false end

    if #current.rows > 0 then
      job.groups[#job.groups + 1] = {
        group = current.group,
        name = current.name,
        index = current.index,
        count = #current.rows,
        rows = format.compact(current.rows),
      }
      job.shown = job.shown + #current.rows
    end
    job.current = nil
    job.groupIndex = job.groupIndex + 1
    job.rowIndex = 1
    if built >= BUILD_ROWS_PER_FRAME then return false end
  end
  return true
end

-- Advance to the next card, skipping past the end of each packed column.
local function nextCard(job)
  while job.partIndex <= #job.parts do
    local part = job.parts[job.partIndex]
    local entry = part[job.entryIndex]
    if entry then
      job.card = {
        entry = entry,
        hidden = isCollapsed(entry.group.key) and query == "",
        rowIndex = 1,
        rowNodes = {},
      }
      return true
    end
    job.partIndex = job.partIndex + 1
    job.entryIndex = 1
  end
  return false
end

-- Returns true when the tree is complete.
local function advanceBuild(job)
  local built = 0
  while true do
    if job.card == nil and not nextCard(job) then return true end
    local build = job.card
    local rows = build.entry.rows

    if not build.hidden then
      while build.rowIndex <= #rows and built < BUILD_ROWS_PER_FRAME do
        build.rowNodes[#build.rowNodes + 1] = bindRow(rows[build.rowIndex])
        build.rowIndex = build.rowIndex + 1
        built = built + 1
      end
      if build.rowIndex <= #rows then return false end
    end

    local children = { cardHeader(build.entry) }
    if not build.hidden then
      children[#children + 1] = rowColumnsForNodes(build.rowNodes)
    end
    job.columns[job.partIndex][#job.columns[job.partIndex] + 1] =
      ui.column(cardProps(build.entry), children)
    job.card = nil
    job.entryIndex = job.entryIndex + 1
    if built >= BUILD_ROWS_PER_FRAME then return false end
  end
end

local function assembledCards(job)
  local columns = {}
  for _, nodes in ipairs(job.columns) do
    columns[#columns + 1] = ui.column({ gap = 12, flexGrow = 1 }, nodes)
  end
  return ui.row({ gap = 12, align = "start" }, columns)
end

local function finishBuild(job)
  local children = { header(job.shown), search() }
  for _, item in ipairs(body(job.groups, assembledCards(job))) do
    children[#children + 1] = item
  end
  panel.render(ui.column({ flexGrow = 1, gap = 12 }, children))
end

function onOpen(_context)
  panelOpen = true
  generation = generation + 1
  query = ""
  searchRev = searchRev + 1
  forceReload = false
  panel.render(ui.column({ flexGrow = 1, gap = 12 }, {
    header(0),
    search(),
    ui.row({ flexGrow = 1, align = "center", justify = "center", gap = 8 }, {
      ui.glyph({ name = "keyboard", size = 24, color = "on_surface_variant" }),
      ui.label({ text = noctalia.tr("panel.loading"), fontSize = 12,
        color = "on_surface_variant" }),
    }),
  }))
  scheduleReload()
end

local function hasSpawnActions(res)
  if not res then return false end
  for _, group in ipairs(res.groups or {}) do
    for _, row in ipairs(group.rows or {}) do
      local action = tostring(row.action or row.release or ""):lower()
      if action:sub(1, 6) == "spawn " or action:sub(1, 15) == "spawn-floating " then
        return true
      end
    end
  end
  return false
end

function onFrameTick(_delta)
  if reloadPending then
    -- One frame for the read so it cannot share a budget with the render.
    reloadPending = false
    listRev = listRev + 1
    readSettings()
    plugins.clear()
    clearRowCache()

    local mainPath, tested, fromSystem = config.resolve({ path = configPath })
    local cached = cachedResult(mainPath)
    if cached then
      result, loadError = cached, nil
    else
      result, loadError = config.load({
        path = configPath,
        scanIncludes = scanIncludes,
        mainPath = mainPath,
        tested = tested,
        fromSystem = fromSystem,
      })
      if result then
        memoryCache = cache.capture(result, cacheSettings())
        cacheSavePending = memoryCache ~= nil
      else
        memoryCache = nil
        cacheSavePending = false
      end
    end
    forceReload = false

    -- Build the read-only .desktop icon index in its own frame, never render.
    desktopPending = hasSpawnActions(result) and not desktop.ready()
    panel.setNeedsFrameTick(true)
    return
  end

  -- Persisting is deferred so encode + write never share a frame with the read.
  if cacheSavePending then
    cacheSavePending = false
    if memoryCache then
      local ok, writeError = cache.write(memoryCache)
      if not ok and noctalia.log then
        noctalia.log("umbriel-keybinds: cache write failed: " .. tostring(writeError))
      end
    end
    panel.setNeedsFrameTick(true)
    return
  end

  if desktopPending then
    if not desktop.ready() then
      -- Never block the first render on the .desktop index; rows fall back to
      -- their normal glyphs until the scan finishes, then redraw once. Each
      -- callback is bound to the open generation so stale completions are ignored.
      local callbackGeneration = generation
      local queued = desktop.ensureAsync(function()
        if not panelOpen or callbackGeneration ~= generation then return end
        desktopPending = false
        clearRowCache()
        scheduleRender()
      end)
      if not queued then desktopPending = false end
    else
      desktopPending = false
    end
  end

  if not renderPending then
    panel.setNeedsFrameTick(false)
    return
  end

  renderPending = false
  if buildJob == nil then buildJob = newBuildJob() end
  if buildJob.phase == "filter" then
    if not advanceFilter(buildJob) then
      renderPending = true
      panel.setNeedsFrameTick(true)
      return
    end
    buildJob = makeCardsJob(buildJob.groups, buildJob.shown)
    renderPending = true
    panel.setNeedsFrameTick(true)
    return
  end
  if advanceBuild(buildJob) then
    local job = buildJob
    buildJob = nil
    finishBuild(job)
    panel.setNeedsFrameTick(false)
  else
    renderPending = true
    panel.setNeedsFrameTick(true)
  end
end

-- Plugin settings can change while the panel stays alive; re-read them and
-- rebuild instead of waiting for the next open.
function onConfigChanged()
  readSettings()
  scheduleReload()
end

function onClose()
  panelOpen = false
  generation = generation + 1
  buildJob = nil
  renderPending = false
  reloadPending = false
  desktopPending = false
  forceReload = false
  panel.setNeedsFrameTick(false)
end
