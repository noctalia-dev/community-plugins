--!nonstrict
-- panel.luau
-- Declarative panel: filter tiles, quick capture, task list.
-- The circle button expands a Complete/Reopen + Not now pair under the task,
-- while clicking the task body toggles its description inline (if any).
local state = require("./lib/state.luau")
local theme = require("./lib/theme.luau")
local snapshotLib = require("./lib/snapshot.luau")
local uiOnboarding = require("./lib/ui_onboarding.luau")
local uiHelp = require("./lib/ui_help.luau")
local uiNav = require("./lib/ui_nav.luau")
local uiComposer = require("./lib/ui_composer.luau")
local uiEdit = require("./lib/ui_edit.luau")
local uiTaskList = require("./lib/ui_task_list.luau")

noctalia.setUpdateInterval(1000)

local MUTED = theme.MUTED
local DANGER = theme.DANGER

local client = state.new("panel")

local snap = {}
local open = false
local mode = "list" -- "list" | "projects" | "edit" | "help"
local highlightId = nil
local confirmDeleteId = nil -- task id awaiting a delete confirmation
local actionId = nil -- task id whose complete/reopen pair is expanded
local actionHover = nil -- nil | "do" | "dismiss"
local expandedDescId = nil -- task id whose description is expanded inline

local statusText = nil
local statusKind = nil -- nil | "ok" | "err" | "warn"

-- Search. Local matching runs on every keystroke against the cached views;
-- the server query is debounced because the client allows one command in
-- flight. `searchSent` is the query whose answer we already hold or await.
local SEARCH_DEBOUNCE_MS = 400
local SEARCH_LOCAL_MAX = 50
local searchText = ""
local searchKey = 0
local searchSent = nil
local searchPendingAt = nil

-- Undo state for task.complete. Captured before the row is removed so the
-- user has UNDO_TTL_MS to reverse the action via task.reopen.
-- Delete has no server-side restore, so undo is not offered for it.
local UNDO_TTL_MS = 5000
-- One shape for a single complete and for a batch: the ids to reopen, the title
-- when there is only one of them, and the deadline.
local undo = nil

-- Multi-select mode. The set is panel-local and never published; `selectedCount`
-- is kept alongside it so the footer does not recount on every render.
local selected = {}
local selectedCount = 0

-- Sub-task composer: the parent whose row has an open add-child input.
local subtaskParentId = nil
local subtaskText = ""
local subtaskKey = 0

-- Forward declaration: callbacks defined above render() below.
local render
local defaultsSummary
local enterSelect, exitSelect, completeSelected

local function setStatus(kind, text)
	statusKind = kind
	statusText = text
	if open then
		render()
	end
end

local editForm = uiEdit.new({
	snap = function()
		return snap
	end,
	busy = function()
		return client.busy()
	end,
	send = function(op, args)
		return client.send(op, args)
	end,
	rerender = function()
		render()
	end,
	onBeforeOpen = function()
		actionId, actionHover = nil, nil
		expandedDescId = nil
	end,
	onOpen = function()
		mode = "edit"
	end,
	onClose = function()
		mode = "list"
	end,
})

-- The composer owns Quick Add, the chip pickers and the token shortcuts. It
-- stays panel-local state (never published) and is rebuilt with this entry.
local composer = uiComposer.new({
	snap = function()
		return snap
	end,
	send = function(op, args)
		return client.send(op, args)
	end,
	busy = function()
		return client.busy()
	end,
	rerender = function()
		render()
	end,
	setStatus = setStatus,
	defaultsSummary = function()
		return defaultsSummary()
	end,
})

local function view()
	return snap.view or "today"
end

local function projectName(id)
	return snapshotLib.projectName(snap, id)
end

local function errText(err)
	return snapshotLib.errText(err)
end

-- ── search ─────────────────────────────────────────────────────
local function searchQuery()
	return noctalia.string.trim(((searchText or ""):gsub("%s+", " ")))
end

-- Every task the service has cached, de-duplicated across views.
local function searchCandidates()
	return snapshotLib.candidates(snap)
end

local function localMatches(query)
	if query == "" then
		return {}
	end
	local scored = {}
	for _, t in ipairs(searchCandidates()) do
		local score = noctalia.fuzzyScore(query, t.content or "")
		if score ~= nil then
			scored[#scored + 1] = { t = t, score = score }
		end
	end
	table.sort(scored, function(a, b)
		return a.score > b.score
	end)
	local out = {}
	for i = 1, math.min(#scored, SEARCH_LOCAL_MAX) do
		out[i] = scored[i].t
	end
	return out
end

-- Server results for the current query first, then any local match the server
-- did not return (it searches all projects, the cache only what was opened).
local function searchResults(query)
	local out, seen = {}, {}
	local remote = snap.search
	local haveRemote = type(remote) == "table" and remote.query == query and type(remote.tasks) == "table"
	if haveRemote then
		for _, t in ipairs(remote.tasks) do
			if not seen[t.id] then
				seen[t.id] = true
				out[#out + 1] = t
			end
		end
	end
	for _, t in ipairs(localMatches(query)) do
		if not seen[t.id] then
			seen[t.id] = true
			out[#out + 1] = t
		end
	end
	return out, haveRemote
end

local function enterSearch()
	if client.busy() or mode == "search" then
		return
	end
	mode = "search"
	searchText = ""
	searchSent = nil
	searchPendingAt = nil
	searchKey = searchKey + 1
	actionId, actionHover = nil, nil
	expandedDescId = nil
	confirmDeleteId = nil
	-- 250 ms ticks give the debounce a clock without a timer API.
	noctalia.setUpdateInterval(250)
	render()
end

local function exitSearch()
	if mode ~= "search" then
		return
	end
	mode = "list"
	searchText = ""
	searchSent = nil
	searchPendingAt = nil
	noctalia.setUpdateInterval(1000)
	render()
end

local function sendSearch()
	local query = searchQuery()
	if query == "" or client.busy() then
		return
	end
	if client.send("tasks.search", { query = query }) then
		searchSent = query
		searchPendingAt = nil
		render()
	end
end

-- ── actions ─────────────────────────────────────────────────────
local function openUrl(url)
	if type(url) ~= "string" or url == "" then
		return
	end
	if noctalia.commandExists("xdg-open") then
		noctalia.runAsync({ "xdg-open", url })
	else
		noctalia.copyToClipboard(url, "text/plain")
		setStatus("ok", noctalia.tr("ui.panel.link_copied"))
	end
end

local function goView(key)
	if mode == "search" then
		searchText = ""
		searchSent = nil
		searchPendingAt = nil
		noctalia.setUpdateInterval(1000)
	end
	mode = "list"
	highlightId = nil
	actionId, actionHover = nil, nil
	expandedDescId = nil
	subtaskParentId = nil
	if client.send("tasks.fetch", { view = key }) then
		render()
	end
end

local function openProject(id)
	if mode == "search" then
		searchText = ""
		searchSent = nil
		searchPendingAt = nil
		noctalia.setUpdateInterval(1000)
	end
	mode = "list"
	highlightId = nil
	actionId, actionHover = nil, nil
	expandedDescId = nil
	subtaskParentId = nil
	if client.send("tasks.fetch", { view = "project", project_id = id }) then
		render()
	end
end

-- ── pieces ──────────────────────────────────────────────────────
local function header()
	return uiNav.header({
		busy = client.busy(),
		mode = mode,
		onSearch = function()
			if mode == "search" then
				exitSearch()
			else
				enterSearch()
			end
		end,
		selectMode = (mode == "select"),
		onSelect = function()
			if mode == "select" then
				exitSelect()
			else
				enterSelect()
			end
		end,
		onRefresh = function()
			if client.send("tasks.refresh", {}) then
				render()
			end
		end,
		onToggleHelp = function()
			if mode == "help" then
				mode = "list"
			else
				if mode == "edit" then
					editForm.clear()
				end
				mode = "help"
			end
			render()
		end,
		onOpenSettings = function()
			noctalia.openSettings()
		end,
		onClose = function()
			panel.close()
		end,
	})
end

local function tiles()
	return uiNav.tiles({
		counts = snap.counts,
		mode = mode,
		activeView = view(),
		onSelectView = goView,
	})
end

local function nav()
	return uiNav.nav({
		mode = mode,
		activeView = view(),
		projectName = projectName,
		onSelectView = goView,
		onSelectProjects = function()
			mode = "projects"
			render()
		end,
	})
end

-- ── undo ────────────────────────────────────────────────────────
local function clearUndo()
	undo = nil
	render()
end

local function undoComplete()
	if undo == nil or client.busy() then
		return
	end
	local batch = undo
	undo = nil
	local sent
	if #batch.ids == 1 then
		sent = client.send("task.reopen", { id = batch.ids[1] })
	else
		sent = client.send("tasks.reopen_many", { ids = batch.ids })
	end
	if sent then
		render()
	end
end

-- ── selection ───────────────────────────────────────────────────
local function clearSelection()
	selected = {}
	selectedCount = 0
end

local function toggleSelected(id)
	id = tostring(id)
	if selected[id] then
		selected[id] = nil
		selectedCount = selectedCount - 1
	else
		selected[id] = true
		selectedCount = selectedCount + 1
	end
	render()
end

enterSelect = function()
	if client.busy() or mode ~= "list" or view() == "completed" then
		return
	end
	mode = "select"
	clearSelection()
	actionId, actionHover = nil, nil
	expandedDescId = nil
	subtaskParentId = nil
	render()
end

exitSelect = function()
	if mode ~= "select" then
		return
	end
	mode = "list"
	clearSelection()
	render()
end

-- Closing a parent closes its children, so a selected child of a selected
-- parent is left out: the command would be redundant and, on a retry, could
-- close a recurring task twice.
local function selectedIds()
	local byId = {}
	for _, t in ipairs(snap.tasks or {}) do
		byId[tostring(t.id)] = t
	end
	local ids = {}
	for id in pairs(selected) do
		local t = byId[id]
		local pid = (t ~= nil and t.parent_id ~= nil) and tostring(t.parent_id) or nil
		if pid == nil or not selected[pid] then
			ids[#ids + 1] = id
		end
	end
	table.sort(ids)
	return ids
end

completeSelected = function()
	if client.busy() or selectedCount == 0 then
		return
	end
	local ids = selectedIds()
	if #ids == 0 then
		return
	end
	if client.send("tasks.complete_many", { ids = ids }) then
		render()
	end
end

-- Complete a task, or reopen it when it is already closed. Both are
-- idempotent server-side; an unknown outcome is resolved by refreshing rather
-- than by guessing.
local function submitSubtask(parent)
	if client.busy() then
		return
	end
	local text = noctalia.string.trim(subtaskText)
	if text == "" then
		return
	end
	local args = { text = text, parent_id = tostring(parent.id) }
	-- Sending the project as well keeps the child in the parent's project even
	-- if the API's inheritance rules change; the section is left alone because
	-- the API rejects a section from another project.
	if type(parent.project_id) == "string" and parent.project_id ~= "" then
		args.project_id = parent.project_id
	end
	if client.send("task.create", args) then
		subtaskText = ""
		subtaskParentId = nil
		subtaskKey = subtaskKey + 1
		render()
	end
end

local function toggleSubtask(t)
	local id = tostring(t.id)
	if subtaskParentId == id then
		subtaskParentId = nil
	else
		subtaskParentId = id
		subtaskText = ""
		subtaskKey = subtaskKey + 1
	end
	actionId, actionHover = nil, nil
	render()
end

local function toggleTask(t)
	if client.busy() then
		return
	end
	local id = tostring(t.id)
	local op = (t.checked == true) and "task.reopen" or "task.complete"
	-- Capture the task for undo before the row disappears (complete only;
	-- delete has no server-side restore so undo is not offered for it).
	if op == "task.complete" then
		undo = { ids = { id }, content = t.content, expiry = noctalia.nowMs() + UNDO_TTL_MS }
	else
		-- Reopening cancels any pending undo for this task.
		undo = nil
	end
	-- Collapse the pair first: this destroys the pressed button (the same shape
	-- as the delete confirmation) instead of flipping an `enabled` prop under
	-- the pointer. The reply then removes the row.
	if client.send(op, { id = id }) then
		actionId = nil
		actionHover = nil
		expandedDescId = nil
		render()
	end
end

-- Delete is idempotent, so re-sending is safe; the panel leaves that to the
-- service and only issues the op once.
local function deleteNow(id)
	if client.busy() then
		return
	end
	highlightId = id
	if client.send("task.delete", { id = id }) then
		confirmDeleteId = nil
		actionId = nil
		actionHover = nil
		expandedDescId = nil
		render()
	end
end

local function requestDelete(t)
	if client.busy() then
		return
	end
	local id = tostring(t.id)
	if noctalia.getConfig("confirm_delete") == false then
		deleteNow(id)
		return
	end
	confirmDeleteId = id
	actionId = nil
	actionHover = nil
	expandedDescId = nil
	render()
end

local function setActionHover(kind)
	if actionHover == kind then
		return
	end
	actionHover = kind
	render()
end

-- Named, not a closure: keeps the hover session open across renders.
function onActionHover(state, key)
	local kind = nil
	if state == "true" then
		local prefix = key:sub(1, 2)
		kind = (prefix == "do" and "do") or (prefix == "no" and "dismiss") or nil
	end
	setActionHover(kind)
end

-- Select a row to reveal its pair; select it again (or Not now) to collapse.
local function toggleAction(t)
	local id = tostring(t.id)
	if actionId == id then
		actionId = nil
	else
		actionId = id
	end
	actionHover = nil
	confirmDeleteId = nil
	render()
end

local function toggleDescription(t)
	if not uiTaskList.hasDescription(t) then
		return
	end
	local id = tostring(t.id)
	if expandedDescId == id then
		expandedDescId = nil
	else
		expandedDescId = id
	end
	render()
end

local function taskListCtx()
	return {
		tasks = snap.tasks or {},
		loading = snap.loading,
		undo = undo,
		busy = client.busy(),
		highlightId = highlightId,
		confirmDeleteId = confirmDeleteId,
		selectMode = (mode == "select"),
		selected = selected,
		actionId = actionId,
		actionHover = actionHover,
		expandedDescId = expandedDescId,
		subtaskParentId = subtaskParentId,
		subtaskKey = subtaskKey,
		projectName = projectName,
		onUndo = undoComplete,
		onClearUndo = clearUndo,
		onConfirmDelete = deleteNow,
		onCancelDelete = function()
			confirmDeleteId = nil
			render()
		end,
		onToggleSelected = toggleSelected,
		onToggleAction = toggleAction,
		onToggleTask = toggleTask,
		onDismissAction = function()
			actionId = nil
			actionHover = nil
			render()
		end,
		onToggleSubtask = toggleSubtask,
		onSubtaskChange = function(v)
			subtaskText = v or ""
		end,
		onSubtaskSubmit = submitSubtask,
		onSubtaskCancel = function()
			subtaskParentId = nil
			subtaskText = ""
			render()
		end,
		onOpenUrl = openUrl,
		onCopyLink = function(url)
			noctalia.copyToClipboard(url, "text/plain")
			setStatus("ok", noctalia.tr("ui.panel.link_copied"))
		end,
		onOpenEdit = function(t)
			editForm.open(t)
		end,
		onRequestDelete = requestDelete,
		onToggleDescription = toggleDescription,
		onReopen = function(t)
			if client.busy() then
				return
			end
			if client.send("task.reopen", { id = tostring(t.id) }) then
				render()
			end
		end,
	}
end

local function renderTaskOrConfirm(t, ctx)
	if confirmDeleteId ~= nil and tostring(t.id) == confirmDeleteId then
		return uiTaskList.confirmRow(t, ctx.onConfirmDelete, ctx.onCancelDelete)
	end
	return uiTaskList.taskItem(t, 0, 0, false, ctx)
end

local function taskList()
	return uiTaskList.taskList(taskListCtx())
end

local function completedList()
	return uiTaskList.completedList(taskListCtx())
end

local function projectList()
	return uiTaskList.projectList(snap.projects or {}, openProject)
end

local function onboardingCard()
	return uiOnboarding.card({
		openUrl = openUrl,
	})
end

local function helpView()
	return uiHelp.view()
end

local function searchView()
	local query = searchQuery()
	local list, haveRemote = searchResults(query)

	local inputRow = ui.row({ gap = 6, align = "center" }, {
		ui.input({
			key = "search" .. tostring(searchKey),
			value = "",
			placeholder = noctalia.tr("ui.panel.search.placeholder"),
			flexGrow = 1,
			controlSize = "md",
			focus = true,
			onChange = function(text)
				searchText = text or ""
				searchPendingAt = noctalia.nowMs()
				-- Same key, so the input keeps its buffer, caret, and focus.
				render()
			end,
			onSubmit = sendSearch,
		}),
		ui.button({
			glyph = "x",
			variant = "ghost",
			controlSize = "md",
			tooltip = noctalia.tr("ui.panel.search.clear"),
			onClick = exitSearch,
		}),
	})

	local meta
	if query == "" then
		meta = noctalia.tr("ui.panel.search.hint")
	elseif #list == 0 then
		meta = noctalia.tr("ui.panel.search.empty")
	else
		meta = noctalia.tr("ui.panel.search.results", {
			count = #list,
			source = noctalia.tr(haveRemote and "ui.panel.search.server" or "ui.panel.search.local"),
		})
	end

	local ctx = taskListCtx()
	local rows = {}
	for _, t in ipairs(list) do
		rows[#rows + 1] = renderTaskOrConfirm(t, ctx)
	end

	return ui.column({ gap = 8, flexGrow = 1 }, {
		inputRow,
		ui.label({ text = meta, fontSize = 11, color = MUTED, maxLines = 2 }),
		ui.scroll({ flexGrow = 1, fill = true }, rows),
	})
end

local function onboardingCard()
	return uiOnboarding.card({
		openUrl = openUrl,
	})
end

local function helpView()
	return uiHelp.view()
end

local function body()
	if mode == "help" then
		return helpView()
	end
	if snap.token_configured == false then
		return onboardingCard()
	end
	if mode == "edit" then
		return editForm.render()
	end
	if mode == "projects" then
		return projectList()
	end
	if mode == "search" then
		return searchView()
	end
	if mode == "list" and view() == "completed" then
		return completedList()
	end
	return taskList()
end

local function selectBar()
	return uiTaskList.selectBar(
		selectedCount,
		client.busy(),
		completeSelected,
		function()
			clearSelection()
			render()
		end,
		exitSelect
	)
end

local function clockOf(ms)
	if type(ms) ~= "number" then
		return nil
	end
	local ok, text = pcall(os.date, "%H:%M", math.floor(ms / 1000))
	return ok and text or nil
end

local function footer()
	-- Resolve the status/error banner (shared by all modes).
	local banner = nil
	local network = snap.network
	if network ~= nil and network.online == false and network.mode ~= "off" then
		local at = clockOf(network.last_ok_at or snap.fetched_at)
		local text = at and noctalia.tr("ui.panel.offline.banner", { time = at })
			or noctalia.tr("ui.panel.offline.banner_nodata")
		banner = ui.row({ key = "offline-banner", gap = 6, align = "center" }, {
			ui.label({ text = text, color = "#f5a524", flexGrow = 1, maxLines = 2 }),
			ui.button({
				key = "offline-retry",
				text = noctalia.tr("ui.panel.offline.retry"),
				variant = "ghost",
				controlSize = "sm",
				onClick = function()
					if client.send("ping", {}) then
						render()
					end
				end,
			}),
		})
	elseif snap.outbox_error then
		banner = ui.label({
			text = noctalia.tr("ui.panel.offline.sync_failed", { kind = errText(snap.outbox_error.err) }),
			color = DANGER,
			maxLines = 2,
		})
	elseif snap.error then
		banner = ui.label({
			text = errText(snap.error),
			color = (snap.error.kind == "auth") and DANGER or MUTED,
			maxLines = 2,
		})
	elseif statusText then
		banner = ui.label({
			text = statusText,
			color = (statusKind == "err" and DANGER) or (statusKind == "warn" and "#f5a524") or MUTED,
			maxLines = 2,
		})
	end

	-- In edit mode or help mode there is no quick-add and no separator: the scroll
	-- needs every pixel. Only the banner (if any) is shown.
	if mode == "edit" or mode == "help" then
		if banner then
			return banner
		end
		return nil
	end

	-- Pinned quick-add lives in the footer so it is always visible and never
	-- pushed away by a long list of tasks.
	local items = {}
	if mode == "select" then
		items[#items + 1] = selectBar()
	elseif snap.token_configured ~= false and mode == "list" and view() ~= "completed" then
		items[#items + 1] = composer.render()
	end

	if banner then
		if #items == 0 then
			items[#items + 1] = ui.separator({})
		end
		items[#items + 1] = banner
	end

	if #items == 0 then
		return nil
	end
	return ui.column({ gap = 8 }, items)
end

defaultsSummary = function()
	local d = snap.defaults or {}
	local parts = {}
	if type(d.project) == "string" and noctalia.string.trim(d.project) ~= "" then
		parts[#parts + 1] = "#" .. noctalia.string.trim(d.project)
	end
	if type(d.labels) == "table" then
		for _, l in ipairs(d.labels) do
			if type(l) == "string" and noctalia.string.trim(l) ~= "" then
				parts[#parts + 1] = "@" .. noctalia.string.trim(l)
			end
		end
	end
	if type(d.priority) == "string" and d.priority ~= "" and d.priority ~= "none" then
		parts[#parts + 1] = d.priority
	end
	if #parts == 0 then
		return nil
	end
	return table.concat(parts, " ")
end

render = function()
	local items = { header() }
	if mode == "help" then
		items[#items + 1] = ui.row({ align = "center", gap = 8 }, {
			ui.button({
				glyph = "arrow-left",
				variant = "ghost",
				controlSize = "sm",
				onClick = function()
					mode = "list"
					render()
				end,
			}),
			ui.label({
				text = noctalia.tr("ui.panel.help_view.title"),
				fontSize = 14,
				fontWeight = "bold",
				maxLines = 1,
			}),
		})
	elseif snap.token_configured == false then
		-- Onboarding takes the full body below the header
	elseif mode == "edit" then
		-- Pin the heading above the scroll so it stays visible while the user
		-- scrolls through all the edit fields.
		items[#items + 1] = ui.label({
			text = noctalia.tr("ui.panel.edit.heading"),
			fontSize = 14,
			fontWeight = "bold",
			maxLines = 1,
		})
	else
		items[#items + 1] = tiles()
		items[#items + 1] = nav()
	end
	items[#items + 1] = body()
	local f = footer()
	if f ~= nil then
		items[#items + 1] = f
	end
	panel.render(ui.column({ gap = 10, padding = 12, flexGrow = 1 }, items))
end

-- ── protocol ────────────────────────────────────────────────────
noctalia.state.watch("todoist", function(msg)
	if type(msg) ~= "table" then
		return
	end
	snap = msg
	if open then
		render()
	end
end)

noctalia.state.watch("svc_boot", function()
	-- The service restarted: any in-flight command died with its old VM.
	if client.busy() then
		client.abandon()
		setStatus("warn", noctalia.tr("err.timeout"))
	end
end)

noctalia.state.watch("evt.panel", function(msg)
	local op = client.take(msg)
	if op == nil then
		return
	end
	if op == "ping" then
		if msg.ok then
			setStatus("ok", noctalia.tr("ui.panel.status.ok"))
		else
			setStatus("err", errText(msg.err))
		end
	elseif op == "task.create" then
		if msg.ok then
			snap.error = nil
			snap.outbox_error = nil
			if type(msg.data) == "table" and msg.data.queued then
				setStatus("warn", noctalia.tr("ui.panel.offline.queued"))
			else
				setStatus("ok", noctalia.tr("ui.panel.quick.sent"))
			end
			noctalia.notify(noctalia.tr("notify.created"))
		elseif msg.unknown_outcome then
			setStatus("warn", noctalia.tr("err.unknown_outcome"))
			noctalia.notifyError(noctalia.tr("notify.unknown"), noctalia.tr("err.unknown_outcome"))
		else
			setStatus("err", errText(msg.err))
			noctalia.notifyError(noctalia.tr("notify.failed"), errText(msg.err))
		end
		render()
	elseif op == "task.complete" or op == "task.reopen" or op == "task.delete" then
		if msg.ok then
			snap.error = nil
			if type(msg.data) == "table" and msg.data.queued then
				-- Nothing to undo: the close has not reached Todoist yet.
				undo = nil
				setStatus("warn", noctalia.tr("ui.panel.offline.queued"))
			else
				statusKind, statusText = nil, nil
			end
		elseif msg.unknown_outcome then
			-- The mutation may or may not have landed: re-read rather than
			-- retry, so we never close or reopen a task twice.
			setStatus("warn", noctalia.tr("err.unknown_outcome_refresh"))
			-- Undo is no longer safe: we don't know whether the action landed.
			undo = nil
			client.send("tasks.refresh", {})
		else
			setStatus("err", errText(msg.err))
			-- Complete failed: the task was never removed, so undo is moot.
			undo = nil
		end
		render()
	elseif op == "tasks.complete_many" then
		if msg.ok then
			local completed = (type(msg.data) == "table" and msg.data.completed) or {}
			if #completed > 0 then
				undo = { ids = completed, expiry = noctalia.nowMs() + UNDO_TTL_MS }
			end
			snap.error = nil
			statusKind, statusText = nil, nil
			clearSelection()
			mode = "list"
			render()
		elseif msg.unknown_outcome then
			setStatus("warn", noctalia.tr("err.unknown_outcome_refresh"))
			undo = nil
			clearSelection()
			mode = "list"
			client.send("tasks.refresh", {})
			render()
		else
			local doneIds = (type(msg.data) == "table" and msg.data.completed) or {}
			local failed = (type(msg.data) == "table" and msg.data.failed) or {}
			if #doneIds > 0 then
				undo = { ids = doneIds, expiry = noctalia.nowMs() + UNDO_TTL_MS }
			end
			if #failed > 0 then
				-- Keep the failures selected so a retry is one click away.
				selected = {}
				for _, f in ipairs(failed) do
					if f.id ~= nil then
						selected[tostring(f.id)] = true
					end
				end
				selectedCount = #failed
				setStatus("err", noctalia.tr("ui.panel.select.partial", { done = #doneIds, failed = #failed }))
			else
				setStatus("err", errText(msg.err))
				clearSelection()
			end
			render()
		end
	elseif op == "tasks.reopen_many" then
		if msg.ok then
			snap.error = nil
			statusKind, statusText = nil, nil
		else
			setStatus("err", errText(msg.err))
		end
		render()
	elseif op == "task.update" or op == "task.move" then
		if msg.ok then
			snap.error = nil
			statusKind, statusText = nil, nil
			editForm.onSaved()
		elseif msg.unknown_outcome then
			setStatus("warn", noctalia.tr("err.unknown_outcome_refresh"))
			client.send("tasks.refresh", {})
			render()
		else
			local msgText = errText(msg.err)
			editForm.setError(msgText)
			setStatus("err", msgText)
			render()
		end
	elseif op == "project.create" or op == "section.create" or op == "label.create" then
		local kind = op:match("^(%a+)%.create$")
		if msg.ok then
			snap.error = nil
			statusKind, statusText = nil, nil
			composer.onCreated(kind, msg.data)
		elseif msg.unknown_outcome then
			setStatus("warn", noctalia.tr("err.unknown_outcome"))
			render()
		else
			setStatus("err", errText(msg.err))
			render()
		end
	elseif op == "meta.load" then
		if not msg.ok then
			setStatus("warn", errText(msg.err))
		end
		render()
	elseif op == "tasks.search" then
		if not msg.ok then
			setStatus("err", errText(msg.err))
		else
			render()
		end
	elseif op == "tasks.fetch" or op == "tasks.refresh" then
		if msg.ok then
			snap.error = nil
			if statusKind ~= "ok" then
				statusText = nil
			end
		else
			setStatus("err", errText(msg.err))
		end
		render()
	end
end)

-- ── lifecycle ───────────────────────────────────────────────────
function onOpen(_context)
	open = true
	local current = noctalia.state.get("todoist")
	if type(current) == "table" then
		snap = current
	end

	-- Restore previous session state so the user can continue where they left off (Issue #2)
	local session = noctalia.state.get("panel_session")
	if type(session) == "table" then
		if session.mode and session.mode ~= "edit" and session.mode ~= "help" then
			mode = session.mode
		end
		if type(session.quickText) == "string" and session.quickText ~= "" then
			composer.setText(session.quickText)
		end
		if type(session.quickDesc) == "string" and session.quickDesc ~= "" then
			composer.setDescription(session.quickDesc)
		end
		if session.showQuickDesc ~= nil then
			composer.setShowDescription(session.showQuickDesc)
		end
	end

	-- Deep link from the launcher: switch to the task's project and reveal it.
	local focus = noctalia.state.get("open_task")
	if type(focus) == "table" and focus.id ~= nil then
		noctalia.state.set("open_task", nil)
		highlightId = tostring(focus.id)
		if type(focus.project_id) == "string" and focus.project_id ~= "" then
			mode = "list"
			client.send("tasks.fetch", { view = "project", project_id = focus.project_id })
		end
	end

	render()
end

function onClose()
	open = false
	client.abandon()
	if mode == "search" then
		mode = "list"
		searchText = ""
		searchSent = nil
		searchPendingAt = nil
		noctalia.setUpdateInterval(1000)
	end
	highlightId = nil
	actionId, actionHover = nil, nil
	expandedDescId = nil
	subtaskParentId = nil
	undo = nil
	clearSelection()

	-- Maintain session state across dismissals (Issue #2)
	noctalia.state.set("panel_session", {
		mode = (mode ~= "help") and mode or "list",
		view = snap.view,
		quickText = composer.text(),
		quickDesc = composer.description(),
		showQuickDesc = composer.showDescription(),
	})
end

function update()
	if not open then
		return
	end
	if client.watchdog() then
		setStatus("warn", noctalia.tr("err.timeout"))
		render()
	end
	-- Auto-expire the undo toast when the window has passed.
	if undo ~= nil and noctalia.nowMs() > undo.expiry then
		clearUndo()
	end

	-- Debounced server search: one request per pause in typing, never while a
	-- command is already in flight.
	if mode == "search" then
		local query = searchQuery()
		if query == "" then
			searchSent = nil
			searchPendingAt = nil
		elseif searchPendingAt ~= nil and query ~= searchSent
			and (noctalia.nowMs() - searchPendingAt) >= SEARCH_DEBOUNCE_MS then
			sendSearch()
		end
	end
end
