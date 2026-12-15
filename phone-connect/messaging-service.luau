--!nonstrict
-- Owns messaging state and the Python helper lifecycle. UI entries submit
-- commands through service.luau and observe the published pc.messaging snapshot.
local Model = require("./messaging-model.luau")
local MessagingService = {}

local HISTORY_PAGE_SIZE = 50
local REQUEST_TIMEOUT_MS = 15000
local SYNC_TIMEOUT_SECONDS = 12
local DEFERRED_REQUEST_TIMEOUT_SECONDS = 15
local WATCHDOG_TIMEOUT_SECONDS = 35
local SEND_CONFIRMATION_SECONDS = 30
local REFRESH_DELAY_SECONDS = 2
local REPLAY_DELAY_SECONDS = 6

-- Start one watcher per service. The caller must invoke tick once per second.
-- All tables below are session state; none are persisted to plugin storage.
function MessagingService.start(api, onConnection, onUnconfirmed)
	local devices = {}
	local pending = {}
	local results = {}
	local deferredRequests = {}
	local sendChecks = {}
	local nextSubmission = 0
	local firstSeen = {}
	local activeRequests = {}
	local finishRequest -- Signals may corroborate a send before its process exits.

	-- A daemon reset invalidates every request. A device epoch invalidates only
	-- requests for that phone; both are checked when asynchronous replies arrive.
	local generation = 0
	local lastHeartbeat = 0
	local watcherCheck
	local activeStream
	local watcherReady = false
	local streamStalled = false
	local command -- Forward declaration: ready events release deferred commands.

	local bridgeError = ""
	local bridgeStatus = "starting"
	local snapshotDirty = false
	local snapshotChunks = {}
	local snapshotChunkCount = 0
	local helperPath = api.pluginDir() .. "/bridge.py"

	local function now()
		return os.time()
	end

	-- Commands publish immediately; incoming signals share one publication per tick.
	local function publish()
		snapshotDirty = false
		api.state.set("pc.messaging", {
			devices = devices,
			pending = pending,
			results = results,
			error = bridgeError,
			bridgeStatus = bridgeStatus,
		})
	end

	local function deviceFor(id)
		if not devices[id] then
			devices[id] = Model.device()
		end
		return devices[id]
	end

	-- Checks outlive the input that created them. A subsequent submission can
	-- own this target by the time a phone record arrives.
	local function resolveSend(check, status)
		local target = check.target
		local device = devices[check.cmd.device]
		local copy = device.submissions[check.id]
		if status == "unconfirmed" then
			check.confirmBy = nil
			copy.status = status
		else
			sendChecks[check] = nil
			device.submissions[check.id] = nil
		end
		if pending[target] == check.slot or results[target] == check.slot then
			finishRequest(target, check.cmd, status == "sent", status, copy)
			check.slot = results[target]
		end
		snapshotDirty = true
	end

	local function invalidateSends(id)
		for check in pairs(sendChecks) do
			if not id or check.cmd.device == id then
				sendChecks[check] = nil
				if check.confirmBy then
					resolveSend(check, "unconfirmed")
				elseif not check.accepted then
					activeRequests[check.target] = nil
					finishRequest(
						check.target,
						check.cmd,
						false,
						"Connection changed; check the phone before retrying."
					)
				end
			end
		end
	end

	local function observeSend(id, message)
		-- Index each phone row once instead of copying the entire history into
		-- every outstanding check. Zero means cached before any send or claimed.
		local identity = message.thread .. ":" .. message.id
		firstSeen[id] = firstSeen[id] or {}
		local seen = firstSeen[id]
		seen[identity] = seen[identity] or nextSubmission
		if seen[identity] == 0 or (message.type ~= 2 and message.type ~= 5) then
			return
		end
		local match
		for check in pairs(sendChecks) do
			if
				check.cmd.device == id
				and check.serial <= seen[identity]
				and not check.observed
				and (not match or check.serial < match.serial)
				and Model.matchesSend(check.cmd, message, check.since)
			then
				match = check
			end
		end
		if match then
			-- One phone record must not corroborate two submissions. Also keep
			-- matches found only in a thread snapshot in the open history.
			seen[identity] = 0
			Model.reduce(devices[id], { type = "message", message = message })
			match.observed = message.type == 2 and "sent" or "failed"
			if match.accepted then
				resolveSend(match, match.observed)
			end
		end
	end

	-- Reduce a typed helper event without writing personal data to logs or disk.
	local function applyEvent(bridgeEvent)
		if type(bridgeEvent) ~= "table" then
			return
		end
		if bridgeEvent.type == "heartbeat" then
			return
		end
		if bridgeEvent.type == "ready" then
			bridgeError = ""
			bridgeStatus = "ready"
			watcherReady = true
			local waiting = deferredRequests
			deferredRequests = {}
			for target, item in pairs(waiting) do
				pending[target] = nil
				command(item.cmd)
			end
		elseif bridgeEvent.type == "reset" then
			invalidateSends()
			bridgeStatus = "starting"
			watcherReady = false
			generation = generation + 1
			for id, deviceState in pairs(devices) do
				deviceState.connected = false
				if onConnection then
					onConnection(id, false)
				end
			end
		elseif bridgeEvent.type == "removed" then
			invalidateSends(bridgeEvent.device)
			if onConnection then
				onConnection(bridgeEvent.device, false)
			end
			devices[bridgeEvent.device] = nil
			firstSeen[bridgeEvent.device] = nil
		elseif bridgeEvent.device then
			local deviceState = deviceFor(bridgeEvent.device)
			if
				bridgeEvent.type == "notification"
				or bridgeEvent.type == "notification_removed"
				or bridgeEvent.type == "notifications"
			then
				deviceState.notificationRevision = (deviceState.notificationRevision or 0) + 1
			end
			if bridgeEvent.type == "connection" and not bridgeEvent.connected then
				invalidateSends(bridgeEvent.device)
				deviceState.epoch = (deviceState.epoch or 0) + 1
			end
			Model.reduce(deviceState, bridgeEvent)
			if
				onConnection
				and (bridgeEvent.type == "connection" or bridgeEvent.type == "capabilities")
			then
				onConnection(bridgeEvent.device, deviceState.connected)
			end
			if bridgeEvent.type == "message" then
				observeSend(bridgeEvent.device, bridgeEvent.message)
				local thread = bridgeEvent.message.thread
				local history = deviceState.history[thread]
				if
					history
					and history.loading
					and #Model.sorted(deviceState.messages[thread])
						>= (history.start or 0) + HISTORY_PAGE_SIZE
				then
					history.loading = false
					history.incomplete = false
				end
			elseif bridgeEvent.type == "threads" then
				for _, message in ipairs(bridgeEvent.items or {}) do
					observeSend(bridgeEvent.device, message)
				end
			end
		elseif bridgeEvent.type == "error" then
			bridgeError = bridgeEvent.message or "Bridge failed"
		end
		-- Conversation sync can emit hundreds of signals. Publish their latest
		-- combined state on the service tick, rather than serializing and making
		-- every panel decode the entire history once per message. Commands still
		-- publish pending/results immediately so sends cannot be duplicated.
		snapshotDirty = true
	end

	local function decodeObject(raw)
		local ok, value = pcall(api.json.decode, raw or "")
		if ok and type(value) == "table" then
			return value
		end
		return nil
	end

	-- Stream frames arrive in order. Apply a large snapshot only after every
	-- fragment is present; a new first fragment replaces an incomplete frame.
	local function receiveStreamLine(line)
		local bridgeEvent = decodeObject(line)
		if bridgeEvent then
			lastHeartbeat = now()
		end
		if bridgeEvent and bridgeEvent.type == "chunk" then
			if bridgeEvent.index == 1 then
				snapshotChunks = {}
				snapshotChunkCount = bridgeEvent.count
			end
			if
				bridgeEvent.index ~= #snapshotChunks + 1
				or bridgeEvent.count ~= snapshotChunkCount
				or type(bridgeEvent.data) ~= "string"
			then
				snapshotChunks = {}
				snapshotChunkCount = 0
				return
			end
			table.insert(snapshotChunks, bridgeEvent.data)
			if #snapshotChunks < snapshotChunkCount then
				return
			end
			bridgeEvent = decodeObject(table.concat(snapshotChunks))
			snapshotChunks = {}
			snapshotChunkCount = 0
		end
		if bridgeEvent then
			if
				streamStalled
				and (
					bridgeEvent.type == "ready"
					or (bridgeEvent.type == "heartbeat" and bridgeEvent.ready)
				)
			then
				streamStalled = false
				applyEvent({ type = "ready" })
				for id in pairs(devices) do
					command({ op = "sync", device = id })
				end
				return
			end
			applyEvent(bridgeEvent)
		end
	end

	-- Start the long-running signal subscription after checking Python/Gio.
	-- No history command is released until the helper announces ready.
	local function startWatcher()
		if watcherCheck and now() < watcherCheck.deadline then
			return
		end
		local check = { deadline = now() + REQUEST_TIMEOUT_MS / 1000 }
		watcherCheck = check
		activeStream = nil
		lastHeartbeat = now()
		streamStalled = false
		watcherReady = false
		bridgeStatus = "starting"
		snapshotChunks = {}
		snapshotChunkCount = 0
		local launched = api.runAsync({ "python3", helperPath, "check" }, function(processResult)
			if watcherCheck ~= check then
				return
			end
			watcherCheck = nil
			local result = decodeObject(processResult and processResult.stdout)
			if not processResult or processResult.exitCode ~= 0 or not result or not result.ok then
				bridgeStatus = "unavailable"
				bridgeError = result and result.message
					or "Install Python 3 and PyGObject to use messages and notifications."
				lastHeartbeat = now()
				publish()
				return
			end
			local quoted = "'" .. helperPath:gsub("'", "'\\''") .. "'"
			activeStream = check
			local ok = api.runStream("exec python3 -u " .. quoted .. " watch", function(line)
				if activeStream == check then
					receiveStreamLine(line)
				end
			end)
			if not ok then
				bridgeStatus = "unavailable"
				bridgeError = "Could not start the KDE Connect bridge"
			end
			lastHeartbeat = now()
			publish()
		end, REQUEST_TIMEOUT_MS)
		if not launched then
			watcherCheck = nil
			bridgeStatus = "unavailable"
			lastHeartbeat = now()
			bridgeError = "Install Python 3 and PyGObject to use messages and notifications."
			publish()
		end
	end

	-- Park the submitted text behind a fresh native input. A failed phone
	-- record can restore it, and typing the next draft detaches it permanently.
	local function acceptSend(check)
		check.accepted = true
		if check.observed then
			resolveSend(check, check.observed)
			return
		end
		local cmd = check.cmd
		local device = devices[cmd.device]
		local thread = device.threads[cmd.thread]
		check.confirmBy = now() + SEND_CONFIRMATION_SECONDS
		check.refreshAt = now() + REFRESH_DELAY_SECONDS
		check.slot.confirming = true
		check.slot.submission = check.id
		device.submissions[check.id] = {
			id = check.id,
			serial = check.serial,
			target = check.target,
			thread = cmd.thread,
			destination = cmd.destination,
			addresses = thread and thread.addresses or { cmd.destination },
			body = cmd.text,
			date = check.since * 1000,
			outgoing = true,
			status = "submitted",
		}
		local drafts = api.state.get("pc.drafts") or {}
		local draft = drafts[check.target]
		if draft and draft.text == cmd.text then
			draft.submission = check.id
			draft.rev = (draft.rev or 0) + 1
			api.state.set("pc.drafts", drafts)
		end
		publish()
	end

	-- A read is never a send retry. Do not pass the text, disturb pagination
	-- or let a failed read replace the result of the original request.
	local function refreshSend(check)
		local cmd = check.cmd
		local read = {
			op = check.refreshed and "sms_recent" or "sms_refresh",
			device = cmd.device,
			thread = cmd.thread,
			destination = cmd.destination,
		}
		check.refreshAt = not check.refreshed and now() + REPLAY_DELAY_SECONDS or nil
		check.refreshed = true
		api.runAsync({ "python3", helperPath, "request", api.json.encode(read) }, function(result)
			if not sendChecks[check] or not result or result.exitCode ~= 0 then
				return
			end
			local reply = decodeObject(result.stdout)
			if reply and reply.ok then
				for _, event in ipairs(reply.events or {}) do
					if event.device == cmd.device and event.type == "message" then
						applyEvent(event)
					end
				end
			end
		end, REQUEST_TIMEOUT_MS)
	end

	finishRequest = function(target, command, ok, message, copy)
		pending[target] = nil
		results[target] = { ok = ok, message = message, requestId = command.requestId }
		if command.thread and (message == "sent" or message == "failed") then
			-- Render the status on the actual phone row, even if a newer
			-- incoming message is already at the bottom of the chat.
			results[target].inThread = true
		elseif message == "unconfirmed" and copy then
			results[target].submission = copy.id
		end
		if command.op == "sms_send" and message == "unconfirmed" and onUnconfirmed then
			onUnconfirmed(command.device)
		end
		if
			(ok and command.op == "notification_reply")
			or (command.op == "sms_send" and (ok or message == "failed"))
		then
			local drafts = api.state.get("pc.drafts") or {}
			local draft = drafts[target]
			if
				draft
				and draft.text == command.text
				and (not copy or draft.submission == copy.id)
			then
				draft.submission = nil
				if ok then
					draft.text = ""
				end
				if not copy or not ok then
					draft.rev = (draft.rev or 0) + 1
				end
				api.state.set("pc.drafts", drafts)
			end
		end
		publish()
	end

	-- One request per target may be pending. Capture connection identity before
	-- starting the process so a late reply cannot modify a reconnected device.
	command = function(cmd)
		local submitted = {}
		for key, value in pairs(cmd) do
			submitted[key] = value
		end
		cmd = submitted -- Keep submitted text stable if a caller reuses its table.
		local id = cmd.device
		if not id or id == "" then
			return
		end
		local deviceState = deviceFor(id)
		local target = cmd.target or (id .. ":" .. cmd.op)
		if pending[target] and not pending[target].confirming then
			return
		end
		if cmd.op == "sms_send" and Model.awaitingCopy(deviceState, target, cmd.text) then
			return
		end
		cmd.requestId = cmd.requestId or tostring(api.nowMs())
		-- A missing helper is local to the enhanced tabs. Fail commands promptly
		-- without starting another process or changing any retained draft.
		if bridgeStatus == "unavailable" then
			finishRequest(target, cmd, false, bridgeError)
			return
		end
		pending[target] = { requestId = cmd.requestId, since = now() }
		results[target] = nil
		-- The watcher announces ready only after subscribing. A panel can open
		-- while the helper is starting, so defer reads that depend on its signals.
		if
			not watcherReady
			and (
				cmd.op == "history"
				or cmd.op == "sync"
				or cmd.op == "contacts_sync"
				or cmd.op == "sms_send"
			)
		then
			deferredRequests[target] =
				{ cmd = cmd, deadline = now() + DEFERRED_REQUEST_TIMEOUT_SECONDS }
			publish()
			return
		end
		if cmd.op == "sync" then
			deviceState.status.messages = "loading"
			deviceState.syncDeadline = now() + SYNC_TIMEOUT_SECONDS
		end
		if cmd.op == "contacts_sync" then
			deviceState.status.contacts = "loading"
			deviceState.contactsDeadline = now() + SYNC_TIMEOUT_SECONDS
		end
		if cmd.op == "history" then
			local history = deviceState.history[cmd.thread] or {}
			history.loading = true
			history.deadline = now() + SYNC_TIMEOUT_SECONDS
			history.start = cmd.start or 0
			history.error = nil
			deviceState.history[cmd.thread] = history
		end
		publish()
		local request = { cmd = cmd, deadline = now() + REQUEST_TIMEOUT_MS / 1000 }
		if cmd.op == "sms_send" then
			-- A manual retry of identical text supersedes its old check. Keep
			-- the local copy, but don't let it claim the new send's phone row.
			for check in pairs(sendChecks) do
				if check.target == target and check.cmd.text == cmd.text then
					sendChecks[check] = nil
				end
			end
			nextSubmission = nextSubmission + 1
			request.id = "local:" .. tostring(nextSubmission)
			request.serial = nextSubmission
			request.target = target
			request.slot = pending[target]
			request.since = now()
			sendChecks[request] = true
		end
		local requestDeviceEpoch, requestGeneration, notificationRevision =
			deviceState.epoch or 0, generation, deviceState.notificationRevision or 0
		activeRequests[target] = request
		local launched = api.runAsync(
			{ "python3", helperPath, "request", api.json.encode(cmd) },
			function(processResult)
				if activeRequests[target] ~= request then
					return
				end
				activeRequests[target] = nil
				if
					generation ~= requestGeneration
					or (deviceState.epoch or 0) ~= requestDeviceEpoch
					or devices[id] ~= deviceState
				then
					sendChecks[request] = nil
					finishRequest(
						target,
						cmd,
						false,
						"Connection changed; check the phone before retrying."
					)
					return
				end
				local reply = decodeObject(processResult and processResult.stdout)
				local ok = processResult
					and processResult.exitCode == 0
					and reply
					and reply.ok == true
				if ok then
					for _, bridgeEvent in ipairs(reply.events or {}) do
						-- A notification can be dismissed while a snapshot is in flight.
						if
							bridgeEvent.type ~= "notifications"
							or (deviceState.notificationRevision or 0) == notificationRevision
						then
							applyEvent(bridgeEvent)
						end
					end
					if
						cmd.op == "sync"
						and deviceState.capabilities.messages
						and not next(deviceState.threads)
					then
						deviceState.status.messages = "loading"
					end
				else
					for _, bridgeEvent in ipairs((reply and reply.events) or {}) do
						if bridgeEvent.type == "connection" and bridgeEvent.connected == false then
							applyEvent(bridgeEvent)
						end
					end
					if cmd.op == "sync" then
						deviceState.status.messages = "failed"
						deviceState.syncDeadline = nil
					end
					if cmd.op == "contacts_sync" then
						deviceState.status.contacts = "failed"
						deviceState.contactsDeadline = nil
					end
					if cmd.op == "history" then
						local history = deviceState.history[cmd.thread]
						if history then
							history.loading = false
							history.error = true
						end
					end
				end
				if cmd.op == "sms_send" then
					if not sendChecks[request] then
						return -- A connection event already invalidated the request.
					end
					if ok then
						acceptSend(request)
						return
					end
					sendChecks[request] = nil
				end
				finishRequest(
					target,
					cmd,
					ok == true,
					ok and "accepted"
						or (
							reply and reply.message
							or "Request timed out or failed; check the phone before retrying."
						)
				)
			end,
			REQUEST_TIMEOUT_MS
		)
		if not launched then
			activeRequests[target] = nil
			sendChecks[request] = nil
			finishRequest(target, cmd, false, "Could not start Python 3")
		end
	end

	-- Expire loading indicators, flush signal batches, and recover a dead helper.
	local function tick()
		local changed = false
		for target, request in pairs(activeRequests) do
			if now() >= request.deadline then
				activeRequests[target] = nil
				sendChecks[request] = nil
				finishRequest(
					target,
					request.cmd,
					false,
					"Request timed out; check the phone before retrying."
				)
			end
		end
		for check in pairs(sendChecks) do
			if check.confirmBy and now() >= check.confirmBy then
				resolveSend(check, "unconfirmed")
			elseif check.confirmBy and check.refreshAt and now() >= check.refreshAt then
				refreshSend(check)
			end
		end
		for target, item in pairs(deferredRequests) do
			if now() >= item.deadline then
				deferredRequests[target] = nil
				finishRequest(
					target,
					item.cmd,
					false,
					"KDE Connect bridge is not ready. Refresh after it reconnects."
				)
			end
		end
		for _, deviceState in pairs(devices) do
			for _, pair in ipairs({
				{ "syncDeadline", "messages" },
				{ "contactsDeadline", "contacts" },
			}) do
				if deviceState[pair[1]] and now() >= deviceState[pair[1]] then
					deviceState[pair[1]] = nil
					if deviceState.status[pair[2]] == "loading" then
						deviceState.status[pair[2]] = "empty"
					end
					changed = true
				end
			end
			for thread, history in pairs(deviceState.history) do
				if history.loading and now() >= history.deadline then
					history.loading = false
					local count = #Model.sorted(deviceState.messages[thread])
					history.loaded = count
					-- A short page may be a slow phone, so keep Load older available.
					history.incomplete = count < (history.start or 0) + HISTORY_PAGE_SIZE
					changed = true
				end
			end
		end
		if changed or snapshotDirty then
			publish()
		end
		if now() - lastHeartbeat > WATCHDOG_TIMEOUT_SECONDS then
			local inspectedAt = now()
			lastHeartbeat = inspectedAt
			if watcherReady then
				-- A live helper process is not proof that subscriptions still work.
				-- Defer signal-dependent commands until the stream has recovered.
				-- The helper exits on a prolonged stall and is restarted below.
				streamStalled = true
				applyEvent({ type = "reset" })
				bridgeError = "Phone connection updates stopped. Refresh to reconnect."
				publish()
			end
			api.processMatches(function(running)
				if not running and lastHeartbeat == inspectedAt then
					startWatcher()
				end
			end, helperPath, "watch")
		end
	end

	startWatcher()
	return {
		command = command,
		tick = tick,
		ready = function()
			return watcherReady
		end,
		connection = function(id, connected)
			local deviceState = deviceFor(id)
			if not connected and deviceState.connected then
				applyEvent({ type = "connection", device = id, connected = false })
			elseif connected and not deviceState.connected and watcherReady then
				command({ op = "sync", device = id })
			end
		end,
	}
end

return MessagingService
