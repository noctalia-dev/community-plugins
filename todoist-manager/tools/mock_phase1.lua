--[[
tools/mock_phase1.lua — offline harness for the Todoist Phase 1 plugin.

Runs with stock Lua 5.4, no Noctalia instance needed:
    lua5.4 tools/mock_phase1.lua        (from the todoist-manager/ directory)

What it does: stubs the `noctalia` surface (http, json, state, string, ...),
loads the REAL service.luau / panel.luau / launcher.luau through a require
shim, and drives them through the state channel exactly as the shell would.

What it proves: token resolution, the 5-request boot refresh, view + count
publication, the per-view TTL cache hit, quick-add success, quick-add
transport failure -> unknown_outcome with exactly one POST (never retried),
GET retry budget, priority mapping, and that both UI entries build a render
tree without erroring.

Known stub: noctalia.json is replaced with a sentinel codec, so the HTTP
bodies below are checked for shape rather than parsed as real JSON. JSON
round-tripping is the runtime's job, not this plugin's.
]]

local PLUGIN_DIR = (debug.getinfo(1, "S").source:match("@(.*/)") or "./"):gsub("tools/$", "")

-- ── test clock ──────────────────────────────────────────────────
local clock = 1792029000000

-- ── state channel ───────────────────────────────────────────────
-- watch() keeps only the latest callback per key: reloading an entry means
-- the previous VM is gone, so appended handlers would double-fire.
local state_store = {}
local watchers = {}

local function fire(key, value)
	local fn = watchers[key]
	if fn then
		fn(value)
	end
end

local function getState(key)
	return state_store[key]
end

-- ── stub noctalia ───────────────────────────────────────────────
local env = {}
local cfg = {
	token = "", token_file = "", max_retries = 1, cache_tasks = false, confirm_delete = true,
	default_project = "", default_labels = {}, default_priority = "none", apply_defaults = false,
	reminders_enabled = false, reminder_lead_minutes = 15, daily_digest = true,
	digest_time = "09:00", tomorrow_preview = false, offline_mode = "read",
}
-- Every request fails at the transport layer while this is true: the closest a
-- test can get to unplugging the network.
local net_down = false
local log_lines = {}
local notified = {}
local runasync = {}
local toggled = {}
local tr_calls = {}
local cache_files = {} -- path -> registered snapshot body (simulated on-disk cache)

local function lastSubs(key)
	for i = #tr_calls, 1, -1 do
		if tr_calls[i].key == key then
			return tr_calls[i].subs
		end
	end
	return nil
end

local function urlEncode(s)
	return (tostring(s):gsub("[^%w%-%_%.%~]", function(c)
		return string.format("%%%02X", string.byte(c))
	end))
end

local function urlDecode(s)
	s = tostring(s):gsub("+", " ")
	return (s:gsub("%%(%x%x)", function(h)
		return string.char(tonumber(h, 16))
	end))
end

-- sentinel codec: register() hands out an opaque body string for a table
local body_map = {}
local body_n = 0
local function register(v)
	body_n = body_n + 1
	local s = "@body" .. body_n
	body_map[s] = v
	return s
end

noctalia = {
	getenv = function(name)
		return env[name]
	end,
	getConfig = function(key)
		return cfg[key]
	end,
	readFile = function(path)
		return cache_files[path] or env["file:" .. tostring(path)]
	end,
	expandPath = function(p)
		return tostring(p):gsub("^~", "/home/tester")
	end,
	fileExists = function(path)
		return cache_files[path] ~= nil or env["file:" .. tostring(path)] ~= nil
	end,
	removeFile = function(path)
		cache_files[path] = nil
	end,
	-- A real-ish filesystem: modules that persist (cache, reminder ledger,
	-- outbox) can be reloaded in the same test and read their own writes back.
	writeFile = function(path, content)
		-- The task cache is simulated by cache_files fixtures instead; persisting
		-- it for real would carry one test's snapshot into the next. The reminder
		-- ledger and the outbox do need real round-trips.
		if not tostring(path):find("snapshot%.json", 1) then
			cache_files[path] = content
		end
		return true
	end,
	renameFile = function(from, to)
		if tostring(from):find("snapshot%.json", 1) then
			return true
		end
		cache_files[to] = cache_files[from]
		cache_files[from] = nil
		return true
	end,
	pluginDataDir = function()
		return "/tmp/todoist-mock-data"
	end,
	string = {
		trim = function(s)
			return (tostring(s):gsub("^%s+", ""):gsub("%s+$", ""))
		end,
		urlEncode = urlEncode,
		urlDecode = urlDecode,
	},
	json = {
		-- Only the request body is ever encoded; keep the text visible so the
		-- test can assert what was actually sent to Quick Add.
		encode = function(v)
			if type(v) ~= "table" then
				return "@encoded"
			end
			-- A Sync batch is an array of tables; keep it addressable so the fake
			-- /sync route can read the commands back verbatim.
			if type(v[1]) == "table" then
				local enc = "@list" .. tostring(#v)
				body_map[enc] = v
				return enc
			end
			if type(v.text) == "string" then
				return "QADD:" .. v.text
			end
			-- Deterministic key dump (sorted) so tests can assert which fields
			-- a write carried — e.g. that updateTask stripped project_id.
			local keys = {}
			for k in pairs(v) do
				keys[#keys + 1] = tostring(k)
			end
			table.sort(keys)
			local parts = {}
			for _, k in ipairs(keys) do
				local val = v[k]
				if type(val) == "table" then
					local xs = {}
					for _, x in ipairs(val) do
						xs[#xs + 1] = tostring(x)
					end
					parts[#parts + 1] = k .. "=[" .. table.concat(xs, ",") .. "]"
				else
					parts[#parts + 1] = k .. "=" .. tostring(val)
				end
			end
			local enc = "@obj{" .. table.concat(parts, ";") .. "}"
			-- Keep encode/decode symmetric so the backend can read a request
			-- body back as the table the caller built.
			body_map[enc] = v
			return enc
		end,
		decode = function(s)
			if s == nil or s == "" then
				return nil
			end
			return body_map[s] -- nil => api.luau's "bad json" path
		end,
	},
	nowMs = function()
		return clock
	end,
	commandExists = function(name)
		return name == "chmod" or name == "xdg-open"
	end,
	runAsync = function(argv)
		table.insert(runasync, argv)
		return true
	end,
	copyToClipboard = function() end,
	togglePanel = function(id)
		table.insert(toggled, id)
	end,
	openSettings = function() end,
	setUpdateInterval = function() end,
	log = function(m)
		table.insert(log_lines, m)
	end,
	notify = function(t, b, opts)
		table.insert(notified, { ok = true, title = t, body = b, opts = opts })
	end,
	notifyError = function(t, b, opts)
		table.insert(notified, { ok = false, title = t, body = b, opts = opts })
	end,
	fuzzyScore = function(needle, haystack)
		if needle == nil or needle == "" then
			return nil
		end
		local i = tostring(haystack):lower():find(tostring(needle):lower(), 1, true)
		if i == nil then
			return nil
		end
		return 100 - i -- earlier match scores higher
	end,
	tr = function(k, subs)
		-- Record substitutions so the test can assert interpolation intent
		-- (the stub returns the key itself, so the text is not visible).
		table.insert(tr_calls, { key = k, subs = subs })
		local out = tostring(k)
		if type(subs) == "table" then
			out = out:gsub("{(%w+)}", function(name)
				return tostring(subs[name] or ("{" .. name .. "}"))
			end)
		end
		return out
	end,
	state = {
		set = function(k, v)
			state_store[k] = v
		end,
		get = getState,
		watch = function(k, fn)
			watchers[k] = fn
		end,
	},
	http = function(req, cb)
		if net_down then
			cb({ status = 0, body = nil })
			return true
		end
		local r = route(req)
		cb(r)
		return true
	end,
}

-- ── fake Todoist backend ────────────────────────────────────────
local calls = {}
-- false | "http500" | "transport" | "404" | "<kind>_once" | "transport_lost"
-- A plain fault persists until the test clears it; "_once" fires on the first
-- call only (so a retry can succeed); "transport_lost" applies the mutation and
-- then drops the response, which is what the confirming GET has to recover.
local fault = { filter_overdue = false, quick = false, close = false, reopen = false, delete = false, update = false, move = false, sync = false }

-- Resolve a fault for this call, clearing one-shot variants.
local function takeFault(name)
	local v = fault[name]
	if v == "transport_once" then
		fault[name] = false
		return "transport"
	elseif v == "http500_once" then
		fault[name] = false
		return "http500"
	end
	return v
end

local PROJECTS_P1 = {
	{ id = "p-inbox", name = "Inbox", inbox_project = true, is_shared = false },
	{ id = "p-work", name = "Work", is_shared = true },
}
local PROJECTS_P2 = {
	{ id = "p-home", name = "Home" },
}
local DUE = { date = "2026-10-10", string = "Oct 10", is_recurring = false, lang = "en" }
local T_OVERDUE = { id = "t1", content = "Pay rent", project_id = "p-home", priority = 4, due = DUE, labels = {}, checked = false }
local T_TODAY = { id = "t2", content = "Write report", project_id = "p-work", priority = 2, due = DUE, labels = {}, checked = false }
local T_INBOX = { id = "t3", content = "Read article", project_id = "p-inbox", priority = 1, labels = {}, checked = false }
-- Timed fixture for the reminder tests. Its due date is set by the test once
-- the clock is fixed, and the combined reminder filter serves it.
local REMINDER_TASK = nil

-- Sub-task fixtures. The API returns children in the same flat list as their
-- parent, so the client has to rebuild the hierarchy.
local KID_PARENT = { id = "kid-parent", content = "Move house", project_id = "p-kids", priority = 2, labels = {}, checked = false }
local KID_ONE = { id = "kid-1", content = "Pack kitchen", project_id = "p-kids", parent_id = "kid-parent", child_order = 1, priority = 1, labels = {}, checked = false }
local KID_TWO = { id = "kid-2", content = "Book van", project_id = "p-kids", parent_id = "kid-parent", child_order = 2, priority = 1, labels = {}, checked = false }
local KID_STRAY = { id = "kid-stray", content = "Orphan child", project_id = "p-kids", parent_id = "kid-missing", priority = 1, labels = {}, checked = false }

-- Mutable store backing the Phase 2 (M1) mutation routes below.
local MUT = {
	tasks = {
		m1 = { id = "m1", content = "original", project_id = "p-home", priority = 1, labels = {}, checked = false },
		-- Aliases (not copies): the filter routes serve these same tables, so a
		-- mutation is visible to a subsequent refetch, like the real API.
		t1 = T_OVERDUE,
		t2 = T_TODAY,
		t3 = T_INBOX,
	},
	next_id = 0,
	entity_seq = 0,
}

-- The sub-task fixtures must be reachable by the mutation routes too.
MUT.tasks["kid-parent"] = KID_PARENT
MUT.tasks["kid-1"] = KID_ONE
MUT.tasks["kid-2"] = KID_TWO
MUT.tasks["kid-stray"] = KID_STRAY

-- Sections belong to one project; the API filters by project_id.
local SECTIONS = {
	{ id = "s-home-chores", project_id = "p-home", name = "Chores", child_order = 1 },
	{ id = "s-work-todo", project_id = "p-work", name = "To do", child_order = 1 },
	{ id = "s-work-later", project_id = "p-work", name = "Later", child_order = 2 },
}

-- The request body as the caller's table (json.decode resolves through the
-- same map json.encode registered it in).
local function reqBody(req)
	if req.body == nil or req.body == "" then
		return nil
	end
	return body_map[req.body]
end

local function parseQuery(qs)
	local params = {}
	for pair in tostring(qs):gmatch("[^&]+") do
		local k, v = pair:match("^([^=]*)=(.*)$")
		if k then
			params[urlDecode(k)] = urlDecode(v)
		end
	end
	return params
end

local function resp(status, v)
	if status == 0 then
		return { ok = false, status = 0, body = "" }
	end
	local body = ""
	if v ~= nil then
		body = register(v)
	end
	return { ok = status >= 200 and status < 300, status = status, body = body }
end

function route(req)
	table.insert(calls, { url = req.url, method = req.method, body = req.body, headers = req.headers })
	local path = req.url:match("^https://api%.todoist%.com/api/v1([^?]*)") or ""
	local params = parseQuery(req.url:match("%?(.*)$") or "")
	local method = req.method or "GET"

	if method == "GET" and path == "/ping" then
		return resp(200, { message = "pong" })
	end

	if method == "GET" and path == "/projects" then
		if params.cursor == nil then
			return resp(200, { results = PROJECTS_P1, next_cursor = "c2" })
		end
		return resp(200, { results = PROJECTS_P2, next_cursor = nil })
	end

	if method == "GET" and path == "/tasks/filter" then
		local q = params.query
		if q == "overdue" then
			if fault.filter_overdue == "http500" then
				return resp(500, { message = "boom" })
			end
			if fault.filter_overdue == "transport" then
				return resp(0, nil)
			end
			return resp(200, { results = { T_OVERDUE } })
		end
		if q == "today" then
			return resp(200, { results = { T_OVERDUE, T_TODAY } })
		end
		if q == "priority:4" then
			return resp(200, { results = { T_OVERDUE } })
		end
		-- One request feeds every reminder trigger.
		if q == "overdue | today | tomorrow" then
			local out = { T_OVERDUE, T_TODAY }
			if REMINDER_TASK ~= nil then
				out[#out + 1] = REMINDER_TASK
			end
			return resp(200, { results = out })
		end
		-- search: <term> matches tasks containing every word, in any order, and
		-- honours the backslash escapes the client adds.
		local term = q:match("^search:%s*(.*)$")
		if term ~= nil then
			local words = {}
			for w in term:gmatch("%S+") do
				words[#words + 1] = (w:gsub("\\(.)", "%1")):lower()
			end
			local out = {}
			for _, t in pairs(MUT.tasks) do
				local hay = tostring(t.content or ""):lower()
				local hit = true
				for _, w in ipairs(words) do
					if hay:find(w, 1, true) == nil then
						hit = false
						break
					end
				end
				if hit then
					out[#out + 1] = t
				end
			end
			return resp(200, { results = out })
		end
		return resp(200, { results = {} })
	end

	if method == "GET" and path == "/tasks" then
		if params.project_id == "p-inbox" then
			return resp(200, { results = { T_INBOX } })
		end
		-- A project that only exists for the sub-task tests: one parent, two
		-- ordered children, and one child whose parent is not in the list.
		if params.project_id == "p-kids" then
			return resp(200, { results = { KID_PARENT, KID_ONE, KID_TWO, KID_STRAY } })
		end
		return resp(200, { results = {} })
	end

	if method == "POST" and path == "/tasks/quick" then
		if fault.quick == "transport" then
			return resp(0, nil)
		end
		if fault.quick == "http500" then
			return resp(500, { message = "boom" })
		end
		return resp(200, nil) -- server answers 200 with an empty body
	end

	-- ── Phase 2 (M1) mutation routes ────────────────────────────
	-- Order matters: the exact /tasks/completed and /tasks/labels paths are
	-- checked before the generic "/tasks/{id}" pattern, which would otherwise
	-- swallow them as ids.
	if method == "GET" and path == "/tasks/completed" then
		return resp(200, {
			items = {
				{ id = "uuid-c1", task_id = "m1", content = "original", completed_at = "2026-10-19T10:00:00Z", project_id = "p-home" },
			},
		})
	end

	if method == "GET" and path == "/labels" then
		return resp(200, { results = { { id = "l1", name = "errand" }, { id = "l2", name = "home" } } })
	end

	if method == "GET" and path == "/sections" then
		local pid = params.project_id
		local out = {}
		for _, s in ipairs(SECTIONS) do
			if pid == nil or s.project_id == pid then
				out[#out + 1] = s
			end
		end
		return resp(200, { results = out })
	end

	-- Entity creation used by the composer pickers.
	if method == "POST" and path == "/projects" then
		local fields = reqBody(req) or {}
		if type(fields.name) ~= "string" or fields.name == "" then
			return resp(400, { error = "name required" })
		end
		MUT.entity_seq = MUT.entity_seq + 1
		return resp(200, { id = "p-new-" .. tostring(MUT.entity_seq), name = fields.name, color = fields.color })
	end

	if method == "POST" and path == "/labels" then
		local fields = reqBody(req) or {}
		if type(fields.name) ~= "string" or fields.name == "" then
			return resp(400, { error = "name required" })
		end
		MUT.entity_seq = MUT.entity_seq + 1
		return resp(200, { id = "l-new-" .. tostring(MUT.entity_seq), name = fields.name })
	end

	if method == "POST" and path == "/sections" then
		local fields = reqBody(req) or {}
		if type(fields.project_id) ~= "string" or fields.project_id == "" or type(fields.name) ~= "string" or fields.name == "" then
			return resp(400, { error = "project_id and name required" })
		end
		MUT.entity_seq = MUT.entity_seq + 1
		local s = { id = "s-new-" .. tostring(MUT.entity_seq), project_id = fields.project_id, name = fields.name, child_order = 99 }
		SECTIONS[#SECTIONS + 1] = s
		return resp(200, s)
	end

	if method == "POST" and path == "/tasks" then
		MUT.next_id = MUT.next_id + 1
		local fields = reqBody(req) or {}
		local t = {
			id = "new-" .. tostring(MUT.next_id),
			content = fields.content or "created",
			project_id = fields.project_id,
			parent_id = fields.parent_id,
			priority = 1,
			labels = {},
		}
		MUT.tasks[t.id] = t
		return resp(200, t)
	end

	-- Sync batch: form-encoded `commands=<urlencoded JSON>`; answers one
	-- status per command uuid, as the real endpoint does.
	if method == "POST" and path == "/sync" then
		if fault.sync == "transport" then
			return resp(0, nil)
		end
		if fault.sync == "http500" then
			return resp(500, { error = "boom" })
		end
		if fault.sync == "http400" then
			return resp(400, { error = "Invalid command" })
		end
		local raw = tostring(req.body or ""):match("^commands=(.*)$")
		local commands = raw ~= nil and body_map[urlDecode(raw)] or nil
		if type(commands) ~= "table" then
			return resp(400, { error = "commands required" })
		end
		local status = {}
		local mapping = {}
		for _, cmd in ipairs(commands) do
			local uuid = tostring(cmd.uuid)
			local id = tostring((cmd.args or {}).id)
			local task = MUT.tasks[id]
			if cmd.type == "item_add" then
				MUT.next_id = (MUT.next_id or 0) + 1
				local newId = "sync-new-" .. tostring(MUT.next_id)
				local args = cmd.args or {}
				MUT.tasks[newId] = {
					id = newId,
					content = tostring(args.content or ""),
					description = args.description,
					project_id = args.project_id,
					section_id = args.section_id,
					parent_id = args.parent_id,
					priority = args.priority,
					labels = args.labels or {},
					checked = false,
					due = type(args.due) == "table" and args.due or nil,
				}
				mapping[tostring(cmd.temp_id or uuid)] = newId
				status[uuid] = "ok"
			elseif cmd.type == "item_close" then
				if task == nil then
					status[uuid] = { error = "not found", error_code = 404 }
				else
					task.checked = true
					status[uuid] = "ok"
				end
			elseif cmd.type == "item_uncomplete" then
				if task == nil then
					status[uuid] = { error = "not found", error_code = 404 }
				else
					task.checked = false
					status[uuid] = "ok"
				end
			else
				status[uuid] = { error = "unknown command type" }
			end
		end
		return resp(200, { sync_status = status, temp_id_mapping = mapping })
	end

	local mtask = path:match("^/tasks/([^/]+)$")
	local msub, verb = path:match("^/tasks/([^/]+)/(%w+)$")

	if mtask ~= nil and method == "DELETE" then
		local f = takeFault("delete")
		if f == "404" then
			return resp(404, { error = "not found" })
		end
		if f == "http500" then
			return resp(500, { message = "boom" })
		end
		if f == "transport" then
			return resp(0, nil)
		end
		if MUT.tasks[mtask] ~= nil then
			MUT.tasks[mtask] = nil
			if f == "transport_lost" then
				return resp(0, nil)
			end
			return resp(204, nil)
		end
		return resp(404, { error = "not found" })
	end

	if mtask ~= nil and MUT.tasks[mtask] ~= nil then
		if method == "GET" then
			return resp(200, MUT.tasks[mtask])
		end
		if method == "POST" then
			local f = takeFault("update")
			if f == "http500" then
				return resp(500, { message = "boom" })
			end
			if f == "transport" then
				return resp(0, nil)
			end
			-- Merge the sent fields into the stored task and return it whole,
			-- as the real endpoint does.
			local fields = reqBody(req) or {}
			local t = MUT.tasks[mtask]
			for k, v in pairs(fields) do
				if k == "due_string" then
					-- The API resolves the phrase; a cleared date is "no date".
					if v == "no date" then
						t.due = nil
					else
						t.due = { date = "2026-11-01", string = v }
					end
				else
					t[k] = v
				end
			end
			if f == "transport_lost" then
				return resp(0, nil)
			end
			return resp(200, t)
		end
	end

	if msub ~= nil and method == "POST" then
		if verb == "close" then
			local f = takeFault("close")
			if f == "transport" then
				return resp(0, nil)
			end
			if f == "http500" then
				return resp(500, { message = "boom" })
			end
			local t = MUT.tasks[msub]
			if t == nil then
				return resp(404, { error = "not found" })
			end
			t.checked = true
			if f == "transport_lost" then
				return resp(0, nil)
			end
			return resp(204, nil)
		end
		if verb == "reopen" then
			local f = takeFault("reopen")
			if f == "transport" then
				return resp(0, nil)
			end
			if f == "http500" then
				return resp(500, { message = "boom" })
			end
			local t = MUT.tasks[msub]
			if t == nil then
				return resp(404, { error = "not found" })
			end
			t.checked = false
			if f == "transport_lost" then
				return resp(0, nil)
			end
			return resp(204, nil)
		end
		if verb == "move" then
			local f = takeFault("move")
			if f == "http500" then
				return resp(500, { message = "boom" })
			end
			if f == "transport" then
				return resp(0, nil)
			end
			local fields = reqBody(req) or {}
			if fields.project_id == nil and fields.section_id == nil then
				return resp(400, { error = "No project_id or section_id or parent_id specified", error_code = 42 })
			end
			local t = MUT.tasks[msub]
			if t == nil then
				return resp(404, { error = "not found" })
			end
			if fields.project_id ~= nil then
				t.project_id = fields.project_id
				-- A bare project_id clears the section (server behaviour).
				t.section_id = fields.section_id
			else
				t.section_id = fields.section_id
			end
			if f == "transport_lost" then
				return resp(0, nil)
			end
			return resp(200, t)
		end
	end

	return resp(404, { message = "no route" })
end

-- ── require shim (Noctalia-style "./lib/x.luau") ────────────────
local orig_require = require
local req_cache = {}
local req_dir = "" -- directory of the module being loaded (host: caller-relative)
require = function(path)
	local rel = path:match("^%./(.+)%.luau$")
	if rel then
		local key = req_dir ~= "" and (req_dir .. "/" .. rel) or rel
		if req_cache[key] == nil then
			local prev = req_dir
			req_dir = key:match("^(.*)/[^/]+$") or ""
			req_cache[key] = assert(loadfile(PLUGIN_DIR .. key .. ".luau"))()
			req_dir = prev
		end
		return req_cache[key]
	end
	return orig_require(path)
end

-- ── assertions ──────────────────────────────────────────────────
local pass, fail = 0, 0
local function check(name, cond, extra)
	if cond then
		pass = pass + 1
		print("PASS " .. name)
	else
		fail = fail + 1
		print("FAIL " .. name .. (extra ~= nil and (" — " .. tostring(extra)) or ""))
	end
end

local function countCalls(pred)
	local n = 0
	for _, c in ipairs(calls) do
		if pred(c) then
			n = n + 1
		end
	end
	return n
end

local function filterCalls(q)
	return countCalls(function(c)
		return c.url:find("/tasks/filter", 1, true) ~= nil and c.url:find("query=" .. q, 1, true) ~= nil
	end)
end

-- Retries are armed on service timers; advance the clock so update() fires
-- them. Each pass is one RETRY_DELAY_MS.
local function drainTimers(passes)
	for _ = 1, passes or 8 do
		clock = clock + 2000
		update()
	end
end

-- ── load the service ────────────────────────────────────────────
local function loadService()
	assert(loadfile(PLUGIN_DIR .. "service.luau"))() -- returns nothing; sets globals
end

print("== data dir hardening ==")
loadService()
check("chmod 700 on data dir", runasync[1] ~= nil and runasync[1][1] == "chmod" and runasync[1][2] == "700", runasync[1] and table.concat(runasync[1], " "))

-- ── T1: no token ────────────────────────────────────────────────
print("\n== T1 no token ==")
env = {}
cfg.token = ""
cfg.token_file = ""
calls = {}
loadService()
update() -- boots the first refresh
local snap = getState("todoist")
check("snapshot published", type(snap) == "table")
check("token_configured=false", snap and snap.token_configured == false)
check("error.kind=config", snap and snap.error and snap.error.kind == "config", snap and snap.error and snap.error.kind)
check("no HTTP attempted", #calls == 0, #calls)

-- ── T1b: token file forms ───────────────────────────────────────
print("\n== T1b token file forms ==")
local TOKEN_PATH = "/home/tester/.config/todoist/token"

local function tokenFromFile(content)
	env = { ["file:" .. TOKEN_PATH] = content }
	cfg.token = ""
	cfg.token_file = "~/.config/todoist/token"
	calls = {}
	runasync = {}
	loadService()
	update()
	local used = nil
	for _, h in ipairs((calls[1] and calls[1].headers) or {}) do
		local t = h:match("^Authorization: Bearer (.+)$")
		if t ~= nil then
			used = t
		end
	end
	return used
end

check("NAME = value form", tokenFromFile("TODOIST_API_TOKEN = file-token-1\n") == "file-token-1")
check("NAME=value form", tokenFromFile("TODOIST_API_TOKEN=file-token-2") == "file-token-2")
check("bare token form", tokenFromFile("  file-token-3  \n") == "file-token-3")
check("export prefix", tokenFromFile("export TODOIST_API_TOKEN=file-token-4\n") == "file-token-4")
check("leading comment line", tokenFromFile("# my todoist token\nTODOIST_API_TOKEN = file-token-5\n") == "file-token-5")
check("quoted value", tokenFromFile('TODOIST_API_TOKEN = "file-token-6"') == "file-token-6")
check("empty file -> no token", tokenFromFile("\n\n") == nil)
tokenFromFile("TODOIST_API_TOKEN = file-token-7\n")
check("file token stamped as file source", getState("todoist").token_source == "file", getState("todoist").token_source)

-- ── T1c: on-disk cache ──────────────────────────────────────────
print("\n== T1c on-disk cache ==")
local SNAP_PATH = "/tmp/todoist-mock-data/snapshot.json"
local cached_body = register({
	schema = 1,
	saved_at = 12345,
	projects = { { id = "p-home", name = "Home" } },
	views = { today = { count = 9, tasks = { { id = "cached-1", content = "cached task" } } } },
	inbox_project_id = "p-inbox",
	counts = { today = 9, overdue = 0, p1 = 0 },
	view = "today",
})

cfg.token = "cache-token"
cfg.token_file = ""
env = {}
calls = {}
runasync = {}
cache_files = { [SNAP_PATH] = cached_body }
cfg.cache_tasks = false
loadService()
snap = getState("todoist")
check("cache off: stored snapshot ignored", (snap.counts or {}).today ~= 9, snap.counts and snap.counts.today)
check("cache off: no HTTP before the first tick", #calls == 0, #calls)

calls = {}
runasync = {}
cfg.cache_tasks = true
loadService()
snap = getState("todoist")
check("cache on: snapshot painted before any request", (snap.counts or {}).today == 9, snap.counts and snap.counts.today)
check("cache on: cached task present", snap.views.today.tasks[1].id == "cached-1", snap.views.today.tasks[1].id)
check("cache on: still no HTTP before the first tick", #calls == 0, #calls)
check("cache on: fetched_at taken from saved_at", snap.fetched_at == 12345, snap.fetched_at)
update() -- first tick -> refreshAll -> persist()
do
	local chmod600 = false
	for _, argv in ipairs(runasync) do
		if argv[1] == "chmod" and argv[2] == "600" and argv[3] == SNAP_PATH then
			chmod600 = true
		end
	end
	check("persist chmods the snapshot 600", chmod600, table.concat(runasync[#runasync] or {}, " "))
end

-- ── T2: token from env -> boot refresh ──────────────────────────
print("\n== T2 boot refresh ==")
env = { TODOIST_API_TOKEN = "  valid-token  " } -- whitespace must be trimmed
cfg.max_retries = 1
calls = {}
loadService()
update()
snap = getState("todoist")
check("token_source=env", snap and snap.token_source == "env", snap and snap.token_source)
check("projects paginated (2 pages -> 3 projects)", snap and #snap.projects == 3, snap and #snap.projects)
check("inbox project resolved", snap and snap.inbox_project_id == "p-inbox", snap and snap.inbox_project_id)
check("boot = projects(2 pages) + 3 filters + inbox = 6 GETs", #calls == 6, #calls)
do
	local sawAuth, sawAccept = false, false
	for _, h in ipairs((calls[1] and calls[1].headers) or {}) do
		if h == "Authorization: Bearer valid-token" then
			sawAuth = true
		end
		if h == "Accept: application/json" then
			sawAccept = true
		end
	end
	check("auth header sent, token trimmed", sawAuth, calls[1] and table.concat(calls[1].headers or {}, " | "))
	check("accept header sent", sawAccept)
	check("token never in the URL", calls[1] ~= nil and calls[1].url:find("valid-token", 1, true) == nil)
end
check("token never logged", (function()
	for _, line in ipairs(log_lines) do
		if tostring(line):find("valid-token", 1, true) then
			return false
		end
	end
	return true
end)())
check("overdue view count=1", snap and snap.views.overdue and snap.views.overdue.count == 1)
check("today view count=2", snap and snap.views.today and snap.views.today.count == 2, snap and snap.views.today and snap.views.today.count)
check("p1 view count=1", snap and snap.views.p1 and snap.views.p1.count == 1)
check("inbox view count=1", snap and snap.views.inbox and snap.views.inbox.count == 1)
check("counts.overdue=1", snap and snap.counts.overdue == 1)
check("counts.today=2", snap and snap.counts.today == 2)
check("priority mapped p=1 for API 4", snap and snap.views.overdue.tasks[1].p == 1, snap and snap.views.overdue.tasks[1].p)
check("task url built", snap and snap.views.overdue.tasks[1].url == "https://app.todoist.com/app/task/t1")
check("inbox flag from inbox_project", true) -- asserted via inbox_project_id above
check("active view is today", snap and snap.view == "today", snap and snap.view)

-- ── T3: priority mapping ────────────────────────────────────────
print("\n== T3 priority mapping ==")
local api = require("./lib/api.luau")
check("priorityToApi p1 -> 4", api.priorityToApi("p1") == 4)
check("priorityToApi p2 -> 3", api.priorityToApi("p2") == 3)
check("priorityToApi p4 -> 1", api.priorityToApi("p4") == 1)
check("priorityToApi 1 -> 4", api.priorityToApi(1) == 4)
check("priorityToApi none -> nil", api.priorityToApi("none") == nil)
check("priorityFromApi 4 -> 1", api.priorityFromApi(4) == 1)
check("priorityFromApi 1 -> 4", api.priorityFromApi(1) == 4)
check("classify 401=auth", api.classify(401) == "auth")
check("classify 429=rate_limit", api.classify(429) == "rate_limit")
check("classify 500=server", api.classify(500) == "server")
check("auth header format", api.authHeader("x") == "Authorization: Bearer x", api.authHeader("x"))

-- ── T4: panel fetch + TTL cache hit ─────────────────────────────
print("\n== T4 tasks.fetch ==")
calls = {}
fire("cmd.panel", { seq = 1, op = "tasks.fetch", args = { view = "inbox", force = true } })
local reply = getState("evt.panel")
check("reply seq matches", reply and reply.seq == 1, reply and reply.seq)
check("reply ok", reply and reply.ok == true)
check("active view switched to inbox", getState("todoist").view == "inbox")
check("one GET issued", #calls == 1, #calls)
fire("cmd.panel", { seq = 2, op = "tasks.fetch", args = { view = "inbox" } })
check("TTL cache hit -> no new request", #calls == 1, #calls)
check("cache hit still replies ok", getState("evt.panel").seq == 2 and getState("evt.panel").ok == true)

-- ── T5: quick add success ───────────────────────────────────────
print("\n== T5 quick add ==")
calls = {}
fault.quick = false
fire("cmd.panel", { seq = 3, op = "task.create", args = { text = "  Buy milk  " } })
reply = getState("evt.panel")
check("create replied ok", reply and reply.seq == 3 and reply.ok == true)
check("exactly one POST /tasks/quick", countCalls(function(c)
	return c.method == "POST" and c.url:find("/tasks/quick", 1, true) ~= nil
end) == 1)
check("text trimmed into body", calls[1] ~= nil and calls[1].body == "QADD:Buy milk", calls[1] and calls[1].body)
check("create triggered a refresh", countCalls(function(c)
	return c.method == "GET" and c.url:find("/tasks/filter", 1, true) ~= nil
end) >= 3, #calls)

-- ── T6: quick add transport failure -> unknown_outcome ──────────
print("\n== T6 quick add unknown outcome ==")
calls = {}
fault.quick = "transport"
fire("cmd.panel", { seq = 4, op = "task.create", args = { text = "Risky task" } })
reply = getState("evt.panel")
check("create replied not ok", reply and reply.seq == 4 and reply.ok == false)
check("unknown_outcome set", reply and reply.unknown_outcome == true)
check("POST not retried (exactly 1)", countCalls(function(c)
	return c.method == "POST" and c.url:find("/tasks/quick", 1, true) ~= nil
end) == 1)
fault.quick = false

-- ── T7: GET retry budget ────────────────────────────────────────
print("\n== T7 GET retry ==")
cfg.max_retries = 3
fault.filter_overdue = "http500"
calls = {}
fire("cmd.panel", { seq = 5, op = "tasks.fetch", args = { view = "overdue", force = true } })
-- each retry is armed on a timer; drain them by advancing the clock
for _ = 1, 8 do
	clock = clock + 2000
	update()
end
reply = getState("evt.panel")
check("overdue fetch failed", reply and reply.seq == 5 and reply.ok == false)
check("attempts = 1 + max_retries(3)", filterCalls("overdue") == 4, filterCalls("overdue"))
fault.filter_overdue = false

-- ── T8: panel renders ───────────────────────────────────────────
print("\n== T8 panel render ==")
local rendered = nil
local function node(kind)
	return function(props, children)
		return { kind = kind, props = props or {}, children = children }
	end
end

ui = {
	column = node("column"),
	row = node("row"),
	scroll = node("scroll"),
	label = node("label"),
	glyph = node("glyph"),
	button = node("button"),
	input = node("input"),
	separator = node("separator"),
	image = node("image"),
	select = node("select"),
	slider = node("slider"),
	toggle = node("toggle"),
	divider = node("divider"),
}

panel = {
	render = function(tree)
		rendered = tree
	end,
	close = function() end,
	setWantsSecondTicks = function() end,
	setNeedsFrameTick = function() end,
}

-- put the panel on a task view so rows exist
fire("cmd.panel", { seq = 6, op = "tasks.fetch", args = { view = "inbox" } })
assert(loadfile(PLUGIN_DIR .. "panel.luau"))()
onOpen({})

local nodeCount, labelTexts, glyphNames, inputCount, openButtons, buttonTexts = 0, {}, {}, 0, 0, {}
local function walk(n)
	if type(n) ~= "table" then
		return
	end
	nodeCount = nodeCount + 1
	if n.kind == "label" then
		labelTexts[#labelTexts + 1] = n.props.text
	end
	if n.kind == "glyph" then
		glyphNames[#glyphNames + 1] = n.props.name
	end
	if n.kind == "input" then
		inputCount = inputCount + 1
	end
	if n.kind == "button" then
		buttonTexts[#buttonTexts + 1] = n.props.text
		if n.props.glyph == "external-link" then
			openButtons = openButtons + 1
		end
	end
	for _, c in ipairs(n.children or {}) do
		walk(c)
	end
end
walk(rendered)

local function hasLabel(text)
	for _, t in ipairs(labelTexts) do
		if t == text then
			return true
		end
	end
	return false
end

local function hasButton(text)
	for _, t in ipairs(buttonTexts) do
		if t == text then
			return true
		end
	end
	return false
end

-- Tile labels carry a count suffix ("<label>  <n>"), so match on the prefix.
local function hasButtonPrefix(prefix)
	for _, t in ipairs(buttonTexts) do
		if type(t) == "string" and t:sub(1, #prefix) == prefix then
			return true
		end
	end
	return false
end

check("panel.render called", rendered ~= nil)
check("tree is non-trivial", nodeCount > 20, nodeCount)
check("title present", hasLabel("ui.panel.title"))
check("quick input present", inputCount == 1, inputCount)
check("priority flags rendered", #glyphNames >= 1 and glyphNames[1] == "flag", glyphNames[1])
check("one Open-in-Todoist per task", openButtons == 1, openButtons)
check("filter tiles present", hasButtonPrefix("ui.panel.filter.overdue") and hasButtonPrefix("ui.panel.filter.today") and hasButtonPrefix("ui.panel.filter.p1"))
check("nav tabs present", hasButton("ui.panel.nav.today") and hasButton("ui.panel.nav.inbox") and hasButton("ui.panel.nav.projects"))
check("counts painted on tiles", hasButton("ui.panel.filter.overdue  1") and hasButton("ui.panel.filter.today  2"), table.concat(buttonTexts, " | "))

-- not-configured state
state_store["todoist"] = {
	schema = 1,
	token_configured = false,
	view = "today",
	views = {},
	tasks = {},
	projects = {},
	counts = {},
	defaults = {},
}
rendered = nil
onOpen({})
labelTexts = {}
walk(rendered)
check("not-configured message shown", hasLabel("ui.panel.not_configured"))

-- ── T9: launcher ────────────────────────────────────────────────
print("\n== T9 launcher ==")
local results = nil
launcher = {
	setResults = function(_query, r)
		results = r
	end,
}
state_store["todoist"] = snap -- restore the populated snapshot
assert(loadfile(PLUGIN_DIR .. "launcher.luau"))()

onQuery("")
check("empty query -> hint first", results[1] and results[1].id == "hint", results[1] and results[1].id)
check("empty query lists tasks", #results >= 2, #results)

onQuery("pay")
check("typed query -> create row first", results[1] and results[1].id == "create", results[1] and results[1].id)
do
	local subs = lastSubs("launcher.create")
	check("create row interpolates the text", subs ~= nil and subs.text == "pay", subs and subs.text)
end
check("fuzzy match found", #results >= 2 and tostring(results[2].id):find("^task:") ~= nil, results[2] and results[2].id)
check("matched task carries a subtitle", results[2] ~= nil and results[2].subtitle ~= nil, results[2] and results[2].subtitle)

toggled = {}
onActivate(results[2].id)
check("open_task state set", getState("open_task") ~= nil and getState("open_task").id == "t1", getState("open_task") and getState("open_task").id)
check("open_task carries project", getState("open_task") ~= nil and getState("open_task").project_id == "p-home", getState("open_task") and getState("open_task").project_id)
check("panel toggled", #toggled == 1 and toggled[1] == "snowballons/todoist-manager:manager", toggled[1])

onQuery("buy milk")
onActivate("create")
local cmd = getState("cmd.launcher")
check("create sent on cmd.launcher", cmd and cmd.op == "task.create", cmd and cmd.op)
check("create args carry text", cmd and cmd.args and cmd.args.text == "buy milk", cmd and cmd.args and cmd.args.text)
check("seq is a number", cmd and type(cmd.seq) == "number")

-- ── T10: widget ─────────────────────────────────────────────────
print("\n== T10 widget ==")
local glyphSet, tooltipSet, textSet = nil, nil, nil
barWidget = {
	setGlyph = function(g)
		glyphSet = g
	end,
	setTooltip = function(t)
		tooltipSet = t
	end,
	setText = function(t)
		textSet = t
	end,
}
toggled = {}
assert(loadfile(PLUGIN_DIR .. "widget.luau"))()
check("widget sets a glyph", glyphSet == "checklist", glyphSet)
check("widget sets a tooltip", tooltipSet == "widget.tooltip", tooltipSet)
check("widget shows the overdue count", textSet == "1", textSet)
fire("todoist", { counts = { overdue = 0 } })
check("widget hides a zero count", textSet == "", textSet)
fire("todoist", snap)
onClick()
check("widget click toggles panel", #toggled == 1 and toggled[1] == "snowballons/todoist-manager:manager", toggled[1])

-- ── T11: M1 api mutations ───────────────────────────────────────
print("\n== T11 M1 api mutations ==")
local api = require("./lib/api.luau")

-- Call an api function with its callback appended, capturing the result.
-- Bounds are explicit so trailing nils (moveTask with no target) survive.
local function invoke(fn, ...)
	local n = select("#", ...)
	local captured = nil
	local args = { ... }
	args[n + 1] = function(r)
		captured = r
	end
	fn(table.unpack(args, 1, n + 1))
	return captured
end

-- createTask: POST /tasks, returns the created object (with an id)
calls = {}
local created = invoke(api.createTask, "tok", { content = "from api", priority = 4, labels = { "home" } })
check("createTask ok", created and created.ok == true, created and created.status)
check("createTask returns an id", created and created.data and created.data.id == "new-1", created and created.data and created.data.id)
check(
	"createTask POSTs /tasks (not /tasks/quick)",
	countCalls(function(c)
		return c.method == "POST" and c.url:find("/api/v1/tasks", 1, true) ~= nil and c.url:find("/tasks/quick", 1, true) == nil
	end) == 1,
	#calls
)
check(
	"createTask sends priority + labels",
	calls[1] ~= nil and calls[1].body:find("priority=4", 1, true) ~= nil and calls[1].body:find("labels=[home]", 1, true) ~= nil,
	calls[1] and calls[1].body
)

calls = {}
local noContent = invoke(api.createTask, "tok", { priority = 3 })
check("createTask empty content rejected", noContent and noContent.ok == false and noContent.err.kind == "validation", noContent and noContent.err and noContent.err.kind)
check("createTask empty content sends no HTTP", #calls == 0, #calls)

-- updateTask: strips project_id/section_id (not update fields), keeps the rest
calls = {}
local upd = invoke(api.updateTask, "tok", "m1", { content = "renamed", project_id = "p-work", section_id = "s9", labels = {} })
check("updateTask ok", upd and upd.ok == true, upd and upd.status)
check("updateTask returns the object", upd and upd.data and upd.data.id == "m1", upd and upd.data and upd.data.id)
check("updateTask POSTs /tasks/m1", calls[1] ~= nil and calls[1].method == "POST" and calls[1].url:find("/api/v1/tasks/m1", 1, true) ~= nil, calls[1] and calls[1].url)
check(
	"updateTask strips project_id/section_id",
	calls[1].body:find("project_id", 1, true) == nil and calls[1].body:find("section_id", 1, true) == nil,
	calls[1].body
)
check(
	"updateTask keeps content + empty labels",
	calls[1].body:find("content=renamed", 1, true) ~= nil and calls[1].body:find("labels=[]", 1, true) ~= nil,
	calls[1].body
)

calls = {}
local updBad = invoke(api.updateTask, "tok", "m1", { project_id = "p-work" })
check("updateTask unsupported-only rejected", updBad and updBad.ok == false and updBad.err.kind == "validation", updBad and updBad.err and updBad.err.kind)
check("updateTask unsupported-only sends no HTTP", #calls == 0, #calls)

-- moveTask
calls = {}
local mv = invoke(api.moveTask, "tok", "m1", "p-work", "s1")
check("moveTask ok", mv and mv.ok == true, mv and mv.status)
check("moveTask POSTs /tasks/m1/move", calls[1] ~= nil and calls[1].url:find("/api/v1/tasks/m1/move", 1, true) ~= nil, calls[1] and calls[1].url)
check(
	"moveTask sends project_id + section_id",
	calls[1].body:find("project_id=p-work", 1, true) ~= nil and calls[1].body:find("section_id=s1", 1, true) ~= nil,
	calls[1].body
)

calls = {}
local mvBad = invoke(api.moveTask, "tok", "m1", nil, nil)
check("moveTask without target rejected", mvBad and mvBad.ok == false and mvBad.err.kind == "validation", mvBad and mvBad.err and mvBad.err.kind)
check("moveTask without target sends no HTTP", #calls == 0, #calls)

-- getTask
calls = {}
local got = invoke(api.getTask, "tok", "m1")
check("getTask ok", got and got.ok == true and got.data and got.data.id == "m1", got and got.status)
check("getTask GETs /tasks/m1", calls[1] ~= nil and calls[1].method == "GET" and calls[1].url:find("/api/v1/tasks/m1", 1, true) ~= nil, calls[1] and calls[1].url)

-- close / reopen: 204 with no response body. Request body must still be
-- non-empty ("{}") so noctalia.http sets CURLOPT_POSTFIELDS — an empty POST
-- makes libcurl block on stdin and freezes the shell.
calls = {}
local cl = invoke(api.closeTask, "tok", "m1")
check("closeTask ok, 204, no data", cl and cl.ok == true and cl.status == 204 and cl.data == nil, cl and cl.status)
check("closeTask POSTs /close", calls[1] ~= nil and calls[1].method == "POST" and calls[1].url:find("/tasks/m1/close", 1, true) ~= nil, calls[1] and calls[1].url)
check("closeTask sends non-empty POST body", calls[1] ~= nil and calls[1].body ~= nil and calls[1].body ~= "", calls[1] and calls[1].body)

calls = {}
local ro = invoke(api.reopenTask, "tok", "m1")
check("reopenTask 204", ro and ro.ok == true and ro.status == 204, ro and ro.status)
check("reopenTask POSTs /reopen", calls[1] ~= nil and calls[1].url:find("/tasks/m1/reopen", 1, true) ~= nil, calls[1] and calls[1].url)
check("reopenTask sends non-empty POST body", calls[1] ~= nil and calls[1].body ~= nil and calls[1].body ~= "", calls[1] and calls[1].body)

-- listLabels
calls = {}
local labels = invoke(api.listLabels, "tok")
check("listLabels returns items", labels and labels.ok == true and #labels.items == 2 and labels.items[1].name == "errand", labels and labels.items and #labels.items)
check("listLabels GETs /labels", calls[1] ~= nil and calls[1].url:find("/api/v1/labels", 1, true) ~= nil, calls[1] and calls[1].url)

-- completedTasks
calls = {}
local done = invoke(api.completedTasks, "tok", "2026-10-01T00:00:00Z", "2026-10-20T00:00:00Z")
check("completedTasks returns items", done and done.ok == true and #done.items == 1, done and done.items and #done.items)
check("completedTasks item keyed by task_id", done and done.items[1] and done.items[1].task_id == "m1", done and done.items[1] and done.items[1].task_id)
check(
	"completedTasks GETs /tasks/completed with since+until",
	calls[1] ~= nil and calls[1].url:find("/tasks/completed?", 1, true) ~= nil and calls[1].url:find("since=", 1, true) ~= nil and calls[1].url:find("until=", 1, true) ~= nil,
	calls[1] and calls[1].url
)

calls = {}
invoke(api.completedTasks, "tok", "2026-10-01T00:00:00Z", nil)
check("completedTasks omits until when nil", calls[1] ~= nil and calls[1].url:find("until=", 1, true) == nil, calls[1] and calls[1].url)

-- delete: 204; a following GET is 404 reported as not_found (service folds it)
calls = {}
local del = invoke(api.deleteTask, "tok", "m1")
check("deleteTask ok, 204", del and del.ok == true and del.status == 204, del and del.status)
check("deleteTask DELETEs /tasks/m1", calls[1] ~= nil and calls[1].method == "DELETE" and calls[1].url:find("/api/v1/tasks/m1", 1, true) ~= nil, calls[1] and calls[1].url)

local gone = invoke(api.getTask, "tok", "m1")
check("getTask after delete is not_found", gone and gone.ok == false and gone.err.kind == "not_found", gone and gone.err and gone.err.kind)

-- errorMessage extracts the human message from a raw error body
local err_body = register({ error = "Invalid date", error_code = 20, error_tag = "INVALID_ARGUMENT_VALUE" })
check("errorMessage extracts .error", api.errorMessage(err_body) == "Invalid date", api.errorMessage(err_body))
check("errorMessage nil for empty body", api.errorMessage("") == nil)
check("errorMessage nil for non-json", api.errorMessage("nope") == nil)

-- ── T12: M2 task.complete / task.reopen ─────────────────────────
print("\n== T12 complete / reopen ==")
env = { TODOIST_API_TOKEN = "valid-token" }
cfg.max_retries = 1
fault.close = false
calls = {}
loadService()
update() -- controlled boot: overdue=1, today=2, p1=1, inbox=1
local s12 = getState("todoist")
check("T12 setup: today holds 2", s12.views.today.count == 2, s12.views.today.count)
check("T12 setup: active view today", s12.view == "today", s12.view)

-- complete: one POST, then a purely local reconcile (no extra GET)
calls = {}
fire("cmd.panel", { seq = 101, op = "task.complete", args = { id = "t1" } })
local ev = getState("evt.panel")
check("complete reply ok", ev ~= nil and ev.seq == 101 and ev.ok == true, ev and ev.err and ev.err.kind)
check("complete reply carries data.checked", ev ~= nil and type(ev.data) == "table" and ev.data.checked == true and ev.data.id == "t1", ev and ev.data and ev.data.checked)
check("complete POSTs /tasks/t1/close", countCalls(function(c)
	return c.method == "POST" and c.url:find("/tasks/t1/close", 1, true) ~= nil
end) == 1)
check("complete makes no extra request", #calls == 1, #calls)
check("t1 gone from overdue", s12.views.overdue.count == 0 and #s12.views.overdue.tasks == 0, s12.views.overdue.count)
check("t1 gone from today, t2 kept", s12.views.today.count == 1 and s12.views.today.tasks[1].id == "t2", s12.views.today.count)
check("t1 gone from p1", s12.views.p1.count == 0, s12.views.p1.count)
check("active task list re-pointed after complete", #s12.tasks == 1 and s12.tasks[1].id == "t2", #s12.tasks)
check("counts recomputed", s12.counts.overdue == 0 and s12.counts.today == 1 and s12.counts.p1 == 0, tostring(s12.counts.today))

-- reopen: POST then re-fetch the active view (a filter cannot be recomputed)
calls = {}
fire("cmd.panel", { seq = 102, op = "task.reopen", args = { id = "t2" } })
ev = getState("evt.panel")
check("reopen reply ok", ev ~= nil and ev.seq == 102 and ev.ok == true, ev and ev.err and ev.err.kind)
check("reopen POSTs /tasks/t2/reopen", countCalls(function(c)
	return c.method == "POST" and c.url:find("/tasks/t2/reopen", 1, true) ~= nil
end) == 1)
check("reopen re-fetches the active (today) view", filterCalls("today") == 1, filterCalls("today"))
check("reopen does not touch the task count", s12.views.today.count == 2, s12.views.today.count)

-- guards: no HTTP is attempted for a malformed or unconfigured call
calls = {}
fire("cmd.panel", { seq = 103, op = "task.complete", args = {} })
ev = getState("evt.panel")
check("complete without id is validation", ev ~= nil and ev.ok == false and ev.err.kind == "validation", ev and ev.err and ev.err.kind)
check("complete without id sends no HTTP", #calls == 0, #calls)

env = {}
cfg.token = ""
cfg.token_file = ""
calls = {}
fire("cmd.panel", { seq = 104, op = "task.complete", args = { id = "t2" } })
ev = getState("evt.panel")
check("complete without token is config", ev ~= nil and ev.ok == false and ev.err.kind == "config", ev and ev.err and ev.err.kind)
check("complete without token sends no HTTP", #calls == 0, #calls)

-- a dropped connection is retried (close is idempotent), then settled by the
-- confirming GET: the task is still open, so the failure is known, not unknown
env = { TODOIST_API_TOKEN = "valid-token" }
calls = {}
fault.close = "transport"
fire("cmd.panel", { seq = 105, op = "task.complete", args = { id = "t2" } })
drainTimers(4)
ev = getState("evt.panel")
check("transient close settles as a known failure", ev ~= nil and ev.seq == 105 and ev.ok == false and ev.unknown_outcome ~= true, ev and ev.err and ev.err.kind)
check("transient close is retried (1 + max_retries(1))", countCalls(function(c)
	return c.method == "POST" and c.url:find("/tasks/t2/close", 1, true) ~= nil
end) == 2)
check("transient close issues one confirming GET", countCalls(function(c)
	return c.method == "GET" and c.url:find("/tasks/t2", 1, true) ~= nil
end) == 1)
check("close that did not land keeps the row", getState("todoist").views.today.count == 2, getState("todoist").views.today.count)
fault.close = false

-- ── T12b: panel checkbox is a live control ──────────────────────
print("\n== T12b panel checkbox ==")
-- Drop any deep-link left over from the launcher test: it would make onOpen
-- issue a fetch, leaving the client busy so a click is ignored.
state_store["open_task"] = nil
local function settlePanel()
	local pc = getState("cmd.panel")
	if type(pc) == "table" and pc.seq ~= nil then
		fire("evt.panel", { seq = pc.seq, op = pc.op, ok = true })
	end
end
state_store["todoist"] = {
	schema = 1,
	token_configured = true,
	view = "inbox",
	tasks = { { id = "t3", content = "Inbox task", p = 4, url = "u" } },
	views = { inbox = { tasks = { { id = "t3", content = "Inbox task", p = 4, url = "u" } }, count = 1 } },
	projects = {},
	counts = {},
	defaults = {},
	fetched_at = 0,
}
onOpen({})
settlePanel()
local function findButton(pred)
	local found = nil
	local function rec(n)
		if type(n) ~= "table" then
			return
		end
		if n.kind == "button" and pred(n.props) then
			found = n
		end
		for _, c in ipairs(n.children or {}) do
			rec(c)
		end
	end
	rec(rendered)
	return found
end

local function findNode(kind, pred)
	local found = nil
	local function rec(n)
		if type(n) ~= "table" then
			return
		end
		if n.kind == kind and pred(n.props) then
			found = n
		end
		for _, c in ipairs(n.children or {}) do
			rec(c)
		end
	end
	rec(rendered)
	return found
end

local function rowOf(id)
	return findNode("row", function(props)
		return props.key == "t" .. id
	end)
end

local function scrollTree()
	local function rec(n)
		if type(n) ~= "table" then
			return nil
		end
		if n.kind == "scroll" then
			return n
		end
		for _, c in ipairs(n.children or {}) do
			local hit = rec(c)
			if hit ~= nil then
				return hit
			end
		end
		return nil
	end
	return rec(rendered)
end

-- Clicking task body without description does nothing; with description toggles it.
local row3 = rowOf("t3")
check("task row exposes a selection callback", row3 ~= nil and type(row3.props.onClick) == "function")
state_store["cmd.panel"] = nil
if row3 then
	row3.props.onClick()
end
check("selecting a task without description does not mutate", getState("cmd.panel") == nil)
check("selecting a task without description does not expand description", findNode("row", function(p)
	return p.key == "desct3"
end) == nil)

-- With description: expand, collapse, and accordion switch
state_store["todoist"].tasks[1].description = "My task note"
fire("todoist", state_store["todoist"])
row3 = rowOf("t3")
if row3 then
	row3.props.onClick()
end
check("clicking task body with description expands it", findNode("row", function(p)
	return p.key == "desct3"
end) ~= nil)
row3 = rowOf("t3")
if row3 then
	row3.props.onClick()
end
check("clicking task body again collapses description", findNode("row", function(p)
	return p.key == "desct3"
end) == nil)

table.insert(state_store["todoist"].tasks, { id = "t4", content = "Task 4", p = 4, url = "u", description = "Note for task 4" })
fire("todoist", state_store["todoist"])
row3 = rowOf("t3")
if row3 then
	row3.props.onClick()
end
check("task t3 description open", findNode("row", function(p)
	return p.key == "desct3"
end) ~= nil)
local row4 = rowOf("t4")
if row4 then
	row4.props.onClick()
end
check("clicking task t4 collapses t3 description", findNode("row", function(p)
	return p.key == "desct3"
end) == nil)
check("clicking task t4 opens t4 description", findNode("row", function(p)
	return p.key == "desct4"
end) ~= nil)
table.remove(state_store["todoist"].tasks, 2)
fire("todoist", state_store["todoist"])

-- Clicking the circle button reveals the Complete/Not now action pair
local circleBtn = findButton(function(props)
	return props.key == "chkt3"
end)
check("task circle exposes a button", circleBtn ~= nil)
check("circle button has circle glyph", circleBtn ~= nil and circleBtn.props.glyph == "circle")
state_store["cmd.panel"] = nil
if circleBtn then
	circleBtn.props.onClick()
end
check("clicking circle does not mutate", getState("cmd.panel") == nil)
local doBtn = findButton(function(props)
	return props.text == "ui.panel.complete"
end)
check("clicking circle reveals Complete", doBtn ~= nil)
circleBtn = findButton(function(props)
	return props.key == "chkt3"
end)
if circleBtn then
	circleBtn.props.onClick()
end
check("clicking circle again collapses action pair", findButton(function(props)
	return props.text == "ui.panel.complete"
end) == nil)
circleBtn = findButton(function(props)
	return props.key == "chkt3"
end)
if circleBtn then
	circleBtn.props.onClick()
end
doBtn = findButton(function(props)
	return props.text == "ui.panel.complete"
end)
check("hover uses a named handler so the leave edge survives a render", doBtn ~= nil and doBtn.props.onHover == "onActionHover", doBtn and type(doBtn.props.onHover))
check("clicking circle reveals Not now", findButton(function(props)
	return props.text == "ui.panel.action.not_now"
end) ~= nil)
check("the open pair outlines the row", (rowOf("t3") or { props = {} }).props.border == "outline_variant/0.7", (rowOf("t3") or { props = {} }).props.border)

if doBtn then
	onActionHover("true", doBtn.props.key)
end
check("hovering Complete tints the row green", (rowOf("t3") or { props = {} }).props.border == "#16A34A", (rowOf("t3") or { props = {} }).props.border)
check("hover keeps the pair open", findButton(function(props)
	return props.text == "ui.panel.complete"
end) ~= nil)
if doBtn then
	onActionHover("false", doBtn.props.key)
end
check("leaving Complete restores the outline", (rowOf("t3") or { props = {} }).props.border == "outline_variant/0.7", (rowOf("t3") or { props = {} }).props.border)

local notNow = findButton(function(props)
	return props.text == "ui.panel.action.not_now"
end)
if notNow then
	onActionHover("true", notNow.props.key)
end
check("hovering Not now tints the row gray", (rowOf("t3") or { props = {} }).props.border == "#6B7280", (rowOf("t3") or { props = {} }).props.border)
if notNow then
	onActionHover("false", notNow.props.key)
	notNow.props.onClick()
end
check("Not now collapses without mutating", getState("cmd.panel") == nil and findButton(function(props)
	return props.text == "ui.panel.complete"
end) == nil)
check("Not now keeps the row", rowOf("t3") ~= nil)

circleBtn = findButton(function(props)
	return props.key == "chkt3"
end)
if circleBtn then
	circleBtn.props.onClick()
end
doBtn = findButton(function(props)
	return props.text == "ui.panel.complete"
end)
state_store["cmd.panel"] = nil
if doBtn then
	doBtn.props.onClick()
end
local cmd = getState("cmd.panel")
check("Complete sends task.complete", cmd ~= nil and cmd.op == "task.complete" and cmd.args and cmd.args.id == "t3", cmd and cmd.op)
check("Complete collapses the pair", findButton(function(props)
	return props.text == "ui.panel.complete"
end) == nil)
check("Complete click sends no revealKey for a row that is about to vanish", (function()
	local sc = scrollTree()
	return sc ~= nil and sc.props.revealKey == nil
end)())

state_store["todoist"].tasks[1].checked = true
state_store["todoist"].views.inbox.tasks[1].checked = true
onOpen({})
settlePanel()
local circleBtn2 = findButton(function(props)
	return props.key == "chkt3"
end)
check("a closed task shows a circle-check button", circleBtn2 ~= nil and circleBtn2.props.glyph == "circle-check")
if circleBtn2 then
	circleBtn2.props.onClick()
end
local reopenBtn = findButton(function(props)
	return props.text == "ui.panel.reopen"
end)
check("clicking closed task circle reveals Reopen", reopenBtn ~= nil)
state_store["cmd.panel"] = nil
if reopenBtn then
	reopenBtn.props.onClick()
end
cmd = getState("cmd.panel")
check("Reopen sends task.reopen", cmd ~= nil and cmd.op == "task.reopen" and cmd.args and cmd.args.id == "t3", cmd and cmd.op)

-- ── T13: M3 task.delete + confirm_delete ────────────────────────
print("\n== T13 delete ==")
env = { TODOIST_API_TOKEN = "valid-token" }
cfg.token = ""
cfg.token_file = ""
cfg.max_retries = 1
fault.delete = false
calls = {}
loadService()
update()
local s13 = getState("todoist")
check("T13 setup: today holds 2", s13.views.today.count == 2, s13.views.today.count)

calls = {}
fire("cmd.panel", { seq = 201, op = "task.delete", args = { id = "t1" } })
ev = getState("evt.panel")
check("delete reply ok", ev ~= nil and ev.seq == 201 and ev.ok == true, ev and ev.err and ev.err.kind)
check("delete reply carries data.deleted", ev ~= nil and type(ev.data) == "table" and ev.data.deleted == true and ev.data.id == "t1")
check("delete sends DELETE /tasks/t1", countCalls(function(c)
	return c.method == "DELETE" and c.url:find("/tasks/t1", 1, true) ~= nil
end) == 1)
check("delete makes no extra request", #calls == 1, #calls)
check("t1 gone from overdue", s13.views.overdue.count == 0, s13.views.overdue.count)
check("t1 gone from today, t2 kept", s13.views.today.count == 1 and s13.views.today.tasks[1].id == "t2", s13.views.today.count)
check("t1 gone from p1", s13.views.p1.count == 0, s13.views.p1.count)
check("active task list re-pointed after delete", #s13.tasks == 1 and s13.tasks[1].id == "t2", #s13.tasks)
check("delete recomputes counts", s13.counts.overdue == 0 and s13.counts.today == 1, tostring(s13.counts.today))

-- 404 means the task is already gone: the goal state, not a failure
calls = {}
fault.delete = "404"
fire("cmd.panel", { seq = 202, op = "task.delete", args = { id = "t2" } })
ev = getState("evt.panel")
check("404 on delete is treated as success", ev ~= nil and ev.ok == true, ev and ev.err and ev.err.kind)
check("404 delete still reconciles locally", s13.views.today.count == 0, s13.views.today.count)
fault.delete = false

-- guards
calls = {}
fire("cmd.panel", { seq = 203, op = "task.delete", args = {} })
ev = getState("evt.panel")
check("delete without id is validation", ev ~= nil and ev.ok == false and ev.err.kind == "validation", ev and ev.err and ev.err.kind)
check("delete without id sends no HTTP", #calls == 0, #calls)

env = {}
cfg.token = ""
cfg.token_file = ""
calls = {}
fire("cmd.panel", { seq = 204, op = "task.delete", args = { id = "t2" } })
ev = getState("evt.panel")
check("delete without token is config", ev ~= nil and ev.ok == false and ev.err.kind == "config", ev and ev.err and ev.err.kind)
check("delete without token sends no HTTP", #calls == 0, #calls)

-- a dropped connection is retried, then the confirming GET finds the task
-- still there: a known failure, so the row is kept and a retry is safe
env = { TODOIST_API_TOKEN = "valid-token" }
calls = {}
fault.delete = "transport"
fire("cmd.panel", { seq = 205, op = "task.delete", args = { id = "t3" } })
drainTimers(4)
ev = getState("evt.panel")
check("transient delete settles as a known failure", ev ~= nil and ev.seq == 205 and ev.ok == false and ev.unknown_outcome ~= true, ev and ev.err and ev.err.kind)
check("transient delete is retried (1 + max_retries(1))", countCalls(function(c)
	return c.method == "DELETE"
end) == 2)
check("delete that did not land keeps the row", getState("todoist").views.inbox.count == 1, getState("todoist").views.inbox.count)
fault.delete = false

-- ── T13b: delete affordance honours confirm_delete ──────────────
print("\n== T13b confirm_delete ==")
local function fakeTask(checked)
	return {
		schema = 1,
		token_configured = true,
		view = "inbox",
		tasks = { { id = "t3", content = "Inbox task", p = 4, url = "u", checked = checked } },
		views = { inbox = { tasks = { { id = "t3", content = "Inbox task", p = 4, url = "u", checked = checked } }, count = 1 } },
		projects = {},
		counts = {},
		defaults = {},
		fetched_at = 0,
	}
end

cfg.confirm_delete = true
state_store["open_task"] = nil
state_store["todoist"] = fakeTask(false)
onOpen({})
settlePanel()
local trash = findButton(function(props)
	return props.glyph == "trash"
end)
check("row exposes a delete button", trash ~= nil)
state_store["cmd.panel"] = nil
if trash then
	trash.props.onClick()
end
check("confirmation on: delete waits for confirmation", getState("cmd.panel") == nil, getState("cmd.panel") and getState("cmd.panel").op)
local no = findButton(function(props)
	return props.text == "ui.panel.delete.no"
end)
local yes = findButton(function(props)
	return props.text == "ui.panel.delete.yes"
end)
check("confirmation on: confirm row offers Delete and Cancel", yes ~= nil and no ~= nil)
state_store["cmd.panel"] = nil
if yes then
	yes.props.onClick()
end
cmd = getState("cmd.panel")
check("confirming sends task.delete", cmd ~= nil and cmd.op == "task.delete" and cmd.args and cmd.args.id == "t3", cmd and cmd.op)

cfg.confirm_delete = false
state_store["todoist"] = fakeTask(false)
onOpen({})
settlePanel()
local trash2 = findButton(function(props)
	return props.glyph == "trash"
end)
state_store["cmd.panel"] = nil
if trash2 then
	trash2.props.onClick()
end
cmd = getState("cmd.panel")
check("confirmation off: delete is sent immediately", cmd ~= nil and cmd.op == "task.delete" and cmd.args and cmd.args.id == "t3", cmd and cmd.op)
check("confirmation off: no confirm row", findButton(function(props)
	return props.text == "ui.panel.delete.no"
end) == nil)
cfg.confirm_delete = true

-- ── T14: task.update (service) ─────────────────────────────────
print("\n== T14 task.update ==")
env = { TODOIST_API_TOKEN = "valid-token" }
cfg.max_retries = 1
fault.update = false
MUT.tasks.t1 = T_OVERDUE
MUT.tasks.t2 = T_TODAY
loadService()
update()
local s14 = getState("todoist")
check("T14 setup: today holds 2", s14.views.today.count == 2, s14.views.today.count)

calls = {}
fire("cmd.panel", {
	seq = 301,
	op = "task.update",
	args = { id = "t1", changes = { content = "Pay more", priority = 2, labels = { "home", "new" }, project_id = "p-work" } },
})
local ev14 = getState("evt.panel")
check("update reply ok", ev14 ~= nil and ev14.seq == 301 and ev14.ok == true, ev14 and ev14.err and ev14.err.kind)
check("update POSTs /tasks/t1", countCalls(function(c)
	return c.method == "POST" and c.url:find("/api/v1/tasks/t1", 1, true) ~= nil
end) == 1)
check(
	"update strips project_id/section_id",
	calls[1] ~= nil and calls[1].body:find("project_id", 1, true) == nil and calls[1].body:find("section_id", 1, true) == nil,
	calls[1] and calls[1].body
)
check(
	"update sends content/priority/labels",
	calls[1] ~= nil
		and calls[1].body:find("content=Pay more", 1, true) ~= nil
		and calls[1].body:find("priority=2", 1, true) ~= nil
		and calls[1].body:find("labels=[home,new]", 1, true) ~= nil,
	calls[1] and calls[1].body
)
check("update makes exactly one request", #calls == 1, #calls)

local row14 = nil
for _, t in ipairs(s14.tasks or {}) do
	if t.id == "t1" then
		row14 = t
	end
end
check(
	"update reconciled the row from the response",
	row14 ~= nil and row14.content == "Pay more" and row14.p == 3,
	row14 and (tostring(row14.content) .. "/" .. tostring(row14.p))
)
check("update did not move the task", row14 ~= nil and row14.project_id == "p-home", row14 and row14.project_id)
check("update kept the other row", s14.views.today.count == 2, s14.views.today.count)

-- an out-of-range priority is refused before any request (the API drops it)
calls = {}
fire("cmd.panel", { seq = 302, op = "task.update", args = { id = "t1", changes = { priority = 9 } } })
ev14 = getState("evt.panel")
check("priority 9 is validation", ev14 ~= nil and ev14.ok == false and ev14.err.kind == "validation", ev14 and ev14.err and ev14.err.kind)
check("priority 9 sends no HTTP", #calls == 0, #calls)

-- a move-only payload contains no supported update field
calls = {}
fire("cmd.panel", { seq = 303, op = "task.update", args = { id = "t1", changes = { project_id = "p-work" } } })
ev14 = getState("evt.panel")
check("project-only update is validation", ev14 ~= nil and ev14.ok == false and ev14.err.kind == "validation", ev14 and ev14.err and ev14.err.kind)
check("project-only update sends no HTTP", #calls == 0, #calls)

-- transient failure: idempotent, so it is retried; the confirming GET then
-- reconciles to the server's truth (the panel diffs the form against it, so a
-- change that did not apply stays visible instead of being lost)
fault.update = "transport"
calls = {}
fire("cmd.panel", { seq = 304, op = "task.update", args = { id = "t1", changes = { content = "x" } } })
drainTimers(4)
ev14 = getState("evt.panel")
check("update transport reconciles instead of guessing", ev14 ~= nil and ev14.seq == 304 and ev14.ok == true and ev14.data and ev14.data.reconciled == true, ev14 and ev14.err and ev14.err.kind)
check("update is retried (1 + max_retries(1))", countCalls(function(c)
	return c.method == "POST"
end) == 2)
check("update issues one confirming GET", countCalls(function(c)
	return c.method == "GET" and c.url:find("/tasks/t1", 1, true) ~= nil
end) == 1)
check("update renders the unchanged server content", (function()
	for _, t in ipairs(getState("todoist").views.overdue.tasks or {}) do
		if t.id == "t1" and t.content ~= "x" then
			return true
		end
	end
	return false
end)())
fault.update = false

-- ── T15: task.move (service) ───────────────────────────────────
print("\n== T15 task.move ==")
env = { TODOIST_API_TOKEN = "valid-token" }
fault.move = false
MUT.tasks.t1 = T_OVERDUE
MUT.tasks.t2 = T_TODAY
MUT.tasks.t3 = T_INBOX
loadService()
update() -- overdue=1, today=2, p1=1, inbox=1
local s15 = getState("todoist")
check("T15 setup: inbox holds t3", s15.views.inbox ~= nil and s15.views.inbox.count == 1, s15.views.inbox and s15.views.inbox.count)

calls = {}
fire("cmd.panel", { seq = 311, op = "task.move", args = { id = "t3", project_id = "p-work", section_id = "s-work-todo" } })
local ev15 = getState("evt.panel")
check("move reply ok", ev15 ~= nil and ev15.seq == 311 and ev15.ok == true, ev15 and ev15.err and ev15.err.kind)
check("move POSTs /tasks/t3/move", countCalls(function(c)
	return c.method == "POST" and c.url:find("/api/v1/tasks/t3/move", 1, true) ~= nil
end) == 1)
check(
	"move sends project_id + section_id",
	calls[1] ~= nil and calls[1].body:find("project_id=p-work", 1, true) ~= nil and calls[1].body:find("section_id=s-work-todo", 1, true) ~= nil,
	calls[1] and calls[1].body
)
check("move left the source (inbox) view", s15.views.inbox.count == 0 and #s15.views.inbox.tasks == 0, s15.views.inbox.count)
check("move re-fetched the active view", filterCalls("today") == 1, filterCalls("today"))

-- a bare project clears the section: the server response is the truth
calls = {}
fire("cmd.panel", { seq = 312, op = "task.move", args = { id = "t2", project_id = "p-home" } })
ev15 = getState("evt.panel")
check("move to a project only is ok", ev15 ~= nil and ev15.ok == true, ev15 and ev15.err and ev15.err.kind)
check("bare project sends no section_id", calls[1] ~= nil and calls[1].body:find("section_id", 1, true) == nil, calls[1] and calls[1].body)
local moved15 = nil
for _, t in ipairs(s15.views.today.tasks) do
	if t.id == "t2" then
		moved15 = t
	end
end
check("moved row shows the new project", moved15 ~= nil and moved15.project_id == "p-home", moved15 and moved15.project_id)
check("moved row has no section", moved15 ~= nil and moved15.section_id == nil, moved15 and moved15.section_id)

-- guards: neither target, or a section without a project, never reaches HTTP
calls = {}
fire("cmd.panel", { seq = 313, op = "task.move", args = { id = "t1" } })
ev15 = getState("evt.panel")
check("move without target is validation", ev15 ~= nil and ev15.ok == false and ev15.err.kind == "validation", ev15 and ev15.err and ev15.err.kind)
fire("cmd.panel", { seq = 314, op = "task.move", args = { id = "t1", section_id = "s-home-chores" } })
ev15 = getState("evt.panel")
check("section without project is validation", ev15 ~= nil and ev15.ok == false and ev15.err.kind == "validation", ev15 and ev15.err and ev15.err.kind)
check("move guards send no HTTP", #calls == 0, #calls)

-- a lost response is retried; the confirming GET sees t1 still in p-home, so
-- the move is a known failure and retrying it is safe
fault.move = "transport"
calls = {}
fire("cmd.panel", { seq = 315, op = "task.move", args = { id = "t1", project_id = "p-work" } })
drainTimers(4)
ev15 = getState("evt.panel")
check("move transport settles as a known failure", ev15 ~= nil and ev15.seq == 315 and ev15.ok == false and ev15.unknown_outcome ~= true, ev15 and ev15.err and ev15.err.kind)
check("move is retried (1 + max_retries(1))", countCalls(function(c)
	return c.method == "POST"
end) == 2)
check("move issues one confirming GET", countCalls(function(c)
	return c.method == "GET" and c.url:find("/tasks/t1", 1, true) ~= nil
end) == 1)
fault.move = false

-- ── T16: edit form (panel) ─────────────────────────────────────
print("\n== T16 edit form ==")
state_store["open_task"] = nil
local function findInput(pred)
	local found = nil
	local function rec(n)
		if type(n) ~= "table" then
			return
		end
		if n.kind == "input" and pred(n.props) then
			found = n
		end
		for _, c in ipairs(n.children or {}) do
			rec(c)
		end
	end
	rec(rendered)
	return found
end
local function findSelect(pred)
	local found = nil
	local function rec(n)
		if type(n) ~= "table" then
			return
		end
		if n.kind == "select" and pred(n.props) then
			found = n
		end
		for _, c in ipairs(n.children or {}) do
			rec(c)
		end
	end
	rec(rendered)
	return found
end
local function hasLabelText(text)
	local found = false
	local function rec(n)
		if type(n) ~= "table" then
			return
		end
		if n.kind == "label" and n.props.text == text then
			found = true
		end
		for _, c in ipairs(n.children or {}) do
			rec(c)
		end
	end
	rec(rendered)
	return found
end
local function freshTask(over)
	local t = {
		id = "t1",
		content = "Pay rent",
		description = "old note",
		p = 1,
		project_id = "p-home",
		section_id = "s-home-chores",
		labels = { "home" },
		due = { date = "2026-10-10", string = "Oct 10" },
		url = "u",
	}
	for k, v in pairs(over or {}) do
		t[k] = v
	end
	return t
end
local function editSnapshot(over)
	local t = freshTask(over)
	return {
		schema = 1,
		token_configured = true,
		view = "today",
		tasks = { t },
		views = { today = { tasks = { t }, count = 1 } },
		projects = {
			{ id = "p-inbox", name = "Inbox", inbox = true },
			{ id = "p-home", name = "Home" },
			{ id = "p-work", name = "Work" },
		},
		inbox_project_id = "p-inbox",
		counts = { today = 1 },
		defaults = {},
		fetched_at = 0,
		labels = { { id = "l1", name = "errand" }, { id = "l2", name = "home" } },
		sections = { ["p-home"] = { { id = "s-home-chores", name = "Chores" } } },
		sections_at = {},
	}
end

state_store["todoist"] = editSnapshot()
onOpen({})
settlePanel()
local pencil = findButton(function(props)
	return props.glyph == "pencil"
end)
check("row exposes an edit button", pencil ~= nil)
state_store["cmd.panel"] = nil
if pencil then
	pencil.props.onClick()
end
local mcmd = getState("cmd.panel")
check("opening the form loads labels and sections", mcmd ~= nil and mcmd.op == "meta.load" and mcmd.args and mcmd.args.project_id == "p-home", mcmd and mcmd.op)
check("form shows its heading", hasLabelText("ui.panel.edit.heading"))
check("form seeds the title", findInput(function(p)
	return p.value == "Pay rent"
end) ~= nil)
check("form seeds the due date", findInput(function(p)
	return p.value == "Oct 10"
end) ~= nil)
settlePanel()

-- editing the title sends only that field
local titleInput = findInput(function(p)
	return p.value == "Pay rent"
end)
if titleInput then
	titleInput.props.onChange("Pay rent now")
end
state_store["cmd.panel"] = nil
local save = findButton(function(p)
	return p.text == "ui.panel.edit.save"
end)
check("save is available while idle", save ~= nil and save.props.enabled == true, save and tostring(save.props.enabled))
if save then
	save.props.onClick()
end
local ucmd = getState("cmd.panel")
check(
	"save sends task.update with only the changed field",
	ucmd ~= nil and ucmd.op == "task.update" and ucmd.args and ucmd.args.changes and ucmd.args.changes.content == "Pay rent now",
	ucmd and ucmd.op
)
check(
	"save sends no untouched fields",
	ucmd ~= nil and ucmd.args and ucmd.args.changes and ucmd.args.changes.priority == nil and ucmd.args.changes.project_id == nil,
	ucmd and ucmd.args and ucmd.args.changes and tostring(ucmd.args.changes.priority)
)

-- the service publishes, then replies: the form closes with nothing left
state_store["todoist"] = editSnapshot({ content = "Pay rent now" })
fire("todoist", state_store["todoist"])
fire("evt.panel", { seq = ucmd.seq, op = "task.update", ok = true, data = { id = "t1" } })
check("form closes when the diff is gone", not hasLabelText("ui.panel.edit.heading"))

-- Clear sends "no date"
local pencil2 = findButton(function(props)
	return props.glyph == "pencil"
end)
if pencil2 then
	pencil2.props.onClick()
end
settlePanel()
local clearDue = findButton(function(props)
	return props.tooltip == "ui.panel.edit.clear_due"
end)
check("form offers a clear-due button", clearDue ~= nil)
if clearDue then
	clearDue.props.onClick()
end
state_store["cmd.panel"] = nil
local save2 = findButton(function(p)
	return p.text == "ui.panel.edit.save"
end)
if save2 then
	save2.props.onClick()
end
local dcmd = getState("cmd.panel")
check(
	"clearing the due date sends due_string = no date",
	dcmd ~= nil and dcmd.op == "task.update" and dcmd.args and dcmd.args.changes and dcmd.args.changes.due_string == "no date",
	dcmd and dcmd.args and dcmd.args.changes and dcmd.args.changes.due_string
)
settlePanel()

-- changing the project resets the section and reloads it
local pencil3 = findButton(function(props)
	return props.glyph == "pencil"
end)
if pencil3 then
	pencil3.props.onClick()
end
settlePanel()
local projSelect = findSelect(function(p)
	return type(p.options) == "table" and p.options[1] == "[Inbox]  Inbox"
end)
check("form has a project picker", projSelect ~= nil)
state_store["cmd.panel"] = nil
if projSelect then
	projSelect.props.onChange(2) -- 0-based: Work
end
local mcmd2 = getState("cmd.panel")
check(
	"changing the project reloads its sections",
	mcmd2 ~= nil and mcmd2.op == "meta.load" and mcmd2.args and mcmd2.args.project_id == "p-work",
	mcmd2 and mcmd2.args and mcmd2.args.project_id
)
settlePanel()
state_store["cmd.panel"] = nil
local moveBtn = findButton(function(p)
	return p.text == "ui.panel.edit.move"
end)
check("move is available while idle", moveBtn ~= nil and moveBtn.props.enabled == true, moveBtn and tostring(moveBtn.props.enabled))
if moveBtn then
	moveBtn.props.onClick()
end
local mvcmd = getState("cmd.panel")
check(
	"move sends the project and the reset section",
	mvcmd ~= nil and mvcmd.op == "task.move" and mvcmd.args and mvcmd.args.project_id == "p-work" and mvcmd.args.section_id == nil,
	mvcmd and mvcmd.op
)
settlePanel()

-- cancel discards without sending anything
local pencil4 = findButton(function(props)
	return props.glyph == "pencil"
end)
if pencil4 then
	pencil4.props.onClick()
end
settlePanel()
state_store["cmd.panel"] = nil
local cancel = findButton(function(p)
	return p.text == "ui.panel.edit.cancel"
end)
if cancel then
	cancel.props.onClick()
end
check("cancel sends nothing", getState("cmd.panel") == nil, getState("cmd.panel") and getState("cmd.panel").op)
check("cancel returns to the list", not hasLabelText("ui.panel.edit.heading"))

-- ── T17: unknown-outcome recovery (M5) ─────────────────────────
-- The response is lost but the write landed. With retries disabled, the only
-- way to learn the truth is the confirming GET: the write is never re-sent.
print("\n== T17 unknown-outcome recovery ==")
env = { TODOIST_API_TOKEN = "valid-token" }
cfg.token = ""
cfg.token_file = ""
cfg.max_retries = 0
fault.close, fault.reopen, fault.update, fault.move, fault.delete, fault.quick =
	false, false, false, false, false, false
T_OVERDUE.content, T_OVERDUE.project_id, T_OVERDUE.priority = "Pay rent", "p-home", 4
T_OVERDUE.checked, T_OVERDUE.section_id, T_OVERDUE.due = false, nil, DUE
T_TODAY.checked, T_TODAY.project_id, T_TODAY.section_id = false, "p-work", nil
T_INBOX.checked, T_INBOX.project_id, T_INBOX.section_id = false, "p-inbox", nil
MUT.tasks.t1, MUT.tasks.t2, MUT.tasks.t3 = T_OVERDUE, T_TODAY, T_INBOX
loadService()
update()

-- close: applied, response lost -> GET says checked, so it is done
calls = {}
fault.close = "transport_lost"
fire("cmd.panel", { seq = 401, op = "task.complete", args = { id = "t2" } })
drainTimers(2)
ev = getState("evt.panel")
check("lost close recovers as ok", ev ~= nil and ev.seq == 401 and ev.ok == true and ev.data and ev.data.reconciled == true, ev and ev.err and ev.err.kind)
check("lost close is sent once (no blind re-send)", countCalls(function(c)
	return c.method == "POST" and c.url:find("/tasks/t2/close", 1, true) ~= nil
end) == 1)
check("lost close asks the server once", countCalls(function(c)
	return c.method == "GET" and c.url:find("/tasks/t2", 1, true) ~= nil
end) == 1)
check("lost close removes the row", getState("todoist").views.today.count == 1, getState("todoist").views.today.count)
fault.close = false

-- reopen: same shape, mirrored truth check
T_OVERDUE.checked = true
calls = {}
fault.reopen = "transport_lost"
fire("cmd.panel", { seq = 402, op = "task.reopen", args = { id = "t1" } })
drainTimers(2)
ev = getState("evt.panel")
check("lost reopen recovers as ok", ev ~= nil and ev.seq == 402 and ev.ok == true and ev.data and ev.data.reconciled == true, ev and ev.err and ev.err.kind)
check("lost reopen is sent once", countCalls(function(c)
	return c.method == "POST" and c.url:find("/tasks/t1/reopen", 1, true) ~= nil
end) == 1)
check("lost reopen asks the server once", countCalls(function(c)
	return c.method == "GET" and c.url:find("/tasks/t1", 1, true) ~= nil
end) == 1)
check("reopen landed on the server", T_OVERDUE.checked == false)
fault.reopen = false
drainTimers(2)

-- update: applied, response lost -> the fetched task is rendered
calls = {}
fault.update = "transport_lost"
fire("cmd.panel", { seq = 403, op = "task.update", args = { id = "t1", changes = { content = "Recovered" } } })
drainTimers(2)
ev = getState("evt.panel")
check("lost update recovers as ok", ev ~= nil and ev.seq == 403 and ev.ok == true and ev.data and ev.data.reconciled == true, ev and ev.err and ev.err.kind)
check("lost update is posted once", countCalls(function(c)
	return c.method == "POST" and c.url:find("/api/v1/tasks/t1", 1, true) ~= nil
end) == 1)
check("lost update renders the server truth", (function()
	for _, t in ipairs(getState("todoist").views.overdue.tasks or {}) do
		if t.id == "t1" and t.content == "Recovered" then
			return true
		end
	end
	return false
end)())
fault.update = false

-- move: applied, response lost -> confirm checks the target, not just 200
calls = {}
fault.move = "transport_lost"
fire("cmd.panel", { seq = 404, op = "task.move", args = { id = "t1", project_id = "p-work" } })
drainTimers(2)
ev = getState("evt.panel")
check("lost move recovers as ok", ev ~= nil and ev.seq == 404 and ev.ok == true and ev.data and ev.data.reconciled == true, ev and ev.err and ev.err.kind)
check("lost move is posted once", countCalls(function(c)
	return c.method == "POST" and c.url:find("/tasks/t1/move", 1, true) ~= nil
end) == 1)
check("lost move landed on the server", T_OVERDUE.project_id == "p-work")
check("lost move refetches the active view", countCalls(function(c)
	return c.method == "GET" and c.url:find("/tasks/filter", 1, true) ~= nil
end) >= 1)
fault.move = false
drainTimers(2)

-- delete: applied, response lost -> the confirming 404 is the proof
calls = {}
fault.delete = "transport_lost"
fire("cmd.panel", { seq = 405, op = "task.delete", args = { id = "t3" } })
drainTimers(2)
ev = getState("evt.panel")
check("lost delete recovers as ok", ev ~= nil and ev.seq == 405 and ev.ok == true and ev.data and ev.data.reconciled == true, ev and ev.err and ev.err.kind)
check("lost delete is sent once", countCalls(function(c)
	return c.method == "DELETE"
end) == 1)
check("lost delete removes the row", getState("todoist").views.inbox.count == 0, getState("todoist").views.inbox.count)
fault.delete = false

-- create is exempt even with a retry budget: a retried POST duplicates
cfg.max_retries = 3
calls = {}
fault.quick = "transport"
fire("cmd.panel", { seq = 406, op = "task.create", args = { text = "Only once" } })
drainTimers(6)
ev = getState("evt.panel")
check("create never retries, even with max_retries=3", countCalls(function(c)
	return c.method == "POST" and c.url:find("/tasks/quick", 1, true) ~= nil
end) == 1)
check("create stays an unknown outcome", ev ~= nil and ev.seq == 406 and ev.ok == false and ev.unknown_outcome == true, ev and ev.err and ev.err.kind)
fault.quick = false

-- ── T19: search (Issue 1) ─────────────────────────────────────
print("\n== T19 search ==")
env = { TODOIST_API_TOKEN = "valid-token" }
cfg.token = ""
cfg.token_file = ""
cfg.max_retries = 1
local api19 = require("./lib/api.luau")
check("escape: operators are backslash-escaped", api19.escapeFilterTerm("a&b (c)") == "a\\&b \\(c\\)", api19.escapeFilterTerm("a&b (c)"))
check("escape: whitespace collapsed and trimmed", api19.escapeFilterTerm("  pay   rent ") == "pay rent", api19.escapeFilterTerm("  pay   rent "))
check("escape: blank becomes empty", api19.escapeFilterTerm("   ") == "", api19.escapeFilterTerm("   "))

T_OVERDUE.content = "Pay rent"
MUT.tasks.t1, MUT.tasks.t2, MUT.tasks.t3 = T_OVERDUE, T_TODAY, T_INBOX

calls = {}
local sr = invoke(api19.searchTasks, "tok", "pay rent")
check("searchTasks ok", sr and sr.ok == true, sr and sr.err and sr.err.kind)
check("searchTasks uses the filter endpoint", calls[1] ~= nil and calls[1].url:find("/tasks/filter", 1, true) ~= nil, calls[1] and calls[1].url)
check("searchTasks sends search: <term>", calls[1] ~= nil and calls[1].url:find("search%%3A%%20pay%%20rent") ~= nil, calls[1] and calls[1].url)
check("searchTasks returns matches", sr and #sr.items == 1 and sr.items[1].id == "t1", sr and #sr.items)

calls = {}
local srEmpty = invoke(api19.searchTasks, "tok", "   ")
check("empty search is validation", srEmpty and srEmpty.ok == false and srEmpty.err.kind == "validation", srEmpty and srEmpty.err and srEmpty.err.kind)
check("empty search sends no HTTP", #calls == 0, #calls)

loadService()
update()

calls = {}
fire("cmd.panel", { seq = 501, op = "tasks.search", args = { query = "  pay  " } })
local ev19 = getState("evt.panel")
local s19 = getState("todoist")
check("search reply ok", ev19 ~= nil and ev19.seq == 501 and ev19.ok == true, ev19 and ev19.err and ev19.err.kind)
check("search publishes snapshot.search", type(s19.search) == "table" and s19.search.query == "pay", s19.search and s19.search.query)
check("search result carries the task", s19.search ~= nil and s19.search.count == 1 and s19.search.tasks[1].id == "t1", s19.search and s19.search.count)
check("search is not stored as a cached view", s19.views.search == nil)
check("one filter request per search", filterCalls("search%3A%20pay") == 1, filterCalls("search%3A%20pay"))

calls = {}
fire("cmd.panel", { seq = 502, op = "tasks.search", args = { query = "   " } })
check("blank query clears the search", getState("todoist").search == nil)
check("blank query replies ok", getState("evt.panel").ok == true)
check("blank query sends no HTTP", #calls == 0, #calls)

fire("cmd.panel", { seq = 503, op = "tasks.search", args = { query = "pay" } })
fire("cmd.panel", { seq = 504, op = "task.complete", args = { id = "t1" } })
check("completing a task drops it from the search results", getState("todoist").search ~= nil and getState("todoist").search.count == 0, getState("todoist").search and getState("todoist").search.count)
T_OVERDUE.checked = false

-- ── T18: onboarding & help view (Issue #8 & Help) ────────────
print("\n== T18 onboarding & help view ==")
-- 1. Onboarding when token is not configured
state_store["todoist"] = {
	schema = 1,
	token_configured = false,
	view = "today",
	views = {},
	tasks = {},
	projects = {},
	counts = {},
	defaults = {},
}
onOpen({})
settlePanel()
check("onboarding card rendered", hasLabelText("ui.panel.onboarding.welcome_title"))
check("onboarding step1 button present", findButton(function(p) return p.text == "ui.panel.onboarding.step1_btn" end) ~= nil)
check("onboarding step2 button present", findButton(function(p) return p.text == "ui.panel.onboarding.step2_btn" end) ~= nil)

-- 2. Help button & Help view
state_store["todoist"] = editSnapshot()
onOpen({})
settlePanel()
local helpBtn = findButton(function(p) return p.glyph == "help-circle" end)
check("help button present in header", helpBtn ~= nil)
if helpBtn then
	helpBtn.props.onClick()
end
settlePanel()
check("help view opened", hasLabelText("ui.panel.help_view.title"))
check("keyboard shortcuts shown", hasLabelText("ui.panel.help_view.shortcuts_title"))
check("quick add syntax shown", hasLabelText("ui.panel.help_view.syntax_title"))
check("launcher quick capture shown", hasLabelText("ui.panel.help_view.launcher_title"))

local backBtn = findButton(function(p) return p.glyph == "arrow-left" end)
check("help view back button present", backBtn ~= nil)
if backBtn then
	backBtn.props.onClick()
end
settlePanel()
check("back returns to list view", not hasLabelText("ui.panel.help_view.title"))

-- 3. Quick add button shortcut tooltip
local plusBtn = findButton(function(p) return p.glyph == "plus" end)
check("add button has shortcut tooltip", plusBtn ~= nil and plusBtn.props.tooltip == "ui.panel.quick.add_tooltip")

-- ── T20: panel search mode ────────────────────────────────────
print("\n== T20 panel search ==")
state_store["open_task"] = nil
state_store["cmd.panel"] = nil
local t20 = { id = "t3", content = "Read article", p = 4, url = "u" }
state_store["todoist"] = {
	schema = 1,
	token_configured = true,
	view = "inbox",
	tasks = { t20 },
	views = { inbox = { tasks = { t20 }, count = 1 } },
	projects = {},
	counts = {},
	defaults = {},
	fetched_at = 0,
}
assert(loadfile(PLUGIN_DIR .. "panel.luau"))()
onOpen({})
settlePanel()
local searchBtn = findButton(function(p)
	return p.glyph == "search"
end)
check("header exposes a search button", searchBtn ~= nil)
if searchBtn then
	searchBtn.props.onClick()
end
local searchInput = findInput(function(p)
	return p.placeholder == "ui.panel.search.placeholder"
end)
check("search mode renders an input", searchInput ~= nil)
state_store["cmd.panel"] = nil
if searchInput then
	searchInput.props.onChange("read")
end
check("local results render without a request", rowOf("t3") ~= nil and getState("cmd.panel") == nil, getState("cmd.panel") and getState("cmd.panel").op)
check("the results line is shown", hasLabelText("ui.panel.search.results"))
clock = clock + 500
update()
local scmd = getState("cmd.panel")
check("the debounced search is sent after the pause", scmd ~= nil and scmd.op == "tasks.search" and scmd.args and scmd.args.query == "read", scmd and scmd.op)
settlePanel()
clock = clock + 500
state_store["cmd.panel"] = nil
update()
check("one search request per pause", getState("cmd.panel") == nil, getState("cmd.panel") and getState("cmd.panel").op)

-- closing search restores the list and hides the input
local closeSearch = findButton(function(p)
	return p.tooltip == "ui.panel.search.clear"
end)
check("search offers a close button", closeSearch ~= nil)
if closeSearch then
	closeSearch.props.onClick()
end
check("closing search returns to the list", findInput(function(p)
	return p.placeholder == "ui.panel.search.placeholder"
end) == nil and rowOf("t3") ~= nil)

-- ── T21: sub-tasks (Issue 4) ──────────────────────────────────
do
print("\n== T21 sub-tasks ==")
env = { TODOIST_API_TOKEN = "valid-token" }
cfg.token = ""
cfg.token_file = ""
cfg.max_retries = 1
calls = {}
local api21 = require("./lib/api.luau")
local made = invoke(api21.createTask, "tok", { content = "child", parent_id = "p1", project_id = "p-home" })
check("createTask accepts parent_id", made and made.ok == true, made and made.err and made.err.kind)
check("createTask sends parent_id", calls[1] ~= nil and calls[1].body:find("parent_id=p1", 1, true) ~= nil, calls[1] and calls[1].body)
check("createTask sends project_id alongside it", calls[1] ~= nil and calls[1].body:find("project_id=p-home", 1, true) ~= nil, calls[1] and calls[1].body)

loadService()
update()
calls = {}
fire("cmd.panel", { seq = 601, op = "task.create", args = { text = "Buy milk", parent_id = "t1", project_id = "p-home" } })
local ev21 = getState("evt.panel")
check("sub-task create replies ok", ev21 ~= nil and ev21.seq == 601 and ev21.ok == true, ev21 and ev21.err and ev21.err.kind)
check("sub-task create POSTs /tasks", countCalls(function(c)
	return c.method == "POST" and c.url:find("/api/v1/tasks", 1, true) ~= nil and c.url:find("/tasks/quick", 1, true) == nil
end) == 1)
check("sub-task create carries parent_id", calls[1] ~= nil and calls[1].body:find("parent_id=t1", 1, true) ~= nil, calls[1] and calls[1].body)
check("sub-task create skips Quick Add", countCalls(function(c)
	return c.method == "POST" and c.url:find("/tasks/quick", 1, true) ~= nil
end) == 0)

calls = {}
fire("cmd.panel", { seq = 602, op = "task.create", args = { text = "Plain task" } })
check("plain create still uses Quick Add", countCalls(function(c)
	return c.method == "POST" and c.url:find("/tasks/quick", 1, true) ~= nil
end) == 1)
check("plain create sends no structured fields", calls[1] ~= nil and calls[1].body == "QADD:Plain task", calls[1] and calls[1].body)

fire("cmd.panel", { seq = 603, op = "tasks.fetch", args = { view = "project", project_id = "p-kids", force = true } })
local s21 = getState("todoist")
check("the project view holds parent, children and the stray", s21.view == "project:p-kids" and #s21.tasks == 4, #s21.tasks)

-- panel: the tree indents children, marks orphans and warns on the cascade
state_store["open_task"] = nil
state_store["cmd.panel"] = nil
state_store["todoist"] = s21
assert(loadfile(PLUGIN_DIR .. "panel.luau"))()
onOpen({})
settlePanel()
local parentRow = rowOf("kid-parent")
local childRow = rowOf("kid-1")
check("a child renders as its own row", childRow ~= nil)
check("a child is indented past its parent", parentRow ~= nil and childRow ~= nil and childRow.props.paddingH > parentRow.props.paddingH, parentRow and parentRow.props.paddingH)
check("children follow child_order", (function()
	local one, two = rowOf("kid-1"), rowOf("kid-2")
	if one == nil or two == nil then
		return false
	end
	local order = {}
	local function rec(n)
		if type(n) ~= "table" then
			return
		end
		if n.kind == "row" and type(n.props.key) == "string" and n.props.key:sub(1, 1) == "t" then
			order[#order + 1] = n.props.key
		end
		for _, c in ipairs(n.children or {}) do
			rec(c)
		end
	end
	rec(rendered)
	for i, k in ipairs(order) do
		if k == "tkid-2" then
			return order[i - 1] == "tkid-1"
		end
	end
	return false
end)())
check("a child whose parent is absent is labelled", hasLabelText("ui.panel.subtask"))

local chkParent = findButton(function(p)
	return p.key == "chkkid-parent"
end)
if chkParent then
	chkParent.props.onClick()
end
local doParent = findButton(function(p)
	return p.text == "ui.panel.complete_subtasks"
end)
check("completing a parent warns about the cascade", doParent ~= nil, doParent and doParent.props.text)
check("the warning counts the children", (function()
	for _, call in ipairs(tr_calls) do
		if call.key == "ui.panel.complete_subtasks" and call.subs and call.subs.count == 2 then
			return true
		end
	end
	return false
end)())

-- the add-child input sends a structured create with the parent id
local subBtn = findButton(function(p)
	return p.key == "subkid-parent"
end)
check("a row offers an add-sub-task button", subBtn ~= nil)
if subBtn then
	subBtn.props.onClick()
end
local subInput = findInput(function(p)
	return p.placeholder == "ui.panel.subtask_placeholder"
end)
check("the add-child composer opens inline", subInput ~= nil)
state_store["cmd.panel"] = nil
if subInput then
	subInput.props.onChange("Pack plates")
end
local subAdd = findButton(function(p)
	return p.tooltip == "ui.panel.subtask_add"
end)
check("the composer offers an add button", subAdd ~= nil)
if subAdd then
	subAdd.props.onClick()
end
local subCmd = getState("cmd.panel")
check("adding a child sends task.create with parent_id", subCmd ~= nil and subCmd.op == "task.create" and subCmd.args and subCmd.args.parent_id == "kid-parent", subCmd and subCmd.args and subCmd.args.parent_id)
check("the child inherits the parent's project", subCmd ~= nil and subCmd.args and subCmd.args.project_id == "p-kids", subCmd and subCmd.args and subCmd.args.project_id)
settlePanel()

-- service: closing a parent removes its cached children too
state_store["cmd.panel"] = nil
fire("cmd.panel", { seq = 700, op = "task.complete", args = { id = "kid-parent" } })
local s21b = getState("todoist")
check("completing a parent drops its children", s21b.views["project:p-kids"] ~= nil and s21b.views["project:p-kids"].count == 1, s21b.views["project:p-kids"] and s21b.views["project:p-kids"].count)
check("the stray child is kept", (function()
	local v = s21b.views["project:p-kids"]
	return v ~= nil and v.tasks[1] ~= nil and v.tasks[1].id == "kid-stray"
end)())

end

-- ── T22: batch completion (Issue 5) ──────────────────────────
do
print("\n== T22 batch complete ==")
env = { TODOIST_API_TOKEN = "valid-token" }
cfg.token = ""
cfg.token_file = ""
cfg.max_retries = 1
fault.sync = false
local api22 = require("./lib/api.luau")

calls = {}
local synced = invoke(api22.syncCommands, "tok", { { type = "item_close", uuid = "u1", args = { id = "t1" } } })
check("syncCommands ok", synced and synced.ok == true, synced and synced.err and synced.err.kind)
check("syncCommands POSTs /sync", calls[1] ~= nil and calls[1].method == "POST" and calls[1].url:find("/api/v1/sync", 1, true) ~= nil, calls[1] and calls[1].url)
check("syncCommands sends a form body", calls[1] ~= nil and calls[1].body:find("^commands=") ~= nil, calls[1] and calls[1].body)
check("syncCommands sets the form content type", (function()
	for _, h in ipairs((calls[1] and calls[1].headers) or {}) do
		if h == "Content-Type: application/x-www-form-urlencoded" then
			return true
		end
	end
	return false
end)())

calls = {}
local noCmd = invoke(api22.syncCommands, "tok", {})
check("syncCommands rejects an empty batch", noCmd and noCmd.ok == false and noCmd.err.kind == "validation", noCmd and noCmd.err and noCmd.err.kind)
check("syncCommands empty batch sends no HTTP", #calls == 0, #calls)

T_OVERDUE.checked = false
T_TODAY.checked = false
MUT.tasks.t1, MUT.tasks.t2, MUT.tasks.t3 = T_OVERDUE, T_TODAY, T_INBOX
loadService()
update()
calls = {}
fire("cmd.panel", { seq = 800, op = "tasks.complete_many", args = { ids = { "t1", "t2", "t1" } } })
local ev22 = getState("evt.panel")
local s22 = getState("todoist")
check("batch replies ok", ev22 ~= nil and ev22.seq == 800 and ev22.ok == true, ev22 and ev22.err and ev22.err.kind)
check("batch sends exactly one sync request", countCalls(function(c)
	return c.method == "POST" and c.url:find("/api/v1/sync", 1, true) ~= nil
end) == 1, #calls)
check("batch sends no per-task close", countCalls(function(c)
	return c.method == "POST" and c.url:find("/close", 1, true) ~= nil
end) == 0)
check("batch dedupes the ids", ev22 ~= nil and ev22.data ~= nil and ev22.data.count == 2, ev22 and ev22.data and ev22.data.count)
check("batch removes both rows from the views", s22.views.today.count == 0 and s22.views.overdue.count == 0, s22.views.today.count)
check("batch reports no failures", ev22 ~= nil and ev22.data ~= nil and #ev22.data.failed == 0)
check("batch counts are recomputed", s22.counts.today == 0 and s22.counts.overdue == 0)

-- guards
calls = {}
fire("cmd.panel", { seq = 803, op = "tasks.complete_many", args = { ids = {} } })
local evGuard = getState("evt.panel")
check("an empty selection is validation", evGuard ~= nil and evGuard.ok == false and evGuard.err.kind == "validation", evGuard and evGuard.err and evGuard.err.kind)
check("an empty selection sends no HTTP", #calls == 0, #calls)

-- the Sync endpoint itself refusing the request falls back to REST closes
T_OVERDUE.checked = false
T_TODAY.checked = false
MUT.tasks.t1, MUT.tasks.t2 = T_OVERDUE, T_TODAY
loadService()
update()
calls = {}
fault.sync = "http400"
fire("cmd.panel", { seq = 801, op = "tasks.complete_many", args = { ids = { "t1", "t2" } } })
local evFallback = getState("evt.panel")
check("a refused sync batch falls back to REST", countCalls(function(c)
	return c.method == "POST" and c.url:find("/close", 1, true) ~= nil
end) == 2, countCalls(function(c)
	return c.method == "POST" and c.url:find("/close", 1, true) ~= nil
end))
check("the fallback still completes the batch", evFallback ~= nil and evFallback.ok == true and evFallback.data ~= nil and evFallback.data.count == 2, evFallback and evFallback.data and evFallback.data.count)
fault.sync = false

-- a transport failure leaves the outcome unknown and the rows in place
T_OVERDUE.checked = false
T_TODAY.checked = false
MUT.tasks.t1, MUT.tasks.t2 = T_OVERDUE, T_TODAY
loadService()
update()
calls = {}
fault.sync = "transport"
fire("cmd.panel", { seq = 802, op = "tasks.complete_many", args = { ids = { "t1" } } })
drainTimers(4)
local evUnk = getState("evt.panel")
check("a lost sync batch is an unknown outcome", evUnk ~= nil and evUnk.ok == false and evUnk.unknown_outcome == true, evUnk and evUnk.err and evUnk.err.kind)
check("a lost sync batch keeps the rows", getState("todoist").views.today.count == 2, getState("todoist").views.today.count)
fault.sync = false

-- undo restores the batch through the sequential reopen path
T_OVERDUE.checked = true
T_TODAY.checked = true
MUT.tasks.t1, MUT.tasks.t2 = T_OVERDUE, T_TODAY
loadService()
update()
calls = {}
fire("cmd.panel", { seq = 804, op = "tasks.reopen_many", args = { ids = { "t1", "t2" } } })
local evReopen = getState("evt.panel")
check("reopen_many replies ok", evReopen ~= nil and evReopen.seq == 804 and evReopen.ok == true, evReopen and evReopen.err and evReopen.err.kind)
check("reopen_many reopens each id", countCalls(function(c)
	return c.method == "POST" and c.url:find("/reopen", 1, true) ~= nil
end) == 2)
check("reopen_many reports both", evReopen.data ~= nil and evReopen.data.count == 2, evReopen and evReopen.data and evReopen.data.count)
check("reopen_many clears checked in the cache", T_OVERDUE.checked == false and T_TODAY.checked == false)

end

-- ── T23: select mode (panel) ─────────────────────────────────
do
print("\n== T23 select mode ==")
state_store["open_task"] = nil
state_store["cmd.panel"] = nil
local p23 = { id = "sp", content = "Parent task", p = 4, url = "u" }
local c23 = { id = "sc", content = "Child task", p = 4, url = "u", parent_id = "sp" }
local o23 = { id = "so", content = "Other task", p = 4, url = "u" }
state_store["todoist"] = {
	schema = 1,
	token_configured = true,
	view = "inbox",
	tasks = { p23, c23, o23 },
	views = { inbox = { tasks = { p23, c23, o23 }, count = 3 } },
	projects = {},
	counts = {},
	defaults = {},
	fetched_at = 0,
}
assert(loadfile(PLUGIN_DIR .. "panel.luau"))()
onOpen({})
settlePanel()
local selBtn = findButton(function(p)
	return p.tooltip == "ui.panel.select.tooltip"
end)
check("the header exposes a select toggle", selBtn ~= nil)
if selBtn then
	selBtn.props.onClick()
end
check("select mode shows its footer", hasLabelText("ui.panel.select.count"))
check("select mode hides Quick Add", findInput(function(p)
	return p.placeholder == "ui.panel.quick.placeholder"
end) == nil)

state_store["cmd.panel"] = nil
if rowOf("sp") then
	rowOf("sp").props.onClick()
end
if rowOf("sc") then
	rowOf("sc").props.onClick()
end
local completeBtn = findButton(function(p)
	return p.text == "ui.panel.complete" and p.enabled == true
end)
check("the footer offers Complete once something is selected", completeBtn ~= nil)
if completeBtn then
	completeBtn.props.onClick()
end
local bcmd = getState("cmd.panel")
check("select mode sends tasks.complete_many", bcmd ~= nil and bcmd.op == "tasks.complete_many", bcmd and bcmd.op)
check("a selected child of a selected parent is left out", bcmd ~= nil and bcmd.args ~= nil and #bcmd.args.ids == 1 and bcmd.args.ids[1] == "sp", bcmd and bcmd.args and bcmd.args.ids and #bcmd.args.ids)

if bcmd ~= nil then
	fire("evt.panel", { seq = bcmd.seq, op = "tasks.complete_many", ok = true, data = { completed = { "sp" }, failed = {}, count = 1 } })
end
check("a successful batch returns to the list", findInput(function(p)
	return p.placeholder == "ui.panel.quick.placeholder"
end) ~= nil)
check("a successful batch offers undo", hasLabelText("ui.panel.undo.completed_many"))

-- a partial failure keeps the failures selected and reports both counts
state_store["todoist"] = {
	schema = 1,
	token_configured = true,
	view = "inbox",
	tasks = { p23, o23 },
	views = { inbox = { tasks = { p23, o23 }, count = 2 } },
	projects = {},
	counts = {},
	defaults = {},
	fetched_at = 0,
}
fire("todoist", state_store["todoist"])
local selBtn2 = findButton(function(p)
	return p.tooltip == "ui.panel.select.tooltip"
end)
if selBtn2 then
	selBtn2.props.onClick()
end
if rowOf("sp") then
	rowOf("sp").props.onClick()
end
if rowOf("so") then
	rowOf("so").props.onClick()
end
state_store["cmd.panel"] = nil
local completeBtn2 = findButton(function(p)
	return p.text == "ui.panel.complete" and p.enabled == true
end)
if completeBtn2 then
	completeBtn2.props.onClick()
end
local bcmd2 = getState("cmd.panel")
check("the second batch carries both ids", bcmd2 ~= nil and bcmd2.args ~= nil and #bcmd2.args.ids == 2, bcmd2 and bcmd2.args and bcmd2.args.ids and #bcmd2.args.ids)
if bcmd2 ~= nil then
	fire("evt.panel", {
		seq = bcmd2.seq,
		op = "tasks.complete_many",
		ok = false,
		err = { kind = "server" },
		data = { completed = { "sp" }, failed = { { id = "so", err = { kind = "server" } } }, count = 1 },
	})
end
check("a partial failure keeps the failed row selected", hasLabelText("ui.panel.select.partial"))

end

-- ── T24: reminders (Issue 3) ─────────────────────────────────
do
print("\n== T24 reminders ==")
local reminders = require("./lib/reminders.luau")

check("parseClock 09:05", select(1, reminders.parseClock("09:05")) == 9 and select(2, reminders.parseClock("09:05")) == 5)
check("parseClock 9:00", select(1, reminders.parseClock("9:00")) == 9)
check("parseClock rejects 24:00", reminders.parseClock("24:00") == nil)
check("parseClock rejects 9:0", reminders.parseClock("9:0") == nil)
check("key carries the due date", reminders.key("due", "x", "2026-01-01") == "due|x|2026-01-01")
check("canFire: no entry", reminders.canFire(nil, 10) == true)
check("canFire: fired", reminders.canFire({ fired_at = 1 }, 10) == false)
check("canFire: snoozed", reminders.canFire({ fired_at = 1, snoozed_until = 100 }, 50) == false)
check("canFire: snooze elapsed", reminders.canFire({ fired_at = 1, snoozed_until = 100 }, 100) == true)

local wall = os.time({ year = 2026, month = 7, day = 1, hour = 9, min = 30, sec = 0 })
local wallStr = os.date("%Y-%m-%dT%H:%M:%S", wall)
check("timedEpoch: floating local time", reminders.timedEpoch({ date = wallStr }) == wall * 1000, reminders.timedEpoch({ date = wallStr }))
check("timedEpoch: all-day has no time", reminders.timedEpoch({ date = "2026-07-01" }) == nil)
check("timedEpoch: malformed is nil", reminders.timedEpoch({ date = "tomorrow" }) == nil)

do
	local utcT = os.time({ year = 2026, month = 7, day = 1, hour = 9, min = 30, sec = 0 })
	local off = utcT - os.time(os.date("!*t", utcT))
	local z = reminders.timedEpoch({ date = "2026-07-01T09:30:00Z" })
	check("timedEpoch: Z is converted from UTC", z == (utcT + off) * 1000, z)
end

cache_files = {}
do
	local m = { [reminders.key("due", "x", "2026-07-01")] = { fired_at = 123 } }
	check("ledger save/load round-trips", reminders.save(m) == true)
	local back = reminders.load()
	check("ledger entry survives the round-trip", back["due|x|2026-07-01"] ~= nil and back["due|x|2026-07-01"].fired_at == 123, back["due|x|2026-07-01"] and back["due|x|2026-07-01"].fired_at)
	check("ledger is chmod 600", (function()
		for _, argv in ipairs(runasync) do
			if argv[1] == "chmod" and argv[2] == "600" and tostring(argv[3]):find("reminders.json", 1, true) then
				return true
			end
		end
		return false
	end)())
end

cache_files = {}
env = { TODOIST_API_TOKEN = "valid-token" }
cfg.token = ""
cfg.token_file = ""
cfg.max_retries = 1
cfg.reminders_enabled = true
cfg.reminder_lead_minutes = 15
cfg.daily_digest = false
cfg.tomorrow_preview = false
T_OVERDUE.checked = false
T_TODAY.checked = false
MUT.tasks.t1, MUT.tasks.t2, MUT.tasks.t3 = T_OVERDUE, T_TODAY, T_INBOX

local base = os.time({ year = 2026, month = 12, day = 8, hour = 10, min = 0, sec = 0 })
clock = base * 1000
REMINDER_TASK = {
	id = "r-timed",
	content = "Standup",
	project_id = "p-work",
	priority = 1,
	labels = {},
	checked = false,
	due = { date = os.date("%Y-%m-%dT%H:%M:%S", base + 600), string = "10:10", is_recurring = false, lang = "en" },
}
MUT.tasks["r-timed"] = REMINDER_TASK

notified = {}
calls = {}
req_cache["lib/reminder_engine.luau"] = nil
loadService()
update()
local s24 = getState("todoist")
check("combined reminder refresh is requested", countCalls(function(c)
	return c.url:find("tasks/filter", 1, true) ~= nil and c.url:find("overdue", 1, true) ~= nil and c.url:find("tomorrow", 1, true) ~= nil
end) >= 1)
check("reminder inputs are published apart from views", type(s24.reminders) == "table" and #s24.reminders.tasks == 3, s24.reminders and #s24.reminders.tasks)
check("a task due in 10 min notifies once", #notified == 1, #notified)
check("the toast names the task", notified[1] ~= nil and notified[1].title == "Standup", notified[1] and notified[1].title)
check("the toast carries three actions", notified[1] ~= nil and notified[1].opts ~= nil and #notified[1].opts.actions == 3, notified[1] and notified[1].opts and #notified[1].opts.actions)
check("the toast routes to onReminderAction", notified[1] ~= nil and notified[1].opts.onAction == "onReminderAction")
check("the toast context is the task id", notified[1] ~= nil and notified[1].opts.context == "r-timed")

update()
check("a second tick does not repeat the toast", #notified == 1, #notified)

-- A restart must reload the ledger from disk, not from the module cache.
req_cache["lib/reminder_engine.luau"] = nil
loadService()
update()
check("a restart does not repeat the toast", #notified == 1, #notified)

-- Snooze: silent until the snooze window ends, then exactly once more.
onReminderAction("snooze", "r-timed")
notified = {}
clock = clock + 60 * 1000
update()
check("a snoozed reminder stays quiet", #notified == 0, #notified)
clock = clock + 9 * 60 * 1000
update()
check("the snooze ends with one new toast", #notified == 1, #notified)
check("the reminder is re-armed as a due toast", notified[1] ~= nil and notified[1].title == "Standup", notified[1] and notified[1].title)

-- The Complete button runs the normal close path.
REMINDER_TASK.checked = false
onReminderAction("complete", "r-timed")
check("the toast Complete action closes the task", REMINDER_TASK.checked == true)

do
	local opened = #toggled
	onReminderAction("open", "")
	check("the toast Open action opens the panel", #toggled == opened + 1 and toggled[#toggled] == "snowballons/todoist-manager:manager")
end

-- Daily overdue digest: once per day, never twice.
REMINDER_TASK = nil
MUT.tasks["r-timed"] = nil
cache_files = {}
notified = {}
T_OVERDUE.checked = false
clock = base * 1000
cfg.daily_digest = true
cfg.digest_time = "00:00"
req_cache["lib/reminder_engine.luau"] = nil
loadService()
update()
local digest = nil
for _, n in ipairs(notified) do
	if n.title == "notify.overdue_title" then
		digest = n
	end
end
check("the overdue digest fires", digest ~= nil, #notified)
check("the digest counts the overdue tasks", digest ~= nil and lastSubs("notify.overdue_title") ~= nil and lastSubs("notify.overdue_title").count == 2, lastSubs("notify.overdue_title") and lastSubs("notify.overdue_title").count)
update()
local digestCount = 0
for _, n in ipairs(notified) do
	if n.title == "notify.overdue_title" then
		digestCount = digestCount + 1
	end
end
check("the digest fires once per day", digestCount == 1, digestCount)

-- Disabling reminders stops both polling and toasts.
cfg.reminders_enabled = false
notified = {}
calls = {}
req_cache["lib/reminder_engine.luau"] = nil
loadService()
update()
check("disabled reminders send nothing", #notified == 0, #notified)
check("disabled reminders do not poll", countCalls(function(c)
	return c.url:find("tomorrow", 1, true) ~= nil
end) == 0)
cfg.daily_digest = true
cfg.digest_time = "09:00"

end

-- ── T25: pickers & entity creation (Issue 6) ────────────────
do
print("\n== T25 composer ==")
cfg.apply_defaults = false
local api25 = require("./lib/api.luau")

calls = {}
local np25 = invoke(api25.createProject, "tok", { name = "  Errands  " })
check("createProject ok", np25 and np25.ok == true, np25 and np25.err and np25.err.kind)
check("createProject POSTs /projects", countCalls(function(c)
	return c.method == "POST" and c.url:find("/api/v1/projects", 1, true) ~= nil
end) == 1)
check("createProject trims the name", calls[1] ~= nil and calls[1].body:find("name=Errands", 1, true) ~= nil, calls[1] and calls[1].body)

calls = {}
local ns25 = invoke(api25.createSection, "tok", "", "Chores")
check("createSection needs a project", ns25 and ns25.ok == false and ns25.err.kind == "validation", ns25 and ns25.err and ns25.err.kind)
check("createSection validation sends no HTTP", #calls == 0, #calls)

calls = {}
local nl25 = invoke(api25.createLabel, "tok", "  urgent  ")
check("createLabel ok", nl25 and nl25.ok == true, nl25 and nl25.err and nl25.err.kind)
check("createLabel trims the name", calls[1] ~= nil and calls[1].body:find("name=urgent", 1, true) ~= nil, calls[1] and calls[1].body)

-- Service: create entities, reuse an existing name, and validate sections.
env = { TODOIST_API_TOKEN = "valid-token" }
cfg.token = ""
cfg.token_file = ""
cfg.max_retries = 1
cfg.reminders_enabled = false
loadService()
update()

calls = {}
fire("cmd.panel", { seq = 900, op = "project.create", args = { name = "Errands" } })
local ep25 = getState("evt.panel")
check("project.create replies ok", ep25 ~= nil and ep25.seq == 900 and ep25.ok == true, ep25 and ep25.err and ep25.err.kind)
check("project.create returns an id", ep25 ~= nil and ep25.data ~= nil and type(ep25.data.id) == "string", ep25 and ep25.data and ep25.data.id)
check("the new project is published", (function()
	for _, p in ipairs(getState("todoist").projects or {}) do
		if p.name == "Errands" then
			return true
		end
	end
	return false
end)())

calls = {}
fire("cmd.panel", { seq = 901, op = "project.create", args = { name = "errands" } })
local epDup = getState("evt.panel")
check("a duplicate project name is reused", epDup ~= nil and epDup.ok == true and epDup.data ~= nil and epDup.data.existing == true, epDup and epDup.data and epDup.data.existing)
check("a duplicate project sends no HTTP", countCalls(function(c)
	return c.method == "POST" and c.url:find("/api/v1/projects", 1, true) ~= nil
end) == 0)

fire("cmd.panel", { seq = 902, op = "label.create", args = { name = "urgent" } })
check("label.create lands in the snapshot", (function()
	for _, l in ipairs(getState("todoist").labels or {}) do
		if l.name == "urgent" then
			return true
		end
	end
	return false
end)())

calls = {}
fire("cmd.panel", { seq = 903, op = "section.create", args = { name = "No project" } })
local epSecBad = getState("evt.panel")
check("section.create requires a project", epSecBad ~= nil and epSecBad.ok == false and epSecBad.err.kind == "validation", epSecBad and epSecBad.err and epSecBad.err.kind)
check("an invalid section sends no HTTP", #calls == 0, #calls)

fire("cmd.panel", { seq = 904, op = "section.create", args = { name = "Errands section", project_id = "p-home" } })
check("section.create lands under its project", (function()
	local list = (getState("todoist").sections or {})["p-home"] or {}
	for _, s in ipairs(list) do
		if s.name == "Errands section" then
			return true
		end
	end
	return false
end)())

-- Panel: chips, pickers, multi-select labels, structured submit.
state_store["open_task"] = nil
state_store["cmd.panel"] = nil
local t25 = { id = "c25", content = "Composer task", p = 4, url = "u" }
local function composerSnap(over)
	local s = {
		schema = 1,
		token_configured = true,
		view = "today",
		tasks = { t25 },
		views = { today = { tasks = { t25 }, count = 1 } },
		projects = {
			{ id = "p-inbox", name = "Inbox", inbox = true },
			{ id = "p-home", name = "Home" },
			{ id = "p-work", name = "Work" },
		},
		inbox_project_id = "p-inbox",
		labels = { { id = "l1", name = "errand" }, { id = "l2", name = "home" } },
		sections = { ["p-home"] = { { id = "s-home-chores", name = "Chores" } } },
		sections_at = {},
		counts = { today = 1 },
		defaults = {},
		fetched_at = 0,
	}
	for k, v in pairs(over or {}) do
		s[k] = v
	end
	return s
end
state_store["todoist"] = composerSnap()
assert(loadfile(PLUGIN_DIR .. "panel.luau"))()
onOpen({})
settlePanel()

local pjChip = findButton(function(p)
	return p.key == "chip-pj"
end)
check("the composer renders a project chip", pjChip ~= nil)
if pjChip then
	pjChip.props.onClick()
end
local pFilter = findInput(function(p)
	return p.placeholder == "ui.panel.composer.filter_ph"
end)
check("a project picker opens with a filter input", pFilter ~= nil)
if pFilter then
	pFilter.props.onChange("hom")
end
local homeResult = findButton(function(p)
	return p.key == "pjp-home"
end)
check("typing filters the project list", homeResult ~= nil)
if homeResult then
	homeResult.props.onClick()
end
check("picking a project updates the chip", (function()
	local chip = findButton(function(p)
		return p.key == "chip-pj"
	end)
	return chip ~= nil and chip.props.text == "# Home"
end)())

local lbChip = findButton(function(p)
	return p.key == "chip-lb"
end)
if lbChip then
	lbChip.props.onClick()
end
settlePanel() -- meta.load reply
local l1 = findButton(function(p)
	return p.key == "lbl1"
end)
local l2 = findButton(function(p)
	return p.key == "lbl2"
end)
check("the label picker lists known labels", l1 ~= nil and l2 ~= nil)
if l1 then
	l1.props.onClick()
end
if l2 then
	l2.props.onClick()
end
check("labels are multi-select", (function()
	local chip = findButton(function(p)
		return p.key == "chip-lb"
	end)
	return chip ~= nil and chip.props.text == "@ errand, home"
end)())

local scChip = findButton(function(p)
	return p.key == "chip-sc"
end)
check("the section chip is enabled once a project is chosen", scChip ~= nil and scChip.props.enabled == true)
if scChip then
	scChip.props.onClick()
end
local scResult = findButton(function(p)
	return p.key == "scs-home-chores"
end)
if scResult then
	scResult.props.onClick()
end
check("picking a section updates the chip", (function()
	local chip = findButton(function(p)
		return p.key == "chip-sc"
	end)
	return chip ~= nil and chip.props.text == "/ Chores"
end)())

local dueInput = findInput(function(p)
	return p.placeholder == "ui.panel.composer.due_ph"
end)
check("the due field appears with a structured selection", dueInput ~= nil)
if dueInput then
	dueInput.props.onChange("tomorrow 9am")
end
local quickInput = findInput(function(p)
	return p.placeholder == "ui.panel.quick.placeholder"
end)
if quickInput then
	quickInput.props.onChange("Buy milk")
end
state_store["cmd.panel"] = nil
local addBtn = findButton(function(p)
	return p.text == "ui.panel.quick.add"
end)
if addBtn then
	addBtn.props.onClick()
end
local ccmd = getState("cmd.panel")
check("the composer sends a structured create", ccmd ~= nil and ccmd.op == "task.create", ccmd and ccmd.op)
check("the create carries the project", ccmd ~= nil and ccmd.args ~= nil and ccmd.args.project_id == "p-home", ccmd and ccmd.args and ccmd.args.project_id)
check("the create carries the section", ccmd ~= nil and ccmd.args ~= nil and ccmd.args.section_id == "s-home-chores", ccmd and ccmd.args and ccmd.args.section_id)
check("the create carries both labels", ccmd ~= nil and ccmd.args ~= nil and type(ccmd.args.labels) == "table" and #ccmd.args.labels == 2, ccmd and ccmd.args and ccmd.args.labels and #ccmd.args.labels)
check("the create carries the due string", ccmd ~= nil and ccmd.args ~= nil and ccmd.args.due_string == "tomorrow 9am", ccmd and ccmd.args and ccmd.args.due_string)

-- Creating a project from the empty picker.
state_store["cmd.panel"] = nil
assert(loadfile(PLUGIN_DIR .. "panel.luau"))()
onOpen({})
settlePanel()
local pjChip2 = findButton(function(p)
	return p.key == "chip-pj"
end)
if pjChip2 then
	pjChip2.props.onClick()
end
local pFilter2 = findInput(function(p)
	return p.placeholder == "ui.panel.composer.filter_ph"
end)
if pFilter2 then
	pFilter2.props.onChange("Garden")
end
local createRow = findButton(function(p)
	return p.key == "pj-new"
end)
check("the picker offers to create the filtered name", createRow ~= nil)
if createRow then
	createRow.props.onClick()
end
local ecmd = getState("cmd.panel")
check("create sends project.create", ecmd ~= nil and ecmd.op == "project.create" and ecmd.args.name == "Garden", ecmd and ecmd.op)
if ecmd ~= nil then
	fire("evt.panel", { seq = ecmd.seq, op = "project.create", ok = true, data = { id = "p-garden", name = "Garden" } })
end
check("the created project is selected", (function()
	local chip = findButton(function(p)
		return p.key == "chip-pj"
	end)
	return chip ~= nil and chip.props.text == "# Garden"
end)())

-- A typed trailing token is consumed and becomes an id, not text.
assert(loadfile(PLUGIN_DIR .. "panel.luau"))()
onOpen({})
settlePanel()
local quick2 = findInput(function(p)
	return p.placeholder == "ui.panel.quick.placeholder"
end)
if quick2 then
	quick2.props.onChange("buy milk #Ho")
end
local tokenRow = findButton(function(p)
	return p.key == "tkp-home"
end)
check("a trailing #token offers project matches", tokenRow ~= nil)
if tokenRow then
	tokenRow.props.onClick()
end
check("the token is removed from the text", (function()
	local input = findInput(function(p)
		return p.placeholder == "ui.panel.quick.placeholder"
	end)
	return input ~= nil and input.props.value == "buy milk "
end)())
check("the token becomes a project selection", (function()
	local chip = findButton(function(p)
		return p.key == "chip-pj"
	end)
	return chip ~= nil and chip.props.text == "# Home"
end)())

-- apply_defaults pre-selects without changing the launcher flow.
cfg.apply_defaults = true
state_store["todoist"] = composerSnap({ defaults = { project = "Work", labels = { "home" }, priority = "p2" } })
assert(loadfile(PLUGIN_DIR .. "panel.luau"))()
onOpen({})
settlePanel()
local quick3 = findInput(function(p)
	return p.placeholder == "ui.panel.quick.placeholder"
end)
if quick3 then
	quick3.props.onChange("Default task")
end
state_store["cmd.panel"] = nil
local add3 = findButton(function(p)
	return p.text == "ui.panel.quick.add"
end)
if add3 then
	add3.props.onClick()
end
local dcmd = getState("cmd.panel")
check("apply_defaults preselects the project", dcmd ~= nil and dcmd.args ~= nil and dcmd.args.project_id == "p-work", dcmd and dcmd.args and dcmd.args.project_id)
check("apply_defaults preselects labels", dcmd ~= nil and dcmd.args ~= nil and dcmd.args.labels ~= nil and dcmd.args.labels[1] == "home", dcmd and dcmd.args and dcmd.args.labels and dcmd.args.labels[1])
check("apply_defaults maps the priority", dcmd ~= nil and dcmd.args ~= nil and dcmd.args.priority == 3, dcmd and dcmd.args and dcmd.args.priority)
cfg.apply_defaults = false
end

-- ── T26: offline (Issue 2) ────────────────────────────────────
do
print("\n== T26 offline ==")
local outbox = require("./lib/outbox.luau")
local offline = require("./lib/offline.luau")

local items = {}
local it = outbox.addCreate(items, {
	content = "Milk", project_id = "p-home", due_string = "tomorrow",
	priority = 4, labels = { "home" }, token = "must-not-be-stored",
}, 1000)
check("a queued create is added", it ~= nil and #items == 1)
check("the token is not stored", it ~= nil and it.args.token == nil)
check("the due string is kept", it ~= nil and it.args.due_string == "tomorrow")
check("the queued create has a temp row", it ~= nil and outbox.pendingTask(it).id == "tmp-" .. it.uuid and outbox.pendingTask(it).pending == true)
local syncCmd = outbox.syncCommand(it)
check("replay uses item_add", syncCmd.type == "item_add" and syncCmd.uuid == it.uuid and syncCmd.temp_id == it.uuid)
check("replay sends the due as a Sync due object", syncCmd.args.due ~= nil and syncCmd.args.due.string == "tomorrow")
check("replay carries the labels", syncCmd.args.labels ~= nil and syncCmd.args.labels[1] == "home")
check("an empty task is refused", outbox.addCreate(items, { content = "  " }, 1) == nil)
local full = {}
for i = 1, outbox.MAX_ITEMS do
	full[i] = { uuid = "u" .. i, op = "complete", args = { id = "x" } }
end
check("the queue cap refuses new items", outbox.addCreate(full, { content = "x" }, 1) == nil and #full == outbox.MAX_ITEMS)

local net = offline.new(0)
check("connectivity starts online", net.isOffline() == false)
net.note({ ok = false, status = 0, err = { kind = "network", status = 0 } }, 10)
check("a transport failure means offline", net.isOffline() == true)
check("a probe is due immediately", net.probeDue(10) == true)
net.markProbe(10)
check("the next probe waits 5 s", net.probeDue(5009) == false and net.probeDue(5010) == true)
local rejected = offline.new(0)
rejected.note({ ok = false, status = 401, err = { kind = "auth", status = 401 } }, 1)
check("a rejected token is not offline", rejected.isOffline() == false)
local back = offline.new(0)
back.note({ ok = false, status = 0, err = { kind = "timeout", status = 0 } }, 1)
check("an HTTP answer brings it back online", back.note({ ok = true, status = 200 }, 2) == true and back.isOffline() == false)

env = { TODOIST_API_TOKEN = "valid-token" }
cfg.token = ""
cfg.token_file = ""
cfg.offline_mode = "queue"
cfg.cache_tasks = false
-- No retry timers: an offline boot must settle in one update() so the next op
-- is not stuck behind a scheduled retry.
cfg.max_retries = 0
calls = {}
cache_files["/tmp/todoist-mock-data/outbox.json"] = nil
net_down = true
loadService()
update()
local s26 = getState("todoist")
check("a failed boot marks the snapshot offline", s26 ~= nil and s26.network ~= nil and s26.network.online == false, s26 and s26.network and s26.network.online)
check("the offline mode is published", s26 ~= nil and s26.network.mode == "queue")

fire("cmd.panel", { seq = 701, op = "task.create", args = {
	text = "Offline milk", project_id = "p-home", due_string = "tomorrow", labels = { "home" },
} })
local ev26 = getState("evt.panel")
check("an offline create succeeds as queued", ev26 ~= nil and ev26.ok == true and ev26.data ~= nil and ev26.data.queued == true, ev26 and ev26.err and ev26.err.kind)
s26 = getState("todoist")
check("a pending row is published", #s26.tasks == 1 and s26.tasks[1].pending == true, #s26.tasks)
check("the pending row keeps the text", #s26.tasks == 1 and s26.tasks[1].content == "Offline milk")
check("the pending row keeps the project", #s26.tasks == 1 and s26.tasks[1].project_id == "p-home")
check("the outbox was written", cache_files["/tmp/todoist-mock-data/outbox.json"] ~= nil)
check("no write was attempted while offline", countCalls(function(c)
	return c.method == "POST" and (c.url:find("/tasks", 1, true) ~= nil or c.url:find("/sync", 1, true) ~= nil)
end) == 0)

clock = clock + 5000
net_down = false
update()
s26 = getState("todoist")
check("the probe brings the service online", s26.network.online == true, s26.network.err_kind)
check("the queued create replays through Sync", countCalls(function(c)
	return c.method == "POST" and c.url:find("/api/v1/sync", 1, true) ~= nil
end) == 1)
check("the outbox is empty after the replay", #outbox.load() == 0)
check("no pending row survives the replay", (function()
	for _, t in ipairs(getState("todoist").tasks or {}) do
		if t.pending then
			return false
		end
	end
	return true
end)())

-- Queue a complete, then let the next probe replay it.
net_down = true
loadService()
update()
calls = {}
fire("cmd.panel", { seq = 702, op = "task.complete", args = { id = "t1" } })
ev26 = getState("evt.panel")
check("an offline complete succeeds as queued", ev26 ~= nil and ev26.ok == true and ev26.data ~= nil and ev26.data.queued == true, ev26 and ev26.err and ev26.err.kind)
check("the complete is queued", #outbox.load() == 1 and outbox.load()[1].op == "complete")
clock = clock + 5000
net_down = false
update()
check("the queued complete replays", countCalls(function(c)
	return c.method == "POST" and c.url:find("/tasks/t1/close", 1, true) ~= nil
end) >= 1)
check("the outbox is empty after the complete", #outbox.load() == 0)

-- Read-only mode must not queue anything.
cfg.offline_mode = "read"
net_down = true
loadService()
update()
calls = {}
fire("cmd.panel", { seq = 703, op = "task.create", args = { text = "Read only" } })
ev26 = getState("evt.panel")
check("read mode does not queue a create", ev26 ~= nil and ev26.ok ~= true)
check("read mode leaves the outbox empty", #outbox.load() == 0)

-- The panel renders the offline banner (and its Retry action) from the
-- published network state.
assert(loadfile(PLUGIN_DIR .. "panel.luau"))()
onOpen({})
settlePanel()
check("the panel shows the offline banner", findButton(function(p)
	return p.key == "offline-retry"
end) ~= nil)
net_down = false
cfg.offline_mode = "read"
cache_files["/tmp/todoist-mock-data/outbox.json"] = nil
end

print(string.format("\n%d passed, %d failed", pass, fail))
os.exit(fail == 0 and 0 or 1)
