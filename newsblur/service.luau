--!nonstrict
--!nolint FunctionUnused
-- service.luau
-- The only entry that talks to NewsBlur. Owns the session cookie, the request
-- scheduler (one in flight), the rate-limit pause, the snapshots on disk and the
-- read/star queue. Panels send commands on nb.cmd and read published state.
local api = require("./lib/api.luau")
local authLib = require("./lib/auth.luau")
local cache = require("./lib/cache.luau")
local feedsLib = require("./lib/feeds.luau")
local htmlLib = require("./lib/html.luau")
local http = require("./lib/http.luau")
local queueLib = require("./lib/queue.luau")
local sessionLib = require("./lib/session.luau")
local storiesLib = require("./lib/stories.luau")

noctalia.setUpdateInterval(1000)

local VERSION = "0.2.0"
local SCHEMA = 1
local PAGE_SIZE = 30
local PAGE_MAX = 400
local REQUEST_TIMEOUT_MS = 40000
local ARTICLE_CACHE_MAX = 20
local PAGE_CACHE_MAX = 24
local CONTENT_CACHE_MAX_BYTES = 16 * 1024 * 1024
local CONTENT_MAX_ENTRY_BYTES = 512 * 1024

-- ── settings ────────────────────────────────────────────────────
local function cfg(key)
	return noctalia.getConfig(key)
end

-- (server, err). Blank means the hosted default; any other unusable value is
-- an error, never a silent fallback to newsblur.com.
local function configuredServer()
	return authLib.normalizeServer(cfg("server"))
end

local function syncIntervalMs()
	local minutes = tonumber(cfg("sync_minutes")) or 5
	minutes = math.max(1, math.min(60, math.floor(minutes)))
	return minutes * 60 * 1000
end

-- ── state ───────────────────────────────────────────────────────
local function emptyMeta()
	return {
		schema = SCHEMA,
		version = VERSION,
		server = configuredServer(),
		username = nil,
		auth = "signed_out",
		premium = nil,
		paywall = false,
		counts = { unread = 0, focus = nil, saved = 0 },
		status = "idle",
		message = nil,
		retryAt = 0,
		syncedAt = 0,
		offline = false,
		queue = { reads = 0, stars = 0 },
	}
end

local session = sessionLib.load()
local meta = emptyMeta()
local feedModel = feedsLib.empty()
-- Notifications are quiet by default: refresh_feeds only carries counts, so
-- a Focus story's identity comes from the Focus hash poll when ps rises.
local NOTIFY_COOLDOWN_MS = 30 * 60 * 1000
local NOTIFY_MAX_PER_POLL = 3
local notificationState = {
	focusPs = nil,
	seenHashOrder = {},
	seenHashSet = {},
	lastNotifyAt = 0,
	primed = false,
	batches = {},
	batchOrder = {},
}
-- Each panel keeps its own page and article view so opening the reader never
-- clobbers the quick panel's list (and vice versa).
local VIEWS = { "quick", "reader" }
local pages = {
	quick = storiesLib.emptyPage("unread", noctalia.tr("tabs.unread")),
	reader = storiesLib.emptyPage("unread", noctalia.tr("tabs.unread")),
}

local function emptyArticle()
	return {
		schema = SCHEMA,
		hash = nil,
		title = nil,
		markdown = nil,
		loading = false,
		error = nil,
	}
end

local articles = { quick = emptyArticle(), reader = emptyArticle() }

local function viewOf(sender)
	return sender == "reader" and "reader" or "quick"
end
local pageCache = {}
local pageOrder = {}
local articleCache = {}
-- Story HTML stays in the service VM: published summaries are small, and the
-- article is built on demand.
local contentCache = {}
local contentOrder = {}
local contentBytes = 0

local q = queueLib.load()

local jobs = {}
local inflight = nil
local bucketReady = {}
local pausedUntil = 0
local rateFails = 0
local offlineFails = 0
local nextRefreshAt = 0
local pageGen = { quick = 0, reader = 0 }
local articleGen = { quick = 0, reader = 0 }
local lastCmd = {}
-- Bumped whenever the account identity changes (sign-out, server switch, new
-- sign-in). Async callbacks compare it before they touch state or disk.
local accountEpoch = 0

local BUCKET_MS = {
	feeds = 2500,
	refresh = 60000,
	stories = 700,
	starred = 3000,
	writes = 1500,
	text = 6000,
}

-- ── publishing ──────────────────────────────────────────────────
local function publishMeta()
	local pending = queueLib.pending(q)
	meta.queue = pending
	noctalia.state.set("nb.meta", meta)
end

local function publishFeeds()
	noctalia.state.set("nb.feeds", feedModel)
end

local function publishPage(view)
	noctalia.state.set("nb.page." .. view, pages[view])
end

local function publishArticle(view)
	noctalia.state.set("nb.article." .. view, articles[view])
end

local function publishAll()
	publishMeta()
	publishFeeds()
	for _, view in ipairs(VIEWS) do
		publishPage(view)
		publishArticle(view)
	end
end

local function publishServerConfigError()
	meta.status = "error"
	meta.message = noctalia.tr("error.server_config")
	publishMeta()
end

-- One reset for every reason an account stops being usable: sign-out, a
-- changed server, or a restored session that belongs to another server.
local function resetAccount()
	accountEpoch = accountEpoch + 1
	-- Keep intent ids rising across the reset: an in-flight response for the
	-- old account must not match a new account's intent by reusing an id.
	local previousNextId = tonumber(q and q.nextId) or 0
	session = nil
	sessionLib.remove()
	cache.clearAll()
	q = queueLib.empty()
	q.nextId = previousNextId
	pageCache = {}
	pageOrder = {}
	articleCache = {}
	contentCache = {}
	contentOrder = {}
	contentBytes = 0
	feedModel = feedsLib.empty()
	-- Backoff and scheduling belong to the old account too: a rate-limit pause
	-- on one server must not delay the next sign-in.
	pausedUntil = 0
	rateFails = 0
	offlineFails = 0
	bucketReady = {}
	jobs = {}
	if inflight ~= nil then
		inflight.abandoned = true
		inflight = nil
	end
	nextRefreshAt = 0
	notificationState.focusPs = nil
	notificationState.primed = false
	notificationState.lastNotifyAt = 0
	notificationState.batches = {}
	notificationState.batchOrder = {}
	notificationState.seenHashOrder = {}
	notificationState.seenHashSet = {}
	for _, view in ipairs(VIEWS) do
		pageGen[view] = pageGen[view] + 1
		articleGen[view] = articleGen[view] + 1
		pages[view] = storiesLib.emptyPage("unread", noctalia.tr("tabs.unread"))
		articles[view] = emptyArticle()
	end
	meta = emptyMeta()
end

-- One exit for a request that cannot use the configured server: a changed
-- origin drops the account, an unusable value only reports the setting.
local function failServer(serverErr)
	if serverErr == "server_changed" then
		resetAccount()
		meta.auth = "signed_out"
		meta.status = "error"
		meta.message = noctalia.tr("auth.server_changed")
		publishAll()
	else
		publishServerConfigError()
	end
end

-- The origin that owns the current credential. The setting is only a
-- comparison value; session.server is the authority.
local function requestServer()
	if session == nil then
		return nil, "signed_out"
	end
	local configured = configuredServer()
	if configured == nil then
		return nil, "bad_server"
	end
	local bound = session.server
	if type(bound) ~= "string" or bound ~= configured then
		return nil, "server_changed"
	end
	return bound, nil
end

-- ── persistence ─────────────────────────────────────────────────
local function saveMeta()
	cache.save("meta.json", {
		schema = SCHEMA,
		counts = meta.counts,
		premium = meta.premium,
		paywall = meta.paywall,
		syncedAt = meta.syncedAt,
		server = meta.server,
		username = meta.username,
		focusPs = notificationState.focusPs,
		seenFocusHashes = notificationState.seenHashOrder,
		lastNotifyAt = notificationState.lastNotifyAt,
	})
end

local function saveFeeds()
	cache.save("feeds.json", feedModel)
end

local function savePages()
	cache.save("pages.json", { schema = SCHEMA, views = pageCache })
end

local function saveArticles()
	local entries = {}
	local count = 0
	for hash, cached in pairs(articleCache) do
		entries[hash] = cached
		count = count + 1
	end
	while count > ARTICLE_CACHE_MAX do
		local oldestHash, oldestAt = nil, nil
		for hash, cached in pairs(entries) do
			local at = tonumber(cached.fetchedAt) or 0
			if oldestAt == nil or at < oldestAt then
				oldestHash, oldestAt = hash, at
			end
		end
		if oldestHash ~= nil then
			entries[oldestHash] = nil
			count = count - 1
		else
			break
		end
	end
	articleCache = entries
	cache.save("articles.json", { schema = SCHEMA, entries = entries })
end

-- ── counts ──────────────────────────────────────────────────────
local function recomputeFolders()
	for _, folder in ipairs(feedModel.folders or {}) do
		local unread = 0
		for _, id in ipairs(folder.feedIds or {}) do
			local feed = feedsLib.get(feedModel, id)
			if feed ~= nil then
				unread = unread + (feed.unread or 0)
			end
		end
		folder.unread = unread
	end
end

local function refreshUnreadTotal()
	meta.counts.unread = feedsLib.unreadTotal(feedModel)
	recomputeFolders()
end

-- delta is -1 for read and +1 for unread. A hidden story (score < 0) moves ng
-- and never changes the unread total.
local function adjustUnread(story, delta)
	local feed = feedsLib.get(feedModel, story.feedId)
	if feed ~= nil then
		local bucket = "nt"
		if (tonumber(story.score) or 0) > 0 then
			bucket = "ps"
		elseif (tonumber(story.score) or 0) < 0 then
			bucket = "ng"
		end
		feed[bucket] = math.max(0, (feed[bucket] or 0) + delta)
		feed.unread = (feed.ps or 0) + (feed.nt or 0)
	end
	refreshUnreadTotal()
end

-- ── session and errors ──────────────────────────────────────────
local function expireSession()
	meta.auth = "expired"
	meta.status = "error"
	meta.message = noctalia.tr("error.unauthorized")
	publishMeta()
end

local function noteResult(result)
	if result.kind == http.KIND.ok then
		rateFails = 0
		offlineFails = 0
		meta.offline = false
		meta.retryAt = 0
		return true
	end
	if result.kind == http.KIND.auth then
		expireSession()
		return false
	end
	if result.kind == http.KIND.ua then
		meta.auth = "expired"
		meta.status = "error"
		meta.message = noctalia.tr("error.user_agent")
		publishMeta()
		return false
	end
	if result.kind == http.KIND.rate_limit then
		rateFails = rateFails + 1
		local delay = math.min(900, 60 * (2 ^ (rateFails - 1)))
		pausedUntil = noctalia.nowMs() + delay * 1000
		meta.status = "rate_limited"
		meta.retryAt = pausedUntil
		meta.message = noctalia.tr("error.rate_limit")
		publishMeta()
		return false
	end
	if result.kind == http.KIND.network then
		offlineFails = math.min(offlineFails + 1, 4)
		local delays = { 5, 10, 30, 120 }
		local delay = delays[offlineFails] or 120
		meta.offline = true
		meta.status = "error"
		meta.retryAt = noctalia.nowMs() + delay * 1000
		meta.message = noctalia.tr("error.network")
		publishMeta()
		return false
	end
	meta.status = "error"
	meta.message = result.message or noctalia.tr("error.server")
	publishMeta()
	return false
end

-- ── scheduler ───────────────────────────────────────────────────
local function enqueue(job)
	if job.name ~= nil then
		if job.skipIfInflight == true and inflight ~= nil and inflight.job.name == job.name then
			return
		end
		for i, queued in ipairs(jobs) do
			if queued.name == job.name then
				jobs[i] = job
				if queued.onCancel ~= nil then
					queued.onCancel()
				end
				return
			end
		end
	end
	jobs[#jobs + 1] = job
end

local function pump()
	if inflight ~= nil then
		return
	end
	local now = noctalia.nowMs()
	if now < pausedUntil then
		return
	end
	local bestIndex, bestPriority = nil, nil
	for i, job in ipairs(jobs) do
		local readyAt = bucketReady[job.bucket] or 0
		if now >= readyAt and (bestPriority == nil or job.priority < bestPriority) then
			bestIndex, bestPriority = i, job.priority
		end
	end
	if bestIndex == nil then
		return
	end
			local job = table.remove(jobs, bestIndex)
		bucketReady[job.bucket] = now + (BUCKET_MS[job.bucket] or 1000)
		local current = { job = job, started = now, abandoned = false }
		inflight = current
		job.run(function()
			if inflight ~= nil and inflight.job == job then
				inflight = nil
			end
			pump()
		end)
end

local function request(spec, priority, bucket, handler, opts)
	local jobKey = (opts and opts.key) or spec.path
	local onCancel = opts and opts.onCancel or nil
	local skipIfInflight = opts and opts.skipIfInflight == true or false
	enqueue({
		name = jobKey,
		skipIfInflight = skipIfInflight,
		onCancel = onCancel,
		priority = priority,
		bucket = bucket,
		run = function(done)
			-- Settle the in-flight job exactly once, even when a failure path
			-- hands the handler its own error.
			local settled = false
			local function finish()
				if settled then
					return
				end
				settled = true
				done()
			end
			local server, serverErr = requestServer()
			if server == nil then
				if serverErr ~= "signed_out" then
					failServer(serverErr)
				end
				-- Tell the caller too, so its reply is sent and no panel waits on
				-- a request that never left the process.
				handler({ kind = http.KIND.server, status = 0, config = serverErr == "bad_server" }, false, finish)
				return
			end
							local cookie = sessionLib.cookieHeader(session)
				if cookie == nil then
					expireSession()
					handler({ kind = http.KIND.auth, status = 0 }, false, finish)
					return
				end
				local guard = inflight
				local epoch = accountEpoch
				local owner = session
				http.send({
					server = server,
					path = spec.path,
					method = spec.method,
					query = spec.query,
					form = spec.form,
					cookie = cookie,
					protected = true,
				}, function(result)
					-- Drop a response whose account, session, server, or job no
					-- longer owns the state it wants to update.
					if (guard ~= nil and guard.abandoned)
						or epoch ~= accountEpoch
						or meta.auth == "signing_in"
						or owner == nil
						or session ~= owner
						or session.server ~= server then
						handler({ kind = http.KIND.server, status = 0, canceled = true }, false, finish)
						return
					end
					local ok = noteResult(result)
					handler(result, ok, finish)
				end)
		end,
	})
	pump()
end

-- ── page helpers ────────────────────────────────────────────────
local function pageKey(kind, feedId, folderId, pageNo)
	return kind .. ":" .. tostring(feedId or folderId or "all") .. ":" .. tostring(pageNo) .. ":" .. tostring(PAGE_SIZE)
end

local function titleFor(kind, feedId)
	if kind == "focus" then
		return noctalia.tr("tabs.focus")
	elseif kind == "saved" then
		return noctalia.tr("tabs.saved")
	elseif kind == "feed" then
		local feed = feedsLib.get(feedModel, feedId)
		return feed ~= nil and feed.title or noctalia.tr("tabs.unread")
	end
	return noctalia.tr("tabs.unread")
end

local function findStory(hash, preferredView)
	if preferredView ~= nil then
		local story = storiesLib.find(pages[preferredView], hash)
		if story ~= nil then
			return story
		end
	end
	for _, view in ipairs(VIEWS) do
		if view ~= preferredView then
			local story = storiesLib.find(pages[view], hash)
			if story ~= nil then
				return story
			end
		end
	end
	return nil
end

local function cloneStory(story)
	local copy = {}
	for k, v in pairs(story) do
		copy[k] = v
	end
	return copy
end

local function clonePage(src)
	local copy = {}
	for k, v in pairs(src) do
		if k == "stories" and type(v) == "table" then
			local storiesCopy = {}
			for i, story in ipairs(v) do
				storiesCopy[i] = type(story) == "table" and cloneStory(story) or story
			end
			copy.stories = storiesCopy
		else
			copy[k] = v
		end
	end
	return copy
end

local function putPageCache(key, page)
	if type(key) ~= "string" or type(page) ~= "table" then
		return
	end
	local snapshot = clonePage(page)
	snapshot.loading = false
	for i, existing in ipairs(pageOrder) do
		if existing == key then
			table.remove(pageOrder, i)
			break
		end
	end
	pageOrder[#pageOrder + 1] = key
	pageCache[key] = snapshot
	while #pageOrder > PAGE_CACHE_MAX do
		local oldest = table.remove(pageOrder, 1)
		pageCache[oldest] = nil
	end
end

local function rememberContent(hash, html)
	if type(hash) ~= "string" or type(html) ~= "string" or html == "" then
		return
	end
	if #html > CONTENT_MAX_ENTRY_BYTES then
		html = html:sub(1, CONTENT_MAX_ENTRY_BYTES)
	end
	local old = contentCache[hash]
	if old ~= nil then
		contentBytes = contentBytes - #old
	else
		contentOrder[#contentOrder + 1] = hash
	end
	contentCache[hash] = html
	contentBytes = contentBytes + #html
	while #contentOrder > 200 or contentBytes > CONTENT_CACHE_MAX_BYTES do
		local oldest = table.remove(contentOrder, 1)
		if oldest == nil then
			break
		end
		local removed = contentCache[oldest]
		if removed ~= nil then
			contentBytes = contentBytes - #removed
			contentCache[oldest] = nil
		end
	end
end

-- ── jobs ────────────────────────────────────────────────────────
-- onNotifyAction (below) marks stories read through setRead, which is
-- defined further down; forward-declare it so the callback resolves.
local setRead

local function focusPsTotal()
	local total = 0
	for _, feed in pairs(feedModel.feeds or {}) do
		total = total + (tonumber(feed.ps) or 0)
	end
	return total
end

local function rememberSeenFocusHash(hash)
	if type(hash) ~= "string" or hash == "" or notificationState.seenHashSet[hash] == true then
		return
	end
	notificationState.seenHashSet[hash] = true
	notificationState.seenHashOrder[#notificationState.seenHashOrder + 1] = hash
	while #notificationState.seenHashOrder > 500 do
		local oldest = table.remove(notificationState.seenHashOrder, 1)
		notificationState.seenHashSet[oldest] = nil
	end
end

local function restoreSeenFocusHashes(list)
	notificationState.seenHashOrder = {}
	notificationState.seenHashSet = {}
	if type(list) ~= "table" then
		return
	end
	for _, hash in ipairs(list) do
		rememberSeenFocusHash(hash)
	end
end

local function uniqueFeedTitles(stories)
	local seen = {}
	local titles = {}
	for _, story in ipairs(stories or {}) do
		local title = story.feedTitle
		if type(title) == "string" and title ~= "" and not seen[title] then
			seen[title] = true
			titles[#titles + 1] = title
		end
	end
	return titles
end

local function panelIsOpenOnFocus()
	if noctalia.state.get("nb.open.quick") == true then
		local page = pages.quick
		if page ~= nil and page.kind == "focus" then
			return true
		end
	end
	if noctalia.state.get("nb.open.reader") == true then
		local page = pages.reader
		if page ~= nil and page.kind == "focus" then
			return true
		end
	end
	return false
end

local function pendingReadHashes()
	local pending = {}
	for _, intent in ipairs(q.intents or {}) do
		if intent.op == "read" and intent.hash ~= nil then
			pending[intent.hash] = true
		end
	end
	return pending
end

local NOTIFY_BATCH_MAX = 20

local function rememberNotifyBatch(key, batch)
	if notificationState.batches[key] == nil then
		notificationState.batchOrder[#notificationState.batchOrder + 1] = key
	end
	notificationState.batches[key] = batch
	while #notificationState.batchOrder > NOTIFY_BATCH_MAX do
		local oldest = table.remove(notificationState.batchOrder, 1)
		notificationState.batches[oldest] = nil
	end
end

local function notifyFocusStories(candidates)
	if #candidates == 0 then
		return 0
	end
	local title = noctalia.tr("notify.focus_title", { count = #candidates })
	local feedTitles = uniqueFeedTitles(candidates)
	local body = #feedTitles > 0 and noctalia.tr("notify.focus_body", { feeds = table.concat(feedTitles, ", ") }) or nil
	local batchKey = candidates[1].hash
	local batch = {}
	for _, story in ipairs(candidates) do
		batch[#batch + 1] = {
			hash = story.hash,
			feedId = story.feedId,
			score = tonumber(story.score) or 0,
		}
	end
	rememberNotifyBatch(batchKey, batch)

	local options = {
		actions = {
			{ id = "default", label = noctalia.tr("notify.open") },
			{ id = "mark_read", label = noctalia.tr("notify.mark_read") },
		},
		onAction = "onNotifyAction",
		context = batchKey,
	}

	local ok = pcall(function()
		noctalia.notify(title, body, options)
	end)
	if ok then
		for _, story in ipairs(candidates) do
			rememberSeenFocusHash(story.hash)
		end
		notificationState.lastNotifyAt = noctalia.nowMs()
		return #candidates
	end
	return 0
end

function onNotifyAction(actionId, context)
	local firstHash = context
	if type(firstHash) ~= "string" or firstHash == "" then
		return
	end
	if session == nil or meta.auth ~= "signed_in" then
		return
	end
	if actionId == "mark_read" then
		local batch = notificationState.batches[firstHash]
		if type(batch) ~= "table" then
			return
		end
		notificationState.batches[firstHash] = nil
		for _, item in ipairs(batch) do
			setRead(item.hash, true, item.score, item.feedId)
		end
	elseif actionId == "default" or actionId == "open" then
		noctalia.state.set("nb.nav", {
			target = "quick",
			kind = "focus",
			hash = firstHash,
		})
		if noctalia.state.get("nb.open.quick") ~= true then
			noctalia.togglePanel("snowballons/newsblur:quick")
		end
	end
end

local function maybeNotifyFromRefresh(result)
	if cfg("notifications") ~= true or meta.auth ~= "signed_in" or meta.paywall == true then
		return
	end
	if noctalia.nowMs() < pausedUntil then
		return
	end

	-- Baseline first: the first poll after boot, sign-in or resume only primes
	-- the counter, and a rise seen while the panel is open or inside the
	-- cooldown is consumed rather than queued for a later toast.
	local newPs = focusPsTotal()
	local previousPs = notificationState.focusPs
	local wasPrimed = notificationState.primed
	notificationState.focusPs = newPs
	if not wasPrimed then
		notificationState.primed = true
		return
	end
	if previousPs == nil or newPs <= previousPs then
		return
	end
	if panelIsOpenOnFocus() then
		return
	end
	local now = noctalia.nowMs()
	if notificationState.lastNotifyAt > 0 and (now - notificationState.lastNotifyAt) < NOTIFY_COOLDOWN_MS then
		return
	end

	request(api.unreadHashes("focus"), 45, "stories", function(hashesResult, hashesOk, done)
		done()
		if not hashesOk then
			return
		end
		local byFeed = hashesResult.data and hashesResult.data.unread_feed_story_hashes or {}
		local fresh = {}
		local pending = pendingReadHashes()
		for _, list in pairs(byFeed) do
			for _, hash in ipairs(list or {}) do
				if type(hash) == "string" and hash ~= "" and not notificationState.seenHashSet[hash] and pending[hash] ~= true then
					fresh[#fresh + 1] = hash
				end
			end
		end
		if #fresh == 0 then
			return
		end
		table.sort(fresh)
		local capped = {}
		for i = 1, math.min(#fresh, NOTIFY_MAX_PER_POLL) do
			capped[#capped + 1] = fresh[i]
		end
		request(api.riverByHashes(capped), 45, "stories", function(storiesResult, storiesOk, storiesDone)
			storiesDone()
			if not storiesOk then
				return
			end
			local list = storiesLib.fromResponse(storiesResult.data, feedModel.feeds, os.time())
			local candidates = {}
			for _, story in ipairs(list) do
				if (tonumber(story.score) or 0) > 0 and story.read ~= true and not notificationState.seenHashSet[story.hash] then
					candidates[#candidates + 1] = story
					if #candidates >= NOTIFY_MAX_PER_POLL then
						break
					end
				end
			end
			if #candidates > 0 then
				notifyFocusStories(candidates)
				saveMeta()
			end
		end, { key = "notify:focus_stories" })
	end, { key = "notify:focus_hashes", skipIfInflight = true })
end

local function queueFlush()
	if session == nil or meta.auth == "expired" or meta.auth == "signed_out" or meta.auth == "signing_in" then
		return
	end
	enqueue({
		name = "queue.flush",
		skipIfInflight = true,
		priority = 10,
		bucket = "writes",
		run = function(done)
			local server, serverErr = requestServer()
			if server == nil then
				if serverErr ~= "signed_out" then
					failServer(serverErr)
				end
				done()
				return
			end
			local nowS = os.time()
			local readIntents = {}
			local unreadIntent = nil
			for _, intent in ipairs(queueLib.due(q, "read", nowS, 12)) do
				if intent.op == "read" and #readIntents < 5 then
					readIntents[#readIntents + 1] = intent
				elseif intent.op == "unread" and unreadIntent == nil then
					unreadIntent = intent
				end
			end

			local starIntent = nil
			if #readIntents == 0 and unreadIntent == nil then
				local stars = queueLib.due(q, "star", nowS, 1)
				starIntent = stars[1]
				if starIntent == nil then
					done()
					return
				end
			end

			local spec, intents
			if #readIntents > 0 then
				local hashes = {}
				intents = readIntents
				for _, intent in ipairs(readIntents) do
					hashes[#hashes + 1] = intent.hash
				end
				spec = api.markRead(hashes)
			elseif unreadIntent ~= nil then
				intents = { unreadIntent }
				spec = api.markUnread({ unreadIntent.hash })
			else
				intents = { starIntent }
				spec = starIntent.op == "star" and api.star(starIntent.hash) or api.unstar(starIntent.hash)
			end

							local guard = inflight
				local epoch = accountEpoch
				local owner = session
				local requestQueue = q
				http.send({
					server = server,
					path = spec.path,
					method = spec.method,
					query = spec.query,
					form = spec.form,
					cookie = sessionLib.cookieHeader(session),
					protected = true,
				}, function(result)
					done()
					-- A response from another account, server, queue, or an abandoned
					-- job must not settle or rewrite the current account's state.
					if (guard ~= nil and guard.abandoned)
						or epoch ~= accountEpoch
						or q ~= requestQueue
						or owner == nil
						or session ~= owner
						or session.server ~= server then
						return
					end
					local ok = noteResult(result)
					if ok then
					for _, intent in ipairs(intents) do
						-- Settle only the exact request that was sent. If the user
						-- replaced it while it was in flight, the newer intent stays.
						queueLib.ack(q, intent)
					end
					if result.data ~= nil and tonumber(result.data.starred_count) ~= nil then
						meta.counts.saved = tonumber(result.data.starred_count)
						feedModel.starredCount = meta.counts.saved
					end
				elseif result.kind == http.KIND.api or result.kind == http.KIND.too_old then
					for _, intent in ipairs(intents) do
						-- A rejection of an old request says nothing about the
						-- replacement the user has already made.
						if queueLib.isCurrent(q, intent) then
							local story = findStory(intent.hash)
							if intent.op == "unread" then
								-- The unread counter was incremented optimistically.
								adjustUnread({ feedId = intent.feedId, score = intent.score }, -1)
								if story ~= nil then
									story.read = true
								end
								for _, view in ipairs(VIEWS) do
									storiesLib.applyRead(pages[view], intent.hash, true)
								end
								for _, cachedPage in pairs(pageCache) do
									storiesLib.applyRead(cachedPage, intent.hash, true)
								end
							elseif intent.op == "read" then
								-- The read mark was refused; put the row and the count back.
								adjustUnread({ feedId = intent.feedId, score = intent.score }, 1)
								if story ~= nil then
									story.read = false
								end
								for _, view in ipairs(VIEWS) do
									storiesLib.applyRead(pages[view], intent.hash, false)
								end
								for _, cachedPage in pairs(pageCache) do
									storiesLib.applyRead(cachedPage, intent.hash, false)
								end
							end
							queueLib.ack(q, intent)
						end
					end
					meta.message = result.message or noctalia.tr("error.too_old")
				else
					for _, intent in ipairs(intents) do
						if queueLib.isCurrent(q, intent) then
							local attempts = (intent.attempts or 0) + 1
							local delay = math.min(900, 2 ^ math.min(attempts, 9))
							queueLib.defer(q, intent, os.time() + delay, true)
						end
					end
				end
				queueLib.save(q)
				publishMeta()
				for _, view in ipairs(VIEWS) do
					publishPage(view)
				end
			end)
		end,
	})
	pump()
end

local function applyPendingIntentCounts()
	local savedDelta = 0
	for _, intent in ipairs(q.intents or {}) do
		if intent.op == "read" or intent.op == "unread" then
			local feed = feedsLib.get(feedModel, intent.feedId)
			if feed ~= nil then
				local delta = intent.op == "read" and -1 or 1
				local score = tonumber(intent.score) or 0
				local bucket = "nt"
				if score > 0 then
					bucket = "ps"
				elseif score < 0 then
					bucket = "ng"
				end
				feed[bucket] = math.max(0, (feed[bucket] or 0) + delta)
				feed.unread = (feed.ps or 0) + (feed.nt or 0)
			end
		elseif intent.op == "star" then
			savedDelta = savedDelta + 1
		elseif intent.op == "unstar" then
			savedDelta = savedDelta - 1
		end
	end
	if savedDelta ~= 0 then
		feedModel.starredCount = math.max(0, (feedModel.starredCount or 0) + savedDelta)
	end
	refreshUnreadTotal()
end

local function jobRefresh()
	request(api.refreshFeeds(), 40, "refresh", function(result, ok, done)
		done()
		if not ok then
			return
		end
		feedsLib.applyRefresh(feedModel, result.data)
		applyPendingIntentCounts()
		meta.status = "idle"
		meta.message = nil
		meta.syncedAt = noctalia.nowMs()
		meta.counts.saved = feedModel.starredCount or meta.counts.saved
		saveFeeds()
		saveMeta()
		publishMeta()
		publishFeeds()
		maybeNotifyFromRefresh(result)
		queueFlush()
	end, { key = "sync.refresh", skipIfInflight = true })
end

local function jobFeeds()
	request(api.feeds(), 30, "feeds", function(result, ok, done)
		done()
		if not ok then
			return
		end
		local model, reason = feedsLib.normalize(result.data)
		if model == nil then
			if reason == "auth" then
				expireSession()
			else
				meta.status = "error"
				meta.message = noctalia.tr("error.unexpected")
				publishMeta()
			end
			return
		end
		feedModel = model
		meta.auth = "signed_in"
		meta.username = result.data.user_profile and result.data.user_profile.username or meta.username
		meta.server = session and session.server or configuredServer()
		meta.status = "idle"
		meta.message = nil
		meta.offline = false
		meta.syncedAt = noctalia.nowMs()
		applyPendingIntentCounts()
		meta.counts.saved = feedModel.starredCount or 0
		saveFeeds()
		saveMeta()
		publishAll()
		queueFlush()

		request(api.isPremium(), 55, "feeds", function(premiumResult, premiumOk, premiumDone)
			premiumDone()
			if premiumOk and premiumResult.data ~= nil then
				meta.premium = premiumResult.data.is_premium == true
				saveMeta()
				publishMeta()
			end
		end, { key = "sync.premium", skipIfInflight = true })
	end, { key = "sync.feeds", skipIfInflight = true })
end

local function startPage(view, kind, feedId, folderId, pageNo, append)
	pageGen[view] = pageGen[view] + 1
	local gen = pageGen[view]
	local key = pageKey(kind, feedId, folderId, pageNo)
	local model = pages[view]

	if not append then
		local cached = pageCache[key]
		if cached ~= nil then
			model = clonePage(cached)
		else
			local fresh = storiesLib.emptyPage(kind, titleFor(kind, feedId))
			fresh.key = key
			fresh.feedId = feedId
			fresh.folderId = folderId
			fresh.page = pageNo
			model = fresh
		end
		pages[view] = model
	end
	model.loading = true
	model.error = nil
	publishPage(view)

	request(api.page(kind, { page = pageNo, limit = PAGE_SIZE, feedId = feedId }), 20, kind == "saved" and "starred" or "stories", function(result, ok, done)
		done()
		if gen ~= pageGen[view] then
			return
		end
		model.loading = false
		if not ok then
			if result.kind == http.KIND.rate_limit then
				model.error = noctalia.tr("error.rate_limit")
			elseif result.kind == http.KIND.not_found then
				model.error = noctalia.tr("error.not_found")
			elseif result.kind == http.KIND.network then
				model.error = noctalia.tr("error.network")
			else
				model.error = result.message or noctalia.tr("error.server")
			end
			publishPage(view)
			return
		end

		local list, flags = storiesLib.fromResponse(result.data, feedModel.feeds, os.time())
		-- Strip story_content before publishing: a page carries summaries only.
		for _, story in ipairs(list) do
			rememberContent(story.hash, story.content)
			story.content = nil
		end
		if flags.paywall then
			meta.paywall = true
		end
		-- Free-mode focus fallback (PLAN 10.4): a paywalled river focus page
		-- still yields per-feed focus stories. Poll the focus hash set, fetch
		-- by hash in batches, and keep only Focus stories (score > 0).
		if flags.paywall and kind == "focus" and pageNo == 1 and not append then
			model.loading = true
			local function finishFocus(stories, isPaywall)
				model.stories = stories
				model.hasMore = false
				model.paywall = isPaywall == true
				model.loading = false
				model.fetchedAt = noctalia.nowMs()
				model.page = pageNo
				model.kind = kind
				model.feedId = feedId
				model.folderId = folderId
				model.title = titleFor(kind, feedId)
				model.key = key
				model.error = nil
				putPageCache(key, model)
				meta.counts.focus = #stories
				savePages()
				publishPage(view)
				publishMeta()
			end
			local function focusOnlyFrom(gathered)
				local focusOnly = {}
				for _, story in ipairs(gathered) do
					if (tonumber(story.score) or 0) > 0 then
						focusOnly[#focusOnly + 1] = story
					end
				end
				return focusOnly
			end
			request(api.unreadHashes("focus"), 21, "stories", function(hashesResult, hashesOk, hashesDone)
				hashesDone()
				if gen ~= pageGen[view] then
					return
				end
				if not hashesOk then
					finishFocus(list, true)
					return
				end
				local byFeed = hashesResult.data and hashesResult.data.unread_feed_story_hashes or {}
				local hashes = {}
				for _, feedHashes in pairs(byFeed) do
					for _, hash in ipairs(feedHashes or {}) do
						if type(hash) == "string" and hash ~= "" then
							hashes[#hashes + 1] = hash
						end
					end
				end
				if #hashes == 0 then
					finishFocus(list, true)
					return
				end
				table.sort(hashes)
				local gathered = {}
				local function fetchBatch(offset)
					if offset > #hashes then
						local focusOnly = focusOnlyFrom(gathered)
						finishFocus(focusOnly, #focusOnly == 0)
						return
					end
					local batch = {}
					for i = offset, math.min(offset + 99, #hashes) do
						batch[#batch + 1] = hashes[i]
					end
					request(api.riverByHashes(batch), 22, "stories", function(batchResult, batchOk, batchDone)
						batchDone()
						if gen ~= pageGen[view] then
							return
						end
						if not batchOk then
							local focusOnly = focusOnlyFrom(gathered)
							if #focusOnly > 0 then
								finishFocus(focusOnly, false)
							else
								finishFocus(list, true)
							end
							return
						end
						local batchList = storiesLib.fromResponse(batchResult.data, feedModel.feeds, os.time())
						for _, story in ipairs(batchList) do
							rememberContent(story.hash, story.content)
							story.content = nil
							gathered[#gathered + 1] = story
						end
						fetchBatch(offset + 100)
					end, { key = "focus_fallback:" .. view .. ":batch:" .. tostring(offset) })
				end
				fetchBatch(1)
			end, { key = "focus_fallback:" .. view .. ":hashes" })
			publishPage(view)
			publishMeta()
			return
		end
		local merged = append and storiesLib.merge(model.stories or {}, list) or list
		model.stories = merged
		model.hasMore = flags.hasMore == true
		model.paywall = flags.paywall == true or model.paywall == true
		model.fetchedAt = noctalia.nowMs()
		model.page = pageNo
		model.kind = kind
		model.feedId = feedId
		model.folderId = folderId
		model.title = titleFor(kind, feedId)
		model.key = key
		model.error = nil
		putPageCache(key, model)
		if kind == "focus" then
			meta.counts.focus = #merged
		end
		savePages()
		publishPage(view)
		publishMeta()
	end, { key = "page:" .. view })
	pump()
end

local function publishArticleFor(view, story, rawHtml)
	local markdown = htmlLib.toMarkdown(rawHtml or "", story.url)
	local article = {
		schema = SCHEMA,
		hash = story.hash,
		title = story.title,
		feedTitle = story.feedTitle,
		authors = story.authors,
		publishedAt = story.timestamp,
		markdown = markdown,
		source = "feed",
		url = story.url,
		read = story.read,
		starred = story.starred,
		loading = false,
		error = nil,
		message = nil,
		fetchedAt = noctalia.nowMs(),
	}
	articleCache[story.hash] = article
	saveArticles()
	articles[view] = article
	publishArticle(view)
end

local function openStory(view, hash)
	articleGen[view] = articleGen[view] + 1
	local gen = articleGen[view]
	local story = findStory(hash, view)
	if story == nil then
		articles[view] = {
			schema = SCHEMA,
			hash = hash,
			title = noctalia.tr("error.not_found"),
			markdown = nil,
			loading = false,
			error = noctalia.tr("error.not_found"),
		}
		publishArticle(view)
		return
	end

	local cached = articleCache[hash]
	if cached ~= nil and type(cached.markdown) == "string" and cached.markdown ~= "" then
		cached.read = story.read
		cached.starred = story.starred
		articles[view] = cached
		publishArticle(view)
		return
	end

	local content = contentCache[hash]
	if type(content) == "string" and content ~= "" then
		publishArticleFor(view, story, content)
		return
	end

	-- A restored page holds summaries only, so fetch this story's content once.
	articles[view] = {
		schema = SCHEMA,
		hash = hash,
		title = story.title,
		loading = true,
	}
	publishArticle(view)
	request(api.byHash(hash), 25, "stories", function(result, ok, done)
		done()
		if gen ~= articleGen[view] then
			return
		end
		if not ok then
			local article = articles[view]
			article.loading = false
			article.error = result.message or noctalia.tr("error.network")
			publishArticle(view)
			return
		end
		local list = storiesLib.fromResponse(result.data, feedModel.feeds, os.time())
		local fetched = list[1]
		if fetched == nil then
			local article = articles[view]
			article.loading = false
			article.error = noctalia.tr("error.not_found")
			publishArticle(view)
			return
		end
		rememberContent(hash, fetched.content)
		publishArticleFor(view, story, fetched.content)
	end, { key = "story:" .. view })
end

setRead = function(hash, readWanted, score, feedId, preferredView)
	local story = findStory(hash, preferredView)
	if story == nil then
		story = { hash = hash, score = score or 0, feedId = feedId, read = not readWanted }
	end
	if story.read == readWanted then
		return
	end
	for _, view in ipairs(VIEWS) do
		storiesLib.applyRead(pages[view], hash, readWanted)
		local article = articles[view]
		if article ~= nil and article.hash == hash then
			article.read = readWanted
			publishArticle(view)
		end
		publishPage(view)
	end
	for _, cachedPage in pairs(pageCache) do
		storiesLib.applyRead(cachedPage, hash, readWanted)
	end
	adjustUnread(story, readWanted and -1 or 1)
	queueLib.add(q, {
		hash = hash,
		op = readWanted and "read" or "unread",
		feedId = story.feedId,
		score = story.score,
	})
	queueLib.save(q)
	publishMeta()
	queueFlush()
end

local function setStar(hash, starred, preferredView)
	local story = findStory(hash, preferredView)
	if story == nil then
		return
	end
	if story.starred == starred then
		return
	end
	for _, view in ipairs(VIEWS) do
		storiesLib.applyStar(pages[view], hash, starred)
		local article = articles[view]
		if article ~= nil and article.hash == hash then
			article.starred = starred
			publishArticle(view)
		end
		publishPage(view)
	end
	for _, cachedPage in pairs(pageCache) do
		storiesLib.applyStar(cachedPage, hash, starred)
	end
	meta.counts.saved = math.max(0, (meta.counts.saved or 0) + (starred and 1 or -1))
	feedModel.starredCount = meta.counts.saved
	queueLib.add(q, { hash = hash, op = starred and "star" or "unstar", feedId = story.feedId })
	queueLib.save(q)
	publishMeta()
	queueFlush()
end

-- ── replies ─────────────────────────────────────────────────────
local function reply(sender, id, ok, err)
	noctalia.state.set("nb.evt", { sender = sender, id = id, ok = ok, error = err })
end

-- ── commands ────────────────────────────────────────────────────
local handlers = {}

handlers["auth.password"] = function(args, sender, id)
	local server = configuredServer()
	if server == nil then
		publishServerConfigError()
		reply(sender, id, false, "bad_server")
		return
	end
	local epoch = accountEpoch
	local previous = session
	meta.auth = "signing_in"
	meta.status = "syncing"
	publishMeta()

	authLib.loginPassword(server, args.username, args.password, function(ok, result)
		if epoch ~= accountEpoch then
			reply(sender, id, false, "canceled")
			return
		end
		if not ok then
			meta.auth = previous ~= nil and "signed_in" or "signed_out"
			meta.status = "idle"
			local code = result and result.error or "credentials"
			meta.message = result and result.message or nil
			publishMeta()
			reply(sender, id, false, code)
			return
		end
		if configuredServer() ~= server then
			meta.auth = previous ~= nil and "signed_in" or "signed_out"
			meta.status = "error"
			meta.message = noctalia.tr("auth.server_changed")
			publishMeta()
			reply(sender, id, false, "server_changed")
			return
		end

		authLib.validateCookie(server, result.cookie, function(valid, validation)
			if epoch ~= accountEpoch then
				reply(sender, id, false, "canceled")
				return
			end
			if not valid then
				local kind = validation and validation.kind
				local code = "credentials"
				local message = noctalia.tr("error.unauthorized")
				if kind == http.KIND.network then
					code = "network"
					message = noctalia.tr("error.network")
				elseif kind == http.KIND.rate_limit then
					code = "rate_limit"
					message = noctalia.tr("error.rate_limit")
				end
				meta.auth = previous ~= nil and "signed_in" or "signed_out"
				meta.status = "idle"
				meta.message = message
				publishMeta()
				reply(sender, id, false, code)
				return
			end
			if configuredServer() ~= server then
				meta.auth = previous ~= nil and "signed_in" or "signed_out"
				meta.status = "error"
				meta.message = noctalia.tr("auth.server_changed")
				publishMeta()
				reply(sender, id, false, "server_changed")
				return
			end
			-- A sign-in replaces the account: drop the old account's data and
			-- invalidate callbacks that still belong to it.
			resetAccount()
			session = result
			sessionLib.save(session)
			meta.auth = "signed_in"
			meta.server = server
			meta.username = session.username
			meta.status = "idle"
			meta.message = nil
			publishMeta()
			reply(sender, id, true)
			jobFeeds()
			nextRefreshAt = noctalia.nowMs() + syncIntervalMs()
			pump()
		end)
	end)
end

handlers["auth.cookie"] = function(args, sender, id)
	local value = sessionLib.cookieValue({ cookie = args.cookie })
	if value == nil then
		reply(sender, id, false, "missing_fields")
		return
	end
	local server = configuredServer()
	if server == nil then
		publishServerConfigError()
		reply(sender, id, false, "bad_server")
		return
	end
	local epoch = accountEpoch
	local previous = session
	local prevAuth = meta.auth
	meta.auth = "signing_in"
	meta.status = "syncing"
	publishMeta()

	authLib.validateCookie(server, value, function(valid, validation)
		if epoch ~= accountEpoch then
			reply(sender, id, false, "canceled")
			return
		end
		if not valid then
			local kind = validation and validation.kind
			local code = "credentials"
			local message = noctalia.tr("error.unauthorized")
			if kind == http.KIND.network then
				code = "network"
				message = noctalia.tr("error.network")
			elseif kind == http.KIND.rate_limit then
				code = "rate_limit"
				message = noctalia.tr("error.rate_limit")
			end
			meta.auth = previous ~= nil and prevAuth or "signed_out"
			meta.status = "error"
			meta.message = message
			publishMeta()
			reply(sender, id, false, code)
			return
		end
		if configuredServer() ~= server then
			meta.auth = previous ~= nil and prevAuth or "signed_out"
			meta.status = "error"
			meta.message = noctalia.tr("auth.server_changed")
			publishMeta()
			reply(sender, id, false, "server_changed")
			return
		end
		local data = validation.data or {}
		local newSession = {
			schema = sessionLib.SCHEMA,
			server = server,
			username = data.user_profile and data.user_profile.username or data.username,
			cookie = value,
			userId = data.user_id,
			savedAt = os.time(),
		}
		-- A sign-in replaces the account: drop the old account's data and
		-- invalidate callbacks that still belong to it.
		resetAccount()
		session = newSession
		sessionLib.save(session)
		meta.auth = "signed_in"
		meta.username = session.username
		meta.server = server
		meta.status = "idle"
		publishAll()
		reply(sender, id, true)
		jobFeeds()
		nextRefreshAt = noctalia.nowMs() + syncIntervalMs()
		pump()
	end)
end

handlers["auth.logout"] = function(args, sender, id)
	local old = session
	resetAccount()
	publishAll()
	reply(sender, id, true)
	if old ~= nil then
		authLib.logout(old.server, old.cookie)
	end
end

handlers["sync.feeds"] = function(args, sender, id)
	jobFeeds()
	reply(sender, id, true)
end

handlers["sync.refresh"] = function(args, sender, id)
	jobRefresh()
	reply(sender, id, true)
end

handlers["page.load"] = function(args, sender, id)
	local kind = args.kind or "unread"
	if kind ~= "unread" and kind ~= "focus" and kind ~= "saved" and kind ~= "feed" then
		kind = "unread"
	end
	local feedId = nil
	if kind == "feed" then
		feedId = tonumber(args.feedId)
		if feedId == nil then
			reply(sender, id, false, "bad_args")
			return
		end
	elseif args.feedId ~= nil then
		feedId = tonumber(args.feedId)
	end
	local pageNo = math.max(1, math.min(PAGE_MAX, tonumber(args.page) or 1))
	startPage(viewOf(sender), kind, feedId, args.folderId, pageNo, false)
	reply(sender, id, true)
end

handlers["page.more"] = function(args, sender, id)
	local view = viewOf(sender)
	local model = pages[view]
	if model.hasMore ~= true then
		reply(sender, id, true)
		return
	end
	local nextPage = math.min(PAGE_MAX, (model.page or 1) + 1)
	startPage(view, model.kind or "unread", model.feedId, model.folderId, nextPage, true)
	reply(sender, id, true)
end

handlers["story.load"] = function(args, sender, id)
	openStory(viewOf(sender), args.hash)
	reply(sender, id, true)
end

handlers["story.read"] = function(args, sender, id)
	setRead(args.hash, true, args.score, args.feedId, viewOf(sender))
	reply(sender, id, true)
end

handlers["story.unread"] = function(args, sender, id)
	setRead(args.hash, false, args.score, args.feedId, viewOf(sender))
	reply(sender, id, true)
end

-- Full text is a user action, never an auto-fetch: `t` in the reading view.
handlers["story.original"] = function(args, sender, id)
	local view = viewOf(sender)
	local story = findStory(args.hash, view)
	if story == nil then
		reply(sender, id, false, "not_found")
		return
	end
	local cached = articleCache[args.hash]
	if cached ~= nil and cached.source == "original" and type(cached.markdown) == "string" and cached.markdown ~= "" then
		articles[view] = cached
		publishArticle(view)
		reply(sender, id, true)
		return
	end

	local gen = articleGen[view]
	request(api.originalText(args.hash), 50, "text", function(result, ok, done)
		done()
		local stillCurrent = gen == articleGen[view] and articles[view] ~= nil and articles[view].hash == args.hash
		if not ok then
			if result.canceled == true then
				reply(sender, id, false, "canceled")
				return
			end
			-- Keep the feed content; the badge is enough to explain the miss.
			if stillCurrent then
				articles[view].message = noctalia.tr("error.full_text")
				publishArticle(view)
			end
			reply(sender, id, false, result.kind)
			return
		end
		local data = result.data or {}
		if data.failed == true or type(data.original_text) ~= "string" or #data.original_text < 100 then
			if stillCurrent then
				articles[view].message = noctalia.tr("error.full_text")
				publishArticle(view)
			end
			reply(sender, id, false, "failed")
			return
		end
		local markdown = htmlLib.toMarkdown(data.original_text, story.url)
		local article = {
			schema = SCHEMA,
			hash = args.hash,
			title = story.title,
			feedTitle = story.feedTitle,
			authors = story.authors,
			publishedAt = story.timestamp,
			markdown = markdown,
			source = "original",
			url = story.url,
			read = story.read,
			starred = story.starred,
			loading = false,
			error = nil,
			message = nil,
			fetchedAt = noctalia.nowMs(),
		}
		articleCache[args.hash] = article
		saveArticles()
		if stillCurrent then
			articles[view] = article
			publishArticle(view)
			reply(sender, id, true)
		else
			reply(sender, id, false, "canceled")
		end
	end, {
		key = "original:" .. view .. ":" .. tostring(args.hash),
		onCancel = function()
			reply(sender, id, false, "canceled")
		end,
	})
end

handlers["story.save"] = function(args, sender, id)
	setStar(args.hash, true, viewOf(sender))
	reply(sender, id, true)
end

handlers["story.unsave"] = function(args, sender, id)
	setStar(args.hash, false, viewOf(sender))
	reply(sender, id, true)
end

handlers["queue.flush"] = function(args, sender, id)
	queueLib.save(q)
	queueFlush()
	reply(sender, id, true)
end

-- Mark every unread story in one feed older than `cutoff` as read. The panel
-- confirms first; here we validate, call the server, then refresh counts so
-- the optimistic zero is reconciled by the next poll.
handlers["feed.markOlder"] = function(args, sender, id)
	local feedId = tonumber(args.feedId)
	local cutoff = tonumber(args.cutoff)
	if feedId == nil or cutoff == nil or cutoff <= 0 then
		reply(sender, id, false, "bad_args")
		return
	end
	local feed = feedsLib.get(feedModel, feedId)
	if feed == nil or (feed.unread or 0) <= 0 then
		reply(sender, id, false, "nothing")
		return
	end

	request(api.markFeedRead(feedId, cutoff), 15, "writes", function(result, ok, done)
		done()
		if not ok then
			-- noteResult already published an honest status; nothing to roll back
			-- because the feed counts were not touched yet.
			reply(sender, id, false, result.canceled == true and "canceled" or result.kind)
			return
		end
		feed.ps = 0
		feed.nt = 0
		feed.unread = 0
		refreshUnreadTotal()
		local function markPageStoriesOlderRead(page)
			if type(page) ~= "table" then
				return
			end
			for _, story in ipairs(page.stories or {}) do
				if story.feedId == feedId and (tonumber(story.timestamp) or 0) <= cutoff then
					story.read = true
				end
			end
		end
		for _, view in ipairs(VIEWS) do
			markPageStoriesOlderRead(pages[view])
			local art = articles[view]
			if art ~= nil and art.hash ~= nil then
				local st = findStory(art.hash, view)
				if st ~= nil and st.feedId == feedId and (tonumber(st.timestamp) or 0) <= cutoff then
					art.read = true
					publishArticle(view)
				end
			end
		end
		for _, cachedPage in pairs(pageCache) do
			markPageStoriesOlderRead(cachedPage)
		end
		meta.status = "idle"
		meta.message = nil
		saveFeeds()
		savePages()
		saveMeta()
		publishMeta()
		publishFeeds()
		for _, view in ipairs(VIEWS) do
			publishPage(view)
		end
		reply(sender, id, true)
		jobRefresh()
	end, {
		key = "mark_feed_read:" .. tostring(feedId) .. ":" .. tostring(cutoff),
		onCancel = function()
			reply(sender, id, false, "canceled")
		end,
	})
end

handlers["diag.ping"] = function(args, sender, id)
	reply(sender, id, true)
end

noctalia.state.watch("nb.cmd", function(cmd)
	if type(cmd) ~= "table" or type(cmd.op) ~= "string" then
		return
	end
	local sender = tostring(cmd.sender or "unknown")
	local id = tonumber(cmd.id) or 0
	if id <= (lastCmd[sender] or 0) then
		return
	end
	lastCmd[sender] = id

	-- Take a copy, then remove the envelope before any async work. This keeps
	-- a password or cookie out of long-lived plugin state and clears it even
	-- if the handler replies with an error or never replies.
	local args = cmd.args or {}
	local current = noctalia.state.get("nb.cmd")
	if type(current) == "table" and current.sender == cmd.sender and current.id == cmd.id then
		noctalia.state.set("nb.cmd", nil)
	end

	local handler = handlers[cmd.op]
	if handler == nil then
		reply(sender, id, false, "unsupported")
		return
	end
	handler(args, sender, id)
end)

-- ── restore ─────────────────────────────────────────────────────
cache.cleanupTmp()

local restoreServer = configuredServer()

if session ~= nil then
	local bound = session.server
	if restoreServer == nil or bound ~= restoreServer then
		-- The reset already set meta.server to the configured value.
		failServer(restoreServer == nil and "bad_server" or "server_changed")
	else
		local cachedFeeds = cache.load("feeds.json", SCHEMA)
		if type(cachedFeeds) == "table" and type(cachedFeeds.feeds) == "table" and type(cachedFeeds.order) == "table" then
			-- An older snapshot could save an empty feed map beside a populated order
			-- (integer table keys do not survive JSON). Ignore it and refetch.
			if next(cachedFeeds.feeds) ~= nil or #cachedFeeds.order == 0 then
				if type(cachedFeeds.folders) ~= "table" then
					cachedFeeds.folders = {}
				end
				feedModel = cachedFeeds
			end
		end

		local cachedPages = cache.load("pages.json", SCHEMA)
		if type(cachedPages) == "table" and type(cachedPages.views) == "table" then
			for k, v in pairs(cachedPages.views) do
				if type(k) == "string" and type(v) == "table" and type(v.stories) == "table" then
					putPageCache(k, v)
				end
			end
			local cached = pageCache[pageKey("unread", nil, nil, 1)]
			if cached ~= nil then
				for _, view in ipairs(VIEWS) do
					pages[view] = clonePage(cached)
				end
			end
		end

		local cachedArticles = cache.load("articles.json", SCHEMA)
		if type(cachedArticles) == "table" and type(cachedArticles.entries) == "table" then
			for k, v in pairs(cachedArticles.entries) do
				if type(k) == "string" and type(v) == "table" and type(v.hash) == "string" then
					articleCache[k] = v
				end
			end
		end

		local cachedMeta = cache.load("meta.json", SCHEMA)
		if type(cachedMeta) == "table" then
			if type(cachedMeta.counts) == "table" then
				meta.counts = {
					unread = tonumber(cachedMeta.counts.unread) or 0,
					focus = tonumber(cachedMeta.counts.focus),
					saved = tonumber(cachedMeta.counts.saved) or 0,
				}
			end
			if type(cachedMeta.premium) == "boolean" then
				meta.premium = cachedMeta.premium
			end
			meta.paywall = cachedMeta.paywall == true
			meta.syncedAt = tonumber(cachedMeta.syncedAt) or 0
			if type(cachedMeta.username) == "string" then
				meta.username = cachedMeta.username
			end
			notificationState.focusPs = tonumber(cachedMeta.focusPs)
			notificationState.lastNotifyAt = tonumber(cachedMeta.lastNotifyAt) or 0
			restoreSeenFocusHashes(cachedMeta.seenFocusHashes)
		end

		meta.server = restoreServer
		refreshUnreadTotal()
		meta.auth = "signed_in"
		meta.username = session.username or meta.username
		meta.status = "idle"
		publishAll()

		jobFeeds()
		nextRefreshAt = noctalia.nowMs() + syncIntervalMs()
		queueLib.save(q)
		queueFlush()
		pump()
	end
else
	resetAccount()
	meta.auth = "signed_out"
	meta.server = restoreServer
	if restoreServer == nil then
		meta.status = "error"
		meta.message = noctalia.tr("error.server_config")
	end
	publishAll()
end

-- ── lifecycle ───────────────────────────────────────────────────
function update()
	local now = noctalia.nowMs()

	if inflight ~= nil and (now - inflight.started) > REQUEST_TIMEOUT_MS then
		-- Mark the running job so a late response is dropped, then release
		-- the slot so the next request can start.
		inflight.abandoned = true
		inflight = nil
		offlineFails = math.min(offlineFails + 1, 4)
		meta.offline = true
		meta.status = "error"
		meta.message = noctalia.tr("error.network")
		publishMeta()
	end

	if session == nil or meta.auth == "expired" or meta.auth == "signed_out" or meta.auth == "signing_in" then
		return
	end
	if now < pausedUntil then
		return
	end
	if now >= nextRefreshAt then
		nextRefreshAt = now + syncIntervalMs()
		jobRefresh()
	end
	if meta.offline and meta.retryAt > 0 and now >= meta.retryAt then
		meta.retryAt = 0
		meta.offline = false
		publishMeta()
		jobFeeds()
	end
	-- Retry pending marks whenever the backoff has expired. The flush job is
	-- de-duplicated by name, so calling this every tick queues at most one.
	if #q.intents > 0 then
		queueFlush()
	end
	pump()
end

function onConfigChanged()
	local server = configuredServer()
	if session ~= nil and (server == nil or session.server ~= server) then
		failServer(server == nil and "bad_server" or "server_changed")
		return
	end
	if server == nil then
		meta.server = nil
		publishServerConfigError()
		return
	end
	meta.server = server
	-- Leave meta.auth alone: a session can be expired while still present, and
	-- a settings change must not turn that back into "signed_in".
	if session == nil then
		meta.status = "idle"
		meta.message = nil
	end
	nextRefreshAt = noctalia.nowMs() + 1000
	publishMeta()
end

function onResume()
	notificationState.primed = false
	meta.offline = false
	offlineFails = 0
	if noctalia.nowMs() >= pausedUntil then
		pausedUntil = 0
		meta.retryAt = 0
	end
	nextRefreshAt = noctalia.nowMs() + 2000
	publishMeta()
end

function onSuspend()
	if session == nil then
		return
	end
	queueLib.save(q)
	saveFeeds()
	savePages()
	saveMeta()
end

function onExit()
	if session == nil then
		return
	end
	queueLib.save(q)
	saveFeeds()
	savePages()
	saveMeta()
end

function onEnable()
	if session ~= nil and meta.auth ~= "expired" and meta.auth ~= "signed_out" then
		jobFeeds()
	end
end
