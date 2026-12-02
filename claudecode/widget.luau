--!nonstrict
-- Claude Code Usage — bar widget (thin presentation client).
--
-- The fetch logic lives in service.luau; this pill only mirrors the published
-- "usage" / "status" state. Quota tracks and the ring with a reset marker show
-- allowance remaining. The original styles show usage.
--
-- Left click opens the click panel for this pill. Right click forces a refresh.

local shared = require("./shared.luau")
local ring = require("./ring.luau")
local formatTokens, formatCost = shared.formatTokens, shared.formatCost
local paceColor = shared.paceColor
local remaining, quotaColor = shared.remaining, shared.quotaColor
local round = shared.round

local PANEL_ID = "jrohland/claudecode:popout"

local usage = noctalia.state.get("usage")
local status = noctalia.state.get("status")

local function widgetProfile()
  return (noctalia.getConfig("profile") or ""):match("^%s*(.-)%s*$")
end

-- Settings are re-read every render so a change in the widget's settings panel
-- lands on the next tick without a reload.
local function config()
  local style = noctalia.getConfig("pill_style") or "glyph_text"
  local legacyRingOnly = style == "ring"
  return {
    metric = noctalia.getConfig("pill_metric") or "five_hour",
    model = (noctalia.getConfig("pill_weekly_model") or ""):match("^%s*(.-)%s*$"),
    style = legacyRingOnly and "ring_text" or style,
    legacyRingOnly = legacyRingOnly,
    showPercentage = noctalia.getConfig("show_percentage") ~= false,
    showProfile = noctalia.getConfig("show_profile_name") == true,
    showTimeLeft = noctalia.getConfig("show_time_left") == true,
    showPace = noctalia.getConfig("show_pace") == true,
    size = tonumber(noctalia.getConfig("ring_size")) or 16,
    thickness = tonumber(noctalia.getConfig("ring_thickness")) or 3,
    fillColor = noctalia.getConfig("ring_color"),
    trackColor = noctalia.getConfig("ring_track_color"),
  }
end

local function labelText(name, text)
  if name == "" then return text end
  if text == "" then return name end
  return `{name} · {text}`
end

local function pillExtras(window, cfg)
  local extras = {}
  if cfg.showTimeLeft then
    local countdown = shared.formatCountdownShort(window.resetIso)
    if countdown then table.insert(extras, countdown) end
  end
  local delta = window.pace.delta
  if cfg.showPace and delta ~= nil then
    table.insert(extras, (delta >= 0 and "↑" or "↓") .. tostring(round(math.abs(delta))))
  end
  return table.concat(extras, " ")
end

local function extrasLabel(text, color, vertical)
  return ui.label({
    text = vertical and text:gsub(" ", "\n") or text,
    color = color, textAlign = "center",
    fontSize = vertical and 11 or nil,
    maxWidth = vertical and 26 or nil, maxLines = vertical and 3 or 1,
  })
end

local function renderTrack(name, windows, cfg)
  local vertical = barWidget.isVertical()
  local container = vertical and ui.column or ui.row
  local children = {}
  if name ~= "" then
    table.insert(children, ui.label({
      text = name, color = "on_surface_variant",
      fontSize = vertical and 11 or nil,
      maxWidth = vertical and 26 or 180, maxLines = 1,
    }))
  end
  local tracks = {}
  local percentages = {}
  for _, window in windows do
    local status = window.status
    table.insert(tracks, ui.progress({
      progress = remaining(window.percent),
      marker = shared.resetMarker(window.resetIso, window.pace), markerColor = "on_surface",
      fill = quotaColor(status, "on_surface_variant"),
      track = status == "over_quota" and "error/0.55" or "on_surface/0.18",
      width = vertical and 20 or 48, height = #windows == 1 and 5 or 3, radius = 3,
    }))
    if cfg.showPercentage then
      if #percentages > 0 and not vertical then
        table.insert(percentages, ui.label({ text = "·", color = "on_surface_variant" }))
      end
      table.insert(percentages, ui.label({
        text = `{round(remaining(window.percent) * 100)}%`,
        color = quotaColor(status, "on_surface"), fontSize = vertical and 11 or nil,
      }))
    end
  end
  table.insert(children, ui.column({ gap = 5, align = "center" }, tracks))
  if #percentages > 0 then
    table.insert(children, container({ gap = 3, align = "center" }, percentages))
  end
  local first = windows[1]
  local extras = pillExtras(first, cfg)
  if extras ~= "" then
    table.insert(children, extrasLabel(extras, quotaColor(first.status, "on_surface_variant"), vertical))
  end
  barWidget.render(container({ gap = vertical and 5 or 7, align = "center" }, children))
end

local function usesNativeRing(cfg)
  return cfg.style == "remaining_ring" and ui.ring ~= nil
end

local function renderNotice(cfg, name, glyph, message, tooltip)
  local color = "on_surface_variant"
  barWidget.setTooltip(tooltip)
  local text = labelText(name, message)
  if cfg.style == "quota_track" or usesNativeRing(cfg) then
    local vertical = barWidget.isVertical()
    local container = vertical and ui.column or ui.row
    if vertical and message ~= "" then text = message end
    barWidget.render(container({ gap = 6, align = "center" }, {
      ui.glyph({ name = glyph, size = 14, color = color }),
      ui.label({ text = text, color = color, fontSize = vertical and 11 or nil, maxLines = 1, maxWidth = vertical and 26 or nil }),
    }))
    return
  end
  barWidget.setGlyph(glyph)
  barWidget.setGlyphColor(color)
  barWidget.setColor(color)
  barWidget.setText(text)
end

local function renderQuotaRing(cfg, name, windows, color)
  local vertical = barWidget.isVertical()
  local container = vertical and ui.column or ui.row
  local first = windows[1]
  local graphic = {
    ui.ring({
      progress = remaining(first.percent), width = cfg.size, height = cfg.size, thickness = cfg.thickness,
      fill = quotaColor(first.status, "on_surface_variant"),
      track = first.status == "over_quota" and "error/0.55" or "on_surface/0.18",
    }),
  }
  local reset = shared.resetMarker(first.resetIso, first.pace)
  if reset then
    table.insert(graphic, ui.progress({
      progress = reset, width = math.min(cfg.size, 20), height = 3, radius = 2,
      fill = "on_surface/0.45", track = "on_surface/0.18",
    }))
  end
  local children = { ui.column({ gap = 2, align = "center" }, graphic) }
  if name ~= "" then
    table.insert(children, ui.label({
      text = name, color = color, fontSize = vertical and 11 or nil,
      maxWidth = vertical and 26 or 180, maxLines = 1,
    }))
  end
  if cfg.showPercentage then
    for index, window in windows do
      if index > 1 and not vertical then
        table.insert(children, ui.label({ text = "·", color = "on_surface_variant" }))
      end
      table.insert(children, ui.label({
        text = `{round(remaining(window.percent) * 100)}%`, color = quotaColor(window.status, "on_surface"),
        fontSize = vertical and 11 or nil,
      }))
    end
  end
  local extras = pillExtras(first, cfg)
  if extras ~= "" then table.insert(children, extrasLabel(extras, color, vertical)) end
  barWidget.render(container({ gap = vertical and 5 or 4, align = "center" }, children))
end

local function renderClassic(cfg, profile, name, windows, showRemaining)
  local first = windows[1]
  local worst = "unknown"
  for _, window in windows do
    if shared.SEVERITY[window.status] > shared.SEVERITY[worst] then worst = window.status end
  end
  local statusColor = showRemaining and quotaColor or paceColor
  local color = statusColor(worst, "on_surface")
  if usesNativeRing(cfg) then
    renderQuotaRing(cfg, name, windows, color)
    return
  end
  local ringPath = nil
  if cfg.style ~= "glyph_text" then
    local windowId = first.kind == "session" and "five_hour" or "seven_day"
    if first.model ~= "" then windowId = `weekly-{first.model}` end
    ringPath = ring.path({
      frac = showRemaining and remaining(first.percent) or first.percent / 100,
      marker = showRemaining and shared.resetMarker(first.resetIso, first.pace) or nil,
      exhausted = showRemaining and first.status == "over_quota",
      role = statusColor(first.status, showRemaining and "on_surface_variant" or "on_surface"),
    }, {
      profile = profile,
      window = windowId,
      style = cfg.style,
      size = cfg.size,
      thickness = cfg.thickness,
      fillColor = cfg.fillColor,
      trackColor = cfg.trackColor,
    })
  end

  -- The old Ring only selection kept its text hidden when the image loaded.
  local showDetails = not cfg.legacyRingOnly or not ringPath
  local percentages = {}
  if cfg.showPercentage and showDetails then
    for _, window in windows do
      local value = showRemaining and remaining(window.percent) * 100 or window.percent
      table.insert(percentages, `{round(value)}%`)
    end
  end
  local extras = showDetails and pillExtras(first, cfg) or ""
  local showWarning = not cfg.showPace and (worst == "over" or worst == "over_quota")
  local detail = labelText(table.concat(percentages, " · "), extras)
  if detail ~= "" and showWarning then
    detail ..= " ↑"
  end
  local text = labelText(name, detail)

  if ringPath then
    barWidget.setImage(ringPath, true, cfg.size, cfg.size)
  else
    barWidget.setGlyph("robot")
    barWidget.setGlyphColor(color)
  end
  barWidget.setText(text)
  barWidget.setColor(color)
end

local function renderTooltip(data, profile, showRemaining, windows, tracked)
  -- Summary tooltip. Key/value rows rather than one newline-joined string: the
  -- shell lays those out as a two-column grid, so the labels and the numbers
  -- line up instead of drifting with the width of each line.
  local rate = usage.usd_eur_rate
  local todayTokens = (type(data.daily) == "table" and data.daily[shared.todayIndex()]) or 0

  local rows = {}
  local function row(key, value) table.insert(rows, { key = key, value = value }) end

  -- Header: the plan on the right, so it reads as this account's identity.
  if profile ~= "" then row(noctalia.tr("profile"), profile) end
  row(noctalia.tr("plan"), shared.planName(data.subscription or data.subscription_type, data.tier or data.rate_limit_tier))
  if tracked then
    local labels = {}
    for _, window in tracked do table.insert(labels, window.label) end
    row(noctalia.tr("bar_windows"), table.concat(labels, " · "))
  end

  -- One row per window the API enforces, including a model-scoped week when the
  -- plan has one: "16%  ·  3h 26m (19:29)" — how much is gone, how long is left,
  -- and the clock time it comes back.
  --
  -- Everything here is kept to one width on purpose. The shell right-aligns the
  -- value cell, so a row that is shorter than its neighbours pushes its
  -- percentage out of line with theirs. Two things were cut to hold that width:
  -- the pace phrase, which the column was truncating anyway and which the pill's
  -- own color and the panel both still carry, and the weekday in front of the
  -- reset time, which the countdown beside it already tells you.
  for _, w in windows do
    local value = showRemaining
      and noctalia.tr("quota_left", { percent = round(remaining(w.percent) * 100) })
      or `{round(w.percent)}%`
    local countdown = shared.formatCountdownShort(w.resetIso)
    if countdown then
      local clock = shared.formatResetClock(w.resetIso)
      value = clock and `{value}  ·  {countdown} ({clock})` or `{value}  ·  {countdown}`
    end
    row(w.label, value)
  end

  row(noctalia.tr("today"), `{formatTokens(todayTokens)}  ({formatCost(data.today_cost, rate)})`)
  row(noctalia.tr("week"), `{formatTokens(data.week_tokens)}  ({formatCost(data.week_cost, rate)})`)

  barWidget.setTooltip(rows)
end

local function render()
  local cfg = config()
  local profile = widgetProfile()
  local name = ""
  if cfg.showProfile then
    name = (profile == "" or profile == "default") and noctalia.tr("default_profile") or profile
  end
  local data = usage
  if profile ~= "" then data = shared.pinnedProfile(usage, profile) end

  local failure
  if status and status.available == false then
    failure = status.message ~= "" and status.message or noctalia.tr("unavailable")
  elseif profile ~= "" and (status and status.state == "error" or usage and not data) then
    failure = shared.profileUnavailable(profile)
  end
  if failure then
    renderNotice(cfg, name, "robot-off", profile ~= "" and noctalia.tr("unavailable_short") or "", failure)
    return
  end

  if type(data) ~= "table" then
    renderNotice(cfg, name, "robot", "…", noctalia.tr("loading"))
    return
  end

  local allWindows = shared.windows(data)
  local windows = shared.barWindows(data, allWindows, cfg.metric, cfg.model)
  if not windows then
    renderNotice(cfg, name, "robot-off", noctalia.tr("unavailable_short"),
      noctalia.tr("model_window_unavailable", { model = cfg.model }))
    return
  end
  local showRemaining = shared.showsQuotaRemaining(cfg.style)
  if cfg.style == "quota_track" then
    renderTrack(name, windows, cfg)
  else
    renderClassic(cfg, profile, name, windows, showRemaining)
  end

  local tracksModel = cfg.metric ~= "five_hour" and cfg.model ~= ""
  renderTooltip(data, profile, showRemaining, allWindows, tracksModel and windows or nil)
end

-- ── wiring ─────────────────────────────────────────────────────────────────

noctalia.state.watch("usage", function(value)
  usage = value
  render()
end)

noctalia.state.watch("status", function(value)
  status = value
  render()
end)

function update()
  noctalia.setUpdateInterval(5000)
  render()
end

-- Left click: open / close the attached usage panel.
function onClick()
  noctalia.state.set("panel_request", {
    profile = widgetProfile(),
    style = noctalia.getConfig("pill_style"),
  })
  noctalia.togglePanel(PANEL_ID)
end

-- Right click: force an immediate refresh (service watches refresh_nonce).
function onRightClick()
  shared.requestRefresh()
end
