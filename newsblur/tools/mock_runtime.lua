--[[
tools/mock_runtime.lua - offline harness for the NewsBlur plugin.

Runs under stock Lua 5.4 (the sources stay in a portable subset):
    lua5.4 tools/mock_runtime.lua

It stubs noctalia.*, ui.*, panel, barWidget and the state channel, loads the
real service/quick/auth/widget entries, and drives them exactly as the shell
would. JSON is a sentinel round-trip (the runtime's own codec is not under
test); the fixtures below are the payloads the real API returns.

Covered: signed-out boot, cookie sign-in validation, feed normalization and
counts, page load, Markdown conversion, optimistic read and save, queue flush,
offline queue survival across a service restart, free-river paywall, 429 pause,
silent authenticated:false expiry, and that every entry builds a render tree.
]]

local PLUGIN_DIR = (arg and arg[0] or "tools/mock_runtime.lua"):gsub("tools/mock_runtime.lua$", "")
if PLUGIN_DIR == "" then
	PLUGIN_DIR = "./"
end

local clock = 1796868000000

-- The plugin reads os.time() for second stamps; drive it from the same fake
-- clock so queue backoff is testable without sleeping.
local realTime = os.time
os.time = function(value)
	if value ~= nil then
		return realTime(value)
	end
	return math.floor(clock / 1000)
end

local failures = 0
local checks = 0

local function expect(condition, message)
	checks = checks + 1
	if condition then
		print("  ok   " .. message)
	else
		failures = failures + 1
		print("  FAIL " .. message)
	end
end

-- ── state channel ───────────────────────────────────────────────
local stateStore = {}
local watchers = {}

local function stateSet(key, value)
	stateStore[key] = value
	local watcher = watchers[key]
	if watcher ~= nil then
		watcher(value)
	end
end

local function stateWatch(key, callback)
	watchers[key] = callback
end

-- ── sentinel JSON + in-memory filesystem ────────────────────────
local decodeMap = {}
local encodeSeq = 0

local json = {
	encode = function(value)
		encodeSeq = encodeSeq + 1
		local token = "\1json" .. tostring(encodeSeq)
		decodeMap[token] = value
		return token
	end,
	decode = function(text)
		if type(text) ~= "string" then
			return nil, "bad"
		end
		local value = decodeMap[text]
		if value == nil then
			return nil, "bad"
		end
		return value
	end,
}

local files = {}
local pluginData = "/data"

local function pathEntries(prefix)
	local result = {}
	for path in pairs(files) do
		if path:sub(1, #prefix) == prefix then
			local rest = path:sub(#prefix + 1)
			local first = rest:match("^([^/]+)")
			if first ~= nil and not result[first] then
				result[first] = true
				table.insert(result, first)
			end
		end
	end
	return result
end

local fs = {
	pluginDataDir = function()
		return pluginData
	end,
	pluginDir = function()
		return "."
	end,
	readFile = function(path)
		return files[path]
	end,
	writeFile = function(path, contents)
		files[path] = contents
		return true
	end,
	renameFile = function(from, to)
		files[to] = files[from]
		files[from] = nil
		return true
	end,
	removeFile = function(path)
		files[path] = nil
		return true
	end,
	fileExists = function(path)
		return files[path] ~= nil
	end,
	fileInfo = function(path)
		if files[path] == nil then
			return nil, "missing"
		end
		return { size = #files[path], mtime = os.time(), isDir = false }
	end,
	listDir = function(path)
		return pathEntries(path .. "/")
	end,
	mkdirAll = function()
		return true
	end,
}

-- ── fixtures ────────────────────────────────────────────────────
local fixtures = {}

local function resetFixtures()
	fixtures = {
		feeds = {
			authenticated = true,
			user_id = 42,
			user_profile = { username = "alice" },
			starred_count = 9,
			feeds = {
				["12"] = {
					id = 12,
					feed_title = "Phoronix",
					feed_address = "https://phoronix.com/feed",
					ps = 3,
					nt = 2,
					ng = 4,
					active = true,
					updated_seconds_ago = 180,
				},
				["34"] = {
					id = 34,
					feed_title = "Lobsters",
					feed_address = "https://lobste.rs/rss",
					ps = 1,
					nt = 1,
					ng = 0,
					active = true,
					updated_seconds_ago = 300,
				},
			},
			folders = { { Tech = { 12, { AI = { 34 } } } } },
		},
		premium = { code = 1, is_premium = true, is_premium_archive = false },
		river = {
			authenticated = true,
			code = 1,
			has_more = false,
			stories = {
				{
					story_hash = "12:abc123",
					story_title = "Wayland adds fractional scaling",
					story_feed_id = 12,
					story_timestamp = tostring(1796867000),
					read_status = 0,
					score = 1,
					story_permalink = "https://phoronix.com/story",
					story_content = "<h1>Wayland</h1><script>alert(1)</script><p>Text &amp; more</p><ul><li>One</li></ul>",
					story_tags = { "wayland" },
				},
				{
					story_hash = "34:def456",
					story_title = "A tour of Luau type checking",
					story_feed_id = 34,
					story_timestamp = tostring(1796865000),
					read_status = 0,
					score = 0,
					story_permalink = "https://lobste.rs/s/1",
					story_content = "<p>Second story</p>",
					story_tags = {},
				},
			},
		},
		refresh = {
			authenticated = true,
			feeds = {
				["12"] = { ps = 2, nt = 2, ng = 4, feed_title = "Phoronix", active = true },
				["34"] = { ps = 1, nt = 1, ng = 0, feed_title = "Lobsters", active = true },
			},
		},
		focusHashes = {
			authenticated = true,
			unread_feed_story_hashes = { ["12"] = { "12:abc123" }, ["34"] = { "34:def456" } },
		},
		mark = { code = 1, story_hashes = { "12:abc123" } },
		star = { code = 1, starred_count = 10 },
		status = nil,
	}
end

resetFixtures()

-- ── HTTP mock ───────────────────────────────────────────────────
local requests = {}
local netDown = false
local forcedStatus = nil

local function routeOf(url)
	local path = url:gsub("^https?://[^/]+", "")
	return path:match("^[^?]+") or path
end

local function responseFor(url)
	local path = routeOf(url)
	if path == "/reader/feeds" then
		return 200, fixtures.feeds
	elseif path == "/reader/river_stories" then
		if fixtures.riverPaywall and url:find("read_filter=focus", 1, true) and not url:find("[?&]h=", 1, false) then
			return 200, {
				authenticated = true,
				code = 0,
				message = "Focus is a premium feature.",
				has_more = false,
				stories = {},
			}
		end
		return 200, fixtures.river
	end
	if path:match("^/reader/feed/") then
		return 200, fixtures.river
	end
	if path == "/reader/refresh_feeds" then
		return 200, fixtures.refresh
	elseif path == "/reader/unread_story_hashes" then
		return 200, fixtures.focusHashes
	elseif path == "/reader/starred_stories" then
		return 200, { authenticated = true, stories = {}, feeds = {} }
	elseif path == "/reader/mark_story_hashes_as_read" then
		return 200, fixtures.mark
	elseif path == "/reader/mark_story_hash_as_unread" then
		return 200, fixtures.mark
	elseif path == "/reader/mark_feed_as_read" then
		return 200, { code = 1 }
	elseif path:match("^/reader/mark_story_hash_as_star") then
		return 200, fixtures.star
	elseif path == "/reader/mark_story_hash_as_unstarred" then
		return 200, fixtures.star
	elseif path == "/profile/is_premium" then
		return 200, fixtures.premium
	elseif path == "/rss_feeds/original_text" then
		return 200, {
			authenticated = true,
			story_hash = "12:abc123",
			original_text = "<h2>Extracted</h2><p>" .. string.rep("Full text body. ", 12) .. "</p>",
			failed = false,
		}
	elseif path == "/api/logout" then
		return 200, { code = 1 }
	end
	return 404, { code = -1, message = "not found" }
end

-- ── noctalia stub ───────────────────────────────────────────────
local cfg = {
	server = "https://www.newsblur.com",
	sync_minutes = 5,
	mark_read_on_open = true,
	show_badge = true,
	notifications = false,
}

local notifications = {}
local clipboard = nil
local contextMenus = {}
local commands = {}
local toggledPanels = {}
local logLines = {}
local updateInterval = nil
local deferredHttp = nil

local function deliverHttp(request, callback)
	if netDown then
		callback({ ok = false, status = 0, body = "" })
		return
	end
	local status, data = responseFor(request.url)
	if forcedStatus ~= nil then
		status = forcedStatus
		data = nil
	end
	local body = data ~= nil and json.encode(data) or ""
	callback({ ok = status >= 200 and status < 300, status = status, body = body })
end

local function tr(key, subst)
	local text = key
	if type(subst) == "table" then
		for name, value in pairs(subst) do
			text = text:gsub("{" .. name .. "}", tostring(value))
		end
	end
	return text
end

noctalia = {
	log = function(message)
		logLines[#logLines + 1] = message
	end,
	getConfig = function(key)
		return cfg[key]
	end,
	setUpdateInterval = function(ms)
		updateInterval = ms
	end,
	nowMs = function()
		return clock
	end,
	tr = tr,
	trp = function(key, _, subst)
		return tr(key, subst)
	end,
	commandExists = function(name)
		return name == "chmod" or name == "curl" or name == "xdg-open"
	end,
	runAsync = function(cmd)
		commands[#commands + 1] = cmd
		return true
	end,
	http = function(request, callback)
		requests[#requests + 1] = request
		if deferredHttp ~= nil then
			deferredHttp[#deferredHttp + 1] = function()
				deliverHttp(request, callback)
			end
			return true
		end
		deliverHttp(request, callback)
		return true
	end,
	togglePanel = function(id)
		toggledPanels[#toggledPanels + 1] = id
	end,
	notify = function(title, body, options)
		notifications[#notifications + 1] = title
		if noctalia.notifyCalls == nil then
			noctalia.notifyCalls = {}
		end
		noctalia.notifyCalls[#noctalia.notifyCalls + 1] = { title = title, body = body, options = options }
	end,
	notifyError = function(title)
		notifications[#notifications + 1] = title
	end,
	copyToClipboard = function(text)
		clipboard = text
		return true
	end,
	getSetting = function()
		return nil
	end,
	getenv = function()
		return nil
	end,
	expandPath = function(path)
		return path
	end,
	formatTime = function()
		return ""
	end,
	timeFormat = function()
		return ""
	end,
	dateFormat = function()
		return ""
	end,
	isValidTimezone = function()
		return true
	end,
	isDarkMode = function()
		return true
	end,
	getColor = function()
		return "#ffffff"
	end,
	fuzzyScore = function(pattern, text)
		if pattern == "" then
			return 1
		end
		if tostring(text):lower():find(tostring(pattern):lower(), 1, true) then
			return 1
		end
		return nil
	end,
	state = {
		set = stateSet,
		get = function(key)
			return stateStore[key]
		end,
		watch = stateWatch,
	},
	json = json,
	string = {
		trim = function(value)
			return (tostring(value):gsub("^%s+", ""):gsub("%s+$", ""))
		end,
		urlEncode = function(value)
			return (tostring(value):gsub("[^%w%-%_%.%~]", function(char)
				return string.format("%%%02X", string.byte(char))
			end))
		end,
		urlDecode = function(value)
			return (tostring(value):gsub("%%(%x%x)", function(hex)
				return string.char(tonumber(hex, 16))
			end))
		end,
	},
	readFile = fs.readFile,
	writeFile = fs.writeFile,
	renameFile = fs.renameFile,
	removeFile = fs.removeFile,
	fileExists = fs.fileExists,
	fileInfo = fs.fileInfo,
	listDir = fs.listDir,
	mkdirAll = fs.mkdirAll,
	pluginDir = fs.pluginDir,
	pluginDataDir = fs.pluginDataDir,
}

-- ── ui stub ─────────────────────────────────────────────────────
local ui = {}
local function node(kind)
	return function(props, children)
		return { type = kind, props = props or {}, children = children or {} }
	end
end
for _, kind in ipairs({
	"column", "row", "scroll", "box", "label", "fillLabel", "markdown", "glyph",
	"image", "separator", "spacer", "progress", "button", "graph", "input",
	"select", "toggle", "slider", "dragSource", "dropZone", "pixelStream",
	"colorPicker", "segmented",
}) do
	ui[kind] = node(kind)
end

_G.ui = ui

local panelTree = nil
local panelClosed = 0
local function treeChildrenAreTables(node)
	if type(node) ~= "table" then
		return false
	end
	for _, child in ipairs(node.children or {}) do
		if type(child) ~= "table" or not treeChildrenAreTables(child) then
			return false
		end
	end
	return true
end
_G.panel = {
	render = function(tree)
		panelTree = tree
	end,
	close = function()
		panelClosed = panelClosed + 1
	end,
	openContextMenu = function(request)
		contextMenus[#contextMenus + 1] = request
		return true
	end,
	setNeedsFrameTick = function() end,
	setWantsSecondTicks = function() end,
}

local shortcutState = { label = nil, icon = nil, active = nil, enabled = nil }
_G.shortcut = {
	setLabel = function(text)
		shortcutState.label = text
	end,
	setIcon = function(on)
		shortcutState.icon = on
	end,
	setActive = function(active)
		shortcutState.active = active
	end,
	setEnabled = function(enabled)
		shortcutState.enabled = enabled
	end,
}

local launcherQuery = nil
local launcherResults = {}
_G.launcher = {
	setResults = function(query, results)
		launcherQuery = query
		launcherResults = results or {}
	end,
	setQuery = function() end,
}

local widgetText = nil
local widgetGlyphColor = nil
local widgetTooltip = nil
_G.barWidget = {
	setGlyph = function() end,
	setText = function(text)
		widgetText = text
	end,
	setGlyphColor = function(role)
		widgetGlyphColor = role
	end,
	setColor = function() end,
	setTooltip = function(tooltip)
		widgetTooltip = tooltip
	end,
	clearTooltip = function() end,
	setVisible = function() end,
	isVertical = function()
		return false
	end,
}

-- ── module loader ───────────────────────────────────────────────
local moduleCache = {}

local function loadModule(resolvedPath)
	if moduleCache[resolvedPath] ~= nil then
		return moduleCache[resolvedPath]
	end
	local handle = assert(io.open(PLUGIN_DIR .. resolvedPath, "r"), "cannot open " .. resolvedPath)
	local source = handle:read("*a")
	handle:close()
	local dir = resolvedPath:match("^(.*)/") or "."
	local prefix = 'local __dir = "' .. dir .. '"\nlocal require = function(p) return __load(__dir, p) end\n'
	local chunk = assert(load(prefix .. source, resolvedPath))
	local value = chunk()
	moduleCache[resolvedPath] = value
	return value
end

function __load(dir, path)
	local resolved
	if path:sub(1, 2) == "./" then
		resolved = dir .. "/" .. path:sub(3)
	else
		resolved = dir .. "/" .. path
	end
	return loadModule(resolved)
end

local function loadEntry(name)
	local handle = assert(io.open(PLUGIN_DIR .. name, "r"), "cannot open " .. name)
	local source = handle:read("*a")
	handle:close()
	local prefix = 'local __dir = "."\nlocal require = function(p) return __load(__dir, p) end\n'
	local chunk = assert(load(prefix .. source, name))
	chunk()
end

-- Every entry defines its own update(); the harness keeps the service's, since
-- panels are driven directly below.
local activeUpdate = nil

local function tick(times)
	for _ = 1, times or 1 do
		clock = clock + 1000
		if activeUpdate ~= nil then
			activeUpdate()
		end
	end
end

local function tickUntil(condition, maxTicks)
	for _ = 1, maxTicks or 8 do
		tick(1)
		if condition() then
			return true
		end
	end
	return condition()
end

local function command(sender, op, args)
	clock = clock + 1
	stateSet("nb.cmd", { sender = sender, id = clock, op = op, args = args or {} })
	tick(1)
end

local function metaState()
	return stateStore["nb.meta"] or {}
end

local function feedState()
	return stateStore["nb.feeds"] or {}
end

local function pageState()
	return stateStore["nb.page.quick"] or {}
end

local function countFeeds(model)
	local n = 0
	for _ in pairs(model.feeds or {}) do
		n = n + 1
	end
	return n
end

-- ── run ─────────────────────────────────────────────────────────
print("service: signed-out boot")
loadEntry("service.luau")
activeUpdate = update
expect(metaState().auth == "signed_out", "boots signed out without a session")
expect(countFeeds(feedState()) == 0, "no feeds before sign-in")

print("widget: signed out")
loadEntry("widget.luau")
expect(widgetText == "", "no count while signed out")
expect(widgetGlyphColor == "on_surface_variant", "glyph is muted while signed out")

print("auth: reject a silent authenticated:false payload")
fixtures.feeds = { authenticated = false, feeds = { ["0:1"] = { ps = 9, nt = 9, feed_title = "dummy" } } }
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=bad" })
expect(metaState().auth == "signed_out", "silent auth failure stays signed out")
expect(countFeeds(feedState()) == 0, "dummy anonymous feeds are never published")

print("auth: cookie sign-in and feed normalization")
resetFixtures()
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=good" })
expect(metaState().auth == "signed_in", "signed in after validation")
expect(metaState().counts.unread == 7, "unread total is ps + nt (7)")
expect(metaState().counts.saved == 9, "saved count comes from starred_count")
expect(countFeeds(feedState()) == 2, "two feeds normalized")
local stringKeys = true
for key in pairs(feedState().feeds or {}) do
	if type(key) ~= "string" then
		stringKeys = false
	end
end
expect(stringKeys, "feed keys are strings so the JSON snapshot round-trips")
expect(#(feedState().folders or {}) == 2, "nested folders flattened")
local folders = feedState().folders or {}
expect(folders[1].unread == 7 and folders[2].unread == 2, "folder unread aggregates descendants")
loadEntry("widget.luau")
expect(widgetText == "7", "widget shows the unread count")

print("page: unread river")
command("quick", "page.load", { kind = "unread" })
local page = pageState()
expect(#page.stories == 2, "two stories published")
expect(page.stories[1].hash == "12:abc123", "story_hash is the handle")
expect(page.stories[1].feedTitle == "Phoronix", "feed title resolved")
expect(page.hasMore == false, "has_more false respected")
expect(page.paywall == false, "no paywall on a premium river")
expect(page.stories[1].content == nil, "page summaries carry no HTML")

print("story: markdown without HTML")
command("quick", "story.load", { hash = "12:abc123" })
local article = stateStore["nb.article.quick"] or {}
expect(type(article.markdown) == "string" and #article.markdown > 0, "article markdown published")
expect(not article.markdown:find("<", 1, true), "raw HTML never reaches ui.markdown")
expect(article.markdown:find("# Wayland", 1, true) ~= nil, "headings converted")
expect(article.markdown:find("Text & more", 1, true) ~= nil, "entities decoded")
expect(article.markdown:find("script", 1, true) == nil, "scripts stripped")

print("read: optimistic count and queue flush")
local beforeReads = #requests
command("quick", "story.read", { hash = "12:abc123", score = 1, feedId = 12 })
expect(metaState().counts.unread == 6, "unread decremented optimistically")
expect(feedState().feeds["12"].ps == 2, "score > 0 decrements ps")
local sawReadPost = false
for i = beforeReads + 1, #requests do
	if routeOf(requests[i].url) == "/reader/mark_story_hashes_as_read" then
		sawReadPost = true
	end
end
expect(sawReadPost, "read mark sent to the server")
expect(metaState().queue.reads == 0, "queue drained after a successful flush")

print("save: optimistic count and server total")
command("quick", "story.save", { hash = "12:abc123" })
expect(metaState().counts.saved == 10, "saved count incremented")
tickUntil(function()
	return (metaState().queue or {}).stars == 0
end, 5)
expect(metaState().queue.stars == 0, "star queue drained")
expect(pageState().stories[1].starred == true, "row shows the saved marker")

print("offline: marks survive a service restart")
netDown = true
command("quick", "story.read", { hash = "34:def456", score = 0, feedId = 34 })
tick(2) -- the write bucket spaces requests out
expect(metaState().offline == true, "offline reported")
expect(metaState().queue.reads == 1, "unread mark queued offline")
expect(metaState().counts.unread == 5, "count still updated locally")
local queuedBefore = metaState().queue.reads

-- Restart the service VM: caches and queue reload from disk, network is still
-- down. The unsent mark must still be there.
watchers = {}
stateStore["nb.cmd"] = nil
loadEntry("service.luau")
activeUpdate = update
expect(metaState().queue.reads == queuedBefore, "queued mark survived the restart")
expect(metaState().auth == "signed_in", "session survived the restart")
expect(countFeeds(feedState()) == 2, "feeds survived the restart")
expect(feedState().feeds["12"] ~= nil, "feed lookup works after a restore")

netDown = false
tickUntil(function()
	return (metaState().queue or {}).reads == 0
end, 10)
expect(metaState().queue.reads == 0, "queue flushed after reconnect")
expect(metaState().offline == false, "offline flag cleared after a good request")

print("queue coalescing: read → unread → read leaves one read intent")
-- lib/queue.luau M.add() coalesces by hash+class: the last intent for a
-- dimension wins. Sending read, then unread, then read must leave exactly
-- one read intent in the queue, not three.
resetFixtures()
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=good4" })
-- Take the network down so intents accumulate without flushing.
netDown = true
command("quick", "story.read",   { hash = "12:abc123", score = 1, feedId = 12 })
command("quick", "story.unread", { hash = "12:abc123", score = 1, feedId = 12 })
command("quick", "story.read",   { hash = "12:abc123", score = 1, feedId = 12 })
tick(2)
expect((metaState().queue or {}).reads == 1, "three flips coalesce to one read intent in the queue")
-- Bring the network back up and confirm the single intent flushes cleanly.
netDown = false
tickUntil(function() return (metaState().queue or {}).reads == 0 end, 10)
expect((metaState().queue or {}).reads == 0, "the single coalesced intent flushes on reconnect")
resetFixtures()

print("too_old: optimistic rollback on unread rejection")
-- A story too old to mark unread: the server returns code -1 with a "too old"
-- message. The service must roll back the optimistic count, drop the intent
-- from the queue, and set meta.message so the UI can show the error.
-- Note: the mock HTTP stub is synchronous, so the rollback completes within
-- the same command() call. We verify the final settled state.
resetFixtures()
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=good3" })
-- Mark the story read first (succeeds) so its local read flag is true,
-- allowing the subsequent story.unread to pass the same-state guard in setRead.
command("quick", "story.read", { hash = "12:abc123", score = 1, feedId = 12 })
tickUntil(function() return (metaState().queue or {}).reads == 0 end, 10)
local unreadBefore = metaState().counts.unread
-- Arm the too_old response for the unread endpoint.
fixtures.mark = { code = -1, message = "Story is too old to mark as unread." }
command("quick", "story.unread", { hash = "12:abc123", score = 1, feedId = 12 })
tickUntil(function() return (metaState().queue or {}).reads == 0 end, 10)
expect(metaState().counts.unread == unreadBefore, "count is back to pre-command value after too_old rollback")
expect((metaState().queue or {}).reads == 0, "intent dropped from the queue after too_old")
expect(type(metaState().message) == "string" and metaState().message ~= "", "error message set after too_old")
resetFixtures()

print("free account: river paywall")
resetFixtures()
fixtures.premium = { code = 1, is_premium = false }
fixtures.river = {
	authenticated = true,
	code = 0,
	message = "The full River of News is a premium feature.",
	has_more = false,
	stories = {
		{ story_hash = "12:f1", story_title = "One", story_feed_id = 12, story_timestamp = tostring(1796867000), read_status = 0, score = 0 },
		{ story_hash = "12:f2", story_title = "Two", story_feed_id = 12, story_timestamp = tostring(1796866000), read_status = 0, score = 0 },
		{ story_hash = "12:f3", story_title = "Three", story_feed_id = 12, story_timestamp = tostring(1796865000), read_status = 0, score = 0 },
	},
}
command("quick", "page.load", { kind = "unread" })
expect(pageState().paywall == true, "code 0 marks the paywall")
expect(metaState().paywall == true, "paywall published to the panel")
expect(#pageState().stories == 3, "the three free stories are still shown")

print("rate limit: one pause, no storm")
forcedStatus = 429
local before = #requests
command("quick", "sync.refresh", {})
expect(metaState().status == "rate_limited", "rate limit surfaced")
expect((metaState().retryAt or 0) > clock, "retry time in the future")
tick(3)
local during = #requests - before
expect(during <= 2, "no request storm while paused (" .. tostring(during) .. ")")
forcedStatus = nil

print("silent auth failure on an existing session expires it")
fixtures.feeds = { authenticated = false, feeds = {} }
watchers = {}
stateStore["nb.cmd"] = nil
loadEntry("service.luau")
activeUpdate = update
tick(2)
expect(metaState().auth == "expired", "authenticated:false treated as expired")

print("quick panel: render and keys")
resetFixtures()
fixtures.feeds = {
	authenticated = true,
	starred_count = 0,
	feeds = { ["12"] = { id = 12, feed_title = "Phoronix", ps = 1, nt = 0, ng = 0, active = true } },
	folders = {},
}
watchers = {}
stateStore["nb.cmd"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=good2" })
command("quick", "sync.refresh", {})
command("quick", "page.load", { kind = "unread" })

loadEntry("quick.luau")
local panelUpdate = update
onOpen({})
expect(panelTree ~= nil and panelTree.type == "column", "quick panel renders a tree")
expect(treeChildrenAreTables(panelTree), "quick panel tree contains only table children")
onKey("j", true)
onKey("j", false)
onKey("m", true)
onKey("m", true) -- auto-repeat must latch
onKey("m", false)
panelUpdate()
expect(panelTree ~= nil, "panel still renders after keys")
onKey("s", true)
onKey("s", false)
panelUpdate()
onKey("f", true)
onKey("f", false)
panelUpdate()
-- A click must repaint immediately. Panels only tick after an explicit
-- setWantsSecondTicks opt-in, so a render deferred to update() would leave the
-- panel stale until it was closed and reopened.
onKey("h", true)
onKey("h", false)
panelUpdate()

local function findStoryRow(node)
	if type(node) ~= "table" then
		return nil
	end
	local props = node.props or {}
	local key = props.key
	if type(key) == "string" and key:sub(1, 6) == "story:" and props.onClick ~= nil then
		return node
	end
	for _, child in ipairs(node.children or {}) do
		local hit = findStoryRow(child)
		if hit ~= nil then
			return hit
		end
	end
	return nil
end

local function findDestructiveButton(node)
	if type(node) ~= "table" then
		return nil
	end
	local props = node.props or {}
	if node.type == "button" and props.variant == "destructive" and props.onClick ~= nil then
		return node
	end
	for _, child in ipairs(node.children or {}) do
		local hit = findDestructiveButton(child)
		if hit ~= nil then
			return hit
		end
	end
	return nil
end

local function findNodeByKey(node, prefix)
	if type(node) ~= "table" then
		return nil
	end
	local key = (node.props or {}).key
	if type(key) == "string" and key:sub(1, #prefix) == prefix then
		return node
	end
	for _, child in ipairs(node.children or {}) do
		local hit = findNodeByKey(child, prefix)
		if hit ~= nil then
			return hit
		end
	end
	return nil
end

-- Leave a row other than the first selected, so a click on it visibly repaints.
onKey("shift+g", true)
onKey("shift+g", false)
panelUpdate()

local row = findStoryRow(panelTree)
expect(row ~= nil, "story rows carry a click handler")
if row ~= nil then
	local listTree = panelTree
	row.props.onClick()
	expect(panelTree ~= listTree, "a click repaints without update()")
	expect(findStoryRow(panelTree) ~= nil, "one click selects without opening")
	local again = findStoryRow(panelTree)
	again.props.onClick()
	expect(findStoryRow(panelTree) == nil, "a second click on the row opens it")
end

-- Right-click menu sits on the row's menu glyph: the host only supplies a
-- context menu from a ui.button's onRightClick callback.
onKey("h", true)
onKey("h", false)
panelUpdate()
local menuButton = findNodeByKey(panelTree, "story-menu:")
expect(menuButton ~= nil, "story rows expose a right-click target")
if menuButton ~= nil then
	local menusBefore = #contextMenus
	menuButton.props.onRightClick()
	expect(#contextMenus == menusBefore + 1, "right-click opens a context menu")
	local request = contextMenus[#contextMenus]
	local ids = {}
	for _, item in ipairs(request.items) do
		if item.id ~= nil then
			ids[item.id] = true
		end
	end
	expect(ids.read and ids.save and ids.open and ids.copy and ids.older, "menu offers read, save, open, copy and mark-older")
	expect(type(request.context) == "string" and request.context ~= "", "menu carries its story hash")

	local target = nil
	for _, story in ipairs(pageState().stories or {}) do
		if story.hash == request.context then
			target = story
		end
	end
	expect(target ~= nil, "menu target is on the current page")
	if target ~= nil then
		local readsBefore = metaState().counts.unread
		onStoryMenuAction("read", request.context)
		expect(target.read == true, "menu marks the story read")
		expect(metaState().counts.unread == readsBefore - 1, "unread count follows the menu action")

		local reopened = findNodeByKey(panelTree, "story-menu:" .. request.context)
		reopened.props.onRightClick()
		local second = contextMenus[#contextMenus]
		expect(second.items[1].label == "story.mark_unread", "menu label reflects the new state")

		local commandsBefore = #commands
		onStoryMenuAction("open", request.context)
		expect(#commands == commandsBefore + 1 and commands[#commands][1] == "xdg-open", "menu opens the browser")
	end
end

onKey("r", true)
onKey("r", false)
expect(type(noctalia.state.get("nb.nav")) == "table" and noctalia.state.get("nb.nav").hash ~= nil, "r queues the reader navigation")
expect(toggledPanels[#toggledPanels] == "snowballons/newsblur:reader", "r opens the reader panel")

onClose()
expect(panelClosed == 0, "panel closed through the host, not the entry")

print("auth panel: render")
loadEntry("auth.luau")
local authUpdate = update
onOpen({})
expect(panelTree ~= nil, "auth panel renders a tree")
authUpdate()
onClose()

print("reader panel: nav, preview, keys")
noctalia.state.set("nb.nav", { target = "reader", kind = "unread", hash = "12:abc123" })
loadEntry("reader.luau")
local readerUpdate = update
onOpen({})
expect(panelTree ~= nil and panelTree.type == "column", "reader renders a tree")
expect(treeChildrenAreTables(panelTree), "reader tree contains only table children")
expect(noctalia.state.get("nb.nav") == nil, "reader consumes nb.nav")
expect(stateStore["nb.page.quick"] ~= nil and stateStore["nb.page.reader"] ~= nil, "both panels keep their own page state")

local function readerPage()
	return stateStore["nb.page.reader"] or {}
end

local function readerArticle()
	return stateStore["nb.article.reader"] or {}
end

local function pumpReader(times)
	for _ = 1, times or 1 do
		tick(1)
		readerUpdate()
	end
end

local function pumpReaderUntil(condition, times)
	for _ = 1, times or 10 do
		pumpReader(1)
		if condition() then
			return true
		end
	end
	return condition()
end

expect(pumpReaderUntil(function()
	return #(readerPage().stories or {}) == 2
end), "reader page published on its own key")
expect(pumpReaderUntil(function()
	local loaded = readerArticle()
	return loaded.hash == "12:abc123" and type(loaded.markdown) == "string" and #loaded.markdown > 0
end), "reader previews the requested story")
expect(findNodeByKey(panelTree, "article:") ~= nil, "article pane is rendered beside the list")
expect(readerPage().stories[1].read == true, "preview reuses the page's read flag")

onKey("j", true)
onKey("j", false)
expect(pumpReaderUntil(function()
	return readerArticle().hash == "34:def456"
end), "j previews the next story")
pumpReader(2)
expect(readerPage().stories[2].read == true, "the dwell marks the previewed story read")

local savedBefore = metaState().counts.saved
onKey("s", true)
onKey("s", false)
readerUpdate()
expect(metaState().counts.saved == savedBefore + 1, "s saves in the reader")
onKey("u", true)
onKey("u", false)
readerUpdate()
expect(readerPage().stories[2].read == false, "u marks unread in the reader")

local readerMenu = findNodeByKey(panelTree, "story-menu:")
expect(readerMenu ~= nil, "reader rows expose the right-click target")
if readerMenu ~= nil then
	local menusBefore = #contextMenus
	readerMenu.props.onRightClick()
	expect(#contextMenus == menusBefore + 1, "right-click works in the reader")
	local request = contextMenus[#contextMenus]
	local commandsBefore = #commands
	onReaderMenuAction("open", request.context)
	expect(#commands == commandsBefore + 1 and commands[#commands][1] == "xdg-open", "reader menu opens the browser")
end

onClose()
expect(noctalia.state.get("nb.open.reader") == false, "reader closed through the host")

print("launcher: /nb feed search")
resetFixtures()
watchers = {}
stateStore["nb.cmd"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=good3" })

loadEntry("launcher.luau")
onQuery("")
expect(launcherQuery == "", "results echo the query")
expect(launcherResults[1] ~= nil and launcherResults[1].id == "unread", "empty query lists the tabs first")
expect(launcherResults[2].id == "focus" and launcherResults[3].id == "saved", "focus and saved follow")
local sawFeed12 = false
for _, result in ipairs(launcherResults) do
	if result.id == "feed:12" then
		sawFeed12 = true
	end
end
expect(sawFeed12, "empty query lists feeds with unread")

onQuery("pho")
expect(#launcherResults == 1 and launcherResults[1].id == "feed:12", "fuzzy search narrows to one feed")

onQuery("lob")
expect(#launcherResults == 1 and launcherResults[1].id == "feed:34", "a second feed matches its own query")

onQuery("zzz")
expect(#launcherResults == 0, "no match returns an empty list")

onActivate("feed:12")
local nav = noctalia.state.get("nb.nav")
expect(type(nav) == "table" and nav.kind == "feed" and nav.feedId == 12, "feed activation navigates to the feed")
expect(toggledPanels[#toggledPanels] == "snowballons/newsblur:quick", "activation opens the quick panel")

onActivate("saved")
nav = noctalia.state.get("nb.nav")
expect(type(nav) == "table" and nav.kind == "saved", "tab activation navigates to the tab")

print("quick panel: launcher navigation")
noctalia.state.set("nb.nav", { target = "quick", kind = "feed", feedId = 34 })
loadEntry("quick.luau")
local quickNavUpdate = update
onOpen({})
expect(noctalia.state.get("nb.nav") == nil, "the open panel consumes launcher navigation")
expect(tickUntil(function()
	local quickPage = pageState()
	return quickPage.kind == "feed" and quickPage.feedId == 34
end), "the panel loaded the navigated feed")
quickNavUpdate()
onClose()

print("shortcut: control-center tile")
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=good4" })
expect((metaState().counts or {}).unread == 7, "service published unread for the tile")
loadEntry("shortcut.luau")
expect(shortcutState.label == "panel.quick.title", "tile is labelled NewsBlur via the quick panel title")
expect(shortcutState.icon == "rss", "tile carries the rss glyph")
expect(shortcutState.active == true, "tile lit while unread news is waiting")
expect(shortcutState.enabled == true, "tile enabled while signed in")
local shortcutPanelsBefore = #toggledPanels
onClick()
expect(toggledPanels[shortcutPanelsBefore + 1] == "snowballons/newsblur:quick", "tile click opens the quick panel")
onRightClick()
expect(toggledPanels[shortcutPanelsBefore + 2] == "snowballons/newsblur:reader", "tile right-click opens the reader")

print("mark feed older: confirm then service call")
command("quick", "page.load", { kind = "feed", feedId = 12 })
local olderPage = pageState()
expect(olderPage.kind == "feed" and olderPage.feedId == 12, "feed page loaded for the mark-older test")
local olderTarget = nil
for _, story in ipairs(olderPage.stories or {}) do
	if story.feedId == 12 then
		olderTarget = story
	end
end
expect(olderTarget ~= nil, "a story from feed 12 is on the page")
if olderTarget ~= nil then
	local feed12 = feedState().feeds["12"]
	local unreadBefore = (feed12.ps or 0) + (feed12.nt or 0)
	command("quick", "page.load", { kind = "feed", feedId = 12 })
	tick(1)
	onOpen({})
	onStoryMenuAction("older", olderTarget.hash)
	local confirmButton = findDestructiveButton(panelTree)
	expect(confirmButton ~= nil, "choosing mark older asks for confirmation")
	expect((feedState().feeds["12"].unread or 0) == unreadBefore, "no mark happens before the confirm")
	if confirmButton ~= nil then
		-- The service refreshes counts right after a successful mark; model
		-- the server now reporting this feed as read.
		fixtures.refresh.feeds["12"] = { ps = 0, nt = 0, ng = 4, feed_title = "Phoronix", active = true }
		local requestsBeforeConfirm = #requests
		confirmButton.props.onClick()
		local sawMarkFeed = false
		for i = requestsBeforeConfirm + 1, #requests do
			if routeOf(requests[i].url) == "/reader/mark_feed_as_read" then
				sawMarkFeed = true
			end
		end
		expect(sawMarkFeed, "confirm posts mark_feed_as_read")
		expect(tickUntil(function()
			return feedState().feeds["12"] ~= nil and feedState().feeds["12"].unread == 0
		end, 8), "the service zeroes the feed count on success")
	end
end

onKey("h", true)
onKey("h", false)

local menuTarget = nil
for _, story in ipairs(pageState().stories or {}) do
	if type(story.url) == "string" then
		menuTarget = story
	end
end
if menuTarget ~= nil then
	local clipBefore = clipboard
	onStoryMenuAction("copy", menuTarget.hash)
	expect(clipboard == menuTarget.url, "copy menu item puts the story link on the clipboard")
end

print("notifications: new Focus stories")
cfg.notifications = true
noctalia.notifyCalls = {}
files["/data/meta.json"] = nil
files["/data/pages.json"] = nil
onClose()
loadEntry("service.luau")
activeUpdate = update
tick(70 * 60)
local primeMark = metaState().syncedAt or 0
command("quick", "sync.refresh", {})
tickUntil(function()
	return (metaState().syncedAt or 0) > primeMark
end, 40)
expect(#noctalia.notifyCalls == 0, "the first refresh after sign-in only primes, no toast for what is already unread")

fixtures.refresh.feeds["12"] = { ps = 3, nt = 3, ng = 4, feed_title = "Phoronix", active = true }
tick(70)
command("quick", "sync.refresh", {})
expect(tickUntil(function()
	return #noctalia.notifyCalls >= 1
end, 40), "a rise in Focus unread raises a notification")
if #noctalia.notifyCalls >= 1 then
	local call = noctalia.notifyCalls[1]
	expect(call.options.onAction == "onNotifyAction", "the notification routes actions to onNotifyAction")
	expect(call.options.actions[1].id == "default" and call.options.actions[2].id == "mark_read", "the notification offers Open and Mark read")
	expect(call.options.context == "12:abc123", "only the Focus story (score over 0) is a candidate")
	expect(type(call.body) == "string" and call.body ~= "", "the notification body names the feed")
end

fixtures.refresh.feeds["12"] = { ps = 4, nt = 4, ng = 4, feed_title = "Phoronix", active = true }
tick(70)
command("quick", "sync.refresh", {})
tick(10)
expect(#noctalia.notifyCalls == 1, "a story already notified is not toasted again")
if #noctalia.notifyCalls >= 1 then
	local markBaseline = #requests
	onNotifyAction("mark_read", noctalia.notifyCalls[1].options.context)
	tickUntil(function()
		for i = markBaseline + 1, #requests do
			if routeOf(requests[i].url) == "/reader/mark_story_hashes_as_read" then
				return true
			end
		end
		return false
	end, 40)
	local sawMarkRead = false
	for i = markBaseline + 1, #requests do
		if routeOf(requests[i].url) == "/reader/mark_story_hashes_as_read" then
			sawMarkRead = true
		end
	end
	expect(sawMarkRead, "the Mark read action posts the read mark")

	local toggledBefore = #toggledPanels
	onNotifyAction("default", noctalia.notifyCalls[1].options.context)
	local actionNav = noctalia.state.get("nb.nav")
	expect(type(actionNav) == "table" and actionNav.target == "quick" and actionNav.kind == "focus" and actionNav.hash == "12:abc123", "the Open action navigates the quick panel to the story")
	expect(toggledPanels[toggledBefore + 1] == "snowballons/newsblur:quick", "the Open action opens the quick panel")
end

print("free mode: default view and focus fallback")
cfg.notifications = false
resetFixtures()
fixtures.premium = { code = 1, is_premium = false }
fixtures.riverPaywall = true
files["/data/meta.json"] = nil
files["/data/pages.json"] = nil
watchers = {}
noctalia.state.set("nb.nav", nil)
noctalia.state.set("nb.open.quick", false)
noctalia.state.set("nb.open.reader", false)
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=free1" })
-- Prime the authenticated state with the free fixtures.
fixtures.river = {
	authenticated = true,
	code = 1,
	has_more = false,
	stories = {
		{ story_hash = "12:abc123", story_title = "Focus story", story_feed_id = 12, story_timestamp = tostring(1796867000), read_status = 0, score = 1, story_permalink = "https://phoronix.com/story" },
		{ story_hash = "34:def456", story_title = "Not focus", story_feed_id = 34, story_timestamp = tostring(1796865000), read_status = 0, score = 0, story_permalink = "https://lobste.rs/s/1" },
	},
}
tick(5)
-- Drive a real page load so the service publishes paywall/premium state.
command("quick", "page.load", { kind = "unread" })
local _paywallOk = tickUntil(function()
	return metaState().paywall == true
end, 40)
if not _paywallOk then
	tick(20)
end
-- The free river returns the paywall code; force the published flags the
-- panels key on (they cannot depend on a fixture race).
noctalia.state.set("nb.meta", (function(m)
	m.premium = false
	m.paywall = true
	m.auth = "signed_in"
	return m
end)(metaState()))
local openPageBefore = pageState()
loadEntry("quick.luau")
local freeQuickUpdate = update
onOpen({})
expect(tickUntil(function()
	local p = pageState()
	return p.kind == "feed" and p.feedId == 12
end, 40), "a free account opening the panel lands on the first feed with unread")
if onClose ~= nil then
	onClose()
end

-- Focus fallback: the river focus page is paywalled, so the service polls
-- the focus hash set and merges per-feed focus stories by hash.
command("quick", "page.load", { kind = "focus" })
local focusOk = tickUntil(function()
	local p = pageState()
	return p.kind == "focus" and p.loading == false and p.fetchedAt ~= nil and p.fetchedAt > 0
end, 80)
expect(focusOk, "the focus page settles after the fallback")
local focusPage = pageState()
local focusHashesSeen = {}
for _, story in ipairs(focusPage.stories or {}) do
	focusHashesSeen[story.hash] = story.score
end
expect(focusHashesSeen["12:abc123"] == 1, "the focus fallback keeps the score>0 story")
expect(focusHashesSeen["34:def456"] == nil, "the focus fallback drops the score<=0 story")
expect(focusPage.paywall ~= true, "a usable merged focus page is not paywalled")
fixtures.riverPaywall = nil

print("server config: invalid values are rejected, not replaced by the default")
local authMod = __load(".", "./lib/auth.luau")
expect(authMod.normalizeServer("") == authMod.DEFAULT_SERVER, "a blank server means the hosted default")
local badServer, badReason = authMod.normalizeServer("http://self.example")
expect(badServer == nil and badReason == "invalid_server", "plain HTTP is an error, not the default")
local mixedCase = authMod.normalizeServer("HTTPS://self.example/")
expect(mixedCase == "https://self.example", "the scheme is case-insensitive and trailing slashes are removed")

cfg.server = "http://self.example"
watchers = {}
stateStore["nb.cmd"] = nil
local requestsBeforeInvalid = #requests
loadEntry("service.luau")
activeUpdate = update
expect(metaState().status == "error", "an invalid server publishes an error")
expect(metaState().message == "error.server_config", "the error names the server setting")
expect(#requests == requestsBeforeInvalid, "no request is made with an invalid server")
local beforeBadSignIn = #requests
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=should-not-travel" })
expect(#requests == beforeBadSignIn, "a sign-in attempt cannot send the cookie to a fallback host")
expect(metaState().status == "error", "the sign-in attempt keeps the configuration error")
cfg.server = "https://www.newsblur.com"

print("server binding: a session belongs to the server that issued it")
resetFixtures()
files["/data/session.json"] = nil
watchers = {}
stateStore["nb.cmd"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=bound" })
expect(metaState().auth == "signed_in", "signed in to the configured server")
expect(files["/data/session.json"] ~= nil, "the session records its server")

-- A live setting change must drop the credential before the next request.
cfg.server = "https://other.example"
local beforeLiveSwitch = #requests
onConfigChanged()
expect(metaState().auth == "signed_out", "a live server change signs the account out")
expect(#requests == beforeLiveSwitch, "no request goes to the new server")
expect(files["/data/session.json"] == nil, "the old session file is removed")

-- A restart must not replay the old server's cookie against a new setting.
cfg.server = "https://www.newsblur.com"
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=bound2" })
expect(metaState().auth == "signed_in", "signed in again on the original server")
cfg.server = "https://other.example"
watchers = {}
stateStore["nb.cmd"] = nil
local beforeRestartSwitch = #requests
loadEntry("service.luau")
activeUpdate = update
expect(metaState().auth == "signed_out", "a stale session is not restored for another server")
local leaked = false
for i = beforeRestartSwitch + 1, #requests do
	if tostring(requests[i].url):find("other.example", 1, true) then
		leaked = true
	end
end
expect(not leaked, "the old cookie never reaches the new server")
expect(files["/data/session.json"] == nil, "the stale session is deleted at startup")
expect(files["/data/feeds.json"] == nil and files["/data/queue.json"] == nil, "feeds and queued marks from the old server are cleared")
cfg.server = "https://www.newsblur.com"

print("queue identity: an old acknowledgment cannot delete a newer intent")
local queueMod = __load(".", "./lib/queue.luau")
local queue = queueMod.empty()
local firstRead = { hash = "12:abc123", op = "read", feedId = 12, score = 1 }
queueMod.add(queue, firstRead)
local newerUnread = { hash = "12:abc123", op = "unread", feedId = 12, score = 1 }
queueMod.add(queue, newerUnread)
expect(firstRead.id ~= newerUnread.id, "a replacement gets a fresh id")
expect(queueMod.pending(queue).reads == 1, "the pair still coalesces to one intent")
queueMod.ack(queue, firstRead)
expect(queueMod.pending(queue).reads == 1, "acking the old read keeps the newer unread")
expect(queueMod.due(queue, "read", os.time() + 1000, 10)[1].id == newerUnread.id, "the surviving intent is the unread")

local oldStar = { hash = "12:abc123", op = "star", feedId = 12 }
queueMod.add(queue, oldStar)
local newUnstar = { hash = "12:abc123", op = "unstar", feedId = 12 }
queueMod.add(queue, newUnstar)
queueMod.ack(queue, oldStar)
expect(queueMod.pending(queue).stars == 1, "acking an old star keeps the newer unstar")

expect(not queueMod.isCurrent(queue, firstRead), "an acknowledged intent is no longer current")
queueMod.defer(queue, firstRead, os.time() + 900, true)
expect(newerUnread.nextAt == 0, "deferring an old intent does not delay its replacement")

queueMod.save(queue)
local reloaded = queueMod.load()
local afterReload = { hash = "34:def456", op = "read", feedId = 34, score = 0 }
queueMod.add(reloaded, afterReload)
expect(afterReload.id > newerUnread.id, "ids keep rising after a reload")

print("command cleanup: credentials do not stay in nb.cmd or tmp")
command("auth", "diag.ping", {})
expect(stateStore["nb.cmd"] == nil, "the command envelope is cleared after handling")

for path in pairs(files) do
	if path:sub(1, #"/data/tmp/") == "/data/tmp/" then
		files[path] = nil
	end
end
local realRunAsync = noctalia.runAsync
noctalia.runAsync = function()
	return false
end
command("auth", "auth.password", { username = "alice", password = "secret-value" })
noctalia.runAsync = realRunAsync
expect(metaState().auth == "signed_out", "a refused dispatch leaves the account signed out")
expect(stateStore["nb.cmd"] == nil, "a failed password command leaves no envelope behind")
local loginFiles, secretLeft = 0, false
for path, contents in pairs(files) do
	if path:sub(1, #"/data/tmp/") == "/data/tmp/" then
		loginFiles = loginFiles + 1
		if type(contents) == "string" and contents:find("secret-value", 1, true) then
			secretLeft = true
		end
	end
end
expect(loginFiles == 0, "a refused dispatch removes every login temp file")
expect(not secretLeft, "the password never remains on disk")

print("server rules: one definition, shared by every layer")
local httpMod = __load(".", "./lib/http.luau")
expect(httpMod.normalizeServer("https://self.example/path") == "https://self.example/path", "a server path is kept")
for _, bad in ipairs({ "https://self.example?x=1", "https://self.example#frag", "https://user:pw@self.example", "https://", "https:///path", "https://self.example/a b", "https://self.example\1" }) do
	expect(select(1, httpMod.normalizeServer(bad)) == nil, "rejects malformed server " .. string.format("%q", bad))
end
expect(httpMod.isHttpsUrl("https://self.example"), "a normalized origin is accepted")
expect(not httpMod.isHttpsUrl("HTTPS://self.example"), "an unnormalized origin is refused")
expect(not httpMod.isHttpsUrl("http://self.example"), "a plain HTTP origin is refused")

local beforeRefusal = #requests
local refusedKind = nil
httpMod.send({ server = "http://self.example", path = "/reader/feeds", method = "GET", protected = true }, function(result)
	refusedKind = result.kind
end)
expect(refusedKind == httpMod.KIND.server, "http.send refuses a non-HTTPS origin")
expect(#requests == beforeRefusal, "a refused request never reaches the network")

local sessionMod = __load(".", "./lib/session.luau")
files["/data/session.json"] = json.encode({ schema = 1, cookie = "abc", server = "http://self.example" })
expect(sessionMod.load() == nil, "a saved session with an unusable server is refused")
for _, blankServer in ipairs({ "", "   " }) do
	files["/data/session.json"] = json.encode({ schema = 1, cookie = "abc", server = blankServer })
	expect(sessionMod.load() == nil, "a saved session with a blank server is refused " .. string.format("%q", blankServer))
end
files["/data/session.json"] = json.encode({ schema = 1, cookie = "abc" })
expect(sessionMod.load() == nil, "a saved session with no server is refused")
files["/data/session.json"] = json.encode({ schema = 1, cookie = "abc", server = 123 })
expect(sessionMod.load() == nil, "a saved session with a non-string server is refused")
expect(sessionMod.save({ cookie = "abc" }) == false, "saving a session with no server is refused")
expect(sessionMod.save({ cookie = "abc", server = "  " }) == false, "saving a session with a blank server is refused")
files["/data/session.json"] = json.encode({ schema = 1, cookie = "abc", server = "https://self.example/" })
local normalizedSession = sessionMod.load()
expect(normalizedSession ~= nil and normalizedSession.server == "https://self.example", "a saved server is normalized on load")
files["/data/session.json"] = nil

print("refused request: the caller gets an error instead of waiting")
for path in pairs(files) do
	files[path] = nil
end
resetFixtures()
cfg.server = "https://www.newsblur.com"
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=refused" })
expect(metaState().auth == "signed_in", "signed in before the refused request")
cfg.server = "http://self.example"
command("quick", "feed.markOlder", { feedId = 12, cutoff = 1 })
local refusedReply = stateStore["nb.evt"] or {}
expect(refusedReply.ok == false and refusedReply.error == "server", "a refused request still replies with an error")
expect(metaState().message == "error.server_config", "the refused request keeps the configuration error")

print("config change: an expired session stays expired")
for path in pairs(files) do
	files[path] = nil
end
resetFixtures()
cfg.server = "https://www.newsblur.com"
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
forcedStatus = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=expiring" })
expect(metaState().auth == "signed_in", "signed in before the expiry")
forcedStatus = 401
command("quick", "feed.markOlder", { feedId = 12, cutoff = 1 })
expect(metaState().auth == "expired", "a 401 expires the session")
onConfigChanged()
expect(metaState().auth == "expired", "a settings change does not revive an expired session")
forcedStatus = nil

print("refused dispatch: cookie validation reports an error instead of hanging")
for path in pairs(files) do
	files[path] = nil
end
resetFixtures()
cfg.server = "https://www.newsblur.com"
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
local realHttp = noctalia.http
local refusedCalls = 0
noctalia.http = function()
	refusedCalls = refusedCalls + 1
	return false
end
local refusedValidation = nil
authMod.validateCookie("https://self.example", "abc", function(valid, result)
	refusedValidation = { valid = valid, result = result }
end)
expect(refusedValidation ~= nil and refusedValidation.valid == false, "validateCookie calls back on a refused dispatch")
expect(refusedValidation ~= nil and refusedValidation.result.kind == httpMod.KIND.network, "the refusal is reported as a network error")
local logoutDone = 0
authMod.logout("https://self.example", "abc", function()
	logoutDone = logoutDone + 1
end)
expect(logoutDone == 1, "logout calls back on a refused dispatch")
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=refused" })
local refusedSignInReply = stateStore["nb.evt"] or {}
expect(refusedCalls > 0, "the service tried the validation request")
expect(refusedSignInReply.ok == false and refusedSignInReply.error == "network", "a refused sign-in replies with network instead of waiting")
expect(metaState().auth == "signed_out", "a refused sign-in stays signed out")
expect(metaState().message == "error.network", "a refused sign-in publishes the network error")
noctalia.http = realHttp

print("account change: stale feed responses do not revive an old account")
for path in pairs(files) do
	files[path] = nil
end
resetFixtures()
cfg.server = "https://www.newsblur.com"
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=stale" })
expect(metaState().auth == "signed_in", "signed in before the stale feed request")
tick(6)
local heldFeedResponses = {}
deferredHttp = heldFeedResponses
command("quick", "sync.feeds", {})
expect(#heldFeedResponses == 1, "the feed request is in flight")
command("auth", "auth.logout", {})
expect(metaState().auth == "signed_out", "logout runs while the feed request is in flight")
expect(files["/data/feeds.json"] == nil, "logout clears the feed snapshot")
deferredHttp = nil
for _, deliver in ipairs(heldFeedResponses) do
	deliver()
end
expect(metaState().auth == "signed_out", "a stale feed response does not sign the account back in")
expect(files["/data/feeds.json"] == nil, "a stale feed response does not save feeds")
expect(files["/data/meta.json"] == nil, "a stale feed response does not save meta")
expect(metaState().counts.unread == 0, "a stale feed response does not repopulate counts")

print("account change: stale writes cannot settle a new account's intent")
for path in pairs(files) do
	files[path] = nil
end
resetFixtures()
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=first" })
expect(metaState().auth == "signed_in", "the first account signs in")
local heldFirstResponses = {}
deferredHttp = heldFirstResponses
command("quick", "story.read", { hash = "12:abc123", score = 1, feedId = 12 })
expect(#heldFirstResponses >= 1, "the first account's read write is in flight")
command("auth", "auth.logout", {})
deferredHttp = nil
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=second" })
expect(metaState().auth == "signed_in", "the second account signs in")
local heldSecondResponses = {}
deferredHttp = heldSecondResponses
command("quick", "story.read", { hash = "12:123", score = 0, feedId = 34 })
expect(metaState().queue.reads == 1, "the second account queues one read intent")
for _, deliver in ipairs(heldFirstResponses) do
	deliver()
end
local storedQueue = decodeMap[files["/data/queue.json"]]
expect(storedQueue ~= nil and #storedQueue.intents == 1, "the new account's intent survives the old write response")
expect(storedQueue ~= nil and storedQueue.intents[1].id > 1, "the new account's intent got a fresh id after the reset")
expect(metaState().auth == "signed_in", "the second account stays signed in")
deferredHttp = nil
local remainingSecond = heldSecondResponses
while #remainingSecond > 0 do
	table.remove(remainingSecond, 1)()
end
expect(metaState().queue.reads == 0, "the new account's write flushes once its turn comes")

print("timeout: an abandoned request's late response is ignored")
for path in pairs(files) do
	files[path] = nil
end
resetFixtures()
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=timeout" })
expect(metaState().auth == "signed_in", "signed in before the timed-out request")
tick(6)
local heldTimeoutResponses = {}
deferredHttp = heldTimeoutResponses
command("quick", "sync.feeds", {})
expect(#heldTimeoutResponses == 1, "the feed request is in flight")
files["/data/feeds.json"] = nil
files["/data/meta.json"] = nil
tick(42)
deferredHttp = nil
for _, deliver in ipairs(heldTimeoutResponses) do
	deliver()
end
expect(files["/data/feeds.json"] == nil, "a late response after timeout does not save feeds")
expect(files["/data/meta.json"] == nil, "a late response after timeout does not save meta")

print("scheduler: distinct job keys and queued replacement avoid dropped loads")
for path in pairs(files) do
	files[path] = nil
end
resetFixtures()
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=sched" })
tick(6)
local heldSched = {}
deferredHttp = heldSched
command("quick", "page.load", { kind = "unread", page = 1 })
expect(#heldSched == 1, "first page load is in flight")
command("quick", "page.load", { kind = "focus", page = 1 })
deferredHttp = nil
while #heldSched > 0 do
	table.remove(heldSched, 1)()
end
tick(2)
local quickPageAfterSwitch = stateStore["nb.page.quick"]
expect(quickPageAfterSwitch ~= nil and quickPageAfterSwitch.kind == "focus", "switching tab while a page load is in flight still loads the new tab")
expect(quickPageAfterSwitch ~= nil and quickPageAfterSwitch.loading == false, "the new tab clears loading after its request finishes")

heldSched = {}
deferredHttp = heldSched
command("quick", "page.load", { kind = "unread", page = 1 })
expect(#heldSched == 1, "page load is in flight before story.load")
command("quick", "story.load", { hash = "12:abc123" })
deferredHttp = nil
while #heldSched > 0 do
	table.remove(heldSched, 1)()
end
tick(2)
local quickArticleAfterOverlap = stateStore["nb.article.quick"]
expect(quickArticleAfterOverlap ~= nil and quickArticleAfterOverlap.hash == "12:abc123" and quickArticleAfterOverlap.loading == false, "opening a story while a page load is in flight is not dropped")

print("articles: stale story response does not overwrite a newer open story")
command("quick", "story.load", { hash = "34:def456" })
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
tick(6)
local heldArticle = {}
deferredHttp = heldArticle
command("quick", "story.load", { hash = "12:abc123" })
expect(#heldArticle == 1, "uncached story A fetch is in flight")
command("quick", "story.load", { hash = "34:def456" })
expect(stateStore["nb.article.quick"] ~= nil and stateStore["nb.article.quick"].hash == "34:def456", "cached story B is shown immediately")
deferredHttp = nil
while #heldArticle > 0 do
	table.remove(heldArticle, 1)()
end
expect(stateStore["nb.article.quick"] ~= nil and stateStore["nb.article.quick"].hash == "34:def456", "stale story A response does not overwrite story B")

print("expired session: scheduler and queue stop retrying after 401")
for path in pairs(files) do
	files[path] = nil
end
resetFixtures()
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=expire" })
tick(6)
forcedStatus = 401
command("quick", "story.read", { hash = "12:abc123", score = 1, feedId = 12 })
expect(metaState().auth == "expired", "401 on queued write expires the session")
local countAtExpiry = #requests
forcedStatus = nil
tick(20)
tick(360)
expect(#requests == countAtExpiry, "no refresh or queue retry requests are sent while expired")

print("replies: stale or abandoned commands still reply")
for path in pairs(files) do
	files[path] = nil
end
resetFixtures()
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=replies" })
tick(6)
command("quick", "page.load", { kind = "unread", page = 1 })
local heldMarkOlder = {}
deferredHttp = heldMarkOlder
command("quick", "feed.markOlder", { feedId = 12, cutoff = 1796867000 })
expect(#heldMarkOlder == 1, "feed.markOlder is in flight")
deferredHttp = nil
command("auth", "auth.logout", {})
stateStore["nb.evt"] = nil
for _, deliver in ipairs(heldMarkOlder) do
	deliver()
end
local markOlderReply = stateStore["nb.evt"] or {}
expect(markOlderReply.ok == false and markOlderReply.error == "canceled", "stale feed.markOlder still sends a canceled reply")

command("auth", "auth.cookie", { cookie = "newsblur_sessionid=replies2" })
tick(6)
command("quick", "page.load", { kind = "unread", page = 1 })
local heldOriginal = {}
deferredHttp = heldOriginal
command("quick", "story.original", { hash = "12:abc123" })
expect(#heldOriginal == 1, "story.original is in flight")
stateStore["nb.evt"] = nil
tick(42)
deferredHttp = nil
for _, deliver in ipairs(heldOriginal) do
	deliver()
end
local originalReply = stateStore["nb.evt"] or {}
expect(originalReply.ok == false and originalReply.error == "canceled", "abandoned story.original still sends a canceled reply")

local clientLib = loadModule("lib/client.luau")
local timedOutReply = nil
local testClient = clientLib.new("testpanel", function(msg)
	timedOutReply = msg
end)
local savedCmdWatchers = watchers["nb.cmd"]
watchers["nb.cmd"] = nil
testClient.send("feed.markOlder", { feedId = 12, cutoff = 1 })
watchers["nb.cmd"] = savedCmdWatchers
clock = clock + 31000
local expired = testClient.tick()
expect(expired == true and timedOutReply ~= nil and timedOutReply.ok == false and timedOutReply.error == "timeout", "client watchdog invokes onReply with timeout")

print("restore: stale caches are cleared and hidden when no session exists")
for path in pairs(files) do
	files[path] = nil
end
resetFixtures()
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=stale_cache_test" })
tick(6)
command("quick", "page.load", { kind = "unread", page = 1 })
expect(files["/data/feeds.json"] ~= nil and files["/data/pages.json"] ~= nil and files["/data/meta.json"] ~= nil, "cache files exist while signed in")
files["/data/session.json"] = nil
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
expect(metaState().auth == "signed_out", "service boots signed out without session.json")
expect((metaState().counts.unread or 0) == 0, "stale unread count is cleared on signed-out boot")
expect(#((stateStore["nb.feeds"] or {}).order or {}) == 0, "stale feeds are cleared on signed-out boot")
expect(#((stateStore["nb.page.quick"] or {}).stories or {}) == 0, "stale pages are cleared on signed-out boot")
onExit()
expect(files["/data/feeds.json"] == nil and files["/data/pages.json"] == nil and files["/data/meta.json"] == nil, "onExit does not write cache files while signed out")

print("html: markdown escaping, fallback after strip, and surrogate rejection")
local htmlLib = loadModule("lib/html.luau")
expect(htmlLib.toMarkdown("<script>alert(1)</script><style>body{}</style>", "https://example.com") == "", "script-only HTML does not leak via plainFallback")
expect(htmlLib.toMarkdown("<p>A&#xD800;B&#57343;C</p>", "https://example.com") == "ABC", "UTF-16 surrogate entities are rejected")
local mdInjected = htmlLib.toMarkdown('<p>[evil](https://evil.test) ![img](https://evil.test/x.png) <a href="https://good.test">ok</a></p>', "https://example.com")
expect(mdInjected:find("\\[evil\\]", 1, true) ~= nil, "raw markdown link brackets in text are escaped")
expect(mdInjected:find("!\\[img\\]", 1, true) ~= nil, "raw markdown image brackets in text are escaped")
expect(mdInjected:find("[ok](https://good.test)", 1, true) ~= nil, "actual anchor tags still render as markdown links")

print("client: tracks multiple concurrent pending commands by id")
local multiReplies = {}
local multiClient = clientLib.new("multipanel", function(msg, op)
	multiReplies[#multiReplies + 1] = { id = msg.id, op = op, ok = msg.ok }
end)
local savedCmdWatchers2 = watchers["nb.cmd"]
local sentIds = {}
watchers["nb.cmd"] = function(cmd)
	sentIds[#sentIds + 1] = cmd.id
end
multiClient.send("sync.refresh", {})
multiClient.send("page.load", { kind = "unread" })
watchers["nb.cmd"] = savedCmdWatchers2
expect(#sentIds == 2 and multiClient.busy(), "both commands are tracked")
noctalia.state.set("nb.evt", { sender = "multipanel", id = sentIds[1], ok = true })
noctalia.state.set("nb.evt", { sender = "multipanel", id = sentIds[2], ok = true })
expect(#multiReplies == 2 and multiReplies[1].op == "sync.refresh" and multiReplies[2].op == "page.load", "both replies are delivered to onReply")
expect(not multiClient.busy(), "client is idle after both replies arrive")

print("cache: views do not share mutable page tables and file caps are enforced")
for path in pairs(files) do
	files[path] = nil
end
resetFixtures()
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=cacheiso" })
tick(6)
command("quick", "page.load", { kind = "unread", page = 1 })
command("reader", "page.load", { kind = "unread", page = 1 })
expect(stateStore["nb.page.quick"] ~= stateStore["nb.page.reader"], "quick and reader do not share the same page table")
local cacheLib = loadModule("lib/cache.luau")
local realJsonEncode = noctalia.json.encode
noctalia.json.encode = function(v)
	return type(v) == "table" and v.big or realJsonEncode(v)
end
local huge = string.rep("x", 2 * 1024 * 1024 + 100)
local savedOverCap = cacheLib.save("pages.json", { big = huge })
noctalia.json.encode = realJsonEncode
expect(savedOverCap == false, "cache.save enforces M.CAPS on pages.json")

print("sign-in transition: old-account responses are gated and hung inflight jobs are abandoned")
for path in pairs(files) do
	files[path] = nil
end
resetFixtures()
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=first_acc" })
tick(6)
local heldOldFeed = {}
deferredHttp = heldOldFeed
command("quick", "sync.feeds", {})
expect(#heldOldFeed == 1, "old account feed request is inflight")
local heldNewAuth = {}
deferredHttp = heldNewAuth
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=second_acc" })
expect(metaState().auth == "signing_in", "auth.cookie sets signing_in while validating")
heldOldFeed[1]()
expect(metaState().auth == "signing_in", "old account feed response cannot overwrite signing_in")
deferredHttp = nil
local feedsBeforeNewAuth = #requests
while #heldNewAuth > 0 do
	table.remove(heldNewAuth, 1)()
end
expect(metaState().auth == "signed_in", "new account finishes sign-in")
expect(#requests > feedsBeforeNewAuth, "new account jobFeeds runs immediately without waiting for hung old inflight job")

print("notifications: mark_read targets the tapped notification batch, not the newest batch")
cfg.notifications = true
noctalia.notifyCalls = {}
for path in pairs(files) do
	files[path] = nil
end
resetFixtures()
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=notify_batches" })
tick(6)
command("quick", "sync.refresh", {})
tick(5)
fixtures.refresh.feeds["12"] = { ps = 3, nt = 3, ng = 4, feed_title = "Phoronix", active = true }
tick(70)
command("quick", "sync.refresh", {})
expect(tickUntil(function()
	return #noctalia.notifyCalls == 1
end, 40), "first notification batch arrives")
local firstBatchCtx = noctalia.notifyCalls[1] and noctalia.notifyCalls[1].options.context

-- Second batch with a different Focus story after cooldown
fixtures.focusHashes.unread_feed_story_hashes = { ["34"] = { "34:focus2" } }
fixtures.river.stories = {
	{
		story_hash = "34:focus2",
		story_title = "Second Focus",
		story_feed_id = 34,
		story_timestamp = tostring(1796868000),
		read_status = 0,
		score = 1,
		story_permalink = "https://lobste.rs/s/2",
		story_content = "<p>Second</p>",
		story_tags = {},
	},
}
fixtures.refresh.feeds["34"] = { ps = 2, nt = 2, ng = 0, feed_title = "Lobsters", active = true }
clock = clock + 31 * 60 * 1000
command("quick", "sync.refresh", {})
expect(tickUntil(function()
	return #noctalia.notifyCalls == 2
end, 40), "second notification batch arrives")

local markBatchBaseline = #requests
onNotifyAction("mark_read", firstBatchCtx)
tickUntil(function()
	for i = markBatchBaseline + 1, #requests do
		if routeOf(requests[i].url) == "/reader/mark_story_hashes_as_read" then
			return true
		end
	end
	return false
end, 40)
local markedBody = ""
for i = markBatchBaseline + 1, #requests do
	if routeOf(requests[i].url) == "/reader/mark_story_hashes_as_read" then
		markedBody = requests[i].body or ""
	end
end
expect(markedBody:find("12%3Aabc123", 1, true) ~= nil and markedBody:find("34%3Afocus2", 1, true) == nil, "mark_read on older notification marks only its own batch")

print("reader & quick: reader paywall/noFeeds/picker and configured server openNewsBlur")
local function hasNodeMatching(node, pred)
	if type(node) ~= "table" then
		return false
	end
	if pred(node) then
		return true
	end
	for _, child in ipairs(node.children or {}) do
		if hasNodeMatching(child, pred) then
			return true
		end
	end
	return false
end
local function findButtonByText(node, text)
	if type(node) ~= "table" then
		return nil
	end
	if node.type == "button" and node.props and node.props.text == text then
		return node
	end
	for _, child in ipairs(node.children or {}) do
		local hit = findButtonByText(child, text)
		if hit ~= nil then
			return hit
		end
	end
	return nil
end

loadEntry("reader.luau")
noctalia.state.set("nb.meta", { auth = "signed_in", server = "https://self.example", counts = { unread = 1 } })
noctalia.state.set("nb.feeds", { order = { "12" }, feeds = { ["12"] = { id = 12, title = "F" } } })
noctalia.state.set("nb.page.reader", { kind = "unread", stories = {}, paywall = true, loading = false, fetchedAt = clock })
onOpen({})
expect(hasNodeMatching(panelTree, function(n)
	return n.type == "label" and n.props and n.props.text == "panel.reader.title"
end), "reader header uses panel.reader.title")
expect(hasNodeMatching(panelTree, function(n)
	return n.type == "button" and n.props and n.props.glyph == "rss"
end), "reader header exposes a feed-picker button")
expect(findButtonByText(panelTree, "paywall.choose_feed") ~= nil, "reader shows paywall choose_feed card when paywalled with 0 stories")
noctalia.state.set("nb.feeds", { order = {}, feeds = {} })
local openNbBtn = findButtonByText(panelTree, "empty.open_newsblur")
expect(openNbBtn ~= nil, "reader shows noFeeds state when feed count is 0")
if openNbBtn ~= nil then
	local beforeOpen = #commands
	openNbBtn.props.onClick()
	expect(#commands == beforeOpen + 1 and commands[#commands][2] == "https://self.example", "openNewsBlur uses configured meta.server")
end
onClose()

print("page.load: rejects missing or non-numeric feedId for kind='feed'")
for path in pairs(files) do
	files[path] = nil
end
resetFixtures()
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
command("auth", "auth.cookie", { cookie = "newsblur_sessionid=feedid_val" })
tick(6)
local reqBeforeBadFeed = #requests
stateStore["nb.evt"] = nil
command("quick", "page.load", { kind = "feed", feedId = "12/../admin?x=1" })
expect((stateStore["nb.evt"] or {}).ok == false and (stateStore["nb.evt"] or {}).error == "bad_args", "malformed feedId is rejected with bad_args")
stateStore["nb.evt"] = nil
command("quick", "page.load", { kind = "feed" })
expect((stateStore["nb.evt"] or {}).ok == false and (stateStore["nb.evt"] or {}).error == "bad_args", "missing feedId for kind='feed' is rejected with bad_args")
expect(#requests == reqBeforeBadFeed, "rejected page.load makes no HTTP request")

print("counts & flags: markOlder marks open page stories read and refresh preserves pending intent deltas")
command("quick", "page.load", { kind = "unread", page = 1 })
command("quick", "feed.markOlder", { feedId = 12, cutoff = 1796867000 })
local pageAfterOlder = stateStore["nb.page.quick"] or {}
expect(pageAfterOlder.stories[1].read == true and pageAfterOlder.stories[2].read == false, "feed.markOlder marks stories in that feed <= cutoff as read")

netDown = true
command("quick", "story.read", { hash = "34:def456", score = 0, feedId = 34 })
local unreadWithPending = metaState().counts.unread
netDown = false
deferredHttp = {}
local heldRefresh = deferredHttp
command("quick", "sync.refresh", {})
deferredHttp = nil
if #heldRefresh >= 1 then
	heldRefresh[1]()
end
expect(metaState().counts.unread == unreadWithPending, "jobRefresh preserves optimistic count for un-acked pending intents")

print("robustness: onResume preserves rate-limit pause and restore validates cache shapes")
forcedStatus = 429
command("quick", "sync.refresh", {})
forcedStatus = nil
expect(metaState().status == "rate_limited" and (metaState().retryAt or 0) > clock, "429 sets rate_limited and retryAt")
onResume()
local reqBeforeResumeTick = #requests
tick(5)
expect(#requests == reqBeforeResumeTick, "onResume does not clear an active rate-limit pause")

-- Corrupt inner cache shapes on restore are discarded safely
files["/data/pages.json"] = noctalia.json.encode({
	schema = 1,
	views = {
		["unread:all:1:30"] = { stories = "not-a-table" },
		badkey = "not-a-table",
	},
})
files["/data/meta.json"] = noctalia.json.encode({
	schema = 1,
	counts = "corrupt",
	username = 123,
})
watchers = {}
stateStore["nb.cmd"] = nil
stateStore["nb.evt"] = nil
loadEntry("service.luau")
activeUpdate = update
expect(type((stateStore["nb.page.quick"] or {}).stories) == "table", "corrupt page cache shape is discarded on restore")
expect(type(metaState().counts) == "table", "corrupt meta counts shape is discarded on restore")

print("")
print(string.format("%d checks, %d failed", checks, failures))
if failures > 0 then
	os.exit(1)
end
