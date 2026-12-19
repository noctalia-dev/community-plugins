--!nonstrict
-- Queue service: the single owner of Anki state.
--
-- It builds a review queue itself from the configured decks (or a custom
-- Anki search query) using findCards/cardsInfo, grades with answerCards,
-- and suspends with suspend. None of the gui* actions are used, so Anki's
-- reviewer never needs to be open; Anki just has to be running so that
-- AnkiConnect answers.
--
-- Widget and panel only read the snapshot published to noctalia.state and
-- send commands back through it. That keeps exactly one place where a
-- card can be answered twice by accident.

local anki = require("./lib/anki.luau")

local SNAPSHOT_KEY = "anki_snapshot"
local COMMAND_KEY = "anki_command"

local startedAt = os.time()
local queue = {} -- card ids, queue[1] is the current card
local currentInfo = nil -- cardsInfo record for queue[1], cached
local busy = false -- an answer/suspend/bury is in flight
local refreshing = false
local lastCommandSeq = 0
local lastMessage = nil
local deckWarning = nil
local pendingRetry = nil
local answeredRecently = nil -- { cardId, at }: deprioritized after grading -- { cardId, ease } after a "not at top of queue" error
local maybeRetry -- forward declaration, defined below
local answerCard -- forward declaration, defined below

-- Cards buried from the panel. AnkiConnect has no bury action, so bury is
-- plugin-local: the card is hidden from this queue until the next 04:00
-- (Anki's default day rollover). It stays due in Anki's own GUI.
-- Persisted so a shell restart does not resurrect it.
local buriedUntil = {} -- [tostring(cardId)] = epoch

local function buriedPath()
	local dir = noctalia.pluginDataDir()
	if not dir then
		return nil
	end
	return dir .. "/buried.json"
end

local function loadBuried()
	local path = buriedPath()
	if not path then
		return
	end
	local raw = noctalia.readFile(path)
	if not raw then
		return
	end
	local data = noctalia.json.decode(raw)
	if type(data) == "table" then
		buriedUntil = data
	end
end

local function saveBuried()
	local path = buriedPath()
	if path then
		noctalia.writeFile(path, noctalia.json.encode(buriedUntil))
	end
end

local function isLocallyBuried(cardId)
	local until_ = buriedUntil[tostring(cardId)]
	return until_ ~= nil and until_ > os.time()
end

local function nextRollover()
	local t = os.date("*t")
	local today4 = os.time({ year = t.year, month = t.month, day = t.day, hour = 4, min = 0, sec = 0 })
	if os.time() < today4 then
		return today4
	end
	return today4 + 24 * 60 * 60
end

local function publish(status, message)
	local text = nil
	local answer = nil
	if status == "ok" and currentInfo then
		text = anki.render(noctalia.getConfig("format"), currentInfo)
		if text == "" then
			text = currentInfo.deckName or "Anki"
		end
		answer = anki.render(noctalia.getConfig("answer_format"), currentInfo)
		if answer == "" then
			answer = text
		end
	end
	noctalia.state.set(SNAPSHOT_KEY, {
		status = status, -- ok | idle | offline | error | unconfigured
		text = text,
		answer = answer,
		cardId = currentInfo and currentInfo.cardId or nil,
		deckName = currentInfo and currentInfo.deckName or nil,
		remaining = #queue,
		busy = busy,
		message = message or lastMessage or deckWarning,
	})
end

local function configuredDecks()
	local decks = noctalia.getConfig("decks")
	local out = {}
	if type(decks) == "table" then
		for _, name in ipairs(decks) do
			if type(name) == "string" and anki.trim(name) ~= "" then
				table.insert(out, anki.trim(name))
			end
		end
	elseif type(decks) == "string" and anki.trim(decks) ~= "" then
		-- Tolerate a hand-edited config that used a plain string.
		for part in decks:gmatch("[^;]+") do
			if anki.trim(part) ~= "" then
				table.insert(out, anki.trim(part))
			end
		end
	end
	return out
end

-- Runs findCards jobs one after another (AnkiConnect is a single local
-- server; parallel bursts only make ordering harder to reason about).
-- jobs: { { query = ..., cap = number|nil, bucket = table }, ... }
-- Each bucket receives its job's ids, capped, in Anki's returned order.
local function runJobs(jobs, index, done)
	if index > #jobs then
		done(nil)
		return
	end
	local job = jobs[index]
	anki.request("findCards", { query = job.query }, function(ids, err)
		if err then
			done(err)
			return
		end
		if type(ids) == "table" then
			local added = 0
			for _, id in ipairs(ids) do
				if job.cap and added >= job.cap then
					break
				end
				table.insert(job.bucket, id)
				added = added + 1
			end
		end
		runJobs(jobs, index + 1, done)
	end)
end

-- Fetches cardsInfo for queue[1] if we do not already have it, then
-- publishes. A card that vanished (deleted/suspended elsewhere) is
-- dropped and the next one tried.
local function showCurrent()
	if #queue == 0 then
		currentInfo = nil
		publish("idle", nil)
		return
	end
	if currentInfo and currentInfo.cardId == queue[1] then
		publish("ok", nil)
		maybeRetry()
		return
	end
	local wanted = queue[1]
	anki.request("cardsInfo", { cards = { wanted } }, function(result, err)
		if err then
			publish("error", err)
			return
		end
		local info = type(result) == "table" and result[1] or nil
		if not info or not info.cardId then
			table.remove(queue, 1)
			currentInfo = nil
			showCurrent()
			return
		end
		-- The queue may have moved on while the request was in flight.
		if queue[1] ~= wanted then
			showCurrent()
			return
		end
		currentInfo = info
		publish("ok", nil)
		maybeRetry()
	end)
end

local function buildQueue(decks, statsByDeck, customQuery)
	local includeNew = noctalia.getConfig("include_new") ~= false
	local respectLimits = noctalia.getConfig("respect_limits") ~= false
	local jobs = {}
	local buckets = {} -- one ordered id list per deck (or one for custom query)

	if customQuery ~= "" then
		local bucket = {}
		table.insert(buckets, bucket)
		table.insert(jobs, {
			query = "(" .. customQuery .. ") -is:suspended -is:buried",
			cap = nil,
			bucket = bucket,
		})
	else
		for _, deck in ipairs(decks) do
			local bucket = {}
			table.insert(buckets, bucket)
			local base = anki.deckQuery(deck) .. " -is:suspended -is:buried"
			local stats = statsByDeck and statsByDeck[deck] or nil
			-- Learning cards whose step timer has passed, then due reviews,
			-- then new cards. That mirrors Anki's own session order.
			table.insert(jobs, { query = base .. " is:learn is:due", cap = nil, bucket = bucket })
			table.insert(jobs, {
				query = base .. " is:review is:due",
				cap = (respectLimits and stats) and stats.review_count or nil,
				bucket = bucket,
			})
			if includeNew then
				table.insert(jobs, {
					query = base .. " is:new",
					cap = (respectLimits and stats) and stats.new_count or nil,
					bucket = bucket,
				})
			end
		end
	end

	runJobs(jobs, 1, function(err)
		refreshing = false
		if err then
			publish("error", err)
			return
		end

		local seen = {}
		local merged = {}
		local function take(id)
			if not seen[id] and not isLocallyBuried(id) then
				seen[id] = true
				table.insert(merged, id)
			end
		end

		if noctalia.getConfig("queue_order") == "mixed" and #buckets > 1 then
			-- Round-robin across decks, keeping each deck's internal order.
			local positions = {}
			local remaining = true
			while remaining do
				remaining = false
				for i, bucket in ipairs(buckets) do
					local pos = (positions[i] or 0) + 1
					positions[i] = pos
					if bucket[pos] then
						remaining = true
						take(bucket[pos])
					end
				end
			end
		else
			-- Deck priority: finish the first deck before touching the next.
			for _, bucket in ipairs(buckets) do
				for _, id in ipairs(bucket) do
					take(id)
				end
			end
		end

		-- A just-graded card (e.g. Wrong -> learning step) can still match
		-- is:due via learn-ahead. Anki requeues it behind other cards, so
		-- move it to the back instead of showing it again immediately.
		if answeredRecently and os.time() - answeredRecently.at < 600 and #merged > 1 then
			for i, id in ipairs(merged) do
				if id == answeredRecently.cardId then
					table.remove(merged, i)
					table.insert(merged, id)
					break
				end
			end
		end

		-- Keep the card on screen pinned to the front while it is still in
		-- the queue, so a periodic refresh never swaps it mid-thought.
		local pinned = currentInfo and currentInfo.cardId or nil
		queue = merged
		if pinned then
			for i, id in ipairs(queue) do
				if id == pinned then
					table.remove(queue, i)
					table.insert(queue, 1, pinned)
					break
				end
			end
			if queue[1] ~= pinned then
				-- Answered/buried/suspended somewhere else; move on.
				currentInfo = nil
			end
		end
		showCurrent()
	end)
end

local function refresh()
	if refreshing or busy then
		return
	end
	local decks = configuredDecks()
	local customQuery = anki.trim(noctalia.getConfig("custom_query") or "")
	if customQuery == "" and #decks == 0 then
		queue = {}
		currentInfo = nil
		publish("unconfigured", "Choose decks in Settings → Plugins → Anki Reviewer")
		return
	end

	refreshing = true
	-- Validate deck names first: getDeckStats silently *creates* decks
	-- that do not exist, so a typo must never reach it.
	anki.request("deckNames", {}, function(names, err)
		if err then
			refreshing = false
			publish("offline", err)
			return
		end
		local existing = {}
		if type(names) == "table" then
			for _, name in ipairs(names) do
				existing[name] = true
			end
		end
		local valid, missing = {}, {}
		for _, deck in ipairs(decks) do
			if existing[deck] then
				table.insert(valid, deck)
			else
				table.insert(missing, deck)
			end
		end
		if #missing > 0 then
			deckWarning = "Deck not found in Anki: " .. table.concat(missing, ", ")
		else
			deckWarning = nil
		end
		if customQuery == "" and #valid == 0 then
			refreshing = false
			queue = {}
			currentInfo = nil
			publish("error", deckWarning)
			return
		end

		local respectLimits = noctalia.getConfig("respect_limits") ~= false
		if customQuery ~= "" or not respectLimits or #valid == 0 then
			buildQueue(valid, nil, customQuery)
			return
		end
		anki.request("getDeckStats", { decks = valid }, function(stats, statsErr)
			if statsErr then
				-- Limits are a nicety; a stats failure should not stop reviews.
				buildQueue(valid, nil, customQuery)
				return
			end
			local byDeck = {}
			if type(stats) == "table" then
				for _, entry in pairs(stats) do
					if type(entry) == "table" and entry.name then
						byDeck[entry.name] = entry
					end
				end
			end
			buildQueue(valid, byDeck, customQuery)
		end)
	end)
end

local function finishAction(err, note, actedCardId)
	busy = false
	if err then
		lastMessage = err
		if noctalia.notifyError then
			noctalia.notifyError("Anki", err)
		end
		publish(currentInfo and "ok" or "idle", err)
		return
	end
	lastMessage = note
	if actedCardId then
		answeredRecently = { cardId = actedCardId, at = os.time() }
	end
	-- The acted-on card leaves the front; refresh pulls the next one and
	-- re-checks limits/counts after the change.
	if #queue > 0 then
		table.remove(queue, 1)
	end
	currentInfo = nil
	refresh()
end


-- Anki's scheduler only grades the card at the top of its own queue.
-- Our queue mirrors Anki's order, but timing (a learning card coming
-- due, a sibling being buried, answering in the GUI) can desync it for
-- one press. On that specific error the grade was NOT applied, so it is
-- safe to refresh the queue and retry once if the same card is still
-- current; if the queue moved on, say so instead of grading blind.
answerCard = function(cardId, ease, isRetry)
	anki.request("answerCards", { answers = { { cardId = cardId, ease = ease } } }, function(result, err)
		if not err and type(result) == "table" and result[1] == false then
			err = "Anki refused to answer this card"
		end
		if err and not isRetry and err:lower():find("top of", 1, true) then
			busy = false
			pendingRetry = { cardId = cardId, ease = ease }
			lastMessage = "Queue desynced, refreshing and retrying…"
			publish("ok", lastMessage)
			refresh()
			return
		end
		finishAction(err, nil, cardId)
	end)
end

maybeRetry = function()
	if not pendingRetry or busy then
		return
	end
	local retry = pendingRetry
	pendingRetry = nil
	if currentInfo and currentInfo.cardId == retry.cardId then
		busy = true
		publish("ok", nil)
		answerCard(retry.cardId, retry.ease, true)
	else
		lastMessage = "Grade was not applied; the queue had moved on. Press again for this card."
		publish(currentInfo and "ok" or "idle", lastMessage)
	end
end

local function handleCommand(cmd)
	if type(cmd) ~= "table" or busy then
		return
	end
	-- Ignore stale commands replayed from state after a restart, and
	-- commands aimed at a card that is no longer current.
	if not cmd.seq or cmd.seq <= lastCommandSeq then
		return
	end
	if cmd.at and cmd.at < startedAt then
		return
	end
	if not currentInfo or cmd.cardId ~= currentInfo.cardId then
		return
	end
	lastCommandSeq = cmd.seq
	local cardId = currentInfo.cardId
	busy = true
	publish("ok", nil)

	if cmd.action == "answer" then
		local ease = tonumber(cmd.ease)
		if not ease or ease < 1 or ease > 4 then
			busy = false
			publish("ok", "Invalid ease")
			return
		end
		answerCard(cardId, ease, false)
	elseif cmd.action == "suspend" then
		anki.request("suspend", { cards = { cardId } }, function(_, err)
			finishAction(err, nil)
		end)
	elseif cmd.action == "bury" then
		-- Try a real bury first in case this AnkiConnect build has one;
		-- stock AnkiConnect does not, so fall back to plugin-local bury.
		anki.request("buryCards", { cards = { cardId } }, function(_, err)
			if not err then
				finishAction(nil, nil)
				return
			end
			buriedUntil[tostring(cardId)] = nextRollover()
			saveBuried()
			finishAction(nil, "Buried in this plugin until tomorrow (AnkiConnect has no bury)")
		end)
	else
		busy = false
		publish("ok", nil)
	end
end

noctalia.state.watch(COMMAND_KEY, handleCommand)

function update()
	local secs = tonumber(noctalia.getConfig("poll_interval")) or 15
	noctalia.setUpdateInterval(math.max(5, secs) * 1000)
	refresh()
end

function onConfigChanged()
	-- Re-render with the new template/settings immediately.
	currentInfo = nil
	refresh()
end

loadBuried()
publish("idle", nil)
refresh()
