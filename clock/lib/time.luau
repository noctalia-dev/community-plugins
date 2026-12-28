-- Pure time and scheduling helpers for the Clock plugin.
-- Kept Lua 5.4 compatible so the unit tests run without a Luau runtime.

local M = {}

M.DAY_SECONDS = 86400

local function trim(text)
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function contains(list, value)
  for i = 1, #list do
    if list[i] == value then
      return true
    end
  end
  return false
end

local function pad2(value)
  return string.format("%02d", value)
end

M.pad2 = pad2

function M.isoWeekday(year, month, day)
  local offsets = { 0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4 }
  local y = year
  if month < 3 then
    y = y - 1
  end
  local w = (y + math.floor(y / 4) - math.floor(y / 100) + math.floor(y / 400) + offsets[month] + day) % 7
  return ((w + 6) % 7) + 1
end

function M.dateOrdinal(year, month, day)
  local y = year
  if month <= 2 then
    y = y - 1
  end
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local shifted = month > 2 and month - 3 or month + 9
  local doy = math.floor((153 * shifted + 2) / 5) + day - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
end

function M.civilFromDays(days)
  local z = days + 719468
  local era = math.floor(z / 146097)
  local doe = z - era * 146097
  local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
  local year = yoe + era * 400
  local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
  local mp = math.floor((5 * doy + 2) / 153)
  local day = doy - math.floor((153 * mp + 2) / 5) + 1
  local month = mp < 10 and mp + 3 or mp - 9
  if month <= 2 then
    year = year + 1
  end
  return year, month, day
end

function M.dateKey(year, month, day)
  return string.format("%04d-%02d-%02d", year, month, day)
end

function M.addDays(year, month, day, delta)
  local y, m, d = M.civilFromDays(M.dateOrdinal(year, month, day) + delta)
  return y, m, d
end

function M.timeParts(nowSec)
  local t = os.date("*t", nowSec)
  local ordinal = M.dateOrdinal(t.year, t.month, t.day)
  return {
    year = t.year,
    month = t.month,
    day = t.day,
    hour = t.hour,
    minute = t.min,
    second = t.sec,
    wday = t.wday,
    iso = M.isoWeekday(t.year, t.month, t.day),
    ordinal = ordinal,
    key = M.dateKey(t.year, t.month, t.day),
  }
end

function M.formatClock(hour, minute, twelveHour)
  if twelveHour then
    local h = hour % 12
    if h == 0 then
      h = 12
    end
    return string.format("%d:%02d", h, minute), hour < 12 and "AM" or "PM"
  end
  return string.format("%02d:%02d", hour, minute), nil
end

function M.isTwelveHour(mode, systemPattern)
  if mode == "12h" then
    return true
  end
  if mode == "24h" then
    return false
  end
  local pattern = systemPattern or ""
  return pattern:find("%I", 1, true) ~= nil or pattern:find("%p", 1, true) ~= nil
end

-- Parses "HH:MM", "H:MM" or "HHMM" in 24-hour form. A trailing am/pm (or a.m./p.m.)
-- is accepted too, so "7:30 PM" means 19:30 rather than 07:30; the caller has to keep
-- the meridiem out of any label it extracts itself.
function M.parseClock(text)
  local value = trim(text or ""):lower()
  local clock, meridiem = value:match("^(.-)%s*([ap])%.?m%.?$")
  if clock then
    value = clock
  end
  local hour, minute = value:match("^(%d%d?):(%d%d)$")
  if not hour then
    hour, minute = value:match("^(%d%d)(%d%d)$")
  end
  if not hour then
    return nil
  end
  local h = tonumber(hour)
  local m = tonumber(minute)
  if not h or not m or m < 0 or m > 59 then
    return nil
  end
  if meridiem then
    if h < 1 or h > 12 then
      return nil
    end
    if meridiem == "a" then
      h = h % 12
    else
      h = h % 12 + 12
    end
  end
  if h < 0 or h > 23 then
    return nil
  end
  return h, m
end

function M.parseDuration(text)
  local value = trim(text or ""):lower():gsub("%s+", ""):gsub(",", ".")
  if value == "" then
    return nil
  end
  local h, m, s = value:match("^(%d+):(%d+):(%d+)$")
  if h then
    return (tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(s)) * 1000
  end
  m, s = value:match("^(%d+):(%d+)$")
  if m then
    return (tonumber(m) * 60 + tonumber(s)) * 1000
  end
  if value:match("^%d+%.?%d*$") then
    return math.floor(tonumber(value) * 60000 + 0.5)
  end
  local total = 0
  local position = 1
  while position <= #value do
    local startAt, endAt, number, unit = value:find("(%d+%.?%d*)([hms])", position)
    if not startAt or startAt ~= position then
      return nil
    end
    local amount = tonumber(number)
    if not amount then
      return nil
    end
    if unit == "h" then
      total = total + amount * 3600
    elseif unit == "m" then
      total = total + amount * 60
    else
      total = total + amount
    end
    position = endAt + 1
  end
  if position == 1 then
    return nil
  end
  return math.floor(total * 1000 + 0.5)
end

function M.formatDuration(ms)
  local total = math.max(0, math.ceil((ms or 0) / 1000))
  local hours = math.floor(total / 3600)
  local minutes = math.floor(total / 60) % 60
  local seconds = total % 60
  if hours > 0 then
    return string.format("%d:%02d:%02d", hours, minutes, seconds)
  end
  return string.format("%02d:%02d", minutes, seconds)
end

function M.formatStopwatch(ms)
  local total = math.max(0, math.floor(ms or 0))
  local centis = math.floor(total / 10) % 100
  local seconds = math.floor(total / 1000) % 60
  local minutes = math.floor(total / 60000) % 60
  local hours = math.floor(total / 3600000)
  if hours > 0 then
    return string.format("%d:%02d:%02d.%02d", hours, minutes, seconds, centis)
  end
  return string.format("%02d:%02d.%02d", minutes, seconds, centis)
end

function M.formatCompact(ms)
  local total = math.max(0, math.ceil((ms or 0) / 1000))
  local hours = math.floor(total / 3600)
  local minutes = math.floor(total / 60) % 60
  local seconds = total % 60
  if hours > 0 then
    return string.format("%d:%02d", hours, minutes)
  end
  return string.format("%d:%02d", minutes, seconds)
end

function M.parseOffset(text)
  local value = trim(text or ""):upper():gsub("%s+", "")
  if value == "Z" then
    return 0
  end
  value = value:gsub("^UTC", ""):gsub("^GMT", "")
  if value == "" then
    return 0
  end
  local sign, rest = value:match("^([+-]?)(.*)$")
  if not rest or rest == "" then
    return nil
  end
  local hour, minute
  if rest:find(":", 1, true) then
    hour, minute = rest:match("^(%d%d?):(%d%d?)$")
  elseif #rest <= 2 then
    hour, minute = rest, "0"
  elseif #rest == 3 then
    hour, minute = rest:sub(1, 1), rest:sub(2)
  elseif #rest == 4 then
    hour, minute = rest:sub(1, 2), rest:sub(3)
  end
  if not hour then
    return nil
  end
  local h = tonumber(hour)
  local m = tonumber(minute)
  if not h or not m or h > 14 or m > 59 then
    return nil
  end
  local total = h * 60 + m
  if sign == "-" then
    total = -total
  end
  return total
end

function M.formatOffset(minutes)
  local value = minutes or 0
  local sign = value < 0 and "-" or "+"
  local absolute = math.abs(value)
  return string.format("%s%02d:%02d", sign, math.floor(absolute / 60), absolute % 60)
end

function M.hasDay(days, iso)
  if not days then
    return false
  end
  for i = 1, #days do
    if days[i] == iso or (i == iso and days[i] == true) then
      return true
    end
  end
  return false
end

function M.nextDateFor(hour, minute, nowSec)
  local p = M.timeParts(nowSec)
  local target = hour * 60 + minute
  local current = p.hour * 60 + p.minute
  if target > current then
    return p.key
  end
  local y, m, d = M.addDays(p.year, p.month, p.day, 1)
  return M.dateKey(y, m, d)
end

function M.alarmDue(alarm, nowSec)
  if not alarm or not alarm.enabled then
    return false
  end
  local p = M.timeParts(nowSec)
  if alarm.lastFired == p.key then
    return false
  end
  if alarm.hour ~= p.hour or alarm.minute ~= p.minute then
    return false
  end
  local days = alarm.days or {}
  if #days > 0 then
    return M.hasDay(days, p.iso)
  end
  return alarm.onceDate == p.key
end

-- Convert a local wall-clock date and time to a Unix timestamp using the same
-- calendar the runtime exposes through os.date. Plugin sandboxes do not always make
-- os.time agree with os.date about the local timezone, so anchor on nowSec and
-- correct the guess until its wall-clock parts match the requested date and time.
function M.wallTimestamp(year, month, day, hour, minute, nowSec)
  local anchor = nowSec - (nowSec % 60)
  local anchorParts = M.timeParts(anchor)
  local targetOrdinal = M.dateOrdinal(year, month, day)
  local targetMinute = hour * 60 + minute
  local guess = anchor
    + (targetOrdinal - anchorParts.ordinal) * 86400
    + (targetMinute - (anchorParts.hour * 60 + anchorParts.minute)) * 60
  for _ = 1, 4 do
    local parts = M.timeParts(guess)
    local wanted = targetOrdinal * 1440 + targetMinute
    local actual = parts.ordinal * 1440 + parts.hour * 60 + parts.minute
    local delta = (wanted - actual) * 60
    if delta == 0 then
      break
    end
    guess = guess + delta
  end
  return guess
end

function M.nextOccurrence(alarm, nowSec)
  if not alarm or not alarm.enabled then
    return nil
  end
  local p = M.timeParts(nowSec)
  local current = p.hour * 60 + p.minute
  local target = alarm.hour * 60 + alarm.minute
  local days = alarm.days or {}
  for offset = 0, 8 do
    local y, m, d = M.addDays(p.year, p.month, p.day, offset)
    local key = M.dateKey(y, m, d)
    local allowed = false
    if #days > 0 then
      allowed = M.hasDay(days, M.isoWeekday(y, m, d))
    elseif alarm.onceDate then
      allowed = alarm.onceDate == key
    else
      allowed = offset == 0 and target > current or offset == 1
    end
    if allowed then
      local timestamp = M.wallTimestamp(y, m, d, alarm.hour, alarm.minute, nowSec)
      if timestamp and timestamp > nowSec then
        return timestamp, key
      end
    end
  end
  return nil
end

function M.daysSummary(days)
  local count = #(days or {})
  if count == 0 then
    return "once"
  end
  if count == 7 then
    return "daily"
  end
  local weekdays = true
  for day = 1, 5 do
    if not M.hasDay(days, day) then
      weekdays = false
      break
    end
  end
  if weekdays and count == 5 then
    return "weekdays"
  end
  if count == 2 and M.hasDay(days, 6) and M.hasDay(days, 7) then
    return "weekends"
  end
  return "custom"
end

local function parseCoordinatePart(digits, degreeDigits)
  local length = #digits
  if length ~= degreeDigits + 2 and length ~= degreeDigits + 4 then
    return nil
  end
  local degrees = tonumber(digits:sub(1, degreeDigits))
  local minutes = tonumber(digits:sub(degreeDigits + 1, degreeDigits + 2))
  local seconds = tonumber(digits:sub(degreeDigits + 3, degreeDigits + 4) or "0") or 0
  if not degrees or not minutes or minutes >= 60 or seconds >= 60 then
    return nil
  end
  return degrees + minutes / 60 + seconds / 3600
end

function M.parseCoordinate(value)
  local latSign, latDigits, lonSign, lonDigits = tostring(value or ""):match("^([+-])(%d+)([+-])(%d+)$")
  if not latSign then
    return nil, nil
  end
  local lat = parseCoordinatePart(latDigits, 2)
  local lon = parseCoordinatePart(lonDigits, 3)
  if lat == nil or lon == nil then
    return nil, nil
  end
  if latSign == "-" then
    lat = -lat
  end
  if lonSign == "-" then
    lon = -lon
  end
  return lat, lon
end

function M.prettyName(value)
  local name = (value or ""):gsub("_", " ")
  name = name:gsub("(%a)([%w']*)", function(first, rest)
    return first:upper() .. rest:lower()
  end)
  return name
end

function M.zoneCity(zone)
  local city = (zone or ""):match("([^/]+)$") or zone or ""
  local upper = city:upper()
  if upper == "UTC" or upper == "GMT" then
    return upper
  end
  return M.prettyName(city)
end

function M.zoneArea(zone)
  local area = (zone or ""):match("^([^/]+)/")
  if not area then
    return ""
  end
  return M.prettyName(area)
end

function M.parseZoneTab(text)
  local out = {}
  for line in (text or ""):gmatch("[^\n]+") do
    line = line:gsub("\r$", "")
    if line ~= "" and line:sub(1, 1) ~= "#" then
      local country, coords, zone, comment = line:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t?(.*)$")
      if zone and zone ~= "" then
        local lat, lon = M.parseCoordinate(coords)
        out[#out + 1] = {
          zone = zone,
          country = country,
          comment = comment or "",
          lat = lat,
          lon = lon,
          city = M.zoneCity(zone),
          area = M.zoneArea(zone),
        }
      end
    end
  end
  return out
end

local function scoreZone(zone, query)
  local city = zone.city:lower()
  local area = zone.area:lower()
  local id = zone.zone:lower()
  local country = zone.country:lower()
  if city == query then
    return 1000
  end
  if city:sub(1, #query) == query then
    return 850
  end
  if city:find(query, 1, true) then
    return 700
  end
  if id:find(query, 1, true) then
    return 500
  end
  if area:find(query, 1, true) then
    return 350
  end
  if country == query then
    return 200
  end
  return 0
end

function M.searchZones(zones, query, limit)
  local wanted = trim(query or ""):lower()
  local max = limit or 8
  local matches = {}
  for i = 1, #(zones or {}) do
    local zone = zones[i]
    if wanted == "" then
      matches[#matches + 1] = { zone = zone, score = 0 }
    else
      local score = scoreZone(zone, wanted)
      if score > 0 then
        matches[#matches + 1] = { zone = zone, score = score }
      end
    end
  end
  table.sort(matches, function(a, b)
    if a.score ~= b.score then
      return a.score > b.score
    end
    if a.zone.city ~= b.zone.city then
      return a.zone.city < b.zone.city
    end
    return a.zone.zone < b.zone.zone
  end)
  local out = {}
  for i = 1, math.min(max, #matches) do
    out[#out + 1] = matches[i].zone
  end
  return out
end

function M.dayDifference(targetOrdinal, localOrdinal)
  return targetOrdinal - localOrdinal
end

return M
