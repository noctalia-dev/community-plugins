--!nonstrict
-- lib/queue.luau
-- Persistent read/unread/star intents. A mark is a local fact until the server
-- agrees: the queue survives restarts and is the source of truth for retries.
local cache = require("./cache.luau")

local M = {}

M.FILE = "queue.json"
M.SCHEMA = 1
M.MAX_INTENTS = 1000

function M.empty()
	return { schema = M.SCHEMA, intents = {} }
end

function M.load()
	local data = cache.load(M.FILE, M.SCHEMA)
	if type(data) ~= "table" or type(data.intents) ~= "table" then
		return M.empty()
	end
	return data
end

function M.save(q)
	if type(q) ~= "table" then
		return false
	end
	return cache.save(M.FILE, { schema = M.SCHEMA, intents = q.intents })
end

local function classOf(op)
	if op == "star" or op == "unstar" then
		return "star"
	end
	return "read"
end

local function keyOf(hash, op)
	return tostring(hash) .. ":" .. classOf(op)
end

-- Add an intent, coalescing to the last user intent for that dimension.
-- read -> unread leaves one unread intent; star -> unstar leaves one unstar.
function M.add(q, intent)
	if type(q) ~= "table" or type(intent) ~= "table" or type(intent.hash) ~= "string" then
		return q
	end
	intent.key = keyOf(intent.hash, intent.op)
	intent.at = intent.at or os.time()
	intent.attempts = intent.attempts or 0
	intent.nextAt = intent.nextAt or 0

	local intents = {}
	local replaced = false
	for _, existing in ipairs(q.intents or {}) do
		if existing.key == intent.key then
			intents[#intents + 1] = intent
			replaced = true
		else
			intents[#intents + 1] = existing
		end
	end
	if not replaced then
		if #intents >= M.MAX_INTENTS then
			return q
		end
		intents[#intents + 1] = intent
	end
	q.intents = intents
	return q
end

function M.pending(q)
	local reads, stars = 0, 0
	for _, intent in ipairs(q and q.intents or {}) do
		if classOf(intent.op) == "star" then
			stars = stars + 1
		else
			reads = reads + 1
		end
	end
	return { reads = reads, stars = stars }
end

-- Due intents of one class, oldest first. `class` is "read" or "star".
function M.due(q, class, now, max)
	local list = {}
	for _, intent in ipairs(q and q.intents or {}) do
		if classOf(intent.op) == class and (intent.nextAt or 0) <= now then
			list[#list + 1] = intent
			if max ~= nil and #list >= max then
				break
			end
		end
	end
	return list
end

function M.remove(q, key)
	local intents = {}
	for _, intent in ipairs(q and q.intents or {}) do
		if intent.key ~= key then
			intents[#intents + 1] = intent
		end
	end
	q.intents = intents
end

function M.defer(q, key, nextAt, bumpAttempts)
	for _, intent in ipairs(q and q.intents or {}) do
		if intent.key == key then
			intent.nextAt = nextAt
			if bumpAttempts then
				intent.attempts = (intent.attempts or 0) + 1
			end
		end
	end
end

function M.has(q, hash, op)
	local key = keyOf(hash, op)
	for _, intent in ipairs(q and q.intents or {}) do
		if intent.key == key then
			return true
		end
	end
	return false
end

M.classOf = classOf

return M
