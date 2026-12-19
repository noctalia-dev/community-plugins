--!nonstrict
-- service.luau
-- The only entry that talks to Todoist. Owns the token, the command queue
-- (one request in flight, FIFO) and the published snapshot that the panel,
-- launcher and widget read.
local api = require("./lib/api.luau")
local cache = require("./lib/cache.luau")
local tokenLib = require("./lib/token.luau")
local reconcile = require("./lib/reconcile.luau")
local snapshotLib = require("./lib/snapshot.luau")
local batchOpsModule = require("./lib/batch_ops.luau")
local reminderEngineModule = require("./lib/reminder_engine.luau")
local entityOpsModule = require("./lib/entity_ops.luau")
local outboxModule = require("./lib/outbox.luau")
local offlineModule = require("./lib/offline.luau")

local SCHEMA = 1
local WATCHDOG_MS = 30000 -- documented http() has no timeout
local RETRY_DELAY_MS = 2000
local RATE_LIMIT_DELAY_MS = 10000 -- 429: no Retry-After header accessible, use fixed backoff
local VIEW_TTL_MS = 60 * 1000
local PROJECTS_TTL_MS = 5 * 60 * 1000
-- One request feeds every reminder trigger: a timed due, the overdue digest
-- and the optional tomorrow preview.
local REMINDER_QUERY = "overdue | today | tomorrow"
-- Longest search term forwarded to the API. The filter query itself is capped
-- at 1024 characters; anything near this is already past useful.
local SEARCH_MAX_QUERY = 120

noctalia.setUpdateInterval(1000)

-- ── settings ────────────────────────────────────────────────────
local function cfg(key)
	return noctalia.getConfig(key)
end

local function maxRetries()
	local n = tonumber(cfg("max_retries"))
	if n == nil or n < 0 then
		return 0
	end
	return math.floor(n)
end

local function resolveToken()
	return tokenLib.resolve(cfg)
end

-- ── data dir hardening ──────────────────────────────────────────
do
	local dir = noctalia.pluginDataDir()
	if type(dir) == "string" and dir ~= "" and noctalia.commandExists("chmod") then
		noctalia.runAsync({ "chmod", "700", dir })
	end
end

-- ── snapshot ────────────────────────────────────────────────────
local FILTER_VIEWS = {
	overdue = "overdue",
	today = "today",
	p1 = "priority:4",
}

local snapshot = {
	schema = SCHEMA,
	fetched_at = nil,
	loading = false,
	token_configured = false,
	token_source = nil,
	view = "today",
	views = {},
	tasks = {},
	projects = {},
	inbox_project_id = nil,
	counts = {},
	defaults = {},
	labels = {},
	labels_at = nil,
	search = nil, -- { query, tasks, count, fetched_at } — latest server search
	sections = {}, -- project_id -> { { id, name, child_order } }
	sections_at = {}, -- project_id -> stamp
	-- Reminder inputs are kept apart from snapshot.views so the panel's TTL
	-- logic can never evict them. { tasks, fetched_at }
	reminders = nil,
	-- Inferred connectivity (there is no network-state API) plus the number of
	-- writes waiting in the outbox.
	network = { online = true, known = false, last_ok_at = nil, last_err_at = nil, err_kind = nil, queued = 0, mode = "read" },
	-- A queued write the server refused; the panel reports it once.
	outbox_error = nil,
	error = nil,
}

local function publish()
	noctalia.state.set("todoist", snapshot)
end

local function projectNameOf(id)
	return snapshotLib.projectName(snapshot, id)
end

-- The engine owns the ledger and the notification policy; the service only
-- supplies settings, a clock, the notifier and the panel id.
local reminderEngine = reminderEngineModule.new({
	cfg = cfg,
	nowMs = noctalia.nowMs,
	notify = function(title, body, options)
		noctalia.notify(title, body, options)
	end,
	openPanel = function()
		noctalia.togglePanel("snowballons/todoist-manager:manager")
	end,
})

-- Create-project / -section / -label, used by the composer pickers.
local entityOps = entityOpsModule.new({
	getSnapshot = function()
		return snapshot
	end,
	publish = publish,
	resolveToken = resolveToken,
})

-- Offline state and the persisted queue of writes made while offline.
local net = offlineModule.new(noctalia.nowMs())
local outboxItems = outboxModule.load()

local function offlineMode()
	local m = cfg("offline_mode")
	if m ~= "queue" and m ~= "off" then
		return "read"
	end
	return m
end

local function canQueue()
	return offlineMode() == "queue"
end

local function publishNetwork()
	local s = net.state()
	snapshot.network = {
		online = s.online,
		known = s.known,
		last_ok_at = s.last_ok_at,
		last_err_at = s.last_err_at,
		err_kind = s.err_kind,
		queued = #outboxItems,
		mode = offlineMode(),
	}
end

-- Pending creates render above the server rows. They are copies, never part of
-- snapshot.views, so a refresh can replace a view without leaking a temp task
-- into the cache.
local function pendingRows()
	local rows = {}
	for _, item in ipairs(outboxItems) do
		if item.op == "create" then
			rows[#rows + 1] = outboxModule.pendingTask(item)
		end
	end
	return rows
end

local function saveOutbox()
	outboxModule.save(outboxItems)
	publishNetwork()
end

local function setActiveView(key)
	snapshot.view = key
	local v = snapshot.views[key]
	local tasks = (type(v) == "table" and v.tasks) or {}
	if key ~= "completed" and #outboxItems > 0 then
		-- Copy before prepending: snapshot.tasks must not alias the view, or a
		-- sync would leave a temp row behind in the cached view.
		local merged = pendingRows()
		for _, t in ipairs(tasks) do
			merged[#merged + 1] = t
		end
		tasks = merged
	end
	snapshot.tasks = tasks
end

local function readDefaults()
	snapshot.defaults = {
		project = cfg("default_project"),
		labels = cfg("default_labels"),
		priority = cfg("default_priority"),
	}
end

-- ── normalization ───────────────────────────────────────────────
local normTask = reconcile.normTask
local normProject = reconcile.normProject
local sortTasks = reconcile.sortTasks
local findInboxId = reconcile.findInboxId

-- ── queue ───────────────────────────────────────────────────────
local queue = {}
local busy = false
local current = nil
local lastSeq = { panel = 0, launcher = 0, internal = 0 }
local retryTimers = {} -- { at, fn }

local function publishSeq()
	noctalia.state.set("svc_seq", { panel = lastSeq.panel or 0, launcher = lastSeq.launcher or 0 })
end

local function reply(sender, seq, op, result)
	noctalia.state.set("evt." .. sender, {
		seq = seq,
		op = op,
		ok = result.ok == true,
		err = result.err,
		unknown_outcome = result.unknown_outcome == true,
		warning = result.warning,
		-- Additive: lets the panel highlight the task a result refers to.
		data = result.data,
	})
end

-- ── retry ───────────────────────────────────────────────────────
local function delay(ms, fn)
	local job = current
	local at = noctalia.nowMs() + ms
	if job ~= nil and not job.settled then
		job.deadline = math.max(job.deadline, at + WATCHDOG_MS)
	end
	retryTimers[#retryTimers + 1] = { at = at, job = job, fn = fn }
end

-- Reads and idempotent mutations (update/move/close/reopen/delete) may be
-- replayed safely. task.create must never use this: a retried POST creates a
-- second task. Create stays single-shot and reconciles instead.
local function retryTransient(fn, cb, attempt)
	attempt = attempt or 0
	local job = current
	fn(function(r)
		if job ~= nil and job.settled then
			return
		end
		local kind = r.err and r.err.kind
		if r.ok or not api.isTransient(kind) or attempt >= maxRetries() then
			cb(r)
		else
			-- 429s use a longer fixed backoff: noctalia.http exposes no response
			-- headers so the Retry-After value is not readable.
			local ms = (kind == "rate_limit") and RATE_LIMIT_DELAY_MS or RETRY_DELAY_MS
			delay(ms, function()
				if job ~= nil and job.settled then
					return
				end
				retryTransient(fn, cb, attempt + 1)
			end)
		end
	end)
end

-- After a mutation whose response was lost, ask the server what is true
-- instead of replaying the write. cb({ found = true, task = … } | { found =
-- false } | { failed = true, err = … }). A 404 here is authoritative: the task
-- is gone (it is not inferred from absence in a list).
local function confirmTask(token, id, cb)
	retryTransient(function(c)
		api.getTask(token, id, c)
	end, function(r)
		if r.ok and type(r.data) == "table" and r.data.id ~= nil then
			cb({ found = true, task = normTask(r.data) })
		elseif r.ok then
			cb({ failed = true, err = { kind = "server", status = r.status, message = "bad body" } })
		elseif r.err and r.err.kind == "not_found" then
			cb({ found = false })
		else
			cb({ failed = true, err = r.err })
		end
	end)
end

-- ── fetching ────────────────────────────────────────────────────
local function fetchProjects(token, cb)
	retryTransient(function(c)
		api.listProjects(token, c)
	end, function(r)
		if not r.ok then
			cb(false, r.err)
			return
		end
		local projects = {}
		for _, p in ipairs(r.items or {}) do
			projects[#projects + 1] = normProject(p)
		end
		snapshot.projects = projects
		snapshot.inbox_project_id = findInboxId(projects)
		cb(true)
	end)
end

local function fetchView(token, key, spec, cb)
	local function got(r)
		if not r.ok then
			cb(false, r.err)
			return
		end
		local items = {}
		for _, t in ipairs(r.items or {}) do
			if t.is_deleted ~= true then
				items[#items + 1] = normTask(t)
			end
		end
		sortTasks(items)
		snapshot.views[key] = { tasks = items, count = #items, fetched_at = noctalia.nowMs() }
		cb(true)
	end

	if spec.kind == "filter" then
		retryTransient(function(c)
			api.filterTasks(token, spec.query, c)
		end, got)
	elseif spec.kind == "inbox" then
		local pid = snapshot.inbox_project_id
		if pid == nil then
			cb(true) -- no inbox project in this account; nothing to list
			return
		end
		retryTransient(function(c)
			api.listTasks(token, { project_id = pid }, c)
		end, got)
	else
		retryTransient(function(c)
			api.listTasks(token, { project_id = spec.project_id }, c)
		end, got)
	end
end

-- Reminder inputs: one combined filter. Not part of the refresh chain's
-- success contract — a reminder refresh must never fail the panel's refresh.
local function fetchReminders(token, cb)
	retryTransient(function(c)
		api.filterTasks(token, REMINDER_QUERY, c)
	end, function(r)
		if not r.ok then
			cb(false, r.err)
			return
		end
		local items = {}
		for _, t in ipairs(r.items or {}) do
			if t.is_deleted ~= true then
				items[#items + 1] = normTask(t)
			end
		end
		sortTasks(items)
		snapshot.reminders = { tasks = items, fetched_at = noctalia.nowMs() }
		reminderEngine.markRefreshed(noctalia.nowMs())
		-- Evaluate right after the fetch so a due reminder is not delayed by up
		-- to a tick; the ledger makes a redundant evaluation harmless.
		reminderEngine.evaluate(items, projectNameOf)
		publish()
		cb(true)
	end)
end

-- Completed tasks from the last 7 days. The completed endpoint returns a
-- different shape: items have task_id (the real task id) instead of id, and
-- there is no is_deleted flag. Builds normTask-compatible objects with
-- checked = true so the panel can render them and offer reopen.
local COMPLETED_WINDOW_DAYS = 7
local function fetchCompleted(token, cb)
	local now = noctalia.nowMs()
	local sinceMs = now - COMPLETED_WINDOW_DAYS * 24 * 60 * 60 * 1000
	-- ISO 8601 UTC: noctalia.nowMs returns Unix ms.
	local function msToIso(ms)
		-- Lua's os.date with "!%Y-%m-%dT%H:%M:%SZ" formats UTC.
		return os.date("!%Y-%m-%dT%H:%M:%SZ", math.floor(ms / 1000))
	end
	local sinceTs = msToIso(sinceMs)
	retryTransient(function(c)
		api.completedTasks(token, sinceTs, nil, c)
	end, function(r)
		if not r.ok then
			cb(false, r.err)
			return
		end
		local items = {}
		for _, item in ipairs(r.items or {}) do
			-- The completed endpoint item shape differs from the task shape:
			-- use task_id as the task id; synthesise a minimal normTask object.
			local id = item.task_id or item.id
			if id ~= nil then
				items[#items + 1] = {
					id = id,
					content = item.content or "",
					description = item.note or "",
					project_id = item.project_id,
					section_id = nil,
					parent_id = nil,
					labels = {},
					priority = nil,
					p = 4,
					due = nil,
					deadline = nil,
					checked = true,
					added_at = nil,
					child_order = 0,
					url = "https://app.todoist.com/app/task/" .. tostring(id),
					completed_at = item.completed_at,
				}
			end
		end
		-- Most-recently completed first.
		table.sort(items, function(a, b)
			return (a.completed_at or "") > (b.completed_at or "")
		end)
		snapshot.views["completed"] = {
			tasks = items,
			count = #items,
			fetched_at = noctalia.nowMs(),
		}
		cb(true)
	end)
end

-- Sequential runner: stops at the first failure.
local function chain(steps, done)
	local job = current
	local i = 0
	local function next_()
		if job ~= nil and job.settled then
			return
		end
		i = i + 1
		if i > #steps then
			done(nil)
			return
		end
		steps[i](function(ok, err)
			if job ~= nil and job.settled then
				return
			end
			if not ok then
				done(err)
				return
			end
			next_()
		end)
	end
	next_()
end

local function refreshCounts()
	local c = {}
	for key in pairs(FILTER_VIEWS) do
		local v = snapshot.views[key]
		c[key] = (type(v) == "table" and v.count) or 0
	end
	snapshot.counts = c
end

local function persist()
	if cfg("cache_tasks") ~= true then
		return
	end
	cache.save({
		schema = SCHEMA,
		saved_at = noctalia.nowMs(),
		projects = snapshot.projects,
		views = snapshot.views,
		view = snapshot.view,
		inbox_project_id = snapshot.inbox_project_id,
		counts = snapshot.counts,
	})
end

-- Full refresh: projects, the three filter views, and the inbox view.
local function refreshAll(done)
	local token, source = resolveToken()
	snapshot.token_configured = token ~= nil
	snapshot.token_source = source
	readDefaults()

	if token == nil then
		snapshot.loading = false
		snapshot.error = { kind = "config", status = 0, message = "missing token" }
		publish()
		done({ ok = false, err = snapshot.error })
		return
	end

	snapshot.loading = true
	snapshot.error = nil
	publish()

	chain({
		function(cb)
			if snapshot.projects and #snapshot.projects > 0 and snapshot.fetched_at
				and (noctalia.nowMs() - snapshot.fetched_at) < PROJECTS_TTL_MS then
				cb(true)
				return
			end
			fetchProjects(token, cb)
		end,
		function(cb)
			fetchView(token, "overdue", { kind = "filter", query = FILTER_VIEWS.overdue }, cb)
		end,
		function(cb)
			fetchView(token, "today", { kind = "filter", query = FILTER_VIEWS.today }, cb)
		end,
		function(cb)
			fetchView(token, "p1", { kind = "filter", query = FILTER_VIEWS.p1 }, cb)
		end,
		function(cb)
			fetchView(token, "inbox", { kind = "inbox" }, cb)
		end,
		function(cb)
			if not reminderEngine.enabled() then
				cb(true)
				return
			end
			-- Auxiliary: swallow the error so a reminder read cannot mark the
			-- whole snapshot as failed.
			fetchReminders(token, function()
				cb(true)
			end)
		end,
	}, function(err)
		snapshot.loading = false
		if err then
			snapshot.error = err
		else
			snapshot.error = nil
			snapshot.fetched_at = noctalia.nowMs()
		end
		refreshCounts()
		if snapshot.token_configured and snapshot.projects then
			-- keep the active view valid
			if snapshot.views[snapshot.view] == nil then
				snapshot.view = "today"
			end
		end
		setActiveView(snapshot.view)
		publish()
		persist()
		done({ ok = err == nil, err = err })
	end)
end

-- On-demand load of a single view (project click, or a stale view).
local function fetchOne(view, projectId, force, done)
	local token = resolveToken()
	if token == nil then
		done({ ok = false, err = { kind = "config", status = 0, message = "missing token" } })
		return
	end
	local key, spec
	if view == "project" then
		if type(projectId) ~= "string" or projectId == "" then
			done({ ok = false, err = { kind = "validation", status = 0, message = "project_id" } })
			return
		end
		key = "project:" .. projectId
		spec = { kind = "project", project_id = projectId }
	elseif view == "completed" then
		key = "completed"
		spec = { kind = "completed" }
	else
		key = view
		if FILTER_VIEWS[view] then
			spec = { kind = "filter", query = FILTER_VIEWS[view] }
		elseif view == "inbox" then
			spec = { kind = "inbox" }
		else
			done({ ok = false, err = { kind = "validation", status = 0, message = "unknown view" } })
			return
		end
	end

	local existing = snapshot.views[key]
	if not force and type(existing) == "table" and existing.fetched_at
		and (noctalia.nowMs() - existing.fetched_at) < VIEW_TTL_MS then
		setActiveView(key)
		publish()
		done({ ok = true })
		return
	end

	-- Completed view uses its own fetcher (different API shape).
	if view == "completed" then
		snapshot.loading = true
		snapshot.error = nil
		publish()
		fetchCompleted(token, function(ok, err)
			snapshot.loading = false
			snapshot.error = err
			setActiveView("completed")
			publish()
			done({ ok = ok, err = err })
		end)
		return
	end

	if view == "inbox" and snapshot.inbox_project_id == nil and #snapshot.projects == 0 then
		-- need projects before the inbox id is known
		fetchProjects(token, function(ok, err)
			if not ok then
				snapshot.error = err
				publish()
				done({ ok = false, err = err })
				return
			end
			fetchView(token, key, spec, function(ok2, err2)
				snapshot.error = err2
				setActiveView(key)
				publish()
				done({ ok = ok2, err = err2 })
			end)
		end)
		return
	end

	snapshot.loading = true
	snapshot.error = nil
	publish()
	fetchView(token, key, spec, function(ok, err)
		snapshot.loading = false
		if err then
			snapshot.error = err
		else
			snapshot.error = nil
		end
		setActiveView(key)
		publish()
		done({ ok = ok, err = err })
	end)
end

-- ── local reconcile ─────────────────────────────────────────────
local function removeFromViews(id)
	return reconcile.removeFromViews(snapshot, setActiveView, id)
end

local function replaceInViews(t)
	return reconcile.replaceInViews(snapshot, setActiveView, t)
end

local function dropFromForeignProjectViews(id, pid)
	reconcile.dropFromForeignProjectViews(snapshot, setActiveView, id, pid)
end

local function removeWithDescendants(id)
	reconcile.removeWithDescendants(snapshot, setActiveView, id)
end

local function patchInViews(id, patch)
	return reconcile.patchInViews(snapshot, id, patch)
end

-- Re-fetch whatever the panel is showing: a filter view, inbox, or the
-- "project:<id>" key that setActiveView stores.
local function refetchActive(done)
	local key = snapshot.view
	if type(key) ~= "string" or key == "" then
		done({ ok = true })
		return
	end
	local pid = key:match("^project:(.+)$")
	if pid then
		fetchOne("project", pid, true, done)
	else
		fetchOne(key, nil, true, done)
	end
end

-- ── ops ─────────────────────────────────────────────────────────
local enqueueInternal

local function opRemindersRefresh(done)
	if not reminderEngine.enabled() then
		done({ ok = true })
		return
	end
	local token = resolveToken()
	if token == nil then
		done({ ok = false, err = { kind = "config", status = 0, message = "missing token" } })
		return
	end
	fetchReminders(token, function(ok, err)
		done({ ok = ok, err = err })
	end)
end

local function opPing(done)
	local token = resolveToken()
	if token == nil then
		done({ ok = false, err = { kind = "config", status = 0, message = "missing token" } })
		return
	end
	api.ping(token, function(r)
		if r.ok then
			done({ ok = true })
		else
			done({ ok = false, err = r.err })
		end
	end)
end

-- Server-side search. The panel debounces before calling this, so one pause
-- costs one request. Results are kept in snapshot.search rather than in
-- snapshot.views: the search text must not end up in the on-disk task cache,
-- and the published snapshot must not grow by a view per query.
local function opTasksSearch(args, done)
	local raw = args and args.query
	if type(raw) ~= "string" then
		done({ ok = false, err = { kind = "validation", status = 0, message = "query" } })
		return
	end
	local query = noctalia.string.trim((raw:gsub("%s+", " ")))
	if query == "" then
		snapshot.search = nil
		publish()
		done({ ok = true, data = { query = "", count = 0 } })
		return
	end
	if #query > SEARCH_MAX_QUERY then
		query = query:sub(1, SEARCH_MAX_QUERY)
	end
	local token = resolveToken()
	if token == nil then
		done({ ok = false, err = { kind = "config", status = 0, message = "missing token" } })
		return
	end
	retryTransient(function(c)
		api.searchTasks(token, query, c)
	end, function(r)
		if not r.ok then
			done({ ok = false, err = r.err })
			return
		end
		local items = {}
		for _, t in ipairs(r.items or {}) do
			if t.is_deleted ~= true then
				items[#items + 1] = normTask(t)
			end
		end
		sortTasks(items)
		snapshot.search = {
			query = query,
			tasks = items,
			count = #items,
			fetched_at = noctalia.nowMs(),
		}
		publish()
		done({ ok = true, data = { query = query, count = #items } })
	end)
end

-- Fields Quick Add's natural-language parser cannot express. When any of them
-- is present the op takes the structured POST /tasks path instead, which is
-- exact: nothing is guessed from the text. A due date still travels as
-- due_string, which the API parses itself.
local STRUCTURED_CREATE_FIELDS = {
	parent_id = true,
	project_id = true,
	section_id = true,
	priority = true,
	labels = true,
	due_string = true,
}

local function opTaskCreate(args, done)
	local text = noctalia.string.trim(tostring((args and args.text) or ""))
	if text == "" then
		done({ ok = false, err = { kind = "validation", status = 0, message = "empty" } })
		return
	end
	local token = resolveToken()
	if token == nil then
		done({ ok = false, err = { kind = "config", status = 0, message = "missing token" } })
		return
	end
	local note = args and (args.note or args.description)
	local structured = false
	local fields = {}
	if args ~= nil then
		for k in pairs(STRUCTURED_CREATE_FIELDS) do
			if args[k] ~= nil then
				fields[k] = args[k]
				structured = true
			end
		end
	end
	-- Offline queue. The reply is successful on purpose: from the user's point
	-- of view the task exists, and the panel marks the row as pending. Anything
	-- that cannot be replayed later (no queue mode, full queue) falls through
	-- to the ordinary error path.
	if net.isOffline() and canQueue() then
		local queued = { content = text, description = note }
		for k, v in pairs(fields) do
			queued[k] = v
		end
		local item, why = outboxModule.addCreate(outboxItems, queued, noctalia.nowMs())
		if item ~= nil then
			saveOutbox()
			setActiveView(snapshot.view)
			publish()
			done({ ok = true, data = { queued = true, uuid = item.uuid } })
			return
		end
		if why == "full" then
			done({ ok = false, err = { kind = "outbox_full", status = 0, message = "queue full" } })
			return
		end
	end

	-- POST is never retried either way: a lost response may still have created
	-- the task, so the panel is told the outcome is unknown.
	local function finish(r)
		if r.ok then
			done({ ok = true, data = type(r.data) == "table" and { id = r.data.id } or nil })
			enqueueInternal("tasks.refresh", {})
			-- A project view is not part of refreshAll, so re-read whichever
			-- view the panel is actually showing (a new sub-task lands there).
			enqueueInternal("tasks.refetch", {})
		elseif r.err and api.isTransient(r.err.kind) then
			done({ ok = false, unknown_outcome = true, err = r.err })
		else
			done({ ok = false, err = r.err })
		end
	end

	if not structured then
		api.quickAdd(token, text, note, finish)
		return
	end
	fields.content = text
	if note ~= nil then
		fields.description = note
	end
	api.createTask(token, fields, finish)
end

-- Idempotent, so it is retried; if the answer is still unknown the confirming
-- GET decides, and the write is never replayed after that.
local function opTaskComplete(args, done)
	local id = args and args.id
	if type(id) ~= "string" or id == "" then
		done({ ok = false, err = { kind = "validation", status = 0, message = "id" } })
		return
	end
	local token = resolveToken()
	if token == nil then
		done({ ok = false, err = { kind = "config", status = 0, message = "missing token" } })
		return
	end
	local function applied(reconciled)
		removeWithDescendants(id)
		refreshCounts()
		publish()
		persist()
		done({ ok = true, data = { id = id, checked = true, reconciled = reconciled } })
	end

	if net.isOffline() and canQueue() then
		local item, why = outboxModule.addComplete(outboxItems, id, noctalia.nowMs())
		if item ~= nil then
			saveOutbox()
			removeWithDescendants(id)
			refreshCounts()
			publish()
			persist()
			done({ ok = true, data = { id = id, checked = true, queued = true } })
			return
		end
		if why == "full" then
			done({ ok = false, err = { kind = "outbox_full", status = 0, message = "queue full" } })
			return
		end
	end
	retryTransient(function(c)
		api.closeTask(token, id, c)
	end, function(r)
		if r.ok then
			applied(false)
			return
		end
		if not (r.err and api.isTransient(r.err.kind)) then
			done({ ok = false, err = r.err })
			return
		end
		confirmTask(token, id, function(c)
			if c.found == true then
				if c.task.checked == true then
					applied(true)
				else
					-- The server says it is still open: the write did not land,
					-- so this is a plain failure the user can retry.
					done({ ok = false, err = r.err })
				end
			elseif c.found == false then
				done({ ok = false, err = { kind = "not_found", status = 404, message = "task gone" } })
			else
				done({ ok = false, unknown_outcome = true, err = r.err })
			end
		end)
	end)
end

local function opTaskReopen(args, done)
	local id = args and args.id
	if type(id) ~= "string" or id == "" then
		done({ ok = false, err = { kind = "validation", status = 0, message = "id" } })
		return
	end
	local token = resolveToken()
	if token == nil then
		done({ ok = false, err = { kind = "config", status = 0, message = "missing token" } })
		return
	end
	retryTransient(function(c)
		api.reopenTask(token, id, c)
	end, function(r)
		if not r.ok and not (r.err and api.isTransient(r.err.kind)) then
			done({ ok = false, err = r.err })
			return
		end
		local function applied(reconciled)
			patchInViews(id, { checked = false })
			publish()
			persist()
			done({ ok = true, data = { id = id, checked = false, reconciled = reconciled } })
			-- It may now belong to a filter view it was removed from, which we
			-- cannot recompute locally: re-read what the panel is showing.
			enqueueInternal("tasks.refetch", {})
		end
		if r.ok then
			applied(false)
			return
		end
		confirmTask(token, id, function(c)
			if c.found == true then
				if c.task.checked ~= true then
					applied(true)
				else
					done({ ok = false, err = r.err })
				end
			elseif c.found == false then
				done({ ok = false, err = { kind = "not_found", status = 404, message = "task gone" } })
			else
				done({ ok = false, unknown_outcome = true, err = r.err })
			end
		end)
	end)
end

local function opTaskDelete(args, done)
	local id = args and args.id
	if type(id) ~= "string" or id == "" then
		done({ ok = false, err = { kind = "validation", status = 0, message = "id" } })
		return
	end
	local token = resolveToken()
	if token == nil then
		done({ ok = false, err = { kind = "config", status = 0, message = "missing token" } })
		return
	end
	local function applied(reconciled)
		removeWithDescendants(id)
		refreshCounts()
		publish()
		persist()
		done({ ok = true, data = { id = id, deleted = true, reconciled = reconciled } })
	end
	retryTransient(function(c)
		api.deleteTask(token, id, c)
	end, function(r)
		-- A 404 means the task is already gone: the goal state is reached, so
		-- do not infer failure from absence. Any other error is real.
		if r.ok or (r.err and r.err.kind == "not_found") then
			applied(false)
			return
		end
		if not (r.err and api.isTransient(r.err.kind)) then
			done({ ok = false, err = r.err })
			return
		end
		confirmTask(token, id, function(c)
			if c.found == false then
				applied(true)
			elseif c.found == true then
				-- Still there: the delete did not land.
				done({ ok = false, err = r.err })
			else
				done({ ok = false, unknown_outcome = true, err = r.err })
			end
		end)
	end)
end

-- Labels and the sections of one project, for the edit form's pickers.
-- Fetched lazily (the form is the only consumer) and cached for the same
-- window as the project list.
local function opMetaLoad(args, done)
	local token = resolveToken()
	if token == nil then
		done({ ok = false, err = { kind = "config", status = 0, message = "missing token" } })
		return
	end
	local pid = args and args.project_id
	if type(pid) ~= "string" or pid == "" then
		pid = nil
	end

	local function finish(err)
		publish()
		done({ ok = err == nil, err = err, data = { project_id = pid } })
	end

	local function loadSections()
		if pid == nil then
			finish(nil)
			return
		end
		local at = snapshot.sections_at[pid]
		if at and (noctalia.nowMs() - at) < PROJECTS_TTL_MS then
			finish(nil)
			return
		end
		api.listSections(token, pid, function(r)
			if not r.ok then
				finish(r.err)
				return
			end
			local out = {}
			for _, s in ipairs(r.items or {}) do
				out[#out + 1] = { id = s.id, name = s.name or "", child_order = s.child_order }
			end
			table.sort(out, function(a, b)
				return (a.child_order or 0) < (b.child_order or 0)
			end)
			snapshot.sections[pid] = out
			snapshot.sections_at[pid] = noctalia.nowMs()
			finish(nil)
		end)
	end

	if snapshot.labels_at and (noctalia.nowMs() - snapshot.labels_at) < PROJECTS_TTL_MS then
		loadSections()
		return
	end
	api.listLabels(token, function(r)
		if not r.ok then
			-- Labels are a convenience for the picker; the form still works
			-- without them, so do not fail the load or stamp the cache.
			loadSections()
			return
		end
		local out = {}
		for _, l in ipairs(r.items or {}) do
			out[#out + 1] = { id = l.id, name = l.name or "" }
		end
		table.sort(out, function(a, b)
			return a.name < b.name
		end)
		snapshot.labels = out
		snapshot.labels_at = noctalia.nowMs()
		loadSections()
	end)
end

local UPDATE_IGNORED = { project_id = true, section_id = true }

local function opTaskUpdate(args, done)
	local id = args and args.id
	if type(id) ~= "string" or id == "" then
		done({ ok = false, err = { kind = "validation", status = 0, message = "id" } })
		return
	end
	local changes = args and args.changes
	if type(changes) ~= "table" then
		done({ ok = false, err = { kind = "validation", status = 0, message = "changes" } })
		return
	end
	-- Moving is a separate endpoint; the API rejects these fields here.
	local send, n = {}, 0
	for k, v in pairs(changes) do
		if not UPDATE_IGNORED[k] then
			send[k] = v
			n = n + 1
		end
	end
	if n == 0 then
		done({ ok = false, err = { kind = "validation", status = 0, message = "changes" } })
		return
	end
	if send.content ~= nil and (type(send.content) ~= "string" or noctalia.string.trim(send.content) == "") then
		done({ ok = false, err = { kind = "validation", status = 0, message = "content" } })
		return
	end
	if send.priority ~= nil then
		-- The API accepts an out-of-range priority and silently drops it.
		local pr = tonumber(send.priority)
		if pr == nil or pr % 1 ~= 0 or pr < 1 or pr > 4 then
			done({ ok = false, err = { kind = "validation", status = 0, message = "priority" } })
			return
		end
		send.priority = pr
	end
	local token = resolveToken()
	if token == nil then
		done({ ok = false, err = { kind = "config", status = 0, message = "missing token" } })
		return
	end
	local function applied(nt, reconciled)
		-- The response (or the confirming GET) is the full task, so it is the
		-- truth to render; a second read would be a round trip for the same data.
		if nt ~= nil then
			replaceInViews(nt)
		end
		refreshCounts()
		publish()
		persist()
		done({ ok = true, data = { id = id, reconciled = reconciled } })
	end
	local function gone()
		removeFromViews(id)
		refreshCounts()
		publish()
		persist()
		done({ ok = false, err = { kind = "not_found", status = 404, message = "task gone" } })
	end
	retryTransient(function(c)
		api.updateTask(token, id, send, c)
	end, function(r)
		if r.ok then
			applied(type(r.data) == "table" and r.data.id ~= nil and normTask(r.data) or nil, false)
			return
		end
		if r.err and r.err.kind == "not_found" then
			gone()
			return
		end
		if not (r.err and api.isTransient(r.err.kind)) then
			done({ ok = false, err = r.err })
			return
		end
		confirmTask(token, id, function(c)
			if c.found == true then
				-- Render the server's truth; the panel diffs the form against it,
				-- so anything that did not apply stays visible and actionable.
				applied(c.task, true)
			elseif c.found == false then
				gone()
			else
				done({ ok = false, unknown_outcome = true, err = r.err })
			end
		end)
	end)
end

local function opTaskMove(args, done)
	local id = args and args.id
	if type(id) ~= "string" or id == "" then
		done({ ok = false, err = { kind = "validation", status = 0, message = "id" } })
		return
	end
	local pid = args and args.project_id
	if type(pid) ~= "string" or pid == "" then
		pid = nil
	end
	local sid = args and args.section_id
	if type(sid) ~= "string" or sid == "" then
		sid = nil
	end
	-- moveTask needs at least one target, and a section only exists inside a
	-- project. Both are rejected before spending a request.
	if pid == nil and sid == nil then
		done({ ok = false, err = { kind = "validation", status = 0, message = "target" } })
		return
	end
	if pid == nil then
		done({ ok = false, err = { kind = "validation", status = 0, message = "section without project" } })
		return
	end
	local token = resolveToken()
	if token == nil then
		done({ ok = false, err = { kind = "config", status = 0, message = "missing token" } })
		return
	end
	local function applied(nt, reconciled)
		if nt ~= nil then
			replaceInViews(nt)
			dropFromForeignProjectViews(id, nt.project_id or pid)
		end
		refreshCounts()
		publish()
		persist()
		done({ ok = true, data = { id = id, reconciled = reconciled } })
		-- Membership in the destination view (and in the filter views) cannot
		-- be recomputed locally: re-read what the panel is showing.
		enqueueInternal("tasks.refetch", {})
	end
	-- Pass both whenever a section is known: a bare project_id clears it.
	retryTransient(function(c)
		api.moveTask(token, id, pid, sid, c)
	end, function(r)
		if r.ok then
			local nt = type(r.data) == "table" and r.data.id ~= nil and normTask(r.data) or nil
			applied(nt, false)
			return
		end
		if r.err and r.err.kind == "not_found" then
			removeFromViews(id)
			refreshCounts()
			publish()
			persist()
			done({ ok = false, err = { kind = "not_found", status = 404, message = "task gone" } })
			return
		end
		if not (r.err and api.isTransient(r.err.kind)) then
			done({ ok = false, err = r.err })
			return
		end
		confirmTask(token, id, function(c)
			if c.found == true then
				-- A move is only done when the task is actually in the target;
				-- otherwise the write did not land and the user may retry.
				local landed = (c.task.project_id == pid)
					and ((c.task.section_id or nil) == (sid or nil))
				if landed then
					applied(c.task, true)
				else
					done({ ok = false, err = r.err })
				end
			elseif c.found == false then
				removeFromViews(id)
				refreshCounts()
				publish()
				persist()
				done({ ok = false, err = { kind = "not_found", status = 404, message = "task gone" } })
			else
				done({ ok = false, unknown_outcome = true, err = r.err })
			end
		end)
	end)
end

local batchOps = batchOpsModule.new({
	resolveToken = resolveToken,
	retryTransient = retryTransient,
	currentJob = function()
		return current
	end,
	getSnapshot = function()
		return snapshot
	end,
	setActiveView = setActiveView,
	refreshCounts = refreshCounts,
	publish = publish,
	persist = persist,
	enqueueInternal = function(op, args)
		enqueueInternal(op, args)
	end,
})

local function replacePending(uuid, realId)
	reconcile.replacePending(snapshot, uuid, realId)
end

-- One queued item per service turn: the command queue already serialises
-- requests, and stopping at the first transient failure keeps strict FIFO.
local function opOutboxDrain(done)
	local item = outboxModule.first(outboxItems)
	if item == nil then
		publishNetwork()
		done({ ok = true })
		return
	end
	local token = resolveToken()
	if token == nil then
		done({ ok = false, err = { kind = "config", status = 0, message = "missing token" } })
		return
	end
	item.attempts = (item.attempts or 0) + 1

	local function landed(realId)
		replacePending(item.uuid, realId)
		if item.op == "create" and type(realId) == "string" and realId ~= "" then
			local temp = "tmp-" .. item.uuid
			for _, queued in ipairs(outboxItems) do
				if queued.op == "complete" and type(queued.args) == "table" and queued.args.id == temp then
					queued.args.id = realId
				elseif queued.op == "create" and type(queued.args) == "table" and queued.args.parent_id == temp then
					queued.args.parent_id = realId
				end
			end
		end
		outboxModule.drop(outboxItems, item.uuid)
		saveOutbox()
		setActiveView(snapshot.view)
		publish()
		done({ ok = true, data = { uuid = item.uuid, id = realId } })
		if #outboxItems > 0 then
			enqueueInternal("outbox.drain", {})
		end
	end

	local function refused(r)
		-- Permanent: keep the rest of the queue moving, and remember the failure
		-- so the panel can say which write was lost.
		snapshot.outbox_error = {
			op = item.op,
			err = r.err,
			content = item.args.content,
		}
		if item.op == "create" then
			local temp = "tmp-" .. item.uuid
			for i = #outboxItems, 1, -1 do
				local queued = outboxItems[i]
				if queued.op == "complete" and type(queued.args) == "table" and queued.args.id == temp then
					table.remove(outboxItems, i)
				end
			end
		end
		outboxModule.drop(outboxItems, item.uuid)
		saveOutbox()
		setActiveView(snapshot.view)
		publish()
		done({ ok = false, err = r.err })
		if #outboxItems > 0 then
			enqueueInternal("outbox.drain", {})
		end
	end

	if item.op == "create" then
		api.syncCommands(token, { outboxModule.syncCommand(item) }, function(r)
			if r.ok then
				local data = type(r.data) == "table" and r.data or {}
				local mapping = type(data.temp_id_mapping) == "table" and data.temp_id_mapping or {}
				landed(type(mapping[item.uuid]) == "string" and mapping[item.uuid] or nil)
				enqueueInternal("tasks.refetch", {})
			elseif r.err ~= nil and api.isTransient(r.err.kind) then
				item.last_error = r.err.kind
				saveOutbox()
				done({ ok = false, err = r.err })
			else
				refused(r)
			end
		end)
		return
	end

	-- A queued complete. Closing twice is harmless, and a task already gone is
	-- the outcome the user asked for, so `not_found` counts as success.
	local id = item.args.id
	retryTransient(function(c)
		api.closeTask(token, id, c)
	end, function(r)
		if r.ok then
			removeWithDescendants(id)
			refreshCounts()
			landed(nil)
		elseif r.err ~= nil and api.isTransient(r.err.kind) then
			item.last_error = r.err.kind
			saveOutbox()
			done({ ok = false, err = r.err })
		elseif r.err ~= nil and r.err.kind == "not_found" then
			landed(nil)
		else
			refused(r)
		end
	end)
end

local function handleOp(op, args, done)
	if op == "ping" then
		opPing(done)
	elseif op == "tasks.refresh" then
		refreshAll(done)
	elseif op == "tasks.fetch" then
		fetchOne((args and args.view) or "today", args and args.project_id, args and args.force, done)
	elseif op == "tasks.refetch" then
		refetchActive(done)
	elseif op == "tasks.search" then
		opTasksSearch(args, done)
	elseif op == "reminders.refresh" then
		opRemindersRefresh(done)
	elseif op == "project.create" then
		entityOps.createProject(args, done)
	elseif op == "section.create" then
		entityOps.createSection(args, done)
	elseif op == "label.create" then
		entityOps.createLabel(args, done)
	elseif op == "meta.load" then
		opMetaLoad(args, done)
	elseif op == "task.create" then
		opTaskCreate(args, done)
	elseif op == "task.update" then
		opTaskUpdate(args, done)
	elseif op == "task.move" then
		opTaskMove(args, done)
	elseif op == "task.complete" then
		opTaskComplete(args, done)
	elseif op == "task.reopen" then
		opTaskReopen(args, done)
	elseif op == "task.delete" then
		opTaskDelete(args, done)
	elseif op == "tasks.complete_many" then
		batchOps.completeMany(args, done)
	elseif op == "tasks.reopen_many" then
		batchOps.reopenMany(args, done)
	elseif op == "outbox.drain" then
		opOutboxDrain(done)
	else
		done({ ok = false, err = { kind = "validation", status = 0, message = "unknown op" } })
	end
end

-- ── queue mechanics ─────────────────────────────────────────────
-- Forward declaration: finishJob() and enqueueJob() both call pump(), which is
-- defined below them.
local pump

local function finishJob(job, result)
	if job.settled then
		return
	end
	job.settled = true
	if current == job then
		current = nil
	end
	busy = false
	reply(job.sender, job.seq, job.op, result)
	pump()
end

pump = function()
	if busy or #queue == 0 then
		return
	end
	busy = true
	local job = table.remove(queue, 1)
	job.deadline = noctalia.nowMs() + WATCHDOG_MS
	current = job
	job.run(function(result)
		finishJob(job, result)
	end)
end

local function enqueueJob(sender, seq, op, args)
	if seq <= (lastSeq[sender] or 0) then
		return false
	end
	lastSeq[sender] = seq
	publishSeq()
	table.insert(queue, {
		sender = sender,
		seq = seq,
		op = op,
		run = function(done)
			handleOp(op, args, done)
		end,
	})
	pump()
	return true
end

local function enqueue(sender, msg)
	if type(msg) ~= "table" or type(msg.seq) ~= "number" or type(msg.op) ~= "string" then
		return
	end
	enqueueJob(sender, msg.seq, msg.op, msg.args)
end

-- Every request reports its outcome here. A transition back online drains the
-- outbox; the transition itself is what matters, not each successful request.
api.onResult = function(r)
	if current ~= nil and not current.settled then
		current.deadline = math.max(current.deadline, noctalia.nowMs() + WATCHDOG_MS)
	end
	local wasOnline = snapshot.network.online
	local wasKnown = snapshot.network.known
	local cameOnline = net.note(r, noctalia.nowMs())
	publishNetwork()
	if snapshot.network.online ~= wasOnline or wasKnown ~= true or cameOnline then
		publish()
	end
	if cameOnline and #outboxItems > 0 then
		enqueueInternal("outbox.drain", {})
	end
end

enqueueInternal = function(op, args)
	lastSeq.internal = (lastSeq.internal or 0) + 1
	table.insert(queue, {
		sender = "internal",
		seq = lastSeq.internal,
		op = op,
		run = function(done)
			handleOp(op, args, done)
		end,
	})
	pump()
end

-- ── boot ────────────────────────────────────────────────────────
noctalia.state.set("svc_boot", noctalia.nowMs())
publishSeq()
readDefaults()

do
	-- Gate the read on the setting as well: turning caching off must stop the
	-- panel from painting an old snapshot, not just stop writing new ones.
	local cached = nil
	if cfg("cache_tasks") == true then
		cached = cache.load()
	end
	if type(cached) == "table" then
		snapshot.projects = cached.projects or {}
		snapshot.views = cached.views or {}
		snapshot.inbox_project_id = cached.inbox_project_id
		snapshot.counts = cached.counts or {}
		snapshot.fetched_at = cached.saved_at
		snapshot.view = cached.view or "today"
		setActiveView(snapshot.view)
	end
	publishNetwork()
	publish()
end

noctalia.state.watch("cmd.panel", function(msg)
	enqueue("panel", msg)
end)
noctalia.state.watch("cmd.launcher", function(msg)
	enqueue("launcher", msg)
end)

-- A settings change (new token, cache toggle, defaults) must not wait for the
-- next scheduled refresh.
function onConfigChanged()
	readDefaults()
	publishNetwork()
	publish()
	enqueueInternal("tasks.refresh", {})
end

local booted = false

function update()
	local now = noctalia.nowMs()

	-- Reminder scheduling. Disabled means no polling and no toasts at all.
	if reminderEngine.enabled() then
		if snapshot.reminders ~= nil then
			reminderEngine.evaluate(snapshot.reminders.tasks, projectNameOf)
		end
		-- The first tick's tasks.refresh also loads reminders, so only schedule a
		-- dedicated combined request after boot has run.
		if booted and reminderEngine.refreshDue(now) then
			-- Mark first: a queued refresh that fails should not be retried on
			-- every tick. The next window is five minutes away.
			reminderEngine.markRefreshed(now)
			enqueueInternal("reminders.refresh", {})
		end
	end

	-- While offline, probe with the cheapest request the API has; each failure
	-- pushes the next probe further out (5 s, 15 s, 60 s, 5 min).
	if net.isOffline() and net.probeDue(now) then
		net.markProbe(now)
		enqueueInternal("ping", {})
	end

	if busy and current ~= nil and now > current.deadline then
		if snapshot.loading then
			snapshot.loading = false
			publish()
		end
		finishJob(current, { ok = false, err = { kind = "timeout", status = 0, message = "deadline" } })
	end

	for i = #retryTimers, 1, -1 do
		if retryTimers[i].at <= now then
			local t = table.remove(retryTimers, i)
			if t.job == nil or not t.job.settled then
				t.fn()
			end
		end
	end

	if not booted then
		booted = true
		enqueueInternal("tasks.refresh", {})
	end
end

-- Notification buttons name this function in `onAction`; Noctalia looks it up
-- in the entry that posted the toast.
function onReminderAction(id, context)
	if id == "complete" then
		enqueueInternal("task.complete", { id = tostring(context) })
	elseif id == "snooze" then
		reminderEngine.snooze(context)
	elseif id == "open" then
		noctalia.togglePanel("snowballons/todoist-manager:manager")
	end
end

function onSuspend()
	-- Nothing to release: the ledger is already on disk and requests are
	-- single-shot. The hook exists so a future timer stays symmetrical.
end

function onResume()
	-- Wall-clock time jumped by the whole sleep. Refresh now instead of
	-- waiting for the next five-minute window, then let update() evaluate the
	-- catch-up; the ledger keeps already-announced occurrences silent.
	reminderEngine.invalidate()
	enqueueInternal("tasks.refresh", {})
end

-- Test hook: noctalia msg plugin snowballons/todoist-manager:core all ping|refresh
function onIpc(event)
	if event == "ping" then
		enqueueInternal("ping", {})
	elseif event == "refresh" then
		enqueueInternal("tasks.refresh", {})
	end
end
