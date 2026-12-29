--!nonstrict
-- Headroom bar capsule: a logo, a ring gauge and a percentage per provider
-- (per account, when the bar shows every account).
--
-- Presentation only: it watches the report the service publishes and never
-- fetches. Left click opens the panel; right click asks the service for a
-- refresh (bound in plugin.toml, so users can rebind it).

local state = require("./lib/state.luau")
local theme = require("./lib/theme.luau")
local view = require("./lib/view.luau")
local time = require("./lib/time.luau")
local cards = require("./ui/cards.luau")

local ICON_SIZE = 15

local report = noctalia.state.get(state.REPORT)

local function interval(): number
  return if type(report) == "table" and report.interval then report.interval else 300
end

local function appendValue(nodes, window, vertical, stale, now)
  local severity = view.severity(window, now)
  -- At the limit the percentage says nothing new; when you get it back does.
  local exhausted = window.limitReached and window.resetsAt ~= nil and window.resetsAt > now
  local text = if exhausted then time.duration(window.resetsAt - now)
    elseif vertical and not view.isPastReset(window, now) then view.roundPercent(view.shownPercent(window))
    else view.percent(window)
  table.insert(nodes, ui.label({
    text = text,
    color = view.textColor(severity),
    fontWeight = if severity == "ok" then "medium" else "bold",
    opacity = if stale then 0.7 else 1,
  }))
end

local function appendUsage(nodes, account, window, vertical, style, ringStyle, stale, now)
  if style ~= "value" then
    local percent = view.shownPercent(window)
    local color = theme.meterColor(view.severity(window, now))
    local opacity = if stale then 0.6 else 1
    local ring = if ringStyle == "hollow" and not account.busy
      then theme.hollowRing(percent, color, "surface_container")
      else nil
    if ring then
      table.insert(nodes, ui.image({ path = ring, width = ICON_SIZE, height = ICON_SIZE, opacity = opacity }))
    else
      table.insert(nodes, ui.glyph({
        name = if account.busy then "refresh" else theme.ring(percent),
        size = ICON_SIZE,
        color = color,
        opacity = opacity,
      }))
    end
  end
  if style ~= "ring" then
    appendValue(nodes, window, vertical, stale, now)
  end
end

local function resetGraphic(windows, vertical, ring, stale, now)
  local graphic = {}
  local remaining = view.showsRemaining()
  for _, window in windows do
    local progress = view.shownPercent(window) / 100
    local fill = theme.severityColor(view.severity(window, now)) or "on_surface_variant"
    local exhausted = window.usedPercent >= 100 and not view.isPastReset(window, now)
    local track = if exhausted then "error/0.55" else "on_surface/0.18"
    local _, _, forecast = view.pace(window, now)
    local marker = forecast and (if remaining then 1 - forecast.elapsedFraction else forecast.elapsedFraction)
    if ring then
      if ui.ring then
        table.insert(graphic, ui.ring({
          progress = progress, fill = fill, track = track, width = ICON_SIZE, height = ICON_SIZE, thickness = 3,
        }))
      else
        table.insert(graphic, ui.glyph({ name = theme.ring(progress * 100), color = fill, size = ICON_SIZE }))
      end
      if marker then
        table.insert(graphic, ui.progress({
          progress = marker, fill = "on_surface/0.45", track = "on_surface/0.18",
          width = ICON_SIZE, height = 3, radius = 2,
        }))
      end
      break
    end
    table.insert(graphic, ui.progress({
      progress = progress, marker = marker, markerColor = "on_surface",
      fill = fill, track = track, width = if vertical then 20 else 48,
      height = if #windows == 1 then 5 else 3, radius = 3,
    }))
  end
  return ui.column({ gap = if ring then 2 else 5, align = "center", opacity = if stale then 0.6 else 1 }, graphic)
end

local function itemNodes(item, vertical: boolean, style: string, ringStyle: string, now: number)
  local account, windows = item.account, item.windows
  local stale = view.isStale(account, interval(), now)
  local nodes = { cards.logo(item.provider, ICON_SIZE, if stale and #windows == 0 then 0.55 else nil) }
  local tracks = style == "track" or style == "track_value"
  local ringWithReset = ringStyle == "reset_bar" and (style == "ring" or style == "full")

  if #windows == 0 then
    -- Signed in but no numbers yet (first fetch running), filtered empty, or a failure.
    if account.phase == "failing" then
      table.insert(nodes, ui.glyph({ name = "alert-triangle", size = ICON_SIZE - 2, color = "error" }))
    elseif account.phase == "ready" then
      table.insert(nodes, ui.label({ text = "—", color = "on_surface_variant" }))
    else
      table.insert(nodes, ui.label({ text = "…", color = "on_surface_variant" }))
    end
  elseif tracks or ringWithReset then
    table.insert(nodes, resetGraphic(windows, vertical, ringWithReset, stale, now))
    if style == "track_value" or style == "full" then
      for index, window in windows do
        if index > 1 and not vertical then
          table.insert(nodes, ui.label({ text = "·", color = "on_surface_variant" }))
        end
        appendValue(nodes, window, vertical, stale, now)
      end
    end
  else
    for _, window in windows do
      appendUsage(nodes, account, window, vertical, style, ringStyle, stale, now)
    end
  end
  return nodes
end

-- One short row per fact, so the tooltip never truncates:
--   Claude · Weekly   59% used (cached)
--   Resets            6h 5m · 07:59
--   Forecast          ≈ 61% by reset
--   Reset credits     2 · in 6d · Tue 17 Nov
-- With several accounts, the first key names the account: "Claude · Work · Weekly".
local function tooltipRows(items, now: number)
  local rows = {}
  for _, item in items do
    local account = item.account
    if #item.windows > 0 then
      for _, window in item.windows do
        local value = view.percent(window, true)
        if view.isStale(account, interval(), now) then
          value ..= ` ({noctalia.tr("status.cached")})`
        end
        table.insert(rows, { key = `{item.name} · {window.label}`, value = value })
        local untilReset = view.untilReset(window, now)
        if untilReset then
          table.insert(rows, { key = noctalia.tr("tooltip.resets"), value = untilReset })
        end
        local forecast = view.pace(window, now)
        if forecast and window.usedPercent < 100 then
          table.insert(rows, { key = noctalia.tr("tooltip.forecast"), value = forecast })
        end
      end
      if view.creditCount(account.snapshot) > 0 then
        local count, expires = view.creditSummary(account.snapshot, now)
        table.insert(rows, { key = noctalia.tr("resets.label"), value = if expires then `{count} · {expires}` else count })
      end
    else
      local value = if account.phase == "failing"
        then noctalia.tr(`error.{account.error.code}.title`)
        elseif account.phase == "ready" then noctalia.tr("panel.no_matching_models")
        else noctalia.tr("status.fetching")
      table.insert(rows, { key = item.name, value = value })
    end
  end
  return rows
end

local function render()
  local vertical = barWidget.isVertical()
  local now = view.now()
  local items = view.barItems(
    report,
    function(id: string): boolean
      return state.providerMode(id) == "bar"
    end,
    state.config("window", "tightest"),
    math.clamp(state.config("max_items", 3), 1, 8),
    now,
    state.config("bar_accounts", "default") == "all"
  )

  if #items == 0 then
    barWidget.render(ui.row({ gap = 4, align = "center" }, {
      ui.glyph({ name = "gauge", size = ICON_SIZE, color = "on_surface_variant" }),
    }))
    barWidget.setTooltip(noctalia.tr("bar.empty"))
    return
  end

  local style = state.config("bar_style", "full")
  local ringStyle = state.config("ring_style", "filled")
  local container = if vertical then ui.column else ui.row
  local groups = {}
  for _, item in items do
    table.insert(groups, container({ gap = 4, align = "center", key = item.account.key }, itemNodes(item, vertical, style, ringStyle, now)))
  end
  barWidget.render(container({ gap = if vertical then 8 else 10, align = "center" }, groups))
  barWidget.setTooltip(tooltipRows(items, now))
end

noctalia.state.watch(state.REPORT, function(value)
  report = value
  render()
end)

-- Ticks only keep countdowns and the tooltip current; data arrives via watch.
function update()
  render()
end

function onClick()
  noctalia.togglePanel(state.PANEL_ID)
end

noctalia.setUpdateInterval(30000)
render()
