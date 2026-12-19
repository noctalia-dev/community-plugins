--!nonstrict
--!nolint FunctionUnused
-- reader.luau
-- Long form: the story list on the left, the article on the right. Selection
-- previews after a short debounce; the article marks read after the same dwell
-- as the quick panel. Owns nb.page.reader / nb.article.reader, so opening this
-- panel never disturbs the quick panel's list.
local clientLib = require("./lib/client.luau")
local feedsLib = require("./lib/feeds.luau")
local articleView = require("./lib/ui/article.luau")
local footer = require("./lib/ui/footer.luau")
local picker = require("./lib/ui/picker.luau")
local states = require("./lib/ui/states.luau")
local rows = require("./lib/ui/story_row.luau")
local tabs = require("./lib/ui/tabs.luau")
local theme = require("./lib/ui/theme.luau")

noctalia.setUpdateInterval(250)

local PREVIEW_MS = 200
local CLICK_MS = 400
local DWELL_MS = 1000
local STALE_MS = 60 * 1000
local LIST_WIDTH = 300

local meta = {}
local feedModel = feedsLib.empty()
local page = { stories = {}, loading = false, kind = "unread" }
local article = {}

local open = false
local dirty = false
local mode = "read" -- read | picker
local selected = 1
local pickerQuery = ""

local preview = nil -- { hash, at }: debounced story.load
local dwell = nil -- { hash, at, sent }: mark read once the article is shown
local lastClick = nil -- { hash, at }: click, then double-click
local pendingHash = nil -- story to select once the page arrives
local confirmOlder = nil -- { feedId, title, count, cutoff, sent } while confirming

local render

-- Panel ticks are a fixed one-second cadence and only start after the opt-in,
-- so every input repaints immediately instead of waiting for a tick.
local function requestRender()
	dirty = true
	if open then
		render()
	end
end

local client = clientLib.new("reader", function(msg, op)
	if op == "feed.markOlder" and confirmOlder ~= nil then
		if msg.ok == true then
			confirmOlder = nil
			if mode == "confirm" then
				mode = "read"
			end
		else
			confirmOlder.sent = false
		end
	end
	if msg.ok ~= true and type(msg.error) == "string" and msg.error ~= "" then
		if msg.error == "credentials" then
			noctalia.notifyError(noctalia.tr("status.expired"), noctalia.tr("error.unauthorized"))
		end
	end
	requestRender()
end)

local function storiesCount()
	return #(page.stories or {})
end

local function selectedStory()
	local list = page.stories or {}
	return list[selected]
end

local function clampSelection()
	if selected < 1 then
		selected = 1
	end
	if selected > storiesCount() then
		selected = math.max(1, storiesCount())
	end
end

local function signedIn()
	return meta.auth == "signed_in"
end

local function noteStoryRead(story, read)
	if story == nil then
		return
	end
	story.read = read
	if article.hash == story.hash then
		article.read = read
	end
end

local function resetGesture()
	preview = nil
	dwell = nil
end

local function queuePreview(story)
	if story == nil then
		return
	end
	if article.hash == story.hash then
		return
	end
	preview = { hash = story.hash, at = noctalia.nowMs() + PREVIEW_MS }
	dwell = nil
end

local function loadPage(kind, feedId)
	selected = 1
	client.send("page.load", { kind = kind or "unread", feedId = feedId, page = 1 })
	requestRender()
end

local function sendRead(story, readWanted)
	if story == nil or not signedIn() then
		return
	end
	client.send(readWanted and "story.read" or "story.unread", {
		hash = story.hash,
		score = story.score,
		feedId = story.feedId,
	})
	noteStoryRead(story, readWanted)
	requestRender()
end

local function toggleRead()
	local story = selectedStory()
	if story == nil then
		return
	end
	sendRead(story, not story.read)
end

local function markUnread()
	local story = selectedStory()
	if story ~= nil then
		sendRead(story, false)
	end
end

local function markRead()
	local story = selectedStory()
	if story ~= nil then
		sendRead(story, true)
	end
end

local function toggleSave()
	local story = selectedStory()
	if story == nil or not signedIn() then
		return
	end
	local saving = not story.starred
	client.send(saving and "story.save" or "story.unsave", { hash = story.hash })
	story.starred = saving
	if article.hash == story.hash then
		article.starred = saving
	end
	requestRender()
end

local function openInBrowser(story)
	if story == nil or type(story.url) ~= "string" then
		return
	end
	if story.url:match("^https?://") and noctalia.commandExists("xdg-open") then
		noctalia.runAsync({ "xdg-open", story.url })
	end
end

local function openBrowser()
	openInBrowser(selectedStory())
end

local function copyLink()
	local story = selectedStory()
	if story == nil or type(story.url) ~= "string" or story.url == "" then
		return
	end
	noctalia.copyToClipboard(story.url, "text/plain")
end

local function fetchFullText()
	if article.hash == nil then
		return
	end
	client.send("story.original", { hash = article.hash })
end

local function signIn()
	noctalia.togglePanel("snowballons/newsblur:auth")
end

local function syncNow()
	if not signedIn() then
		return
	end
	client.send("sync.refresh", {})
	if page.kind ~= nil and page.fetchedAt ~= nil and page.fetchedAt > 0 then
		client.send("page.load", { kind = page.kind, feedId = page.feedId, folderId = page.folderId, page = 1 })
	end
	requestRender()
end

local function switchTab(kind)
	mode = "read"
	resetGesture()
	loadPage(kind, nil)
end

local function jumpFeed(direction)
	local list = page.stories or {}
	local current = list[selected]
	if current == nil then
		return
	end
	local index = selected + direction
	while index >= 1 and index <= #list do
		if list[index].feedId ~= current.feedId then
			selected = index
			queuePreview(list[index])
			requestRender()
			return
		end
		index = index + direction
	end
end

local function move(delta)
	selected = selected + delta
	clampSelection()
	-- Walking past the last row pulls the next page instead of stopping dead.
	if delta > 0 and selected >= storiesCount() and page.hasMore == true and page.loading ~= true then
		client.send("page.more", {})
	end
	queuePreview(selectedStory())
	requestRender()
end

-- Mouse: one click previews, a second click on the same row opens the story in
-- the browser (the article is already on screen).
local function clickRow(index, story)
	selected = index
	local now = noctalia.nowMs()
	if lastClick ~= nil and lastClick.hash == story.hash and (now - lastClick.at) <= CLICK_MS then
		lastClick = nil
		openInBrowser(story)
		return
	end
	lastClick = { hash = story.hash, at = now }
	queuePreview(story)
	requestRender()
end

local function findStory(hash)
	if type(hash) ~= "string" then
		return nil
	end
	for _, story in ipairs(page.stories or {}) do
		if story.hash == hash then
			return story
		end
	end
	return nil
end

local function askMarkFeedOlder(story)
	if story == nil or story.feedId == nil or not signedIn() then
		return
	end
	local feed = feedsLib.get(feedModel, story.feedId)
	local count = feed ~= nil and (feed.unread or 0) or 0
	if count <= 0 then
		return
	end
	confirmOlder = {
		feedId = story.feedId,
		title = feed ~= nil and feed.title or story.feedTitle,
		count = count,
		cutoff = os.time(),
		sent = false,
	}
	mode = "confirm"
	requestRender()
end

local function doMarkFeedOlder()
	if confirmOlder == nil or confirmOlder.sent then
		return
	end
	confirmOlder.sent = true
	client.send("feed.markOlder", { feedId = confirmOlder.feedId, cutoff = confirmOlder.cutoff })
	requestRender()
end

local function cancelMarkFeedOlder()
	confirmOlder = nil
	mode = "read"
	requestRender()
end

-- panel.openContextMenu draws at the pointer that fired onRightClick, so this
-- must run inside that callback.
local function openStoryMenu(story)
	if story == nil or not signedIn() then
		return
	end
	panel.openContextMenu({
		items = {
			{
				id = "read",
				label = story.read and noctalia.tr("story.mark_unread") or noctalia.tr("story.mark_read"),
			},
			{
				id = "save",
				label = story.starred and noctalia.tr("story.unsave") or noctalia.tr("story.save"),
			},
			{
				id = "older",
				label = noctalia.tr("feed.mark_older"),
				enabled = story.feedId ~= nil and feedsLib.get(feedModel, story.feedId) ~= nil and (feedsLib.get(feedModel, story.feedId).unread or 0) > 0,
			},
			{
				id = "copy",
				label = noctalia.tr("story.copy_link"),
				enabled = type(story.url) == "string" and story.url ~= "",
			},
			{ kind = "separator" },
			{
				id = "open",
				label = noctalia.tr("story.open_browser"),
				enabled = type(story.url) == "string" and story.url ~= "",
			},
		},
		onActivate = "onReaderMenuAction",
		context = story.hash,
		maxVisible = 8,
	})
end

-- Called by the host with the menu's action id and the story hash as context.
function onReaderMenuAction(actionId, context)
	local story = findStory(context)
	if story == nil or not signedIn() then
		return
	end
	if actionId == "read" then
		sendRead(story, not story.read)
	elseif actionId == "save" then
		local saving = not story.starred
		client.send(saving and "story.save" or "story.unsave", { hash = story.hash })
		story.starred = saving
		if article.hash == story.hash then
			article.starred = saving
		end
	elseif actionId == "older" then
		askMarkFeedOlder(story)
	elseif actionId == "copy" then
		if type(story.url) == "string" and story.url ~= "" then
			noctalia.copyToClipboard(story.url, "text/plain")
		end
	elseif actionId == "open" then
		openInBrowser(story)
	end
	requestRender()
end

local function openArticleAction(actionId)
	if actionId == "m" then
		toggleRead()
	elseif actionId == "s" then
		toggleSave()
	elseif actionId == "o" then
		openBrowser()
	elseif actionId == "y" then
		copyLink()
	elseif actionId == "t" then
		fetchFullText()
	end
	requestRender()
end

local function chooseFeed(feed)
	mode = "read"
	pickerQuery = ""
	resetGesture()
	lastClick = nil
	loadPage("feed", feed.id)
end

local function chooseAll()
	mode = "read"
	pickerQuery = ""
	resetGesture()
	lastClick = nil
	loadPage("unread", nil)
end

local function showPicker()
	mode = "picker"
	pickerQuery = ""
	requestRender()
end

local function openNewsBlur()
	local target = type(meta.server) == "string" and meta.server:match("^https://") and meta.server or "https://www.newsblur.com"
	noctalia.runAsync({ "xdg-open", target })
end

local function closePicker()
	mode = "read"
	pickerQuery = ""
	requestRender()
end

-- ── pieces ──────────────────────────────────────────────────────
local function header()
	local counts = meta.counts or {}
	local unread = tonumber(counts.unread) or 0
	return ui.row({ gap = 6, align = "center" }, {
		ui.label({
			text = noctalia.tr("panel.reader.title"),
			fontSize = theme.panelTitleSize,
			fontWeight = "bold",
			maxLines = 1,
		}),
		ui.label({
			text = unread > 0 and noctalia.tr("panel.quick.unread", { count = unread }) or "",
			fontSize = theme.metaSize,
			color = theme.muted,
			flexGrow = 1,
			maxLines = 1,
		}),
		ui.button({
			glyph = "refresh",
			variant = "ghost",
			controlSize = "sm",
			tooltip = noctalia.tr("empty.sync"),
			enabled = signedIn(),
			onClick = syncNow,
		}),
		ui.button({
			glyph = "rss",
			variant = "ghost",
			controlSize = "sm",
			tooltip = noctalia.tr("picker.title"),
			enabled = signedIn(),
			onClick = showPicker,
		}),
		ui.button({
			glyph = "external-link",
			variant = "ghost",
			controlSize = "sm",
			tooltip = noctalia.tr("story.open_browser"),
			enabled = selectedStory() ~= nil,
			onClick = openBrowser,
		}),
		ui.button({
			glyph = "x",
			variant = "ghost",
			controlSize = "sm",
			tooltip = noctalia.tr("help.close"),
			onClick = function()
				panel.close()
			end,
		}),
	})
end

local function listBody()
	if page.loading == true and storiesCount() == 0 then
		return states.skeletons(4)
	end
	if type(page.error) == "string" and page.error ~= "" then
		return states.error(page.error, function()
			loadPage(page.kind or "unread", page.feedId)
		end)
	end
	if meta.auth == "signed_in" and feedsLib.count(feedModel) == 0 then
		return states.noFeeds(openNewsBlur)
	end
	if page.paywall == true and storiesCount() == 0 then
		return states.paywall(showPicker)
	end
	if storiesCount() == 0 then
		local message = page.kind == "saved" and noctalia.tr("empty.no_saved") or noctalia.tr("empty.caught_up")
		return states.empty(message, syncNow)
	end
	local children = {}
	if page.paywall == true then
		children[#children + 1] = ui.row({ gap = 8, align = "center", padding = 8, fill = "surface_container_high", radius = theme.rowRadius }, {
			ui.label({
				text = noctalia.tr("paywall.title"),
				fontSize = theme.metaSize,
				flexGrow = 1,
				maxLines = 2,
			}),
			ui.button({
				text = noctalia.tr("paywall.choose_feed"),
				variant = "ghost",
				controlSize = "sm",
				onClick = showPicker,
			}),
		})
	end
	local storyRows = {}
	for index, story in ipairs(page.stories) do
		storyRows[#storyRows + 1] = rows.render(story, index == selected, function(picked)
			clickRow(index, picked)
		end, function(picked)
			selected = index
			openStoryMenu(picked)
			requestRender()
		end)
	end
	children[#children + 1] = ui.scroll({
		flexGrow = 1,
		gap = 2,
		revealKey = storiesCount() > 0 and ("story:" .. tostring(page.stories[selected].hash)) or nil,
	}, storyRows)
	return ui.column({ gap = 6, flexGrow = 1 }, children)
end

local function articleBody()
	if article.hash == nil and article.loading ~= true then
		return states.card({
			glyph = "book-open",
			title = noctalia.tr("reader.empty"),
		})
	end
	return articleView.render({ article = article, onAction = openArticleAction })
end

local function confirmOlderBody()
	if confirmOlder == nil then
		return articleBody()
	end
	local title = confirmOlder.title or ""
	local head = title ~= "" and (noctalia.tr("feed.mark_older_title") .. " — " .. title)
		or noctalia.tr("feed.mark_older_title")
	return ui.column({ gap = 10, padding = theme.pad, flexGrow = 1, align = "center", justify = "center" }, {
		ui.glyph({ name = "check", size = 22, color = theme.muted }),
		ui.label({
			text = head,
			fontSize = theme.titleSize,
			fontWeight = "medium",
			textAlign = "center",
			maxLines = 2,
		}),
		ui.label({
			text = noctalia.tr("feed.mark_older_body", { count = confirmOlder.count }),
			fontSize = theme.metaSize,
			color = theme.muted,
			textAlign = "center",
			maxLines = 3,
		}),
		ui.row({ gap = 8, align = "center" }, {
			ui.button({
				text = confirmOlder.sent and noctalia.tr("feed.mark_older_pending") or noctalia.tr("feed.mark_older_title"),
				variant = "destructive",
				controlSize = "sm",
				enabled = not confirmOlder.sent,
				onClick = doMarkFeedOlder,
			}),
			ui.button({
				text = noctalia.tr("help.close"),
				variant = "ghost",
				controlSize = "sm",
				onClick = cancelMarkFeedOlder,
			}),
		}),
	})
end

local function pickerBody()
	return picker.render({
		query = pickerQuery,
		feeds = feedsLib.search(feedModel, pickerQuery),
		folders = {},
		onQuery = function(text)
			pickerQuery = text or ""
			requestRender()
		end,
		onPickFeed = chooseFeed,
		onPickAll = chooseAll,
		onClose = closePicker,
	})
end

local function body()
	if not signedIn() and meta.auth ~= "expired" then
		return states.signedOut(signIn)
	end
	if meta.auth == "expired" then
		return states.expired(signIn)
	end
	if mode == "picker" then
		return pickerBody()
	end
	if mode == "confirm" then
		return ui.row({ gap = 12, flexGrow = 1, align = "start" }, {
			ui.column({ width = LIST_WIDTH, gap = 4, flexGrow = 0 }, { listBody() }),
			ui.column({ gap = 8, flexGrow = 1 }, { confirmOlderBody() }),
		})
	end
	return ui.row({ gap = 12, flexGrow = 1, align = "start" }, {
		ui.column({ width = LIST_WIDTH, gap = 4, flexGrow = 0 }, { listBody() }),
		ui.column({ gap = 8, flexGrow = 1 }, { articleBody() }),
	})
end

function render()
	if not open then
		return
	end
	dirty = false
	clampSelection()
	panel.render(ui.column({ gap = 8, padding = 12, flexGrow = 1 }, {
		header(),
		signedIn()
				and tabs.render(page.kind == "feed" and "unread" or (page.kind or "unread"), meta.counts, switchTab)
			or ui.separator({ spacing = 2 }),
		body(),
		footer.render(noctalia.tr("reader.hints"), meta),
	}))
end

-- ── state ───────────────────────────────────────────────────────
noctalia.state.watch("nb.meta", function(value)
	if type(value) == "table" then
		meta = value
		requestRender()
	end
end)

noctalia.state.watch("nb.feeds", function(value)
	if type(value) == "table" then
		feedModel = value
		requestRender()
	end
end)

noctalia.state.watch("nb.page.reader", function(value)
	if type(value) == "table" then
		page = value
		if page.loading ~= true then
			clampSelection()
			if pendingHash ~= nil then
				for index, story in ipairs(page.stories or {}) do
					if story.hash == pendingHash then
						selected = index
					end
				end
				pendingHash = nil
				queuePreview(selectedStory())
			end
		end
		requestRender()
	end
end)

noctalia.state.watch("nb.article.reader", function(value)
	if type(value) == "table" then
		article = value
		local markOnOpen = noctalia.getConfig("mark_read_on_open") ~= false
		if markOnOpen
			and article.hash ~= nil
			and article.loading ~= true
			and article.error == nil
			and article.read ~= true
			and (dwell == nil or dwell.hash ~= article.hash)
		then
			dwell = { hash = article.hash, at = noctalia.nowMs(), sent = false }
		end
		requestRender()
	end
end)

-- ── keys ────────────────────────────────────────────────────────
local held = nil
local MOVE_CHORDS = { j = true, k = true, ["shift+j"] = true, ["shift+k"] = true }

function onKey(chord, pressed)
	if pressed == false or pressed == "false" then
		held = nil
		return
	end
	if not open then
		return
	end

	-- Modal keys never repeat: holding s must not toggle save on and off.
	if MOVE_CHORDS[chord] ~= true then
		if held == chord then
			return
		end
		held = chord
	end

	if mode == "picker" then
		if chord == "h" then
			closePicker()
		end
		return
	end
	if mode == "confirm" then
		if chord == "h" then
			cancelMarkFeedOlder()
		end
		return
	end

	if chord == "j" then
		move(1)
	elseif chord == "k" then
		move(-1)
	elseif chord == "shift+j" then
		jumpFeed(1)
	elseif chord == "shift+k" then
		jumpFeed(-1)
	elseif chord == "return" then
		markRead()
	elseif chord == "m" then
		toggleRead()
	elseif chord == "u" then
		markUnread()
	elseif chord == "s" then
		toggleSave()
	elseif chord == "t" then
		fetchFullText()
	elseif chord == "o" then
		openBrowser()
	elseif chord == "y" then
		copyLink()
	elseif chord == "f" then
		showPicker()
	elseif chord == "1" then
		switchTab("unread")
	elseif chord == "2" then
		switchTab("focus")
	elseif chord == "3" then
		switchTab("saved")
	elseif chord == "ctrl+r" then
		syncNow()
	end
end

-- ── lifecycle ───────────────────────────────────────────────────
function onOpen(_context)
	open = true
	noctalia.state.set("nb.open.reader", true)
	noctalia.setUpdateInterval(250)
	panel.setWantsSecondTicks(true)

	local currentMeta = noctalia.state.get("nb.meta")
	if type(currentMeta) == "table" then
		meta = currentMeta
	end
	local currentFeeds = noctalia.state.get("nb.feeds")
	if type(currentFeeds) == "table" then
		feedModel = currentFeeds
	end
	local currentPage = noctalia.state.get("nb.page.reader")
	if type(currentPage) == "table" and currentPage.fetchedAt ~= nil then
		page = currentPage
	end
	local currentArticle = noctalia.state.get("nb.article.reader")
	if type(currentArticle) == "table" then
		article = currentArticle
	end

	mode = "read"
	selected = 1
	pickerQuery = ""
	confirmOlder = nil
	resetGesture()
	lastClick = nil
	pendingHash = nil

	local nav = noctalia.state.get("nb.nav")
	if type(nav) == "table" and nav.target == "reader" then
		-- Consumed once: the quick panel promoted this story.
		noctalia.state.set("nb.nav", nil)
		pendingHash = nav.hash
		loadPage(nav.kind or "unread", nav.feedId)
	elseif signedIn() then
		-- Free accounts (PLAN 10.3): default to the first feed with unread
		-- instead of the paywalled All river (see quick.luau onOpen).
		local freeAccount = meta.paywall == true or meta.premium == false
		local usablePage = page.kind ~= nil and page.kind ~= "unread" and #(page.stories or {}) > 0
		local feed = nil
		if freeAccount and not usablePage then
			feed = feedsLib.firstUnread(feedModel)
		end
		if feed ~= nil and feed.id ~= nil then
			loadPage("feed", feed.id)
		else
			local stale = page.fetchedAt == nil or page.fetchedAt == 0 or (noctalia.nowMs() - page.fetchedAt) > STALE_MS
			if stale then
				loadPage(page.kind or "unread", page.feedId)
			end
		end
	end

	render()
end

function onClose()
	open = false
	noctalia.state.set("nb.open.reader", false)
	noctalia.setUpdateInterval(1000)
	resetGesture()
	lastClick = nil
	pendingHash = nil
	client.abandon()
	held = nil
end

function update()
	if not open then
		return
	end
	if client.tick() then
		dirty = true
	end

	if preview ~= nil and noctalia.nowMs() >= preview.at then
		local hash = preview.hash
		preview = nil
		if article.hash ~= hash then
			client.send("story.load", { hash = hash })
		end
	end

	if dwell ~= nil and not dwell.sent and noctalia.nowMs() - dwell.at >= DWELL_MS then
		local story = selectedStory()
		if story ~= nil and story.hash == dwell.hash and not story.read then
			client.send("story.read", { hash = story.hash, score = story.score, feedId = story.feedId })
			noteStoryRead(story, true)
		end
		dwell.sent = true
		dirty = true
	end

	if dirty then
		render()
	end
end
