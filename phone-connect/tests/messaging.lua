local directory = arg[1] or "phone-connect"
local Model = assert(loadfile(directory .. "/messaging-model.luau"))()
local d = Model.device()
Model.reduce(d, {
	type = "capabilities",
	connected = true,
	capabilities = { messages = true, contacts = true, notifications = true },
})
local function message(id, date, text)
	return {
		id = id,
		thread = "42",
		date = date,
		body = text,
		addresses = { "+15550100" },
		outgoing = false,
	}
end
Model.reduce(
	d,
	{ type = "contacts", items = { { id = "c", name = "Alex", numbers = { "+1 (555) 0100" } } } }
)
Model.reduce(d, { type = "message", message = message("2", 200, "newer") })
Model.reduce(d, { type = "message", message = message("1", 100, "older 🐈") })
Model.reduce(d, { type = "message", message = message("2", 200, "updated") })
assert(#Model.sorted(d.messages["42"]) == 2, "Duplicate messages must merge")
assert(d.threads["42"].body == "updated", "Older history cannot replace the latest preview")
assert(Model.sorted(d.messages["42"], true)[1].id == "1")
assert(Model.title(d, d.threads["42"]) == "Alex")
assert(Model.matches(d, d.threads["42"], "older 🐈"), "Search includes fetched messages")
assert(Model.matches(d, d.threads["42"], "alex"))
Model.reduce(d, { type = "threads", items = {} })
assert(d.threads["42"], "A late empty snapshot must not erase a new message")
table.insert(d.contacts, { name = "Different person", numbers = { "+15550100" } })
assert(
	Model.name(d.contacts, "+15550100") == "+15550100",
	"Ambiguous contacts must retain the number"
)
Model.reduce(d, { type = "notification", notification = { id = "1", title = "hello" } })
Model.reduce(d, { type = "notification_removed", id = "1" })
assert(next(d.notifications) == nil)
Model.reduce(d, { type = "connection", connected = false })
assert(not d.connected and d.messages["42"], "Offline retains session history")
Model.reduce(d, { type = "thread_removed", thread = "42" })
assert(d.messages["42"] == nil and d.threads["42"] == nil)
local candidate = message("new", 100000, "hello")
candidate.type = 2
assert(Model.matchesSend({ destination = "+1 (555) 0100", text = "hello" }, candidate, 100))
assert(not Model.matchesSend({ destination = "5550100", text = "hello" }, candidate, 100))
candidate.addresses = { "+15550100", "456" }
assert(
	not Model.matchesSend({ destination = "+15550100", text = "hello" }, candidate, 100),
	"A group record cannot confirm a single-recipient send"
)

-- Exercise the service with queued callbacks, including a switch/reconnect while a send is pending.
local state, callbacks, streams, tokens = {}, {}, {}, {}
local publications = 0
local clock = 100
local connections = {}
local suspects = {}
local api = {
	state = {
		get = function(k)
			return state[k]
		end,
		set = function(k, v)
			state[k] = v
			if k == "pc.messaging" then
				publications = publications + 1
			end
		end,
	},
	pluginDir = function()
		return directory
	end,
	nowMs = function()
		return clock * 1000
	end,
	json = {
		encode = function(v)
			local key = tostring(#tokens + 1)
			tokens[#tokens + 1] = v
			return key
		end,
		decode = function(v)
			return tokens[tonumber(v)]
		end,
	},
	runAsync = function(argv, cb)
		table.insert(callbacks, { argv = argv, cb = cb })
		return true
	end,
	runStream = function(_, cb)
		table.insert(streams, cb)
		return true
	end,
	processMatches = function(cb)
		cb(false)
	end,
}
local env = setmetatable({
	os = {
		time = function()
			return clock
		end,
	},
	require = function()
		return Model
	end,
}, { __index = _G })
local service = assert(loadfile(directory .. "/messaging-service.luau", "t", env))().start(
	api,
	function(id, connected)
		connections[id] = connected
	end,
	function(id)
		table.insert(suspects, id)
	end
)
local function complete(ok, events)
	local item = table.remove(callbacks, 1)
	item.cb({
		exitCode = ok and 0 or 1,
		stdout = api.json.encode({
			ok = ok,
			events = events or {},
			message = ok and nil or "Test failure",
		}),
	})
	return item
end
complete(true)
local function emit(e)
	streams[1](api.json.encode(e))
	service.tick()
end
service.command({ op = "history", device = "a", thread = "42" })
assert(#callbacks == 0, "History must wait until the watcher subscribes")
emit({ type = "ready" })
assert(#callbacks == 1, "Ready must release deferred history requests")
complete(true)
emit({ type = "capabilities", device = "a", connected = true, capabilities = { messages = true } })
local before = publications
for i = 1, 700 do
	local m = message(tostring(i), i, "Sync preview")
	m.thread = tostring(i)
	streams[1](api.json.encode({ type = "message", device = "a", message = m }))
end
assert(publications == before, "A sync burst must not publish the full history for each message")
service.tick()
assert(
	publications == before + 1 and state["pc.messaging"].devices.a.threads["700"],
	"One tick must publish all messages in the burst"
)
local framed = message("framed", 701, "Large snapshot")
framed.thread = "framed"
local token = api.json.encode({ type = "threads", device = "a", items = { framed } })
streams[1](api.json.encode({ type = "chunk", index = 1, count = 2, data = token:sub(1, 1) }))
service.tick()
assert(
	not state["pc.messaging"].devices.a.threads.framed,
	"Incomplete frames must not publish a partial snapshot"
)
streams[1](api.json.encode({ type = "chunk", index = 2, count = 2, data = token:sub(2) }))
service.tick()
assert(
	state["pc.messaging"].devices.a.threads.framed,
	"Complete frames must reconstruct and apply the snapshot"
)
state["pc.drafts"] = { ["a:sms:42"] = { text = "Keep this", rev = 0 } }
local command =
	{ op = "sms_send", device = "a", thread = "42", text = "Keep this", target = "a:sms:42" }
service.command(command)
service.command(command)
assert(#callbacks == 1, "Duplicate send must be blocked")
assert(callbacks[1].argv[1] == "python3" and type(callbacks[1].argv) == "table")
complete(false)
assert(state["pc.drafts"]["a:sms:42"].text == "Keep this", "Failed send must retain text")
assert(not state["pc.messaging"].results["a:sms:42"].ok)
emit({ type = "notification", device = "a", notification = { id = "n", title = "temporary" } })
service.command({ op = "sync", device = "a" })
emit({ type = "notification_removed", device = "a", id = "n" })
complete(
	true,
	{ { type = "notifications", device = "a", items = { { id = "n", title = "stale" } } } }
)
assert(
	not state["pc.messaging"].devices.a.notifications.n,
	"A late snapshot cannot resurrect a dismissed notification"
)
local cached = message("cached", clock * 1000, command.text)
cached.type = 2
emit({ type = "threads", device = "a", items = { cached } })
service.command(command)
emit({ type = "capabilities", device = "b", connected = true, capabilities = { messages = true } })
complete(true)
assert(
	state["pc.drafts"]["a:sms:42"].text == "Keep this",
	"Backend acceptance must retain SMS text"
)
assert(state["pc.messaging"].pending["a:sms:42"].confirming, "Wait for the phone after acceptance")
local session = state["pc.messaging"]
local submitted = session.pending["a:sms:42"].submission
assert(session.devices.a.submissions[submitted].status == "submitted")
assert(state["pc.drafts"]["a:sms:42"].submission == submitted)
service.command(command)
assert(#callbacks == 0, "Do not resend identical text during background confirmation")
emit({ type = "message", device = "a", message = cached })
assert(session.pending["a:sms:42"], "A replay of a cached row cannot corroborate a new send")
local function sent(id, kind, thread, text, date)
	local m = message(id, date or clock * 1000, text or "Keep this")
	m.type = kind or 2
	m.thread = thread or "42"
	m.outgoing = true
	return { type = "message", device = "a", message = m }
end
emit(sent("wrong-thread", 2, "99"))
emit(sent("old", 2, "42", nil, 1))
emit(sent("outbox", 4))
assert(
	state["pc.messaging"].pending["a:sms:42"],
	"Wrong thread, old and outbox records cannot corroborate sent SMS"
)
emit(sent("confirmed"))
assert(not session.devices.a.submissions[submitted], "The real message replaces its local copy")
assert(state["pc.drafts"]["a:sms:42"].text == "", "Result belongs to original device")
assert(state["pc.drafts"]["a:sms:42"].rev == 1, "Success must re-key the uncontrolled input")
assert(state["pc.messaging"].results["a:sms:42"].message == "sent")

-- A vanished process callback must not leave the composer locked forever, and
-- cannot complete a newer request after its own deadline has expired.
state["pc.drafts"]["a:sms:42"].text = "Keep this"
service.command(command)
clock = clock + 16
emit({ type = "heartbeat" })
assert(not state["pc.messaging"].pending["a:sms:42"])
assert(state["pc.drafts"]["a:sms:42"].text == "Keep this")
service.command(command)
complete(true) -- Late callback from the expired request.
assert(
	state["pc.messaging"].pending["a:sms:42"]
		and not state["pc.messaging"].pending["a:sms:42"].confirming
)
emit(sent("before-return"))
complete(true)
assert(
	state["pc.messaging"].results["a:sms:42"].message == "sent",
	"Handle phone events before the process returns"
)

state["pc.drafts"]["a:sms:42"].text = "Keep this"
service.command(command)
complete(true)
clock = clock + 2
service.tick()
local refresh = api.json.decode(callbacks[1].argv[4])
assert(refresh.op == "sms_refresh" and refresh.thread == "42" and refresh.device == "a")
assert(not refresh.text and not refresh.attachment, "Confirmation checks must omit SMS content")
complete(false)
assert(session.pending["a:sms:42"].confirming, "A failed history read isn't a send failure")
clock = clock + 6
service.tick()
local replay = api.json.decode(callbacks[1].argv[4])
assert(replay.op == "sms_recent" and replay.thread == "42" and not replay.text)
complete(true)
assert(not session.devices.a.history["42"], "Confirmation checks cannot change page offsets")
local missing = session.pending["a:sms:42"].submission
clock = clock + 31
emit({ type = "heartbeat" })
assert(state["pc.messaging"].results["a:sms:42"].message == "unconfirmed")
assert(session.devices.a.submissions[missing].status == "unconfirmed")
assert(#suspects == 1 and suspects[1] == "a", "An unconfirmed SMS must schedule a health check")
assert(
	not state["pc.messaging"].pending["a:sms:42"] and #callbacks == 0,
	"No automatic resend on confirmation timeout"
)
assert(state["pc.drafts"]["a:sms:42"].text == "Keep this")
emit(sent("late-phone-record"))
assert(state["pc.drafts"]["a:sms:42"].text == "", "A late phone record still corroborates the send")
assert(not session.devices.a.submissions[missing])

state["pc.drafts"]["a:sms:42"].text = "Keep this"
service.command(command)
complete(true)
emit(sent("failed", 5))
assert(not state["pc.messaging"].results["a:sms:42"].ok)
assert(state["pc.drafts"]["a:sms:42"].text == "Keep this")
assert(not state["pc.drafts"]["a:sms:42"].submission, "An explicit failure restores the input")

service.command(command)
complete(true)
state["pc.drafts"]["a:sms:42"].text = "An edited draft"
emit(sent("sent-after-edit"))
assert(
	state["pc.drafts"]["a:sms:42"].text == "An edited draft",
	"Confirmation cannot clear edited text"
)

-- Two different texts can be handed off in quick succession. An earlier
-- confirmation must not complete the newer request, even within one tick.
local target = "a:sms:42"
state["pc.drafts"][target] = { text = "Keep this", rev = 10 }
service.command(command)
complete(true)
local firstCopy = session.pending[target].submission
state["pc.drafts"][target] = { text = "Second", rev = 11 }
service.command({ op = "sms_send", device = "a", target = target, thread = "42", text = "Second" })
assert(#callbacks == 1, "A new text can be sent without waiting for a phone echo")
complete(true)
local secondCopy = session.pending[target].submission
assert(secondCopy ~= firstCopy and session.devices.a.submissions[firstCopy])
local snapshot = sent("snapshot-only").message
emit({ type = "threads", device = "a", items = { snapshot } })
assert(session.devices.a.messages["42"]["snapshot-only"], "Snapshot confirmations enter history")
assert(not session.devices.a.submissions[firstCopy])
assert(
	session.pending[target].submission == secondCopy and state["pc.drafts"][target].text == "Second"
)
emit(sent("second", 2, "42", "Second"))
assert(not session.pending[target] and not session.devices.a.submissions[secondCopy])
assert(state["pc.drafts"][target].text == "")

-- A brand new recipient has no thread to refresh. A replayed message from
-- the helper may be the only indication that the phone recorded the SMS.
local newTarget = "a:sms:new:+15550100"
service.command({
	op = "sms_send",
	device = "a",
	destination = "+15550100",
	text = "First",
	target = newTarget,
})
complete(true)
local newCopy = session.pending[newTarget].submission
assert(Model.timeline(session.devices.a, newTarget, nil)[1].id == newCopy)
clock = clock + 2
service.tick()
local read = api.json.decode(complete(true).argv[4])
assert(read.op == "sms_refresh" and not read.thread)
clock = clock + 6
service.tick()
read = api.json.decode(complete(true, { sent("new", 2, "51", "First") }).argv[4])
assert(read.op == "sms_recent" and read.destination == "+15550100")
assert(session.results[newTarget].message == "sent" and not session.devices.a.submissions[newCopy])

-- A thread composer and a new-message composer can address the same person.
-- Repeated signals for one phone row must not confirm both submissions.
service.command({ op = "sms_send", device = "a", thread = "42", text = "same", target = "a:one" })
service.command({
	op = "sms_send",
	device = "a",
	destination = "+15550100",
	text = "same",
	target = "a:two",
})
complete(true)
complete(true)
emit(sent("one-record", 2, "42", "same"))
emit(sent("one-record", 2, "42", "same"))
local remaining = state["pc.messaging"].pending
assert(
	(remaining["a:one"] ~= nil) ~= (remaining["a:two"] ~= nil),
	"One record can corroborate only one send, even when repeated"
)
emit(sent("second-record", 2, "42", "same"))
assert(not remaining["a:one"] and not remaining["a:two"])

state["pc.drafts"]["a:sms:42"].text = "Keep this"
service.command(command)
emit({ type = "connection", device = "a", connected = false })
complete(true)
assert(state["pc.drafts"]["a:sms:42"].text == "Keep this", "Stale result must not clear draft")
assert(not state["pc.messaging"].results["a:sms:42"].ok)
emit(sent("after-disconnect"))
assert(
	state["pc.drafts"]["a:sms:42"].text == "Keep this",
	"Old-connection signals cannot clear a draft"
)
service.connection("b", false)
service.tick()
assert(
	not state["pc.messaging"].devices.b.connected,
	"Device polling must update messaging connection state"
)
assert(connections.b == false, "Connection updates must reach device surfaces")
emit({ type = "reset" })
assert(not state["pc.messaging"].devices.b.connected)
clock = clock + 40
service.tick()
assert(#callbacks == 1, "Dead stream should be restarted")

-- A process that is still running can have a stalled event stream. Stop sends,
-- retain drafts and recover reads when stream heartbeats resume.
complete(true)
local replacement = streams[2]
replacement(api.json.encode({ type = "ready" }))
replacement(api.json.encode({
	type = "capabilities",
	device = "a",
	connected = true,
	capabilities = { messages = true },
}))
api.processMatches = function(cb)
	cb(true)
end
clock = clock + 40
service.tick()
assert(not state["pc.messaging"].devices.a.connected)
assert(state["pc.messaging"].bridgeStatus == "starting")
service.command(command)
assert(#callbacks == 0, "A stalled stream must defer SMS until subscriptions resume")
replacement(api.json.encode({ type = "heartbeat", ready = false }))
service.tick()
assert(state["pc.messaging"].bridgeStatus == "starting")
assert(#callbacks == 0, "A heartbeat without daemon readiness must keep requests deferred")
replacement(api.json.encode({ type = "heartbeat", ready = true }))
service.tick()
assert(state["pc.messaging"].bridgeStatus == "ready")
assert(#callbacks > 0, "A resumed stream must release deferred requests and resync")
emit({ type = "reset" })
assert(state["pc.messaging"].bridgeStatus == "ready", "Ignore events from a replaced stream")
api.processMatches = function(cb)
	cb(false)
end

-- Dependency failures are published separately from phone connection state.
state, callbacks, streams = {}, {}, {}
service = assert(loadfile(directory .. "/messaging-service.luau", "t", env))().start(api)
complete(false)
assert(state["pc.messaging"].bridgeStatus == "unavailable")
assert(state["pc.messaging"].error == "Test failure")
assert(#streams == 0, "A failed dependency probe must not start a watcher")
state["pc.drafts"] = { ["a:sms:42"] = { text = "Keep this", rev = 0 } }
service.command(command)
assert(#callbacks == 0, "Unavailable helper must reject commands without spawning")
assert(not state["pc.messaging"].results["a:sms:42"].ok)
assert(state["pc.drafts"]["a:sms:42"].text == "Keep this")
clock = clock + 40
service.tick()
complete(true)
emit({ type = "ready" })
assert(state["pc.messaging"].bridgeStatus == "ready", "Installing dependencies must recover")
assert(state["pc.messaging"].error == "")

state, callbacks, streams = {}, {}, {}
service = assert(loadfile(directory .. "/messaging-service.luau", "t", env))().start(api)
clock = clock + 40
service.tick()
assert(#callbacks == 2, "A lost dependency check callback must allow another attempt")
complete(true)
assert(#streams == 0, "A late dependency callback cannot start an extra watcher")
complete(true)
assert(#streams == 1, "The replacement dependency check starts one watcher")

api.runAsync = function()
	return false
end
service = assert(loadfile(directory .. "/messaging-service.luau", "t", env))().start(api)
assert(state["pc.messaging"].bridgeStatus == "unavailable", "Missing Python must be visible")
assert(state["pc.messaging"].error:find("Python 3", 1, true))
print("Messaging model and service regressions passed")
