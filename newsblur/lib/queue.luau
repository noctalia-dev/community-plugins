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
	return { schema = M.SCHEMA, intents = {}, nextId = 0 }
end

function M.load()
	local data = cache.load(M.FILE, M.SCHEMA)
	if type(data) ~= "table" or type(data.intents) ~= "table" then
		return M.empty()
	end
	-- Ids are the acknowledgment handle. Give intents written by an older
	-- version stable ids so a response can only settle the exact request it
	-- belongs to.
	local nextId = tonumber(data.nextId) or 0
	for _, intent in ipairs(data.intents) do
		if type(intent) == "table" then
			local id = tonumber(intent.id)
			if id == nil then
				nextId = nextId + 1
				intent.id = nextId
			elseif id > nextId then
				nextId = id
			end
			intent.at = intent.at or os.time()
		end
	end
	data.nextId = nextId
	return data
end

function M.save(q)
	if type(q) ~= "table" then
		return false
	end
	return cache.save(M.FILE, { schema = M.SCHEMA, intents = q.intents, nextId = q.nextId or 0 })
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
	q.nextId = (tonumber(q.nextId) or 0) + 1
	intent.id = q.nextId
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

function M.isCurrent(q, intent)
	if type(intent) ~= "table" or intent.id == nil then
		return false
	end
	for _, existing in ipairs(q and q.intents or {}) do
		if existing.id == intent.id then
			return true
		end
	end
	return false
end

-- Remove only this exact intent. A response for an older request must not
-- delete the replacement the user made while it was in flight.
function M.ack(q, intent)
	if type(intent) ~= "table" or intent.id == nil then
		return false
	end
	local intents = {}
	local removed = false
	for _, existing in ipairs(q and q.intents or {}) do
		if existing.id == intent.id then
			removed = true
		else
			intents[#intents + 1] = existing
		end
	end
	q.intents = intents
	return removed
end

function M.defer(q, intent, nextAt, bumpAttempts)
	if type(intent) ~= "table" or intent.id == nil then
		return
	end
	for _, existing in ipairs(q and q.intents or {}) do
		if existing.id == intent.id then
			existing.nextAt = nextAt
			if bumpAttempts then
				existing.attempts = (existing.attempts or 0) + 1
			end
		end
	end
end

M.classOf = classOf

return M
