--!nonstrict
-- lib/outbox.luau
-- The persisted queue of writes made while the network was down.
--
-- Only two operations are queued: creating a task and completing one. Both are
-- the ones a user does on a laptop with no connection; an edit or a delete can
-- wait until the panel can show its result.
--
-- Creates are queued as Sync `item_add` commands, never as REST POSTs: the API
-- ignores idempotency headers, so a replayed POST duplicates the task, while
-- Sync skips a uuid it has already applied. Each item's uuid is therefore both
-- its identity on disk and its dedupe key with Todoist.
--
-- The file lives in pluginDataDir() (survives updates) and holds task titles,
-- so it is written 600 like the task cache.
local storage = require("./storage.luau")

local M = {}

M.SCHEMA = 1
-- A cap keeps the file, and the replay after a long trip, bounded. Hitting it
-- refuses new offline writes instead of silently dropping the oldest.
M.MAX_ITEMS = 100

local FILE = "outbox.json"
local seq = 0

-- ── identity ────────────────────────────────────────────────────
function M.newId(now)
	seq = (seq + 1) % 0x1000000
	local stamp = tonumber(now) or 0
	return string.format("%x-%x-%x", stamp, seq, math.random(0, 0xFFFFFF))
end

-- ── persistence ─────────────────────────────────────────────────
-- Stored as an array so the file survives any encoder that drops non-string
-- keys; the uuid is inside each item, not used as a table key.
function M.load()
	local data = storage.loadJson(FILE, M.SCHEMA)
	if data == nil or type(data.items) ~= "table" then
		return {}
	end
	local items = {}
	for _, e in ipairs(data.items) do
		if type(e) == "table" and type(e.uuid) == "string" and e.uuid ~= ""
			and (e.op == "create" or e.op == "complete") and type(e.args) == "table" then
			items[#items + 1] = {
				uuid = e.uuid,
				op = e.op,
				args = e.args,
				created_at = e.created_at,
				attempts = tonumber(e.attempts) or 0,
				last_error = e.last_error,
			}
		end
	end
	return items
end

function M.save(items)
	if type(items) ~= "table" then
		return false
	end
	return storage.saveJson(FILE, { schema = M.SCHEMA, items = items })
end

-- ── queue operations ────────────────────────────────────────────
local CREATE_FIELDS = {
	"content",
	"description",
	"project_id",
	"section_id",
	"parent_id",
	"labels",
	"priority",
	"due_string",
}

-- Normalised create arguments: no token, no UI-only fields, and labels copied
-- so a later mutation of the caller's table cannot change a queued item.
function M.createArgs(args)
	args = args or {}
	local out = {}
	for _, k in ipairs(CREATE_FIELDS) do
		if args[k] ~= nil then
			out[k] = args[k]
		end
	end
	if type(out.labels) == "table" then
		local labels = {}
		for _, name in ipairs(out.labels) do
			labels[#labels + 1] = tostring(name)
		end
		out.labels = labels
	end
	out.content = tostring(out.content or "")
	return out
end

function M.addCreate(items, args, now)
	local a = M.createArgs(args)
	if noctalia.string.trim(a.content) == "" then
		return nil, "validation"
	end
	if #items >= M.MAX_ITEMS then
		return nil, "full"
	end
	local item = {
		uuid = M.newId(now),
		op = "create",
		args = a,
		created_at = now,
		attempts = 0,
	}
	items[#items + 1] = item
	return item
end

function M.addComplete(items, id, now)
	if type(id) ~= "string" or id == "" then
		return nil, "validation"
	end
	if #items >= M.MAX_ITEMS then
		return nil, "full"
	end
	local item = {
		uuid = M.newId(now),
		op = "complete",
		args = { id = id },
		created_at = now,
		attempts = 0,
	}
	items[#items + 1] = item
	return item
end

function M.drop(items, uuid)
	for i = #items, 1, -1 do
		if items[i].uuid == uuid then
			table.remove(items, i)
			return true
		end
	end
	return false
end

function M.first(items)
	return items[1]
end

-- ── replay ──────────────────────────────────────────────────────
-- A Sync item_add for a queued create. `due_string` is the text the user
-- typed (or the composer collected); Sync takes a due object, so it is passed
-- as `due.string`, which Todoist parses the same way it parses the field.
function M.syncCommand(item)
	local a = item.args
	local args = {
		content = a.content,
	}
	if a.description ~= nil and a.description ~= "" then
		args.description = a.description
	end
	if a.project_id ~= nil then
		args.project_id = a.project_id
	end
	if a.section_id ~= nil then
		args.section_id = a.section_id
	end
	if a.parent_id ~= nil then
		args.parent_id = a.parent_id
	end
	if type(a.labels) == "table" and #a.labels > 0 then
		args.labels = a.labels
	end
	if a.priority ~= nil then
		args.priority = a.priority
	end
	if a.due_string ~= nil and tostring(a.due_string) ~= "" then
		args.due = { string = tostring(a.due_string) }
	end
	return {
		type = "item_add",
		uuid = item.uuid,
		temp_id = item.uuid,
		args = args,
	}
end

-- The optimistic row the panel shows for a queued create. `priority` is the
-- raw API value (1..4) like every other task in the snapshot.
function M.pendingTask(item)
	local a = item.args
	return {
		id = "tmp-" .. item.uuid,
		content = a.content,
		description = a.description,
		project_id = a.project_id,
		section_id = a.section_id,
		parent_id = a.parent_id,
		labels = a.labels or {},
		priority = a.priority,
		p = a.priority ~= nil and (5 - math.floor(a.priority)) or nil,
		checked = false,
		pending = true,
		uuid = item.uuid,
	}
end

return M
