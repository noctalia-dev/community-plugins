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
local pace, paceColor = shared.pace, shared.paceColor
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
    extras = noctalia.getConfig("pill_extras") or "none",
    style = legacyRingOnly and "ring_text" or style,
    legacyRingOnly = legacyRingOnly,
    showPercentage = noctalia.getConfig("show_percentage") ~= false,
    showProfile = noctalia.getConfig("show_profile_name") == true,
    size = tonumber(noctalia.getConfig("ring_size")) or 16,
    thickness = tonumber(noctalia.getConfig("ring_thickness")) or 3,
    fillColor = noctalia.getConfig("ring_color"),
    trackColor = noctalia.getConfig("ring_track_color"),
  }
end

local function remaining(used)
  return math.clamp(1 - used / 100, 0, 1)
end

local function resetMarker(window)
  if shared.resetEpoch(window.reset) then return 1 - window.p.timeFrac end
  return nil
end

local function quotaColor(status, calm)
  if status == "over_quota" then return "error" end
  -- The tertiary palette role can be any hue. Use amber to make an
  -- ahead-of-pace warning recognizable in light and dark themes.
  if status == "over" then return noctalia.isDarkMode() and "#E8B64B" or "#8A5E00" end
  return calm
end

local function labelText(name, text)
  if name == "" then return text end
  if text == "" then return name end
  return `{name} · {text}`
end

local function pillExtras(window, mode)
  local extras = {}
  if mode == "countdown" or mode == "both" then
    local countdown = shared.formatCountdownShort(window.reset)
    if countdown then table.insert(extras, countdown) end
  end
  local delta = window.p.delta
  if (mode == "pace" or mode == "both") and delta ~= nil then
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
    local status = window.p.status
    table.insert(tracks, ui.progress({
      progress = remaining(window.used),
      marker = resetMarker(window), markerColor = "on_surface",
      fill = quotaColor(status, "on_surface_variant"),
      track = status == "over_quota" and "error/0.55" or "on_surface/0.18",
      width = vertical and 20 or 48, height = #windows == 1 and 5 or 3, radius = 3,
    }))
    if cfg.showPercentage then
      if #percentages > 0 and not vertical then
        table.insert(percentages, ui.label({ text = "·", color = "on_surface_variant" }))
      end
      table.insert(percentages, ui.label({
        text = `{round(remaining(window.used) * 100)}%`,
        color = quotaColor(status, "on_surface"), fontSize = vertical and 11 or nil,
      }))
    end
  end
  table.insert(children, ui.column({ gap = 5, align = "center" }, tracks))
  if #percentages > 0 then
    table.insert(children, container({ gap = 3, align = "center" }, percentages))
  end
  local first = windows[1]
  local extras = pillExtras(first, cfg.extras)
  if extras ~= "" then
    table.insert(children, extrasLabel(extras, quotaColor(first.p.status, "on_surface_variant"), vertical))
  end
  barWidget.render(container({ gap = vertical and 5 or 7, align = "center" }, children))
end

local function renderNotice(cfg, name, glyph, message, tooltip)
  local color = "on_surface_variant"
  barWidget.setTooltip(tooltip)
  local text = labelText(name, message)
  if cfg.style == "quota_track" then
    local vertical = barWidget.isVertical()
    local container = vertical and ui.column or ui.row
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

local function renderClassic(cfg, profile, name, windows, showRemaining)
  local first = windows[1]
  local worst = "unknown"
  for _, window in windows do
    if shared.SEVERITY[window.p.status] > shared.SEVERITY[worst] then worst = window.p.status end
  end
  local statusColor = showRemaining and quotaColor or paceColor
  local color = statusColor(worst, "on_surface")
  local ringPath = nil
  if cfg.style ~= "glyph_text" then
    ringPath = ring.path({
      frac = showRemaining and remaining(first.used) or first.used / 100,
      marker = showRemaining and resetMarker(first) or nil,
      exhausted = showRemaining and first.p.status == "over_quota",
      role = statusColor(first.p.status, showRemaining and "on_surface_variant" or "on_surface"),
    }, {
      profile = profile,
      window = first.key,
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
      local value = showRemaining and remaining(window.used) * 100 or window.used
      table.insert(percentages, `{round(value)}%`)
    end
  end
  local extras = showDetails and pillExtras(first, cfg.extras) or ""
  local showsPace = cfg.extras == "pace" or cfg.extras == "both"
  local showWarning = not showsPace and (worst == "over" or worst == "over_quota")
  if showRemaining and extras ~= "" and barWidget.isVertical() then
    local children = {
      ringPath and ui.image({ path = ringPath, width = cfg.size, height = cfg.size })
        or ui.glyph({ name = "robot", size = 14, color = color }),
    }
    if name ~= "" then
      table.insert(children, ui.label({ text = name, color = color, fontSize = 11, maxWidth = 26, maxLines = 1 }))
    end
    for _, percentage in percentages do
      table.insert(children, ui.label({ text = percentage, color = color, fontSize = 11 }))
    end
    table.insert(children, extrasLabel(showWarning and extras .. " ↑" or extras, color, true))
    barWidget.render(ui.column({ gap = 5, align = "center" }, children))
    return
  end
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

local function renderTooltip(data, profile, showRemaining)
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
  for _, w in shared.windows(data) do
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

  local windows = {}
  if cfg.metric ~= "seven_day" and shared.hasFiveHourWindow(data) then
    local used = tonumber(data.five_hour_util) or 0
    local reset = data.five_hour_reset
    table.insert(windows, { key = "five_hour", used = used, reset = reset, p = pace(used, reset, shared.FIVE_HOUR_SECS) })
  end
  if cfg.metric ~= "five_hour" or #windows == 0 then
    local used = tonumber(data.seven_day_util) or 0
    local reset = data.seven_day_reset
    table.insert(windows, { key = "seven_day", used = used, reset = reset, p = pace(used, reset, shared.SEVEN_DAY_SECS) })
  end
  local showRemaining = cfg.style == "quota_track" or cfg.style == "remaining_ring"
  if cfg.style == "quota_track" then
    renderTrack(name, windows, cfg)
  else
    renderClassic(cfg, profile, name, windows, showRemaining)
  end

  renderTooltip(data, profile, showRemaining)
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
  noctalia.state.set("panel_profile_request", widgetProfile())
  noctalia.togglePanel(PANEL_ID)
end

-- Right click: force an immediate refresh (service watches refresh_nonce).
function onRightClick()
  shared.requestRefresh()
end
