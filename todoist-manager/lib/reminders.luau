--!nonstrict
-- lib/reminders.luau
-- Pure reminder helpers and the persisted "already notified" ledger.
--
-- Nothing in this module sends a notification. It answers three questions the
-- service turns into toasts:
--   * when exactly is a timed task due, in local epoch milliseconds,
--   * which tasks fall into overdue / today / tomorrow, and
--   * has this occurrence already been announced?
--
-- The ledger lives in pluginDataDir()/reminders.json, like the task cache, and
-- holds task titles only indirectly (the keys are ids), so it is chmod 600.
local dates = require("./dates.luau")
local storage = require("./storage.luau")

local M = {}

M.SCHEMA = 1
-- A reminder key is forgotten after this long. The task is long gone or its
-- due date moved; keeping the key forever would only grow the file.
M.TTL_MS = 30 * 24 * 60 * 60 * 1000

local FILE = "reminders.json"

-- ── ledger persistence ──────────────────────────────────────────
-- Stored as an array (not a map) so the file survives any encoder that drops
-- non-string keys. load() rebuilds the key -> entry map.
function M.load()
	local data = storage.loadJson(FILE, M.SCHEMA)
	if data == nil or type(data.entries) ~= "table" then
		return {}
	end
	local map = {}
	for _, e in ipairs(data.entries) do
		if type(e) == "table" and type(e.key) == "string" and e.key ~= "" then
			map[e.key] = { fired_at = e.fired_at, snoozed_until = e.snoozed_until }
		end
	end
	return map
end

function M.save(map)
	if type(map) ~= "table" then
		return false
	end
	local keys = {}
	for key in pairs(map) do
		keys[#keys + 1] = key
	end
	table.sort(keys)
	local entries = {}
	for _, key in ipairs(keys) do
		local e = map[key] or {}
		entries[#entries + 1] = {
			key = key,
			fired_at = e.fired_at,
			snoozed_until = e.snoozed_until,
		}
	end
	return storage.saveJson(FILE, { schema = M.SCHEMA, entries = entries })
end

-- Drop entries that can no longer fire and are older than the retention
-- window. A future snooze always keeps its entry.
function M.prune(map, now)
	local doomed = {}
	for key, e in pairs(map) do
		local stamp = math.max(tonumber(e.fired_at) or 0, tonumber(e.snoozed_until) or 0)
		if stamp == 0 or (now - stamp) > M.TTL_MS then
			doomed[#doomed + 1] = key
		end
	end
	for _, key in ipairs(doomed) do
		map[key] = nil
	end
	return #doomed
end

-- ── keys and dedupe ─────────────────────────────────────────────
-- The due date is part of the key, so moving a task re-arms the reminder; the
-- task id alone would keep a rescheduled task silent.
function M.key(kind, taskId, dueDate)
	return tostring(kind) .. "|" .. tostring(taskId) .. "|" .. tostring(dueDate or "")
end

-- nil / fired long ago -> true; snoozed -> true only once the snooze is over.
function M.canFire(entry, now)
	if entry == nil then
		return true
	end
	if entry.snoozed_until ~= nil then
		return now >= entry.snoozed_until
	end
	return entry.fired_at == nil
end

-- Marking replaces the entry, which is what ends a snooze cycle.
function M.mark(map, key, now)
	map[key] = { fired_at = now }
end

function M.snooze(map, key, now, ms)
	local e = map[key] or {}
	map[key] = {
		fired_at = e.fired_at or now,
		snoozed_until = now + ms,
	}
end

-- ── clock helpers ───────────────────────────────────────────────
-- "09:00" / "9:00" -> 9, 0. Anything else returns nil, so a bad setting can
-- only disable the digest, never crash the tick.
function M.parseClock(text)
	local h, mi = tostring(text or ""):match("^(%d%d?):(%d%d)$")
	if h == nil then
		return nil
	end
	h, mi = tonumber(h), tonumber(mi)
	if h < 0 or h > 23 or mi < 0 or mi > 59 then
		return nil
	end
	return h, mi
end

function M.localDayKey(nowMs)
	return os.date("%Y-%m-%d", math.floor(nowMs / 1000))
end

-- True once the local wall clock has reached HH:MM today. The caller combines
-- this with the day key in the ledger, so it fires once per day.
function M.clockReached(nowMs, clockText)
	local h, mi = M.parseClock(clockText)
	if h == nil then
		return false
	end
	local d = os.date("*t", math.floor(nowMs / 1000))
	return (d.hour * 60 + d.min) >= (h * 60 + mi)
end

-- Seconds east of UTC at `t` (local - UTC). Derived from os.date rather than
-- %z so it works on every libc Lua builds against.
local function localOffset(t)
	local utc = os.date("!*t", t)
	if utc == nil then
		return 0
	end
	local asLocal = os.time(utc)
	if asLocal == nil then
		return 0
	end
	return t - asLocal
end

-- Epoch milliseconds for a timed due date, or nil for an all-day date.
--
-- Todoist sends "YYYY-MM-DDTHH:MM:SS" (floating local), often with a "Z" or a
-- numeric offset. A floating time is unambiguous: it means the system's local
-- zone, which is the only zone a reminder can be scheduled in without an IANA
-- lookup table. Z and explicit offsets are converted exactly.
function M.timedEpoch(due)
	if type(due) ~= "table" or type(due.date) ~= "string" then
		return nil
	end
	local y, mo, d, h, mi, s, rest = due.date:match(
		"^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)(.*)$"
	)
	if y == nil then
		return nil
	end
	local t = os.time({
		year = tonumber(y),
		month = tonumber(mo),
		day = tonumber(d),
		hour = tonumber(h),
		min = tonumber(mi),
		sec = tonumber(s),
	})
	if t == nil then
		return nil
	end
	-- Drop fractional seconds ("...T10:00:00.000Z") before reading the zone.
	local frac, zone = rest:match("^(%.%d+)(.*)$")
	if frac ~= nil then
		rest = zone
	end
	if rest == "" then
		return t * 1000
	end
	local off = localOffset(t)
	if rest == "Z" or rest == "z" then
		return (t + off) * 1000
	end
	local sign, oh, om = rest:match("^([+-])(%d%d):?(%d%d)$")
	if sign == nil then
		return nil
	end
	local zoneSeconds = (tonumber(oh) * 3600 + tonumber(om) * 60) * (sign == "+" and 1 or -1)
	return (t + off - zoneSeconds) * 1000
end

-- ── classification ──────────────────────────────────────────────
-- Returns the inputs the engine needs:
--   timed    { { task, key, due_ms } } newest due first
--   overdue  tasks whose date part is before today
--   today    tasks whose date part is today
--   tomorrow tasks whose date part is tomorrow
function M.classify(tasks, nowMs)
	local out = { timed = {}, overdue = {}, today = {}, tomorrow = {} }
	for _, t in ipairs(tasks or {}) do
		if type(t) == "table" and t.checked ~= true and type(t.due) == "table" then
			local dateStr = dates.datePart(t.due.date)
			local diff = dateStr ~= nil and dates.dayDiff(dateStr) or nil
			if diff ~= nil then
				if diff < 0 then
					out.overdue[#out.overdue + 1] = t
				elseif diff == 0 then
					out.today[#out.today + 1] = t
				elseif diff == 1 then
					out.tomorrow[#out.tomorrow + 1] = t
				end
			end
			local dueMs = M.timedEpoch(t.due)
			if dueMs ~= nil then
				out.timed[#out.timed + 1] = {
					task = t,
					key = M.key("due", t.id, t.due.date),
					due_ms = dueMs,
				}
			end
		end
	end
	-- Most recent first: catch-up after sleep should mention what just came
	-- due, not the oldest entry in the list.
	table.sort(out.timed, function(a, b)
		return a.due_ms > b.due_ms
	end)
	return out
end

function M.dueLabel(due)
	local f = dates.formatDue(due)
	return f and f.text or nil
end

return M
