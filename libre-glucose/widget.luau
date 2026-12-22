--!nonstrict
-- Bar widget: renders the reading published by service.luau as "6.4 ↗", coloured
-- by range, grey when the data is stale or the service keeps failing.
-- Left click asks the service for an immediate refresh.

local FAILURES_BEFORE_GREY = 3

-- LibreLinkUp TrendArrow: 1 falling fast … 5 rising fast (0 = unknown).
local TREND_GLYPHS = {
  [1] = "arrow-down",
  [2] = "arrow-down-right",
  [3] = "arrow-right",
  [4] = "arrow-up-right",
  [5] = "arrow-up",
}
local TREND_WORDS = {
  [1] = "falling quickly",
  [2] = "falling",
  [3] = "stable",
  [4] = "rising",
  [5] = "rising quickly",
}

local data = noctalia.state.get("glucose")

local function cfg(key: string, fallback: any): any
  local v = noctalia.getConfig(key)
  if v == nil or v == "" then return fallback end
  return v
end

local function rangeColor(mmol: number): string
  -- Classify on the value as displayed (one decimal), so "10.0" is never green.
  local v = math.floor(mmol * 10 + 0.5) / 10
  if v < cfg("low", 3.9) then return cfg("color_low", "#e5484d") end
  if v < cfg("high", 10.0) then return cfg("color_in_range", "#46a758") end
  if v < cfg("very_high", 13.0) then return cfg("color_high", "#f5d90a") end
  return cfg("color_very_high", "#f76b15")
end

-- Readable text on a filled background: dark on light fills, white on dark ones.
local function onFill(hex: string): string
  local r, g, b = hex:match("^#(%x%x)(%x%x)(%x%x)")
  if not r then return "on_primary" end
  local lum = 0.2126 * tonumber(r, 16) + 0.7152 * tonumber(g, 16) + 0.0722 * tonumber(b, 16)
  return lum > 140 and "#111111" or "#ffffff"
end

local function ago(seconds: number): string
  if seconds < 90 then return "just now" end
  local m = math.floor(seconds / 60 + 0.5)
  if m < 120 then return m .. " min ago" end
  return string.format("%.1f h ago", m / 60)
end

local function render()
  local d = data or {}
  local hasValue = tonumber(d.mmol) ~= nil
  local nowS = os.time()
  local age = d.readingTs and (nowS - d.readingTs) or nil

  local stale = not hasValue
    or (age ~= nil and age > cfg("stale_minutes", 10) * 60)
    or (d.failures or 0) >= FAILURES_BEFORE_GREY
    or d.authBlocked

  local units = cfg("units", "mmol")
  local text = "--"
  if hasValue then
    text = units == "mgdl" and tostring(math.floor(d.mgdl + 0.5)) or string.format("%.1f", d.mmol)
  end
  local color = (stale or not hasValue) and cfg("color_stale", "#8b8d98") or rangeColor(d.mmol)
  local glyph = hasValue and TREND_GLYPHS[d.trend] or nil

  -- Tooltip
  local lines = {}
  if hasValue then
    table.insert(lines, string.format("Glucose: %.1f mmol/L  (%d mg/dL)", d.mmol, math.floor(d.mgdl + 0.5)))
    table.insert(lines, "Trend: " .. (TREND_WORDS[d.trend] or "unknown"))
    if d.readingTs then
      table.insert(lines, "Reading: " .. noctalia.formatTime("%H:%M", d.readingTs) .. "  (" .. ago(age) .. ")")
    end
  end
  if stale then
    if d.error then
      table.insert(lines, "No connection: " .. d.error)
    elseif not hasValue then
      table.insert(lines, "Waiting for LibreLinkUp…")
    else
      table.insert(lines, "No recent reading from the sensor")
    end
  elseif d.error then
    table.insert(lines, "Last update failed: " .. d.error)
  end
  table.insert(lines, "Click to refresh")
  local tooltip = table.concat(lines, "\n")

  local background = cfg("color_style", "text") == "background"
  local fg = background and onFill(color) or color

  local children = {
    ui.label({ text = text, color = fg, fontWeight = "bold" }),
  }
  if glyph then
    table.insert(children, ui.glyph({ name = glyph, color = fg }))
  end

  local container = barWidget.isVertical() and ui.column or ui.row
  local props = { gap = 3, align = "center", justify = "center", tooltip = tooltip }
  if background then
    props.fill = color
    props.radius = 6
    props.paddingH = 6
    props.paddingV = 1
  end
  barWidget.render(container(props, children))
end

noctalia.state.watch("glucose", function(value)
  data = value
  render()
end)

function update()
  -- Re-render periodically so the widget greys out even if the service goes quiet.
  noctalia.setUpdateInterval(15000)
  render()
end

function onClick()
  noctalia.state.set("refresh", noctalia.nowMs())
end
