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

local function appendUsage(nodes, account, window, vertical, style, ringStyle, stale, now)
  local severity = view.severity(window, now)
  if style ~= "value" then
    local percent = view.shownPercent(window)
    local color = theme.meterColor(severity)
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
end

local function isQuotaStyle(style: string): boolean
  return style == "quota_track" or style == "quota_ring"
end

local function appendQuota(nodes, item, vertical, style, stale, now)
  local graphic = {}
  local windows = item.windows
  local first = windows[1]
  local ring = style == "quota_ring" and ui.ring ~= nil
  for _, window in windows do
    local progress = view.shownPercent(window, true) / 100
    local fill = theme.severityColor(view.severity(window, now)) or "on_surface_variant"
    local exhausted = window.usedPercent >= 100 and not view.isPastReset(window, now)
    local track = if exhausted then "error/0.55" else "on_surface/0.18"
    local _, _, forecast = view.pace(window, now)
    local marker = if forecast then 1 - forecast.elapsedFraction else nil
    if ring then
      table.insert(graphic, ui.ring({
        progress = progress, fill = fill, track = track, width = ICON_SIZE, height = ICON_SIZE, thickness = 3,
      }))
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
  table.insert(nodes, ui.column({ gap = if ring then 2 else 5, align = "center", opacity = if stale then 0.6 else 1 }, graphic))
  local function label(text: string, color: string, wrap: boolean?)
    table.insert(nodes, ui.label({
      text = if vertical and wrap then text:gsub(" ", "\n") else text, color = color,
      fontSize = if vertical then 11 else nil, maxWidth = if vertical then 26 else 180,
      maxLines = if vertical and wrap then 3 else 1, textAlign = "center",
      opacity = if stale then 0.7 else 1,
    }))
  end
  if state.config("show_account_name", false) then
    label(item.account.name, "on_surface_variant")
  end
  if state.config("show_percentage", true) then
    for index, window in windows do
      if index > 1 and not vertical then label("·", "on_surface_variant") end
      label(view.percent(window, false, true), view.textColor(view.severity(window, now)))
    end
  end
  if state.config("show_time_left", false) and first.resetsAt and first.resetsAt > now then
    label(time.duration(first.resetsAt - now), "on_surface_variant", true)
  end
  if state.config("show_pace", false) then
    local _, _, forecast = view.pace(first, now)
    if forecast then
      local delta = first.usedPercent - forecast.elapsedFraction * 100
      local arrow = if delta >= 0 then "↑" else "↓"
      label(`{arrow}{math.floor(math.abs(delta) + 0.5)}`, view.textColor(view.severity(first, now)))
    end
  end
end

local function itemNodes(item, vertical: boolean, style: string, ringStyle: string, now: number)
  local account, windows = item.account, item.windows
  local stale = view.isStale(account, interval(), now)
  local nodes = { cards.logo(item.provider, ICON_SIZE, if stale and #windows == 0 then 0.55 else nil) }

  if #windows == 0 then
    -- Signed in but no numbers yet (first fetch running), filtered empty, or a failure.
    if account.phase == "failing" then
      table.insert(nodes, ui.glyph({ name = "alert-triangle", size = ICON_SIZE - 2, color = "error" }))
    elseif account.phase == "ready" then
      table.insert(nodes, ui.label({ text = "—", color = "on_surface_variant" }))
    else
      table.insert(nodes, ui.label({ text = "…", color = "on_surface_variant" }))
    end
  elseif isQuotaStyle(style) then
    appendQuota(nodes, item, vertical, style, stale, now)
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
local function tooltipRows(items, now: number, remaining: boolean?)
  local rows = {}
  for _, item in items do
    local account = item.account
    if #item.windows > 0 then
      for _, window in item.windows do
        local value = view.percent(window, true, remaining)
        if view.isStale(account, interval(), now) then
          value ..= ` ({noctalia.tr("status.cached")})`
        end
        table.insert(rows, { key = `{item.name} · {window.label}`, value = value })
        local untilReset = view.untilReset(window, now)
        if untilReset then
          table.insert(rows, { key = noctalia.tr("tooltip.resets"), value = untilReset })
        end
        local forecast = view.pace(window, now, remaining)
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
  barWidget.setTooltip(tooltipRows(items, now, if isQuotaStyle(style) then true else nil))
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
