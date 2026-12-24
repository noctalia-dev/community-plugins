--!nonstrict
-- Panel clock formatting helper for OneDesk.
-- Does NOT use desktopWidget APIs; relies on noctalia.formatTime with os.date fallback.

local M = {}

local function formatWithFallback(pattern, ts, tz)
  if type(noctalia) == "table" and type(noctalia.formatTime) == "function" then
    local ok, formatted = pcall(noctalia.formatTime, pattern, ts, tz)
    if ok and type(formatted) == "string" and formatted ~= "" then
      return formatted
    end
  end
  local okOs, osFormatted = pcall(os.date, pattern, math.floor(ts))
  if okOs and type(osFormatted) == "string" then
    return osFormatted
  end
  return ""
end

function M.formatClock(nowTs, use24h, showSeconds, timezone)
  local ts = tonumber(nowTs) or os.time()
  if ts ~= ts or ts == math.huge or ts == -math.huge or ts < -62135596800 or ts > 253402300799 then
    ts = os.time()
  end
  local tz = type(timezone) == "string" and (timezone:gsub("^%s+", ""):gsub("%s+$", "")) or ""
  if tz ~= "" and type(noctalia) == "table" and type(noctalia.isValidTimezone) == "function" then
    local okValid, valid = pcall(noctalia.isValidTimezone, tz)
    if okValid and valid == false then
      tz = ""
    end
  end
  local is24h = use24h ~= false
  local withSeconds = showSeconds == true

  local timePattern
  if is24h then
    timePattern = withSeconds and "%H:%M:%S" or "%H:%M"
  else
    timePattern = withSeconds and "%I:%M:%S %p" or "%I:%M %p"
  end

  local timeText = formatWithFallback(timePattern, ts, tz)
  local dateText = formatWithFallback("%a, %b %d, %Y", ts, tz)
  if timeText == "" or dateText == "" then
    ts = os.time()
    if timeText == "" then
      timeText = formatWithFallback(timePattern, ts, tz)
    end
    if dateText == "" then
      dateText = formatWithFallback("%a, %b %d, %Y", ts, tz)
    end
  end

  return {
    timeText = timeText,
    dateText = dateText,
    timestamp = ts,
    key = timeText .. "|" .. dateText,
  }
end

function M.tickIntervalMs(showSeconds)
  if showSeconds == true then
    return 1000
  end
  return 15000
end

return M
