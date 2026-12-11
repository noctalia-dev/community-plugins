--!nonstrict
-- lib/time.luau
-- Relative times from story_timestamp. The API's short_parsed_date strings are
-- localized human text, so they are never parsed.
local M = {}

local function plural(n, unit)
	if n == 1 then
		return tostring(n) .. unit
	end
	return tostring(n) .. unit
end

-- Seconds ago -> "20m", "1h", "3d", "now". Compact by design: the row has one
-- line for feed and time.
function M.relative(secondsAgo)
	local n = tonumber(secondsAgo)
	if n == nil then
		return ""
	end
	if n < 60 then
		return "now"
	end
	local minutes = math.floor(n / 60)
	if minutes < 60 then
		return plural(minutes, "m")
	end
	local hours = math.floor(minutes / 60)
	if hours < 24 then
		return plural(hours, "h")
	end
	local days = math.floor(hours / 24)
	if days < 7 then
		return plural(days, "d")
	end
	local weeks = math.floor(days / 7)
	if weeks < 5 then
		return plural(weeks, "w")
	end
	local months = math.floor(days / 30)
	if months < 12 then
		return plural(months, "mo")
	end
	return plural(math.floor(days / 365), "y")
end

function M.relativeFor(timestamp, now)
	local ts = tonumber(timestamp)
	if ts == nil or ts <= 0 then
		return ""
	end
	return M.relative(math.max(0, (tonumber(now) or os.time()) - ts))
end

-- Milliseconds stamp -> compact age, for the widget tooltip.
function M.ago(stampMs, nowMs)
	local stamp = tonumber(stampMs)
	if stamp == nil or stamp <= 0 then
		return nil
	end
	local seconds = math.max(0, math.floor(((tonumber(nowMs) or 0) - stamp) / 1000))
	return M.relative(seconds)
end

function M.clock(ms)
	local stamp = tonumber(ms)
	if stamp == nil or stamp <= 0 then
		return nil
	end
	local ok, text = pcall(os.date, "%H:%M", math.floor(stamp / 1000))
	return ok and text or nil
end

return M
