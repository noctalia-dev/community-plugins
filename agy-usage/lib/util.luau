--!nonstrict
local M = {}

local OK_ROLES = { primary = true, secondary = true, tertiary = true, on_surface = true }
local WARN_ROLES = { secondary = true, tertiary = true, error = true, primary = true }

function M.okColor()
	local value = noctalia.getConfig("ok_color")
	if type(value) == "string" and OK_ROLES[value] then
		return value
	end
	return "primary"
end

function M.warnColor()
	local value = noctalia.getConfig("warn_color")
	if type(value) == "string" and WARN_ROLES[value] then
		return value
	end
	return "secondary"
end

function M.displayMode()
	return noctalia.getConfig("display_mode") == "used" and "used" or "remaining"
end

function M.pct(fraction)
	if type(fraction) ~= "number" then
		return "—"
	end
	return string.format("%d%%", math.floor(math.clamp(fraction, 0, 1) * 100 + 0.5))
end

function M.displayFraction(remaining, displayMode)
	local clamped = math.clamp(remaining, 0, 1)
	if displayMode == "used" then
		return 1 - clamped
	end
	return clamped
end

function M.level(remaining)
	if type(remaining) ~= "number" then
		return "unknown"
	end
	local used = 1 - math.clamp(remaining, 0, 1)
	local warn = math.clamp((tonumber(noctalia.getConfig("warn_percent")) or 70) / 100, 0.01, 0.99)
	local critical = math.max(warn, math.clamp((tonumber(noctalia.getConfig("critical_percent")) or 90) / 100, 0.01, 1))
	if used >= critical then
		return "critical"
	elseif used >= warn then
		return "warn"
	end
	return "ok"
end

function M.levelColor(lvl)
	if lvl == "critical" then
		return "error"
	elseif lvl == "warn" then
		return M.warnColor()
	elseif lvl == "ok" then
		return M.okColor()
	end
	return "on_surface_variant"
end

-- Palette role for a remaining fraction; the thresholds are on the used share.
function M.severity(remaining)
	return M.levelColor(M.level(remaining))
end

function M.windowLabel(window)
	if window == "5h" then
		return noctalia.tr("window.five_hour")
	elseif window == "weekly" then
		return noctalia.tr("window.weekly")
	end
	return tostring(window)
end

function M.windowShort(window)
	if window == "5h" then
		return noctalia.tr("window.five_hour_short")
	elseif window == "weekly" then
		return noctalia.tr("window.weekly_short")
	end
	return tostring(window)
end

-- "Gemini Models" -> "Gemini", "Claude and GPT models" -> "Claude/GPT": short enough for a tooltip key.
function M.groupShort(name)
	if type(name) ~= "string" then
		return "—"
	end
	local short = name:gsub("%s+[Mm]odels$", ""):gsub("%s+and%s+", "/")
	return short
end

local function daysFromCivil(y, m, d)
	y = y - (m <= 2 and 1 or 0)
	local era = (y >= 0 and y or y - 399) // 400
	local yoe = y - era * 400
	local doy = (153 * (m + (m > 2 and -3 or 9)) + 2) // 5 + d - 1
	local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
	return era * 146097 + doe - 719468
end

-- agy prints reset times in UTC ("2026-12-08T01:37:31Z").
local function remainingSeconds(ts)
	if type(ts) ~= "string" then
		return nil
	end
	local y, mo, d, h, mi, s = ts:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)")
	if not y then
		return nil
	end
	local epoch = daysFromCivil(tonumber(y), tonumber(mo), tonumber(d)) * 86400
		+ tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
	return epoch - os.time()
end

function M.countdown(ts)
	local diff = remainingSeconds(ts)
	if diff == nil then
		return nil
	end
	if diff <= 0 then
		return noctalia.tr("countdown.now")
	end
	if diff < 60 then
		return noctalia.tr("countdown.less_than_min")
	end
	local days = diff // 86400
	local hours = (diff % 86400) // 3600
	local mins = (diff % 3600) // 60
	if days > 0 then
		return noctalia.tr("countdown.days_hours", { days = days, hours = hours })
	elseif hours > 0 then
		return noctalia.tr("countdown.hours_mins", { hours = hours, mins = mins })
	end
	return noctalia.tr("countdown.mins", { mins = mins })
end

function M.countdownShort(ts)
	local diff = remainingSeconds(ts)
	if diff == nil then
		return nil
	end
	if diff <= 0 then
		return "0m"
	end
	if diff < 60 then
		return "< 1m"
	end
	local days = diff // 86400
	local hours = (diff % 86400) // 3600
	local mins = (diff % 3600) // 60
	if days > 0 then
		return string.format("%dd %dh", days, hours)
	elseif hours > 0 then
		return string.format("%dh %dm", hours, mins)
	end
	return string.format("%dm", mins)
end

return M
