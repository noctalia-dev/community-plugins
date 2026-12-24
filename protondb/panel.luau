--!nonstrict
-- ProtonDB panel: search the Steam store, pick a game, read its ProtonDB summary.

-- Steam's public store search endpoint. Only results with type "app" become
-- game rows; other store entry types are skipped.
local STEAM_SEARCH_URL = "https://store.steampowered.com/api/storesearch/?term=%s&l=english&cc=US"
-- ProtonDB summary JSON for one Steam App ID (rating, score, totals, confidence).
local PROTONDB_URL = "https://www.protondb.com/api/v1/reports/summaries/%s.json"
-- Report counts double as the signing input for the static report page URLs.
local PROTONDB_COUNTS_URL = "https://www.protondb.com/data/counts.json"
local PROTONDB_REPORTS_URL = "https://www.protondb.com/data/reports/%s/app/%s.json"

local CACHE_TTL_MS = 12 * 60 * 60 * 1000 -- Cached ratings expire after 12 hours.
local COUNTS_TTL_MS = 5 * 60 * 1000 -- counts.json changes as new reports arrive.
local DEBOUNCE_MS = 260 -- Pause in typing before a Steam search fires.
local FALLBACK_MAX_RESULTS = 12
local REPORT_VISIBLE_STEP = 10 -- Cards revealed per "Show more"; API pages hold more.

-- UI tab id -> ProtonDB reports directory slug. The table order is the tab order.
local REPORT_TABS = {
  { id = "all", slug = "all-devices", labelKey = "reports.tab.all" },
  { id = "pc", slug = "pc", labelKey = "reports.tab.pc" },
  { id = "steam_deck", slug = "steam-deck", labelKey = "reports.tab.steam_deck" },
  { id = "chromeos", slug = "chrome-os", labelKey = "reports.tab.chromeos" },
}

local REPORT_TAB_INDEX = {
  all = 0,
  pc = 1,
  steam_deck = 2,
  chromeos = 3,
}

local REPORT_DEVICE_KEYS = {
  pc = "reports.device.pc",
  steamDeck = "reports.device.steam_deck",
  chromeOs = "reports.device.chromeos",
}

-- Per-topic note fields rendered under a report's verdict and concluding notes.
local REPORT_NOTE_FIELDS = {
  { key = "performanceFaults", labelKey = "reports.field.performance" },
  { key = "graphicalFaults", labelKey = "reports.field.graphics" },
  { key = "stabilityFaults", labelKey = "reports.field.stability" },
  { key = "windowingFaults", labelKey = "reports.field.windowing" },
  { key = "inputFaults", labelKey = "reports.field.input" },
  { key = "audioFaults", labelKey = "reports.field.audio" },
  { key = "saveGameFaults", labelKey = "reports.field.saving" },
  { key = "significantBugs", labelKey = "reports.field.bugs" },
  { key = "batteryPerformance", labelKey = "reports.field.battery" },
  { key = "readability", labelKey = "reports.field.readability" },
  { key = "onlineMultiplayerAppraisal", labelKey = "reports.field.multiplayer" },
  { key = "tinkerOverride", labelKey = "reports.field.tinkering" },
  { key = "customizationsUsed", labelKey = "reports.field.customizations" },
  { key = "controlLayoutCustomization", labelKey = "reports.field.controls" },
  { key = "extra", labelKey = "reports.field.extra" },
}

local TIER_STYLES = {
  platinum = { color = "#8ec5d6", glyph = "diamond" },
  gold = { color = "#e0b341", glyph = "trophy" },
  silver = { color = "#9aa7b4", glyph = "medal" },
  bronze = { color = "#c9793f", glyph = "award" },
  borked = { color = "#d9534f", glyph = "alert-triangle" },
}

local CONFIDENCE_KEYS = {
  strong = true,
  good = true,
  fair = true,
  moderate = true,
  low = true,
  weak = true,
  high = true,
}

local function tr(key, subst)
  if subst ~= nil then
    return noctalia.tr(key, subst)
  end
  return noctalia.tr(key)
end

local function trp(key, count, subst)
  local params = {}
  if type(subst) == "table" then
    for name, value in pairs(subst) do
      params[name] = value
    end
  end
  params.count = count
  return noctalia.trp(key, count, params)
end

local function trimmed(value)
  return noctalia.string.trim(tostring(value or ""))
end

local function titleCase(value)
  local text = tostring(value or "")
  if text == "" then return "" end
  return string.upper(string.sub(text, 1, 1)) .. string.sub(text, 2)
end

local function tierLabel(raw)
  local key = string.lower(trimmed(raw))
  if key == "" then return tr("tier.unknown") end
  if TIER_STYLES[key] ~= nil then return tr("tier." .. key) end
  return titleCase(key)
end

local function tierValue(raw)
  if trimmed(raw) == "" then return "—" end
  return tierLabel(raw)
end

local function tierStyle(raw)
  local key = string.lower(trimmed(raw))
  return TIER_STYLES[key] or { color = "#9aa7b4", glyph = "help-circle" }
end

local function confidenceLabel(raw)
  local key = string.lower(trimmed(raw))
  if key == "" then return tr("confidence.unknown") end
  if CONFIDENCE_KEYS[key] then return tr("confidence." .. key) end
  return titleCase(key)
end

local function percent(score)
  local value = tonumber(score) or 0
  return math.round(math.clamp(value, 0, 1) * 100)
end

local function fraction(score)
  local value = tonumber(score) or 0
  return math.clamp(value, 0, 1)
end

local function reportsHttpError(status)
  if status == 0 then
    return tr("reports.error.unreachable")
  end
  return tr("reports.error.http", { status = status })
end

-- ProtonDB serves reports as static files whose names are checksummed from the
-- current counts.json total/timestamp and the requested page. This mirrors the
-- site's client helper. A stale counts/key pair makes the file return 404.
local function checksum(value)
  local acc = 0
  local text = tostring(value) .. "m"
  for i = 1, #text do
    acc = (acc * 31 + string.byte(text, i)) % 4294967296
  end
  -- Mirror signed 32-bit arithmetic before taking the absolute value.
  if acc >= 2147483648 then
    acc = acc - 4294967296
  end
  return math.abs(acc)
end

local function keyedPart(first, second, modulus)
  return string.format("%.0f", second) .. "p" .. string.format("%.0f", first * (second % modulus))
end

local function reportFileKey(appId, page, totalReports, timestamp)
  local source = "p"
    .. keyedPart(appId, totalReports, timestamp)
    .. "*vRT"
    .. keyedPart(page, appId, timestamp)
    .. "undefined"
  return string.format("%.0f", checksum(source))
end

-- Report timestamps are Unix seconds; render them as compact relative ages.
local function relativeTime(timestamp)
  local seconds = tonumber(timestamp)
  if seconds == nil then return "" end
  local elapsed = math.max(0, os.time() - seconds)
  if elapsed < 60 then return tr("reports.time.just_now") end
  local minutes = math.floor(elapsed / 60)
  if minutes < 60 then return trp("reports.time.minutes", minutes) end
  local hours = math.floor(minutes / 60)
  if hours < 24 then return trp("reports.time.hours", hours) end
  local days = math.floor(hours / 24)
  if days < 7 then return trp("reports.time.days", days) end
  if days < 30 then return trp("reports.time.weeks", math.floor(days / 7)) end
  if days < 365 then return trp("reports.time.months", math.floor(days / 30)) end
  return trp("reports.time.years", math.floor(days / 365))
end

-- Panel state. The runtime stays alive while the panel is closed, so state
-- survives a close/reopen until the script reloads.
--
-- The *Seq counters are invalidation tokens for async callbacks: bumping one
-- before a new request or navigation makes responses from older requests no-ops.
-- The generation counters feed the search input's key so opening the panel or
-- returning from a result remounts it cleanly with the intended focus state.
local view = "search"
local panelIsOpen = false
local openGeneration = 0
local inputGeneration = 0

local query = ""
local results = {}
local searching = false
local searchError = nil
local pendingQuery = nil
local pendingAt = 0
local searchSeq = 0
local hoveredId = nil

local selected = nil
local summary = nil
local summaryLoading = false
local summaryRefreshing = false
local summaryError = nil
local summarySeq = 0

-- Reports are held only in memory: reportsEntry is the tab currently on screen,
-- reportsCache is keyed by game id then tab id, and countsCache avoids fetching
-- counts.json for every page while it is still fresh.
local reportsTab = "all"
local reportsEntry = nil
local reportsCache = {}
local reportsSeq = 0
local countsCache = nil
local countsFetchedAt = 0

local maxResults = tonumber(noctalia.getConfig("max_results")) or FALLBACK_MAX_RESULTS
maxResults = math.clamp(math.floor(maxResults), 5, 25)

-- Persisted summary cache: { [appId] = { summary = <API table>, fetchedAt = ms } }.
-- Each entry keeps its own fetch time so expired games refresh individually.
local cacheDir, cacheDirErr = noctalia.pluginDataDir()
local cachePath = cacheDir and (cacheDir .. "/summaries.json") or nil
if cacheDir == nil then
  noctalia.log(`summary cache disabled: {cacheDirErr}`)
end

local cache = {}
if cachePath ~= nil then
  local raw = noctalia.readFile(cachePath)
  if raw then
    local decoded = noctalia.json.decode(raw)
    if type(decoded) == "table" then
      cache = decoded
    end
  end
end

local render
local runSearch
local fetchSummary
local showGame
local setHover
local loadReportPage
local openReportTab

-- Small Steam store thumbnails are downloaded once into thumbs/<appid>.jpg.
-- thumbPending deduplicates requests while a download is in flight. A failed
-- download is not retried during this runtime; the row keeps its gamepad icon.
local thumbsDir = cacheDir and (cacheDir .. "/thumbs") or nil
if thumbsDir ~= nil then
  local ok, err = noctalia.mkdirAll(thumbsDir)
  if not ok then
    noctalia.log(`thumbnail cache disabled: {err}`)
    thumbsDir = nil
  end
end

local thumbReady = {}
local thumbPending = {}

local function thumbPathFor(id)
  if thumbsDir == nil then return nil end
  return thumbsDir .. "/" .. tostring(id) .. ".jpg"
end

local function ensureThumb(item)
  local key = tostring(item.id)
  if thumbReady[key] ~= nil then return end
  local path = thumbPathFor(item.id)
  if path == nil or item.imageUrl == "" then return end
  if noctalia.fileExists(path) then
    thumbReady[key] = path
    return
  end
  if thumbPending[key] then return end

  thumbPending[key] = true
  local accepted = noctalia.download(item.imageUrl, path, function(ok)
    thumbPending[key] = nil
    if not ok then
      noctalia.log(`thumbnail download failed for {item.id}`)
      return
    end
    thumbReady[key] = path
    if panelIsOpen and view == "search" then
      render()
    end
  end)
  if not accepted then
    thumbPending[key] = nil
  end
end

local function saveCache()
  if cachePath == nil then return end
  local encoded = noctalia.json.encode(cache)
  if encoded == nil then return end
  local ok, err = noctalia.writeFile(cachePath, encoded)
  if not ok then
    noctalia.log(`could not write summary cache: {err}`)
  end
end

-- Keep an already rendered summary if a refresh fails, appended as a notice;
-- a first-load failure becomes a full error card instead.
local function failSummary(title, body)
  summaryLoading = false
  summaryRefreshing = false
  noctalia.log(`protondb fetch failed: {body}`)
  if summary ~= nil then
    summaryError = { title = tr("result.error.refresh_title"), body = body }
  else
    summaryError = { title = title, body = body }
  end
  render()
end

-- UI building blocks

local function centered(node, gap)
  return ui.column({ flexGrow = 1, justify = "center", gap = gap or 0 }, { node })
end

local function appHeader()
  return ui.row({ align = "center", gap = 12 }, {
    ui.row({
      width = 40, height = 40, radius = 12, align = "center", justify = "center",
      fill = "primary/0.16", border = "primary/0.35", borderWidth = 1,
    }, {
      ui.glyph({ name = "device-gamepad-2", size = 20, color = "primary" }),
    }),
    ui.column({ gap = 1, flexGrow = 1 }, {
      ui.label({ text = tr("app.title"), fontSize = 19, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
      ui.label({ text = tr("app.tagline"), fontSize = 12, color = "on_surface_variant", maxLines = 1 }),
    }),
    ui.button({ glyph = "x", variant = "ghost", tooltip = tr("action.close"), onClick = "closePanel" }),
  })
end

local function searchBar()
  return ui.row({ gap = 8, align = "center" }, {
    ui.input({
      key = `query-{openGeneration}-{inputGeneration}`,
      value = query,
      placeholder = tr("search.placeholder"),
      fontSize = 15,
      controlSize = "lg",
      focus = true,
      selectAll = query ~= "",
      flexGrow = 1,
      onChange = "onQueryChanged",
      onSubmit = "onQuerySubmitted",
    }),
    ui.button({
      glyph = "search",
      variant = "primary",
      controlSize = "lg",
      tooltip = tr("search.button_tooltip"),
      onClick = "onSearchClicked",
    }),
  })
end

local function noticeCard(glyphName, title, body, tone, action)
  local content = {
    ui.row({ gap = 10, align = "start" }, {
      ui.glyph({ name = glyphName, size = 20, color = tone }),
      ui.column({ gap = 3, flexGrow = 1 }, {
        ui.label({ text = title, fontSize = 14, fontWeight = "bold", color = "on_surface", maxLines = 2 }),
        ui.label({ text = body, fontSize = 12, color = "on_surface_variant", maxLines = 5 }),
      }),
    }),
  }
  if action ~= nil then
    table.insert(content, ui.row({ justify = "end" }, { action }))
  end
  return ui.column({
    gap = 12, padding = 16, radius = 14,
    fill = "surface_container/0.45", border = "outline_variant/0.4", borderWidth = 1,
  }, content)
end

local function searchingCard()
  return ui.column({
    flexGrow = 1, align = "center", justify = "center", gap = 10, padding = 24,
    radius = 16, fill = "surface_container/0.42", border = "outline_variant/0.4", borderWidth = 1,
  }, {
    ui.glyph({ name = "loader", size = 28, color = "primary" }),
    ui.label({
      text = tr("search.searching", { query = trimmed(query) }),
      fontSize = 14, fontWeight = "medium", color = "on_surface", maxWidth = 320, maxLines = 2,
    }),
  })
end

local function emptyCard()
  local function step(number, key)
    return ui.row({ gap = 10, align = "center" }, {
      ui.row({
        width = 24, height = 24, radius = 12, align = "center", justify = "center",
        fill = "primary/0.16",
      }, {
        ui.label({ text = tostring(number), fontSize = 12, fontWeight = "bold", color = "primary" }),
      }),
      ui.label({ text = tr(key), fontSize = 13, color = "on_surface_variant", flexGrow = 1 }),
    })
  end

  return ui.column({
    flexGrow = 1, align = "center", justify = "center", gap = 12, padding = 24,
    radius = 16, fill = "surface_container/0.42", border = "outline_variant/0.4", borderWidth = 1,
  }, {
    ui.row({
      width = 56, height = 56, radius = 18, align = "center", justify = "center",
      fill = "primary/0.14",
    }, {
      ui.glyph({ name = "device-gamepad-2", size = 28, color = "primary" }),
    }),
    ui.label({
      text = tr("empty.title"), fontSize = 17, fontWeight = "bold", color = "on_surface",
      maxWidth = 320, maxLines = 2,
    }),
    ui.label({
      text = tr("empty.body"), fontSize = 13, color = "on_surface_variant",
      maxWidth = 340, maxLines = 4,
    }),
    ui.separator({ spacing = 2 }),
    ui.column({ gap = 8, width = 300 }, {
      step(1, "empty.step1"),
      step(2, "empty.step2"),
      step(3, "empty.step3"),
    }),
  })
end

local function resultRow(item)
  local hovered = hoveredId == item.id
  local accent = hovered and "primary" or "on_surface_variant"
  local thumb = thumbReady[tostring(item.id)]
  local preview
  if thumb ~= nil then
    preview = ui.image({
      key = "thumb-" .. item.id,
      path = thumb,
      width = 68,
      height = 36,
      radius = 8,
      fit = "cover",
      border = hovered and "primary/0.5" or "outline_variant/0.45",
      borderWidth = 1,
    })
  else
    preview = ui.row({
      key = "thumb-fallback-" .. item.id,
      width = 68, height = 36, radius = 8, align = "center", justify = "center",
      fill = hovered and "primary/0.20" or "surface_container_high/0.65",
      border = hovered and "primary/0.45" or "outline_variant/0.4",
      borderWidth = 1,
    }, {
      ui.glyph({ name = "device-gamepad-2", size = 18, color = accent }),
    })
  end

  return ui.row({
    key = "game-" .. item.id,
    align = "center",
    gap = 12,
    padding = 10,
    radius = 12,
    fill = hovered and "surface_container_high/0.75" or "surface_container/0.45",
    border = hovered and "primary/0.45" or "outline_variant/0.4",
    borderWidth = 1,
    onClick = function() showGame(item) end,
    onHover = function(state) setHover(item.id, state == "true") end,
  }, {
    preview,
    ui.column({ gap = 1, flexGrow = 1 }, {
      ui.label({
        text = item.name, fontSize = 14, fontWeight = "medium",
        color = "on_surface", maxLines = 1,
      }),
      ui.label({
        text = tr("result.app_id", { id = item.id }), fontSize = 11,
        color = "on_surface_variant", maxLines = 1,
      }),
    }),
    ui.glyph({ name = "chevron-right", size = 16, color = accent }),
  })
end

local function searchView()
  local children = { appHeader(), searchBar() }
  local q = trimmed(query)

  if searching then
    table.insert(children, searchingCard())
  elseif searchError ~= nil then
    table.insert(children, centered(noticeCard(
      "alert-triangle",
      tr("search.error.title"),
      searchError,
      "error",
      ui.button({
        text = tr("search.retry"),
        glyph = "refresh",
        variant = "secondary",
        onClick = "onSearchClicked",
      })
    )))
  elseif #results > 0 then
    table.insert(children, ui.row({ align = "center", gap = 8 }, {
      ui.label({
        text = noctalia.trp("results.count", #results),
        fontSize = 12, fontWeight = "medium",
        color = "on_surface_variant", flexGrow = 1,
      }),
      ui.label({
        text = tr("search.results_hint"),
        fontSize = 11, color = "on_surface_variant",
      }),
    }))
    local rows = {}
    for _, item in ipairs(results) do
      local game = item
      table.insert(rows, resultRow(game))
    end
    table.insert(children, ui.scroll({ flexGrow = 1, gap = 8 }, rows))
  elseif #q >= 2 then
    table.insert(children, centered(noticeCard(
      "search",
      tr("search.no_results.title"),
      tr("search.no_results.body", { query = q }),
      "on_surface_variant"
    )))
  else
    table.insert(children, emptyCard())
  end

  table.insert(children, ui.row({ justify = "center" }, {
    ui.label({
      text = tr("search.footer"),
      fontSize = 11, color = "on_surface_variant", maxLines = 1,
    }),
  }))

  return ui.column({ flexGrow = 1, gap = 12 }, children)
end

local function resultHeader()
  local name = selected and selected.name or ""
  local id = selected and selected.id or 0
  return ui.row({ align = "center", gap = 10 }, {
    ui.button({
      glyph = "arrow-left",
      variant = "ghost",
      tooltip = tr("action.back"),
      onClick = "backToResults",
    }),
    ui.column({ gap = 1, flexGrow = 1 }, {
      ui.label({
        text = name, fontSize = 17, fontWeight = "bold",
        color = "on_surface", maxLines = 2,
      }),
      ui.label({
        text = tr("result.app_id", { id = id }), fontSize = 12,
        color = "on_surface_variant", maxLines = 1,
      }),
    }),
    ui.button({ glyph = "x", variant = "ghost", tooltip = tr("action.close"), onClick = "closePanel" }),
  })
end

local function summaryHero(style)
  return ui.column({
    gap = 14, padding = 18, radius = 16,
    fill = "surface_container/0.55",
    border = style.color .. "66", borderWidth = 1,
  }, {
    ui.row({ align = "center", gap = 18 }, {
      ui.ring({
        progress = fraction(summary.score),
        fill = style.color,
        track = "surface_container_high/0.85",
        thickness = 9,
        width = 96,
        height = 96,
      }),
      ui.column({ gap = 4, flexGrow = 1 }, {
        ui.label({ text = tr("result.score_label"), fontSize = 11, color = "on_surface_variant" }),
        ui.row({ align = "center", gap = 8 }, {
          ui.glyph({ name = style.glyph, size = 22, color = style.color }),
          ui.label({
            text = tierLabel(summary.tier), fontSize = 26, fontWeight = "heavy",
            color = "on_surface", maxLines = 1,
          }),
        }),
        ui.label({
          text = tr("result.score", { score = percent(summary.score) }),
          fontSize = 14, color = "on_surface_variant",
        }),
      }),
    }),
  })
end

local function statCard(labelKey, valueText, valueColor)
  return ui.column({
    flexGrow = 1, gap = 3, padding = 12, radius = 12,
    fill = "surface_container/0.45",
    border = "outline_variant/0.4", borderWidth = 1,
  }, {
    ui.label({ text = tr(labelKey), fontSize = 11, color = "on_surface_variant" }),
    ui.label({
      text = valueText, fontSize = 15, fontWeight = "bold",
      color = valueColor or "on_surface", maxLines = 1,
    }),
  })
end

-- Summary body: first load is a loading card, while a refresh failure keeps the
-- stale summary visible and appends the error notice below the stats.
local function summaryContent()
  if summary == nil then
    if summaryError ~= nil then
      return noticeCard("alert-triangle", summaryError.title, summaryError.body, "error")
    end
    return ui.column({
      minHeight = 190, align = "center", justify = "center", gap = 10, padding = 22,
      radius = 16, fill = "surface_container/0.45",
      border = "outline_variant/0.4", borderWidth = 1,
    }, {
      ui.glyph({ name = "loader", size = 28, color = "primary" }),
      ui.label({
        text = tr("result.loading.title"), fontSize = 16, fontWeight = "bold",
        color = "on_surface",
      }),
      ui.label({
        text = tr("result.loading.body"), fontSize = 12, color = "on_surface_variant",
        maxWidth = 300, maxLines = 3,
      }),
    })
  end

  local style = tierStyle(summary.tier)
  local bestRaw = trimmed(summary.bestReportedTier)
  local trendRaw = trimmed(summary.trendingTier)
  local bestStyle = tierStyle(bestRaw)
  local trendStyle = tierStyle(trendRaw)
  local total = tonumber(summary.total)
  local totalText = total and tostring(math.floor(total)) or "—"

  local children = {
    summaryHero(style),
    ui.row({ gap = 8 }, {
      statCard("result.stat.best", tierValue(bestRaw), bestRaw ~= "" and bestStyle.color or "on_surface"),
      statCard("result.stat.trending", tierValue(trendRaw), trendRaw ~= "" and trendStyle.color or "on_surface"),
    }),
    ui.row({ gap = 8 }, {
      statCard("result.stat.reports", totalText, "on_surface"),
      statCard("result.stat.confidence", confidenceLabel(summary.confidence), "on_surface"),
    }),
    ui.label({
      text = tr("result.legend"), fontSize = 12, color = "on_surface_variant",
      maxLines = 4,
    }),
  }

  if summaryRefreshing then
    table.insert(children, ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "loader", size = 14, color = "primary" }),
      ui.label({ text = tr("result.refreshing"), fontSize = 12, color = "on_surface_variant" }),
    }))
  end

  if summaryError ~= nil then
    table.insert(children, noticeCard("alert-triangle", summaryError.title, summaryError.body, "error"))
  end

  return ui.column({ gap = 12 }, children)
end

local function resultActions()
  local busy = summaryLoading or summaryRefreshing
  return ui.row({ gap = 8, align = "center" }, {
    ui.button({
      key = "refresh",
      text = summaryRefreshing and tr("action.refreshing") or tr("action.refresh"),
      glyph = "refresh",
      variant = "secondary",
      enabled = not busy and selected ~= nil,
      flexGrow = 1,
      onClick = "refreshSelected",
    }),
    ui.button({
      key = "copy-id",
      text = tr("action.copy_id"),
      glyph = "copy",
      variant = "ghost",
      enabled = selected ~= nil,
      flexGrow = 1,
      onClick = "copyAppId",
    }),
  })
end

local function noteText(notes, key)
  if type(notes) ~= "table" then return "" end
  local value = notes[key]
  if type(value) ~= "string" then return "" end
  return trimmed(value)
end

local function protonLabel(resp)
  local variant = string.lower(trimmed(resp.variant))
  local version = trimmed(resp.protonVersion)
  local custom = trimmed(resp.customProtonVersion)
  if custom ~= "" then return custom end
  if variant == "experimental" then return tr("reports.proton.experimental") end
  if variant == "ge" then
    if version ~= "" then return tr("reports.proton.ge_version", { version = version }) end
    return tr("reports.proton.ge")
  end
  if variant == "notlisted" or variant == "not_listed" then
    if version ~= "" then return tr("reports.proton.version", { version = version }) end
    return tr("reports.proton.custom")
  end
  if version ~= "" then return tr("reports.proton.version", { version = version }) end
  return tr("reports.proton.unknown")
end

local function reportHasTweaks(resp)
  if trimmed(resp.launchOptions) ~= "" then return true end
  if trimmed(resp.customProtonVersion) ~= "" then return true end
  if string.lower(trimmed(resp.tinkerOverride)) == "yes" then return true end
  if string.lower(trimmed(resp.didChangeControlLayout)) == "yes" then return true end
  local variant = string.lower(trimmed(resp.variant))
  return variant == "experimental" or variant == "ge" or variant == "notlisted" or variant == "not_listed"
end

-- In the ALL tab, prefix the reporter meta line with the report's device label.
-- Tally and playtime are optional fields and are omitted when absent.
local function reportMetaLine(report, tabId)
  local parts = {}
  local device = type(report.device) == "table" and report.device or {}
  if tabId == "all" then
    local key = REPORT_DEVICE_KEYS[tostring(device.hardwareType or "")]
    if key ~= nil then table.insert(parts, tr(key)) end
  end

  local contributor = type(report.contributor) == "table" and report.contributor or {}
  local tally = tonumber(contributor.reportTally) or 0
  if tally > 0 then table.insert(parts, trp("reports.count", tally)) end

  local steam = type(contributor.steam) == "table" and contributor.steam or {}
  if steam.owned == true then
    local playtime = tonumber(steam.playtime) or 0
    if playtime > 0 then
      local hours = math.floor(playtime / 60)
      if hours >= 1 then
        table.insert(parts, tr("reports.hours_played", { hours = hours }))
      else
        table.insert(parts, tr("reports.under_hour"))
      end
    else
      table.insert(parts, tr("reports.owned"))
    end
  elseif steam.owned == false then
    table.insert(parts, tr("reports.not_owned"))
  end
  return table.concat(parts, " · ")
end

local function reportHardware(report)
  local device = type(report.device) == "table" and report.device or {}
  local inferred = type(device.inferred) == "table" and device.inferred or {}
  local steam = type(inferred.steam) == "table" and inferred.steam or {}
  local osName = trimmed(steam.os)
  local gpu = trimmed(steam.gpu)
  local ram = trimmed(steam.ram)
  local parts = {}
  if gpu ~= "" then table.insert(parts, gpu) end
  if ram ~= "" then table.insert(parts, tr("reports.ram", { ram = ram })) end
  return osName, table.concat(parts, " · ")
end

-- Report cards intentionally show reporter text only: no avatar URLs are
-- downloaded or rendered. Only an explicit verdict of "no" is negative, and
-- launch options/custom Proton/tinkering flags get a compact tool badge.
local function reportCard(report, index)
  local contributor = type(report.contributor) == "table" and report.contributor or {}
  local steam = type(contributor.steam) == "table" and contributor.steam or {}
  local resp = type(report.responses) == "table" and report.responses or {}
  local notes = type(resp.notes) == "table" and resp.notes or {}

  local nickname = trimmed(steam.nickname)
  if nickname == "" or string.lower(nickname) == "unknown" then
    nickname = tr("reports.anonymous")
  end

  local identity = {
    ui.label({
      text = nickname, fontSize = 13, fontWeight = "bold",
      color = "on_surface", maxLines = 1,
    }),
  }
  local meta = reportMetaLine(report, reportsTab)
  if meta ~= "" then
    table.insert(identity, ui.label({
      text = meta, fontSize = 11, color = "on_surface_variant", maxLines = 1,
    }))
  end

  local headerChildren = {
    ui.column({ gap = 2, flexGrow = 1 }, identity),
  }
  local whenText = relativeTime(report.timestamp)
  if whenText ~= "" then
    table.insert(headerChildren, ui.label({
      text = whenText, fontSize = 11, color = "on_surface_variant", maxLines = 1,
    }))
  end

  local children = {
    ui.row({ align = "start", gap = 8 }, headerChildren),
  }

  local recommended = string.lower(trimmed(resp.verdict)) ~= "no"
  local positiveColor = "#6fcf6f"
  local headline = noteText(notes, "verdict")
  if headline == "" then
    headline = recommended and tr("reports.recommended") or tr("reports.not_recommended")
  end

  local verdictChildren = {
    ui.row({
      width = 26, height = 26, radius = 8, align = "center", justify = "center",
      fill = recommended and "#6fcf6f29" or "error/0.16",
    }, {
      ui.glyph({
        name = recommended and "thumb-up" or "thumb-down",
        size = 15, color = recommended and positiveColor or "error",
      }),
    }),
    ui.label({
      text = headline, fontSize = 13, fontWeight = "medium",
      color = "on_surface", flexGrow = 1, maxLines = 2,
    }),
  }
  if reportHasTweaks(resp) then
    table.insert(verdictChildren, ui.row({
      width = 26, height = 26, radius = 8, align = "center", justify = "center",
      fill = "surface_container_high/0.75", tooltip = tr("reports.tweaked_tooltip"),
    }, {
      ui.glyph({ name = "tool", size = 14, color = "on_surface_variant" }),
    }))
  end
  table.insert(children, ui.row({ align = "center", gap = 8 }, verdictChildren))

  local body = trimmed(resp.concludingNotes)
  if body == "" then body = noteText(notes, "concludingNotes") end
  if body ~= "" and body ~= headline then
    table.insert(children, ui.label({
      text = body, fontSize = 12, color = "on_surface_variant", maxLines = 4,
    }))
  end

  local noteRows = {}
  for _, field in ipairs(REPORT_NOTE_FIELDS) do
    local text = noteText(notes, field.key)
    if text ~= "" then
      table.insert(noteRows, ui.column({ gap = 1 }, {
        ui.label({
          text = tr(field.labelKey), fontSize = 10, fontWeight = "medium",
          color = "primary", maxLines = 1,
        }),
        ui.label({
          text = text, fontSize = 12, color = "on_surface_variant", maxLines = 3,
        }),
      }))
    end
  end
  if #noteRows > 0 then
    table.insert(children, ui.column({ gap = 6 }, noteRows))
  end

  local launchOptions = trimmed(resp.launchOptions)
  if launchOptions ~= "" then
    table.insert(children, ui.column({
      gap = 3, padding = 8, radius = 8,
      fill = "surface_container_high/0.65",
      border = "outline_variant/0.35", borderWidth = 1,
    }, {
      ui.label({
        text = tr("reports.launch_options"), fontSize = 10,
        fontWeight = "medium", color = "on_surface_variant",
      }),
      ui.label({
        text = launchOptions, fontSize = 11, color = "on_surface", maxLines = 3,
      }),
    }))
  end

  local osName, hardware = reportHardware(report)
  local protonChildren = {
    ui.row({
      paddingH = 7, paddingV = 2, radius = 6,
      fill = "primary/0.12", border = "primary/0.25", borderWidth = 1,
    }, {
      ui.label({
        text = protonLabel(resp), fontSize = 11, fontWeight = "medium",
        color = "primary", maxLines = 1,
      }),
    }),
  }
  if osName ~= "" then
    table.insert(protonChildren, ui.label({
      text = osName, fontSize = 11, color = "on_surface_variant",
      flexGrow = 1, maxLines = 1,
    }))
  end
  table.insert(children, ui.row({ align = "center", gap = 8 }, protonChildren))
  if hardware ~= "" then
    table.insert(children, ui.label({
      text = hardware, fontSize = 11, color = "on_surface_variant", maxLines = 1,
    }))
  end

  return ui.column({
    key = "report-" .. tostring(report.id or index),
    gap = 8, padding = 12, radius = 14,
    fill = "surface_container/0.45",
    border = "outline_variant/0.4", borderWidth = 1,
  }, children)
end

local function reportsLoadingCard()
  return ui.column({
    align = "center", justify = "center", gap = 8, padding = 18, radius = 14,
    fill = "surface_container/0.42",
    border = "outline_variant/0.4", borderWidth = 1,
  }, {
    ui.glyph({ name = "loader", size = 22, color = "primary" }),
    ui.label({ text = tr("reports.loading"), fontSize = 12, color = "on_surface_variant" }),
  })
end

local function reportsErrorCard(message)
  return noticeCard(
    "alert-triangle",
    tr("reports.error.title"),
    message,
    "error",
    ui.button({
      text = tr("reports.retry"),
      glyph = "refresh",
      variant = "secondary",
      onClick = "retryReports",
    })
  )
end

local function reportsEmptyCard()
  return noticeCard(
    "info-circle",
    tr("reports.empty.title"),
    tr("reports.empty.body"),
    "on_surface_variant"
  )
end

-- Loaded pages are buffered in entry.items, but only entry.visible cards are
-- rendered. "Show more" first reveals buffered cards, then fetches another page
-- once the buffer is exhausted.
local function reportsSection()
  local options = {}
  for _, tab in ipairs(REPORT_TABS) do
    table.insert(options, { label = tr(tab.labelKey), value = tab.id })
  end

  local children = {
    ui.row({ align = "center", gap = 8 }, {
      ui.glyph({ name = "message-circle", size = 16, color = "primary" }),
      ui.label({
        text = tr("reports.heading"), fontSize = 14, fontWeight = "bold",
        color = "on_surface", flexGrow = 1,
      }),
    }),
    ui.segmented({
      options = options,
      selectedIndex = REPORT_TAB_INDEX[reportsTab] or 0,
      onChange = "onReportTabChanged",
    }),
  }

  local entry = reportsEntry
  if entry == nil or entry.loading then
    table.insert(children, reportsLoadingCard())
  elseif #entry.items == 0 then
    if entry.error ~= nil then
      table.insert(children, reportsErrorCard(entry.error))
    else
      table.insert(children, reportsEmptyCard())
    end
  else
    local visible = math.min(#entry.items, math.max(tonumber(entry.visible) or 0, 0))
    local total = math.max(tonumber(entry.total) or 0, #entry.items)
    table.insert(children, ui.label({
      text = tr("reports.range", { from = 1, to = visible, total = total }),
      fontSize = 11, color = "on_surface_variant", maxLines = 1,
    }))

    local cards = {}
    for i = 1, visible do
      table.insert(cards, reportCard(entry.items[i], i))
    end
    table.insert(children, ui.column({ gap = 8 }, cards))

    if entry.error ~= nil then
      table.insert(children, reportsErrorCard(entry.error))
    elseif visible < #entry.items or #entry.items < total then
      table.insert(children, ui.button({
        key = "reports-more",
        text = entry.loadingMore and tr("reports.loading_more") or tr("reports.show_more"),
        glyph = entry.loadingMore and "loader" or "chevron-down",
        variant = "secondary",
        enabled = not entry.loadingMore,
        onClick = "showMoreReports",
      }))
    end
  end

  return ui.column({ key = "reports-anchor", gap = 10 }, children)
end

-- Key the scroll area per game so switching games starts at the top, and use
-- the reports heading as the reveal anchor so opening a result jumps straight
-- to the community reports section.
local function resultView()
  return ui.column({ flexGrow = 1, gap = 12 }, {
    resultHeader(),
    ui.scroll({
      key = "result-scroll-" .. tostring(selected and selected.id or 0),
      flexGrow = 1,
      gap = 12,
      revealKey = "reports-anchor",
    }, {
      summaryContent(),
      ui.separator({ spacing = 2 }),
      reportsSection(),
    }),
    resultActions(),
  })
end

-- Behaviour

-- Steam store search. Bumping searchSeq before each request makes an older
-- response a no-op, so fast typing never lets a slow response overwrite newer
-- results. Only individual "app" entries are kept, capped by max_results.
runSearch = function(text)
  local q = trimmed(text)
  query = q
  pendingQuery = nil
  searchSeq += 1
  local mySeq = searchSeq
  searchError = nil
  hoveredId = nil
  results = {}

  if #q < 2 then
    searching = false
    render()
    return
  end

  searching = true
  render()

  local url = string.format(STEAM_SEARCH_URL, noctalia.string.urlEncode(q))
  local accepted = noctalia.http({ url = url, headers = { "Accept: application/json" } }, function(res)
    if mySeq ~= searchSeq then return end
    searching = false

    if not res.ok or res.status ~= 200 then
      searchError = res.status == 0 and tr("search.error.unreachable")
        or tr("search.error.http", { status = res.status })
      noctalia.log(`steam search failed with status {res.status}`)
      render()
      return
    end

    local data, err = noctalia.json.decode(res.body)
    if type(data) ~= "table" or type(data.items) ~= "table" then
      searchError = tr("search.error.bad_response")
      noctalia.log(`steam search decode failed: {err}`)
      render()
      return
    end

    local list = {}
    for _, item in ipairs(data.items) do
      if type(item) == "table" and item.type == "app" and item.id ~= nil and item.name ~= nil then
        local game = {
          id = tonumber(item.id) or 0,
          name = tostring(item.name),
          imageUrl = trimmed(item.tiny_image),
        }
        ensureThumb(game)
        table.insert(list, game)
        if #list >= maxResults then break end
      end
    end
    results = list
    render()
  end)

  if not accepted then
    searching = false
    searchError = tr("search.error.rejected")
    render()
  end
end

local function reportSlug(tabId)
  for _, tab in ipairs(REPORT_TABS) do
    if tab.id == tabId then return tab.slug end
  end
  return REPORT_TABS[1].slug
end

-- counts.json is cached briefly because every reports page URL is derived from
-- its total/timestamp pair. force bypasses the cache after a stale-key 404.
local function requestReportCounts(force, callback)
  local now = noctalia.nowMs()
  if not force and countsCache ~= nil and (now - countsFetchedAt) < COUNTS_TTL_MS then
    callback(countsCache, nil)
    return
  end

  local accepted = noctalia.http({
    url = PROTONDB_COUNTS_URL,
    headers = { "Accept: application/json" },
  }, function(res)
    if not res.ok or res.status ~= 200 then
      noctalia.log(`protondb counts failed with status {res.status}`)
      callback(nil, reportsHttpError(res.status))
      return
    end

    local data, err = noctalia.json.decode(res.body)
    local totalReports = type(data) == "table" and tonumber(data.reports) or nil
    local timestamp = type(data) == "table" and tonumber(data.timestamp) or nil
    if totalReports == nil or timestamp == nil or totalReports <= 0 or timestamp <= 0 then
      noctalia.log(`protondb counts decode failed: {err}`)
      callback(nil, tr("reports.error.bad_response"))
      return
    end

    local counts = { reports = totalReports, timestamp = timestamp }
    countsCache = counts
    countsFetchedAt = noctalia.nowMs()
    callback(counts, nil)
  end)

  if not accepted then
    callback(nil, tr("reports.error.rejected"))
  end
end

-- Report callbacks still arrive after switching tabs/games; only render if the
-- entry they belong to is the one currently on screen.
local function reportEntryVisible(entry)
  return entry == reportsEntry
    and view == "result"
    and selected ~= nil
    and selected.id == entry.gameId
end

local function failReportEntry(entry, token, message)
  if token ~= reportsSeq then return end
  entry.loading = false
  entry.loadingMore = false
  entry.error = message
  if reportEntryVisible(entry) then
    render()
  end
end

-- Append fetched pages to the existing buffer. Each response reveals at most one
-- REPORT_VISIBLE_STEP more cards, keeping the rendered list short even when an
-- API page contains many reports. page tracking follows the API response.
local function applyReportPage(entry, token, page, data, append)
  if token ~= reportsSeq then return end

  local incoming = {}
  if type(data) == "table" and type(data.reports) == "table" then
    for _, report in ipairs(data.reports) do
      if type(report) == "table" then
        table.insert(incoming, report)
      end
    end
  end

  if append then
    for _, report in ipairs(incoming) do
      table.insert(entry.items, report)
    end
    entry.visible = math.min(#entry.items, (tonumber(entry.visible) or 0) + REPORT_VISIBLE_STEP)
  else
    entry.items = incoming
    entry.visible = math.min(#entry.items, REPORT_VISIBLE_STEP)
  end

  local total = type(data) == "table" and tonumber(data.total) or nil
  entry.total = math.max(total or #entry.items, #entry.items)
  local responsePage = type(data) == "table" and tonumber(data.page) or nil
  entry.page = math.max(tonumber(entry.page) or 0, responsePage or page)
  entry.loading = false
  entry.loadingMore = false
  entry.error = nil
  if reportEntryVisible(entry) then
    render()
  end
end

-- Request one reports page. `append` keeps existing page data for "Show more";
-- otherwise the entry is reset for a fresh tab/page-1 load. Each call gets a
-- new token so older report requests are ignored. If counts are available from
-- the short-lived cache, a 404 is allowed one retry with forced-fresh counts.
loadReportPage = function(entry, page, append, forceCounts)
  reportsSeq += 1
  local token = reportsSeq
  entry.token = token
  entry.error = nil
  if append then
    entry.loadingMore = true
  else
    entry.loading = true
    entry.loadingMore = false
    entry.items = {}
    entry.total = 0
    entry.page = 0
    entry.visible = 0
  end
  render()

  local slug = reportSlug(entry.tab)

  local function requestPage(counts, allowRetry)
    if token ~= reportsSeq then return end
    local key = reportFileKey(entry.gameId, page, counts.reports, counts.timestamp)
    local url = string.format(PROTONDB_REPORTS_URL, slug, key)
    local accepted = noctalia.http({
      url = url,
      headers = { "Accept: application/json" },
    }, function(res)
      if token ~= reportsSeq then return end

      if res.status == 404 then
        -- A 404 usually means counts.json changed since the key was built.
        -- Retry once with freshly fetched counts; if that still 404s, a later
        -- page is treated as the end of pagination and page 1 as empty.
        if allowRetry then
          requestReportCounts(true, function(freshCounts, err)
            if token ~= reportsSeq then return end
            if freshCounts == nil then
              failReportEntry(entry, token, err)
            else
              requestPage(freshCounts, false)
            end
          end)
          return
        end

        if append and page > 1 then
          entry.total = #entry.items
          entry.page = page
          entry.loading = false
          entry.loadingMore = false
          entry.error = nil
          if reportEntryVisible(entry) then render() end
        else
          applyReportPage(entry, token, page, { page = page, reports = {}, total = 0 }, append)
        end
        return
      end

      if not res.ok or res.status ~= 200 then
        noctalia.log(`protondb reports failed with status {res.status}`)
        failReportEntry(entry, token, reportsHttpError(res.status))
        return
      end

      local data, err = noctalia.json.decode(res.body)
      if type(data) ~= "table" or type(data.reports) ~= "table" then
        noctalia.log(`protondb reports decode failed: {err}`)
        failReportEntry(entry, token, tr("reports.error.bad_response"))
        return
      end

      applyReportPage(entry, token, page, data, append)
    end)

    if not accepted then
      failReportEntry(entry, token, tr("reports.error.rejected"))
    end
  end

  local now = noctalia.nowMs()
  if not forceCounts and countsCache ~= nil and (now - countsFetchedAt) < COUNTS_TTL_MS then
    requestPage(countsCache, true)
  else
    requestReportCounts(forceCounts, function(counts, err)
      if token ~= reportsSeq then return end
      if counts == nil then
        failReportEntry(entry, token, err)
      else
        requestPage(counts, not forceCounts)
      end
    end)
  end
end

-- Reuse an already loaded tab for this game; if that tab is still loading,
-- replace it with a fresh page-1 entry instead. reportsSeq invalidates any
-- in-flight page request from the previous tab.
openReportTab = function(tabId)
  if selected == nil then return end
  local tab = REPORT_TAB_INDEX[tabId] ~= nil and tabId or "all"
  reportsTab = tab
  reportsSeq += 1

  local gameKey = tostring(selected.id)
  local perGame = reportsCache[gameKey]
  if perGame == nil then
    perGame = {}
    reportsCache[gameKey] = perGame
  end

  local cached = perGame[tab]
  if cached ~= nil and not cached.loading and not cached.loadingMore then
    reportsEntry = cached
    render()
    return
  end

  local entry = {
    gameId = selected.id,
    tab = tab,
    items = {},
    total = 0,
    page = 0,
    visible = 0,
    loading = true,
    loadingMore = false,
    error = nil,
    token = 0,
  }
  perGame[tab] = entry
  reportsEntry = entry
  loadReportPage(entry, 1, false, false)
end

-- Reveal ten more built-in cards first; only fetch the next API page once every
-- report already downloaded is visible.
function showMoreReports()
  local entry = reportsEntry
  if entry == nil or entry.loading or entry.loadingMore then return end
  if entry.visible < #entry.items then
    entry.error = nil
    entry.visible = math.min(#entry.items, entry.visible + REPORT_VISIBLE_STEP)
    render()
  elseif #entry.items < entry.total then
    loadReportPage(entry, (tonumber(entry.page) or 0) + 1, true, false)
  end
end

-- Retry a failed request: continue from the next page if cards are already
-- buffered, otherwise retry page 1.
function retryReports()
  local entry = reportsEntry
  if entry == nil or entry.loading or entry.loadingMore then return end
  if #entry.items > 0 then
    loadReportPage(entry, (tonumber(entry.page) or 0) + 1, true, false)
  else
    loadReportPage(entry, 1, false, false)
  end
end

function onReportTabChanged(index, value)
  local tabId = nil
  if type(value) == "string" and REPORT_TAB_INDEX[value] ~= nil then
    tabId = value
  else
    local option = REPORT_TABS[(tonumber(index) or 0) + 1]
    if option ~= nil then tabId = option.id end
  end
  if tabId == nil or tabId == reportsTab then return end
  openReportTab(tabId)
end

-- Fetch the ProtonDB summary for the selected game. summarySeq drops answers
-- for a game that was left while its request was in flight. On success the
-- response is written to the persisted cache with the current timestamp.
fetchSummary = function()
  if selected == nil then return end
  local game = selected
  summarySeq += 1
  local mySeq = summarySeq
  summaryError = nil
  if summary == nil then
    summaryLoading = true
  else
    summaryRefreshing = true
  end
  render()

  local url = string.format(PROTONDB_URL, tostring(game.id))
  local accepted = noctalia.http({ url = url, headers = { "Accept: application/json" } }, function(res)
    if mySeq ~= summarySeq then return end
    summaryLoading = false
    summaryRefreshing = false

    if not res.ok or res.status ~= 200 then
      if res.status == 404 then
        failSummary(tr("result.error.no_data.title"), tr("result.error.no_data.body"))
      elseif res.status == 0 then
        failSummary(tr("result.error.title"), tr("result.error.unreachable"))
      else
        failSummary(tr("result.error.title"), tr("result.error.http", { status = res.status }))
      end
      return
    end

    local data, err = noctalia.json.decode(res.body)
    if type(data) ~= "table" or data.tier == nil then
      noctalia.log(`protondb decode failed for {game.id}: {err}`)
      failSummary(tr("result.error.title"), tr("result.error.bad_response"))
      return
    end

    summary = data
    summaryError = nil
    cache[tostring(game.id)] = { summary = data, fetchedAt = noctalia.nowMs() }
    saveCache()
    render()
  end)

  if not accepted then
    failSummary(tr("result.error.title"), tr("result.error.rejected"))
  end
end

-- Open a game result: reset the result view, start on the ALL reports tab, and
-- show a cached summary immediately when one exists. Reports are always
-- fetched fresh; an expired cached summary is refreshed in the background
-- while stale data stays on screen. Switching games drops the old report cache.
showGame = function(game)
  local gameId = tonumber(game.id) or 0
  if selected == nil or selected.id ~= gameId then
    reportsCache = {}
  end
  selected = { id = gameId, name = tostring(game.name or "") }
  view = "result"
  summary = nil
  summaryLoading = false
  summaryRefreshing = false
  summaryError = nil
  summarySeq += 1
  hoveredId = nil
  reportsTab = "all"
  reportsEntry = nil

  local entry = cache[tostring(selected.id)]
  if type(entry) == "table" and type(entry.summary) == "table" then
    summary = entry.summary
    openReportTab("all")
    local fetchedAt = tonumber(entry.fetchedAt) or 0
    if noctalia.nowMs() - fetchedAt > CACHE_TTL_MS then
      fetchSummary()
    end
  else
    openReportTab("all")
    fetchSummary()
  end
end

setHover = function(id, hovered)
  if hovered then
    if hoveredId == id then return end
    hoveredId = id
  else
    if hoveredId ~= id then return end
    hoveredId = nil
  end
  render()
end

-- Render only while the panel is open. Async updates that finish while closed
-- still update state and are picked up by the next onOpen/render.
render = function()
  if not panelIsOpen then return end
  if view == "result" and selected ~= nil then
    panel.render(resultView())
  else
    panel.render(searchView())
  end
end

-- Panel callbacks

-- Context from `panel-open <id> [context]`: all digits opens that Steam App ID
-- directly (the summary API has no title, so the header uses a placeholder
-- name); any other text starts a search for it. With no context, reopen the
-- previous view, or fire a search that was still debouncing when closed.
function onOpen(context)
  panelIsOpen = true
  openGeneration += 1
  panel.setNeedsFrameTick(false)

  local ctx = trimmed(context)
  if ctx ~= "" then
    pendingQuery = nil
    if string.match(ctx, "^%d+$") then
      local id = tonumber(ctx)
      showGame({ id = id, name = tr("result.app_fallback", { id = id }) })
      return
    end
    query = ctx
    inputGeneration += 1
    runSearch(ctx)
    return
  end

  if pendingQuery ~= nil then
    local q = pendingQuery
    pendingQuery = nil
    runSearch(q)
    return
  end

  render()
end

function onClose()
  panelIsOpen = false
  panel.setNeedsFrameTick(false)
end

-- Search input is debounced with the frame tick rather than a separate timer:
-- typing updates pendingAt and keeps ticks enabled until onFrameTick fires the
-- search. Clearing below two characters cancels any pending request/results.
function onQueryChanged(text)
  query = text or ""
  local q = trimmed(query)
  pendingQuery = nil
  searchSeq += 1
  searchError = nil
  hoveredId = nil

  if #q < 2 then
    results = {}
    searching = false
    panel.setNeedsFrameTick(false)
    render()
    return
  end

  results = {}
  searching = true
  pendingQuery = q
  pendingAt = noctalia.nowMs() + DEBOUNCE_MS
  panel.setNeedsFrameTick(true)
  render()
end

-- Enter and the search button skip the debounce and search immediately.
function onQuerySubmitted(text)
  query = text or ""
  pendingQuery = nil
  panel.setNeedsFrameTick(false)
  runSearch(query)
end

function onSearchClicked()
  pendingQuery = nil
  panel.setNeedsFrameTick(false)
  runSearch(query)
end

function onFrameTick(_deltaMs)
  if pendingQuery ~= nil and noctalia.nowMs() >= pendingAt then
    local q = pendingQuery
    pendingQuery = nil
    panel.setNeedsFrameTick(false)
    runSearch(q)
  end
end

-- Back cancels summary/report callbacks, drops the active report entry, and
-- remounts the search input (inputGeneration) so it regains focus. Previous
-- search text and results remain available for another query or retry.
function backToResults()
  summarySeq += 1
  summaryLoading = false
  summaryRefreshing = false
  summaryError = nil
  reportsSeq += 1
  reportsEntry = nil
  view = "search"
  hoveredId = nil
  inputGeneration += 1
  render()
end

-- Refresh bypasses the persisted summary cache for the selected game and drops
-- its buffered report pages, then reloads the current tab and summary together.
function refreshSelected()
  if view ~= "result" or selected == nil then return end
  if summaryLoading or summaryRefreshing then return end
  local gameKey = tostring(selected.id)
  reportsCache[gameKey] = nil
  reportsEntry = nil
  reportsSeq += 1
  openReportTab(reportsTab)
  fetchSummary()
end

function copyAppId()
  if selected == nil then return end
  local id = tostring(selected.id)
  if noctalia.copyToClipboard(id, "text/plain") then
    noctalia.notify(tr("app.title"), tr("toast.copied", { id = id }))
  end
end

function closePanel()
  panel.close()
end
