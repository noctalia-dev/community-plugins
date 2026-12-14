--!nonstrict
-- lib/reminder_engine.luau
-- Service-side reminder policy: when to refresh, when to toast, and how the
-- toast buttons behave. The ledger and the due-date math live in
-- lib/reminders.luau; this module only decides what the user should see.
--
-- Notifications are toast-only (documented Noctalia behaviour), so an overdue
-- task is announced at most once per day and timed reminders never repeat for
-- the same due date. The dedupe ledger is what makes a restart or a wake from
-- sleep silent.
local reminders = require("./reminders.luau")

local M = {}

-- One cheap combined filter request every five minutes while reminders are on.
M.REFRESH_MS = 5 * 60 * 1000
-- After a sleep the first tick can see hours of missed due times. At most this
-- many are shown as individual toasts; the rest collapse into one summary.
M.MAX_CATCHUP = 3
M.SNOOZE_MS = 10 * 60 * 1000
M.RECENT_MS = 24 * 60 * 60 * 1000

-- env: cfg(key), nowMs(), notify(title, body, options), openPanel()
function M.new(env)
	local self = {
		env = env,
		ledger = reminders.load(),
		last_refresh = nil,
		last_tasks = {},
	}

	reminders.prune(self.ledger, env.nowMs())

	function self.enabled()
		return env.cfg("reminders_enabled") == true
	end

	function self.leadMs()
		local n = tonumber(env.cfg("reminder_lead_minutes"))
		if n == nil or n < 0 then
			n = 15
		end
		return math.floor(n) * 60 * 1000
	end

	function self.refreshDue(now)
		return self.last_refresh == nil or (now - self.last_refresh) >= M.REFRESH_MS
	end

	function self.markRefreshed(now)
		self.last_refresh = now
	end

	-- A wake from sleep may have skipped several refresh windows.
	function self.invalidate()
		self.last_refresh = nil
	end

	function self.save()
		reminders.save(self.ledger)
	end

	local function projectOf(task, projectName)
		local name = type(task.project_id) == "string" and projectName(task.project_id) or nil
		return name
	end

	local function bodyFor(task, projectName)
		local parts = {}
		local name = projectOf(task, projectName)
		if name ~= nil and name ~= "" then
			parts[#parts + 1] = name
		end
		local due = reminders.dueLabel(task.due)
		if due ~= nil and due ~= "" then
			parts[#parts + 1] = due
		end
		return table.concat(parts, " · ")
	end

	local function taskOptions(taskId)
		return {
			actions = {
				{ id = "complete", label = noctalia.tr("notify.complete") },
				{ id = "snooze", label = noctalia.tr("notify.snooze") },
				{ id = "open", label = noctalia.tr("notify.open") },
			},
			onAction = "onReminderAction",
			context = tostring(taskId),
		}
	end

	function self.snooze(taskId)
		local id = tostring(taskId)
		for _, t in ipairs(self.last_tasks or {}) do
			if type(t) == "table" and tostring(t.id) == id and type(t.due) == "table" then
				local key = reminders.key("due", t.id, t.due.date)
				reminders.snooze(self.ledger, key, env.nowMs(), M.SNOOZE_MS)
				self.save()
				return true
			end
		end
		return false
	end

	-- tasks: the combined overdue/today/tomorrow read.
	function self.evaluate(tasks, projectName)
		if not self.enabled() then
			self.last_tasks = {}
			return 0
		end
		local now = env.nowMs()
		self.last_tasks = tasks or {}
		local groups = reminders.classify(self.last_tasks, now)
		local lead = self.leadMs()
		local fired = 0

		-- ── timed reminders ──────────────────────────────────────
		local pending = {}
		for _, item in ipairs(groups.timed) do
			local entry = self.ledger[item.key]
			if reminders.canFire(entry, now)
				and now >= (item.due_ms - lead)
				and now <= (item.due_ms + M.RECENT_MS)
			then
				pending[#pending + 1] = item
			end
		end
		local shown = math.min(#pending, M.MAX_CATCHUP)
		for i = 1, shown do
			local item = pending[i]
			reminders.mark(self.ledger, item.key, now)
			env.notify(item.task.content or noctalia.tr("ui.panel.title"), bodyFor(item.task, projectName), taskOptions(item.task.id))
			fired = fired + 1
		end
		if #pending > shown then
			-- Everything beyond the cap is acknowledged silently by the ledger;
			-- one summary toast says how much was missed.
			for i = shown + 1, #pending do
				reminders.mark(self.ledger, pending[i].key, now)
			end
			env.notify(
				noctalia.tr("notify.overdue_title", { count = #pending - shown }),
				noctalia.tr("notify.missed", { count = #pending - shown }),
				{ actions = { { id = "open", label = noctalia.tr("notify.open") } }, onAction = "onReminderAction", context = "" }
			)
			fired = fired + 1
		end

		local day = reminders.localDayKey(now)

		-- ── daily overdue digest ─────────────────────────────────
		if env.cfg("daily_digest") ~= false then
			local key = reminders.key("overdue", day, "")
			if reminders.clockReached(now, env.cfg("digest_time")) and reminders.canFire(self.ledger[key], now) then
				reminders.mark(self.ledger, key, now)
				local count = #groups.overdue
				if count > 0 then
					local titles = {}
					for i = 1, math.min(count, 3) do
						titles[#titles + 1] = groups.overdue[i].content or ""
					end
					local body = table.concat(titles, ", ")
					if count > 3 then
						body = body .. " …"
					end
					env.notify(
						noctalia.tr("notify.overdue_title", { count = count }),
						noctalia.tr("notify.overdue_body", { titles = body }),
						{ actions = { { id = "open", label = noctalia.tr("notify.open") } }, onAction = "onReminderAction", context = "" }
					)
					fired = fired + 1
				end
			end
		end

		-- ── optional tomorrow preview ────────────────────────────
		if env.cfg("tomorrow_preview") == true then
			local key = reminders.key("tomorrow", day, "")
			if reminders.clockReached(now, env.cfg("digest_time")) and reminders.canFire(self.ledger[key], now) then
				reminders.mark(self.ledger, key, now)
				local count = #groups.tomorrow
				if count > 0 then
					env.notify(
						noctalia.tr("notify.tomorrow_title"),
						noctalia.tr("notify.tomorrow_body", { count = count }),
						{ actions = { { id = "open", label = noctalia.tr("notify.open") } }, onAction = "onReminderAction", context = "" }
					)
					fired = fired + 1
				end
			end
		end

		if fired > 0 then
			reminders.prune(self.ledger, now)
			self.save()
		end
		return fired
	end

	return self
end

return M
