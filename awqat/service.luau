--!nonstrict
-- Background service. It resolves the location, fetches prayer times a month
-- at a time from the AlAdhan calendar API, caches each month on disk,
-- publishes today and tomorrow for the other entries, and sends reminders.
--
-- When the calculation method is "auto", no method is sent and AlAdhan picks the
-- one used where the coordinates are (Umm Al-Qura in Saudi Arabia, for example).

local common = require("./lib/common.luau")
local calendar = require("./lib/calendar.luau")

local API = "https://api.aladhan.com/v1"
local RETRY_DELAYS = { 15, 60, 300, 900, 3600 }
local FIRED_KEY = "awqat.fired"

noctalia.setUpdateInterval(1000)

local months = {} -- ["YYYY-MM"] = { key, days, meta, label }
local pending = nil -- month being fetched
local retryAt, retryCount = 0, 0
local lastError = ""
local publishedFor = ""

-- ── Settings and location ────────────────────────────────────────────────────

local function setting(key, fallback)
	local value = noctalia.getConfig(key)
	if value == nil or value == "" then
		return fallback
	end
	return value
end

local function round2(x: number): number
	return math.floor(x * 100 + 0.5) / 100
end

-- Coordinates Noctalia already resolved for weather, when they match its settings.
local function shellResolvedCoords(location)
	local base = noctalia.getenv("XDG_CACHE_HOME")
	if not base or base == "" then
		base = noctalia.expandPath("~/.cache")
	end
	local raw = noctalia.readFile(base .. "/noctalia/location.json")
	if not raw then
		return nil
	end
	local cached = noctalia.json.decode(raw)
	if type(cached) ~= "table" then
		return nil
	end
	local lat, lon = tonumber(cached.latitude), tonumber(cached.longitude)
	if not lat or not lon then
		return nil
	end
	-- Ignore coordinates left over from a different location setting.
	if location.auto_locate == true then
		if cached.auto_locate ~= true then
			return nil
		end
	elseif cached.address ~= location.address then
		return nil
	end
	return lat, lon, cached.name
end

-- Returns { query, key, label } describing where to fetch for, or nil and an
-- error translation key.
local function resolveLocation()
	if setting("location_mode", "shell") == "manual" then
		local lat, lon = tonumber(setting("latitude", "")), tonumber(setting("longitude", ""))
		if not lat or not lon or math.abs(lat) > 90 or math.abs(lon) > 180 then
			return nil, "error.coords"
		end
		lat, lon = round2(lat), round2(lon)
		return {
			query = string.format("latitude=%.2f&longitude=%.2f", lat, lon),
			key = string.format("c:%.2f,%.2f", lat, lon),
			label = string.format("%.2f, %.2f", lat, lon),
		}
	end

	local location = noctalia.getSetting("location")
	if type(location) ~= "table" then
		location = {}
	end
	if type(location.address) ~= "string" then
		location.address = ""
	end

	local lat, lon, name = shellResolvedCoords(location)
	if not lat then
		local manualLat, manualLon = tonumber(location.latitude), tonumber(location.longitude)
		if location.auto_locate ~= true and location.address == "" and manualLat and manualLon then
			lat, lon = manualLat, manualLon
		end
	end
	if lat then
		lat, lon = round2(lat), round2(lon)
		local label = if type(name) == "string" and name ~= "" then name else location.address
		return {
			query = string.format("latitude=%.2f&longitude=%.2f", lat, lon),
			key = string.format("c:%.2f,%.2f", lat, lon),
			label = if label ~= "" then label else string.format("%.2f, %.2f", lat, lon),
		}
	end

	-- Noctalia has not resolved the address yet: let AlAdhan geocode it.
	if location.address ~= "" then
		return {
			address = location.address,
			key = "a:" .. location.address,
			label = location.address,
		}
	end
	return nil, "error.location"
end

local function optionsQuery()
	local parts = {}
	local method = setting("method", "auto")
	if method ~= "auto" then
		table.insert(parts, "method=" .. noctalia.string.urlEncode(method))
	end
	table.insert(parts, "school=" .. noctalia.string.urlEncode(setting("school", "0")))
	return table.concat(parts, "&")
end

local function cacheKey(loc)
	return loc.key .. "|" .. optionsQuery()
end

-- ── Disk cache ───────────────────────────────────────────────────────────────
-- One small file per month keeps every decode well inside the script CPU budget.

local function monthId(year: number, month: number): string
	return string.format("%04d-%02d", year, month)
end

local function cachePath(id: string)
	local dir = noctalia.pluginDataDir()
	if not dir then
		return nil
	end
	return string.format("%s/calendar-%s.json", dir, id)
end

local function loadFromDisk(id: string, key: string)
	local path = cachePath(id)
	local raw = path and noctalia.readFile(path)
	if not raw then
		return nil
	end
	local stored = noctalia.json.decode(raw)
	if type(stored) ~= "table" or stored.key ~= key or type(stored.days) ~= "table" then
		return nil
	end
	return stored
end

local function saveToDisk(id: string, entry)
	local path = cachePath(id)
	local encoded = path and noctalia.json.encode(entry)
	if encoded then
		noctalia.writeFile(path, encoded)
	end
end

-- ── Fetching ─────────────────────────────────────────────────────────────────

local function fetchMonth(year: number, month: number, loc, key: string)
	if noctalia.getSetting("shell.offline_mode") == true then
		lastError = "error.offline"
		publishedFor = ""
		return
	end

	local url
	if loc.address then
		url = string.format(
			"%s/calendarByAddress/%d/%d?address=%s&iso8601=true&%s",
			API,
			year,
			month,
			noctalia.string.urlEncode(loc.address),
			optionsQuery()
		)
	else
		url = string.format("%s/calendar/%d/%d?%s&iso8601=true&%s", API, year, month, loc.query, optionsQuery())
	end

	-- Arm the retry delay before the request, so any failure, even one that
	-- escapes this callback, waits before the next attempt.
	retryCount = math.min(retryCount + 1, #RETRY_DELAYS)
	retryAt = os.time() + RETRY_DELAYS[retryCount]

	local id = monthId(year, month)
	pending = id
	noctalia.log(string.format("awqat: fetching %s for %s", id, loc.key))
	local accepted = noctalia.http({
		url = url,
		follow_redirects = true,
		headers = { "Accept: application/json" },
	}, function(res)
		pending = nil
		if not res.ok or res.body == "" then
			noctalia.log(string.format("awqat: request failed (status %s)", tostring(res.status)))
			lastError = "error.network"
			publishedFor = ""
			return
		end
		local days, meta = calendar.parseMonth((noctalia.json.decode(res.body)))
		if not days then
			lastError = "error.parse"
			publishedFor = ""
			return
		end
		local entry = { key = key, label = loc.label, meta = meta, days = days }
		months[id] = entry
		saveToDisk(id, entry)
		lastError = ""
		retryCount, retryAt = 0, 0
		publishedFor = ""
		noctalia.log(string.format("awqat: cached %s (method %s)", id, tostring(meta.method)))
	end)
	if accepted == false then
		pending = nil
		lastError = "error.network"
		publishedFor = ""
	end
end

-- Makes sure a month is in memory for the current settings, from disk or the
-- API. Returns true when it is ready.
local function ensureMonth(year: number, month: number, loc, key: string): boolean
	local id = monthId(year, month)
	local entry = months[id]
	if entry and entry.key == key then
		return true
	end
	local stored = loadFromDisk(id, key)
	if stored then
		months[id] = stored
		return true
	end
	if pending == nil and os.time() >= retryAt then
		fetchMonth(year, month, loc, key)
	end
	return false
end

-- ── Publishing ───────────────────────────────────────────────────────────────

local function dateAfter(days: number): string
	local t = os.date("*t")
	return os.date("%Y-%m-%d", os.time({ year = t.year, month = t.month, day = t.day + days, hour = 12 }))
end

local function dayFor(date: string)
	local entry = months[date:sub(1, 7)]
	return entry and entry.days[date], entry
end

local function publish(loc)
	local today, todayEntry = dayFor(dateAfter(0))
	local tomorrow = dayFor(dateAfter(1))
	local days = {}
	if today then
		table.insert(days, today)
	end
	if tomorrow then
		table.insert(days, tomorrow)
	end
	local meta = (todayEntry and todayEntry.meta) or {}
	noctalia.state.set(common.STATE_KEY, {
		days = days,
		location = (todayEntry and todayEntry.label) or (loc and loc.label) or "",
		method = meta.method,
		timezone = meta.timezone,
		error = lastError,
		reminderMinutes = tonumber(setting("reminder_minutes", 10)) or 0,
	})
end

-- ── Reminders ────────────────────────────────────────────────────────────────

local function firedSet()
	local fired = noctalia.state.get(FIRED_KEY)
	return if type(fired) == "table" then fired else {}
end

local function markFired(fired, key: string)
	fired[key] = os.time()
	-- Forget reminders older than two days.
	for k, at in pairs(fired) do
		if os.time() - at > 2 * 86400 then
			fired[k] = nil
		end
	end
	noctalia.state.set(FIRED_KEY, fired)
end

local function checkReminders()
	local data = noctalia.state.get(common.STATE_KEY)
	if type(data) ~= "table" or type(data.days) ~= "table" then
		return
	end
	local lead = (tonumber(setting("reminder_minutes", 10)) or 0) * 60
	local atTime = setting("notify_at_time", true) ~= false
	local now = os.time()
	local fired = nil

	for _, day in ipairs(data.days) do
		for _, id in ipairs(common.PRAYERS) do
			local at = day.times[id]
			local name = common.name(id, day.friday)
			local clock = common.formatClock(day.clocks[id])
			local key = day.date .. ":" .. id

			if lead > 0 and now >= at - lead and now < at - lead + 60 then
				fired = fired or firedSet()
				if not fired[key .. ":before"] then
					markFired(fired, key .. ":before")
					noctalia.notify(
						noctalia.tr("notify.before.title", { name = name }),
						noctalia.tr("notify.before.body", { time = clock, minutes = tostring(lead // 60) })
					)
				end
			end

			if atTime and now >= at and now < at + 60 then
				fired = fired or firedSet()
				if not fired[key .. ":now"] then
					markFired(fired, key .. ":now")
					noctalia.notify(
						noctalia.tr("notify.now.title", { name = name }),
						noctalia.tr("notify.now.body", { time = clock })
					)
				end
			end
		end
	end
end

-- ── Lifecycle ────────────────────────────────────────────────────────────────

local function tick()
	local loc, errorKey = resolveLocation()
	if not loc then
		if lastError ~= errorKey then
			lastError = errorKey
			publish(nil)
		end
		return
	end

	local key = cacheKey(loc)
	local now = os.date("*t")
	local nextYear, nextMonth = now.year, now.month + 1
	if nextMonth > 12 then
		nextYear, nextMonth = now.year + 1, 1
	end
	local ready = ensureMonth(now.year, now.month, loc, key)
	-- In the last week of a month, also fetch the next one, so tomorrow's Fajr is
	-- known on the last day and the times keep working offline.
	if ready and now.day >= 24 then
		ensureMonth(nextYear, nextMonth, loc, key)
	end

	local stamp = table.concat({
		dateAfter(0),
		key,
		lastError,
		tostring(months[monthId(now.year, now.month)] ~= nil),
		tostring(months[monthId(nextYear, nextMonth)] ~= nil),
	}, "|")
	if stamp ~= publishedFor then
		publishedFor = stamp
		publish(loc)
	end
	checkReminders()
end

local function reload(dropDisk: boolean)
	if dropDisk then
		for _, id in ipairs({ dateAfter(0):sub(1, 7), dateAfter(8):sub(1, 7) }) do
			local path = cachePath(id)
			if path and noctalia.fileExists(path) then
				noctalia.removeFile(path)
			end
		end
	end
	months = {}
	retryCount, retryAt = 0, 0
	lastError = ""
	publishedFor = ""
	tick()
end

function update()
	tick()
end

function onConfigChanged()
	reload(false)
end

function onIpc(event, _payload)
	if event == "refresh" then
		reload(true)
	end
end

noctalia.state.watch("awqat.command", function(command)
	if type(command) == "table" and command.action == "refresh" then
		reload(true)
	end
end)

tick()
