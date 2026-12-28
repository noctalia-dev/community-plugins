--!nonstrict
-- lib/reconcile.luau
-- Normalization and local cache reconciliation over the Todoist snapshot.
local api = require("./api.luau")
local dates = require("./dates.luau")

local M = {}

function M.normTask(t)
	return {
		id = t.id,
		content = t.content or "",
		description = t.description,
		project_id = t.project_id,
		section_id = t.section_id,
		parent_id = t.parent_id,
		labels = t.labels or {},
		priority = t.priority, -- raw API 1..4 (4 = very urgent)
		p = api.priorityFromApi(t.priority), -- client 1..4 (1 highest)
		due = t.due,
		deadline = t.deadline,
		checked = t.checked == true,
		added_at = t.added_at,
		child_order = t.child_order,
		url = "https://app.todoist.com/app/task/" .. tostring(t.id),
	}
end

function M.normProject(p)
	return {
		id = p.id,
		name = p.name or "",
		color = p.color,
		parent_id = p.parent_id,
		inbox = p.inbox_project == true,
		shared = p.is_shared == true or p.shared == true,
		child_order = p.child_order,
	}
end

function M.sortTasks(items)
	table.sort(items, function(a, b)
		local ka = dates.dueSortKey(a.due)
		local kb = dates.dueSortKey(b.due)
		if ka ~= kb then
			return ka < kb
		end
		local pa = a.p or 5
		local pb = b.p or 5
		if pa ~= pb then
			return pa < pb
		end
		return (a.child_order or 0) < (b.child_order or 0)
	end)
end

function M.findInboxId(projects)
	for _, p in ipairs(projects) do
		if p.inbox then
			return p.id
		end
	end
	for _, p in ipairs(projects) do
		if string.lower(p.name) == "inbox" then
			return p.id
		end
	end
	return nil
end

function M.dropFromView(v, id)
	local target = tostring(id)
	local kept, hit = {}, false
	for _, t in ipairs(v.tasks) do
		if tostring(t.id) == target then
			hit = true
		else
			kept[#kept + 1] = t
		end
	end
	if hit then
		v.tasks = kept
		v.count = #kept
	end
	return hit
end

function M.removeFromViews(snapshot, setActiveView, id)
	local any = false
	for _, v in pairs(snapshot.views) do
		if type(v) == "table" and type(v.tasks) == "table" then
			if M.dropFromView(v, id) then
				any = true
			end
		end
	end
	-- The view arrays were replaced, so re-point the published active list;
	-- otherwise the panel keeps rendering the removed task.
	if any then
		setActiveView(snapshot.view)
	end
	return any
end

-- Swap a task for the object the server just returned. The row keeps its
-- position inside each view, so no re-sort and no membership guess.
function M.replaceInViews(snapshot, setActiveView, t)
	local any = false
	for _, v in pairs(snapshot.views) do
		if type(v) == "table" and type(v.tasks) == "table" then
			for i, cur in ipairs(v.tasks) do
				if cur.id == t.id then
					v.tasks[i] = t
					any = true
				end
			end
		end
	end
	if any then
		setActiveView(snapshot.view)
	end
	return any
end

-- After a move, a task no longer belongs to the cached view of any other
-- project (or to inbox). Filter views and the destination are left alone.
function M.dropFromForeignProjectViews(snapshot, setActiveView, id, pid)
	local any = false
	for key, v in pairs(snapshot.views) do
		if type(v) == "table" and type(v.tasks) == "table" then
			local owner = key:match("^project:(.+)$")
			if key == "inbox" then
				owner = snapshot.inbox_project_id
			end
			if owner ~= nil and owner ~= pid and M.dropFromView(v, id) then
				any = true
			end
		end
	end
	if any then
		setActiveView(snapshot.view)
	end
end

function M.dropFromSearch(snapshot, id)
	local target = tostring(id)
	local s = snapshot.search
	if type(s) ~= "table" or type(s.tasks) ~= "table" then
		return
	end
	for i = #s.tasks, 1, -1 do
		if tostring(s.tasks[i].id) == target then
			table.remove(s.tasks, i)
		end
	end
	s.count = #s.tasks
end

-- Todoist completes or deletes a task together with its sub-tasks, so the
-- local cache has to drop the descendants too or their rows would linger until
-- the next refresh.
function M.removeWithDescendants(snapshot, setActiveView, id)
	local doomed = { [tostring(id)] = true }
	local changed = true
	while changed do
		changed = false
		for _, v in pairs(snapshot.views) do
			local list = type(v) == "table" and v.tasks or nil
			if type(list) == "table" then
				for _, t in ipairs(list) do
					local pid = t.parent_id ~= nil and tostring(t.parent_id) or nil
					local tid = tostring(t.id)
					if pid ~= nil and doomed[pid] and not doomed[tid] then
						doomed[tid] = true
						changed = true
					end
				end
			end
		end
	end
	for victim in pairs(doomed) do
		M.removeFromViews(snapshot, setActiveView, victim)
		M.dropFromSearch(snapshot, victim)
	end
end

function M.patchInViews(snapshot, id, patch)
	local any = false
	for _, v in pairs(snapshot.views) do
		if type(v) == "table" and type(v.tasks) == "table" then
			for _, t in ipairs(v.tasks) do
				if t.id == id then
					for k, val in pairs(patch) do
						t[k] = val
					end
					any = true
				end
			end
		end
	end
	return any
end

-- Swap an optimistic row for the server id Sync reported.
function M.replacePending(snapshot, uuid, realId)
	local temp = "tmp-" .. uuid
	local function fix(list)
		if type(list) ~= "table" then
			return
		end
		for _, t in ipairs(list) do
			if t.id == temp then
				if type(realId) == "string" and realId ~= "" then
					t.id = realId
					t.url = "https://app.todoist.com/app/task/" .. realId
				end
				t.pending = nil
				t.uuid = nil
			end
		end
	end
	fix(snapshot.tasks)
	for _, v in pairs(snapshot.views) do
		fix(type(v) == "table" and v.tasks or nil)
	end
end

return M
