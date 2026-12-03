local Time = assert(loadfile("lib/time.luau"))()
local Palette = assert(loadfile("lib/palette.luau"))()

local passed, failed = 0, 0

local function show(value)
  if type(value) == "string" then
    return string.format("%q", value)
  end
  return tostring(value)
end

local function check(name, expected, actual)
  if expected == actual then
    passed = passed + 1
  else
    failed = failed + 1
    io.write(string.format("FAIL %s\n  expected: %s\n  actual:   %s\n", name, show(expected), show(actual)))
  end
end

-- Bar widget orientation
-- isVertical() is only valid in the entry render context and reports false inside
-- state.watch callbacks. The widget must read it once at load and keep that layout,
-- otherwise a vertical bar flips between column and row and the whole bar jitters.
local function makeUi(kind)
  local function node(nodeKind)
    return function(props, children)
      return { kind = nodeKind, children = children or {} }
    end
  end
  return {
    column = node("column"),
    row = node("row"),
    glyph = node("glyph"),
    label = node("label"),
  }
end

local function loadWidget(vertical)
  local rendered = {}
  local watchers = {}
  local env = setmetatable({
    ui = makeUi(),
    require = function(path) return assert(loadfile(path))() end,
    barWidget = {
      isVertical = function() return vertical end,
      render = function(value) rendered[#rendered + 1] = value end,
    },
    noctalia = {
      getConfig = function() return nil end,
      timeFormat = function() return "%H:%M" end,
      formatTime = function() return "12:00" end,
      nowMs = function() return 0 end,
      tr = function(key) return key end,
      togglePanel = function() end,
      state = {
        get = function() return nil end,
        set = function() end,
        watch = function(key, callback) watchers[key] = callback end,
      },
    },
  }, { __index = _G })
  assert(loadfile("widget.luau", "t", env))()
  return rendered, watchers, env
end

do
  local rendered, watchers = loadWidget(true)
  check("widget renders at load", 1, #rendered)
  check("vertical bar widget is a column", "column", rendered[1].kind)
  -- Inside the watch callbacks the bar context is gone; the cached orientation must win.
  watchers["clock.timer"]({ state = "running", count = 2, endAtMs = 60000 })
  watchers["clock.alarms"]({})
  local kinds = {}
  for index, value in ipairs(rendered) do
    kinds[index] = value.kind
  end
  local steady = true
  for _, kind in ipairs(kinds) do
    if kind ~= "column" then steady = false end
  end
  check("vertical bar keeps a column after state updates", true, steady)
end

do
  local rendered, watchers = loadWidget(false)
  check("horizontal bar widget is a row", "row", rendered[1].kind)
  for _, callback in pairs(watchers) do
    callback(nil)
  end
  local steady = true
  for _, value in ipairs(rendered) do
    if value.kind ~= "row" then steady = false end
  end
  check("horizontal bar stays a row after state updates", true, steady)
end
local function checkNear(name, expected, actual)
  if actual and math.abs(expected - actual) < 0.000001 then
    passed = passed + 1
  else
    failed = failed + 1
    io.write(string.format("FAIL %s\n  expected: %s\n  actual:   %s\n", name, show(expected), show(actual)))
  end
end

check("iso weekday 2024-01-01", 1, Time.isoWeekday(2024, 1, 1))
check("iso weekday 2024-03-10", 7, Time.isoWeekday(2024, 3, 10))
check("iso weekday 2025-03-10", 1, Time.isoWeekday(2025, 3, 10))
check("iso weekday 2000-02-29", 2, Time.isoWeekday(2000, 2, 29))

check("ordinal epoch", 0, Time.dateOrdinal(1970, 1, 1))
check("ordinal leap day", 1, Time.dateOrdinal(2020, 2, 29) - Time.dateOrdinal(2020, 2, 28))

for _, date in ipairs({
  { 1970, 1, 1 },
  { 1999, 12, 31 },
  { 2000, 2, 29 },
  { 2024, 12, 31 },
  { 2026, 12, 1 },
}) do
  local ordinal = Time.dateOrdinal(date[1], date[2], date[3])
  local y, m, d = Time.civilFromDays(ordinal)
  check("civil roundtrip " .. date[1] .. "-" .. date[2] .. "-" .. date[3],
    Time.dateKey(date[1], date[2], date[3]), Time.dateKey(y, m, d))
end

local y, m, d = Time.addDays(2024, 2, 28, 1)
check("add day over leap", "2024-02-29", Time.dateKey(y, m, d))
y, m, d = Time.addDays(2023, 12, 31, 1)
check("add day over year", "2024-01-01", Time.dateKey(y, m, d))

check("format clock 24h", "07:05", Time.formatClock(7, 5, false))
local text, suffix = Time.formatClock(0, 5, true)
check("format clock 12h midnight", "12:05", text)
check("format clock 12h suffix", "AM", suffix)
text, suffix = Time.formatClock(13, 0, true)
check("format clock 12h afternoon", "1:00", text)
check("format clock 12h PM", "PM", suffix)

check("parse clock padded", 7, select(1, Time.parseClock("07:05")))
check("parse clock minute", 5, select(2, Time.parseClock("07:05")))
check("parse clock bare", 21, select(1, Time.parseClock("2130")))
check("parse clock invalid hour", nil, Time.parseClock("24:00"))
check("parse clock invalid text", nil, Time.parseClock("seven"))
check("parse clock pm", 19, select(1, Time.parseClock("7:30 PM")))
check("parse clock pm minutes", 30, select(2, Time.parseClock("7:30 PM")))
check("parse clock pm glued", 19, select(1, Time.parseClock("7:30PM")))
check("parse clock am lowercase", 0, select(1, Time.parseClock("12:15 am")))
check("parse clock pm noon", 12, select(1, Time.parseClock("12:00 pm")))
check("parse clock am midnight", 0, select(1, Time.parseClock("12:30 a.m.")))
check("parse clock meridiem needs 1-12", nil, Time.parseClock("13:30 PM"))
check("parse clock meridiem needs minutes", nil, Time.parseClock("7 PM"))

check("parse duration plain", 300000, Time.parseDuration("5"))
check("parse duration minutes", 5400000, Time.parseDuration("90m"))
check("parse duration unit mix", 5400000, Time.parseDuration("1h 30m"))
check("parse duration compact", 5400000, Time.parseDuration("1h30m"))
check("parse duration decimal", 5400000, Time.parseDuration("1.5h"))
check("parse duration colon", 90000, Time.parseDuration("1:30"))
check("parse duration colon full", 3661000, Time.parseDuration("1:01:01"))
check("parse duration seconds", 45000, Time.parseDuration("45s"))
check("parse duration invalid", nil, Time.parseDuration("1h30"))
check("parse duration empty", nil, Time.parseDuration(""))

check("format duration 5m", "05:00", Time.formatDuration(300000))
check("format duration 1h", "1:00:00", Time.formatDuration(3600000))
check("format duration ceil", "00:01", Time.formatDuration(1))
check("format duration zero", "00:00", Time.formatDuration(0))
check("format stopwatch short", "01:02.34", Time.formatStopwatch(62340))
check("format stopwatch hour", "1:01:01.01", Time.formatStopwatch(3661010))
check("format compact minutes", "5:00", Time.formatCompact(300000))
check("format compact hours", "1:05", Time.formatCompact(3900000))

check("parse offset colon", 330, Time.parseOffset("+05:30"))
check("parse offset negative", -480, Time.parseOffset("-0800"))
check("parse offset utc", 0, Time.parseOffset("UTC"))
check("parse offset hour only", 300, Time.parseOffset("+5"))
check("parse offset compact", 330, Time.parseOffset("+0530"))
check("parse offset zulu", 0, Time.parseOffset("Z"))
check("format offset", "+05:30", Time.formatOffset(330))
check("format offset negative", "-08:00", Time.formatOffset(-480))

local tab = table.concat({
  "# tz zone table",
  "US\t+404251-0740023\tAmerica/New_York\tEastern (most areas)",
  "JP\t+353916+1394441\tAsia/Tokyo\tJapan",
  "ES\t+4024-00341\tEurope/Madrid\tSpain (mainland)",
}, "\n")
local zones = Time.parseZoneTab(tab)
check("zone tab count", 3, #zones)
check("zone tab zone", "America/New_York", zones[1].zone)
check("zone tab city", "New York", zones[1].city)
check("zone tab area", "America", zones[1].area)
checkNear("zone tab latitude", 40.714166666667, zones[1].lat)
checkNear("zone tab longitude", -74.006388888889, zones[1].lon)

check("search exact", "America/New_York", Time.searchZones(zones, "new york", 5)[1].zone)
check("search country", "Asia/Tokyo", Time.searchZones(zones, "JP", 5)[1].zone)
check("search none", nil, Time.searchZones(zones, "berlin", 5)[1])
check("search limit", 2, #Time.searchZones(zones, "", 2))

local now = os.time({ year = 2025, month = 3, day = 10, hour = 7, min = 0, sec = 0 })
local parts = Time.timeParts(now)
check("time parts hour", 7, parts.hour)
check("time parts iso", 1, parts.iso)
check("next date earlier", "2025-03-11", Time.nextDateFor(6, 59, now))
check("next date later", "2025-03-10", Time.nextDateFor(7, 1, now))

local daily = { enabled = true, hour = 7, minute = 0, days = { 1, 2, 3, 4, 5 } }
check("alarm due", true, Time.alarmDue(daily, now))
check("alarm due wrong minute", false, Time.alarmDue(daily, now + 60))
daily.lastFired = parts.key
check("alarm due once per day", false, Time.alarmDue(daily, now))
daily.lastFired = nil
daily.days = { 2 }
check("alarm due wrong weekday", false, Time.alarmDue(daily, now))

local once = { enabled = true, hour = 7, minute = 0, days = {}, onceDate = parts.key }
check("one time due", true, Time.alarmDue(once, now))
once.onceDate = "2025-03-11"
check("one time other day", false, Time.alarmDue(once, now))

local nextAt = Time.nextOccurrence({ enabled = true, hour = 8, minute = 30, days = {} }, now)
check("next occurrence hour", 8, tonumber(os.date("%H", nextAt)))
check("next occurrence minute", 30, tonumber(os.date("%M", nextAt)))
check("next occurrence day", 10, tonumber(os.date("%d", nextAt)))
nextAt = Time.nextOccurrence({ enabled = true, hour = 6, minute = 30, days = {} }, now)
check("next occurrence tomorrow", 11, tonumber(os.date("%d", nextAt)))
check("next occurrence tomorrow minute", 30, tonumber(os.date("%M", nextAt)))

check("days summary once", "once", Time.daysSummary({}))
check("days summary daily", "daily", Time.daysSummary({ 1, 2, 3, 4, 5, 6, 7 }))
check("days summary weekdays", "weekdays", Time.daysSummary({ 1, 2, 3, 4, 5 }))
check("days summary weekends", "weekends", Time.daysSummary({ 6, 7 }))
check("days summary custom", "custom", Time.daysSummary({ 1, 3, 5 }))

check("palette black luminance", 0, Palette.luminance("#000000"))
check("palette white luminance", 1, Palette.luminance("#ffffff"))
check("palette white is light", true, Palette.isLight("#ffffff"))
check("palette black is light", false, Palette.isLight("#000000"))
check("palette white contrast", "#141218", Palette.contrastText("#ffffff"))
check("palette black contrast", "#f7f3ff", Palette.contrastText("#000000"))
check("palette valid role", true, Palette.isRole("primary_container"))
check("palette invalid role", false, Palette.isRole("primary"))

local parisLat, parisLon = Time.parseCoordinate("+4852+00220")
check("coordinate without seconds lat", "48.8667", string.format("%.4f", parisLat))
check("coordinate without seconds lon", "2.3333", string.format("%.4f", parisLon))
local sydneyLat, sydneyLon = Time.parseCoordinate("-3352+15113")
check("negative coordinate lat", "-33.8667", string.format("%.4f", sydneyLat))
check("coordinate with five longitude digits", "151.2167", string.format("%.4f", sydneyLon))
local tokyoLat, tokyoLon = Time.parseCoordinate("+353916+1394441")
check("coordinate with seconds lat", "35.6544", string.format("%.4f", tokyoLat))
check("coordinate with seconds lon", "139.7447", string.format("%.4f", tokyoLon))
check("invalid coordinate", nil, (Time.parseCoordinate("+48+2")))

io.write(string.format("%d passed, %d failed\n", passed, failed))
if failed > 0 then
  os.exit(1)
end
