--!nonstrict
-- Pure helpers that turn an AlAdhan calendar response into compact per-day
-- records. Kept free of side effects so the parsing rules are easy to check.

local M = {}

local NAMES = {
	fajr = "Fajr",
	sunrise = "Sunrise",
	dhuhr = "Dhuhr",
	asr = "Asr",
	maghrib = "Maghrib",
	isha = "Isha",
}

-- Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's algorithm).
function M.daysFromCivil(y: number, m: number, d: number): number
	if m <= 2 then
		y -= 1
	end
	local era = (if y >= 0 then y else y - 399) // 400
	local yoe = y - era * 400
	local mp = (m + 9) % 12
	local doy = (153 * mp + 2) // 5 + d - 1
	local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
	return era * 146097 + doe - 719468
end

-- Parses "2026-12-23T05:10:00+03:00" into Unix seconds, the "HH:MM" wall clock
-- at the location, and the "YYYY-MM-DD" date.
function M.parseIso(value: string?)
	if type(value) ~= "string" then
		return nil
	end
	local y, mo, d, h, mi, s, zone = value:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):?(%d*)(.*)$")
	if not y then
		return nil
	end
	local function num(text: string): number
		return tonumber(text) or 0
	end
	local offset = 0
	local sign, oh, om = zone:match("^([%+%-])(%d%d):?(%d%d)")
	if sign then
		offset = (num(oh) * 3600 + num(om) * 60) * (if sign == "-" then -1 else 1)
	end
	local days = M.daysFromCivil(num(y), num(mo), num(d))
	local unix = days * 86400 + num(h) * 3600 + num(mi) * 60 + num(s) - offset
	return unix, string.format("%s:%s", h, mi), string.format("%s-%s-%s", y, mo, d)
end

-- Converts one AlAdhan day into { date, friday, hijri, times, clocks }.
function M.compactDay(entry)
	if type(entry) ~= "table" or type(entry.timings) ~= "table" then
		return nil
	end
	local times, clocks = {}, {}
	local date = nil
	for id, apiName in pairs(NAMES) do
		local unix, clock, day = M.parseIso(entry.timings[apiName])
		if not unix then
			return nil
		end
		times[id] = unix
		clocks[id] = clock
		if id == "fajr" then
			date = day
		end
	end

	local gregorian = entry.date and entry.date.gregorian
	local weekday = gregorian and gregorian.weekday and gregorian.weekday.en
	local hijri = entry.date and entry.date.hijri
	local hijriDate = nil
	if type(hijri) == "table" and hijri.month then
		hijriDate = {
			day = tonumber(hijri.day),
			month = tonumber(hijri.month.number),
			year = tonumber(hijri.year),
		}
	end

	return {
		date = date,
		friday = weekday == "Friday",
		hijri = hijriDate,
		times = times,
		clocks = clocks,
	}
end

-- Reads a monthly calendar response (`data` is an array of days). Returns days
-- keyed by date and the metadata the API reports: the timezone and the method
-- it applied.
function M.parseMonth(response)
	if type(response) ~= "table" or response.code ~= 200 or type(response.data) ~= "table" then
		return nil
	end
	local days, count = {}, 0
	local meta = nil
	for _, entry in ipairs(response.data) do
		local day = M.compactDay(entry)
		if day and day.date then
			days[day.date] = day
			count += 1
		end
		if not meta and type(entry.meta) == "table" then
			meta = {
				timezone = entry.meta.timezone,
				method = entry.meta.method and tonumber(entry.meta.method.id),
			}
		end
	end
	if count == 0 then
		return nil
	end
	return days, meta or {}
end

return M
