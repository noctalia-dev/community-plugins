--!nonstrict
--!nolint FunctionUnused
-- quick.luau
-- The triage panel: a keyboard-first list, a reading view, a feed picker and
-- the state cards. All network work belongs to the service; this entry only
-- sends commands and renders published state.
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

local DWELL_MS = 1000
local CLICK_MS = 400 -- second click inside this window opens the story
local STALE_MS = 60 * 1000

local meta = {}
local feedModel = feedsLib.empty()
local page = { stories = {}, loading = false, kind = "unread" }
local article = {}

local open = false
local dirty = false
local mode = "list" -- list | read | picker | help
local selected = 1
local pickerQuery = ""

local dwell = nil -- { hash, at, sent }
local lastClick = nil -- { hash, at } for the select-then-open gesture
local pendingHash = nil -- story to select once a navigation's page arrives
local confirmOlder = nil -- { feedId, title, count, cutoff, sent } while confirming

local render

-- Panels only get update() ticks after setWantsSecondTicks(true), and even then
-- once a second, so anything the user does must repaint at once rather than
-- wait for a tick. Renders are cheap: the host diffs the tree.
local function requestRender()
	dirty = true
	if open then
		render()
	end
end

local client = clientLib.new("quick", function(msg, op)
	if op == "feed.markOlder" and confirmOlder ~= nil then
		if msg.ok == true then
			confirmOlder = nil
			if mode == "confirm" then
				mode = "list"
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

local function selectedStory()
	local list = page.stories or {}
	return list[selected]
end

local function storiesCount()
	return #(page.stories or {})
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

local function loadPage(kind, feedId)
	selected = 1
	client.send("page.load", { kind = kind, feedId = feedId })
	requestRender()
end

local function cancelDwell()
	dwell = nil
end

local function forgetClick()
	lastClick = nil
end

local function openStory(story)
	if story == nil then
		return
	end
	forgetClick()
	mode = "read"
	article = { hash = story.hash, title = story.title, feedTitle = story.feedTitle, loading = true }
	client.send("story.load", { hash = story.hash })
	if noctalia.getConfig("mark_read_on_open") ~= false and not story.read then
		dwell = { hash = story.hash, at = noctalia.nowMs(), sent = false }
	else
		dwell = nil
	end
	requestRender()
end

local function backToList()
	mode = "list"
	cancelDwell()
	forgetClick()
	requestRender()
end

-- Mouse triage: the first click selects, a second click on the same row within
-- CLICK_MS opens it. Keyboard Enter still opens at once.
local function clickRow(index, story)
	selected = index
	local now = noctalia.nowMs()
	if lastClick ~= nil and lastClick.hash == story.hash and (now - lastClick.at) <= CLICK_MS then
		openStory(story)
		return
	end
	lastClick = { hash = story.hash, at = now }
	requestRender()
end

local function toggleRead()
	local story = selectedStory()
	if story == nil or not signedIn() then
		return
	end
	if story.read then
		client.send("story.unread", { hash = story.hash, score = story.score, feedId = story.feedId })
		noteStoryRead(story, false)
		requestRender()
	else
		client.send("story.read", { hash = story.hash, score = story.score, feedId = story.feedId })
		noteStoryRead(story, true)
		requestRender()
	end
end

local function markUnread()
	local story = selectedStory()
	if story == nil or not signedIn() then
		return
	end
	client.send("story.unread", { hash = story.hash, score = story.score, feedId = story.feedId })
	noteStoryRead(story, false)
	requestRender()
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

local function openBrowser()
	local story = selectedStory()
	if story == nil or type(story.url) ~= "string" then
		return
	end
	if story.url:match("^https?://") and noctalia.commandExists("xdg-open") then
		noctalia.runAsync({ "xdg-open", story.url })
	end
end

local function copyLink()
	local story = selectedStory()
	if story == nil or type(story.url) ~= "string" or story.url == "" then
		return
	end
	noctalia.copyToClipboard(story.url, "text/plain")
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
	mode = "list"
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
		onActivate = "onStoryMenuAction",
		context = story.hash,
		maxVisible = 8,
	})
end

-- Called by the host with the menu's action id and the story hash as context.
function onStoryMenuAction(actionId, context)
	local story = findStory(context)
	if story == nil or not signedIn() then
		return
	end
	if actionId == "read" then
		local read = not story.read
		client.send(read and "story.read" or "story.unread", { hash = story.hash, score = story.score, feedId = story.feedId })
		noteStoryRead(story, read)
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
		if type(story.url) == "string" and story.url:match("^https?://") and noctalia.commandExists("xdg-open") then
			noctalia.runAsync({ "xdg-open", story.url })
		end
	end
	requestRender()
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

-- Promote the current story to the reader panel. The reader consumes nb.nav on
-- open, so it lands on the same story without sharing this panel's page state.
local function openReader()
	local story = selectedStory()
	if story == nil then
		return
	end
	noctalia.state.set("nb.nav", {
		target = "reader",
		kind = page.kind or "unread",
		feedId = page.feedId,
		hash = story.hash,
	})
	noctalia.togglePanel("snowballons/newsblur:reader")
end

local function openNewsBlur()
	local target = type(meta.server) == "string" and meta.server:match("^https://") and meta.server or "https://www.newsblur.com"
	noctalia.runAsync({ "xdg-open", target })
end

local function chooseFeed(feed)
	mode = "list"
	pickerQuery = ""
	forgetClick()
	selected = 1
	client.send("page.load", { kind = "feed", feedId = feed.id, page = 1 })
	requestRender()
end

local function chooseAll()
	mode = "list"
	pickerQuery = ""
	forgetClick()
	selected = 1
	client.send("page.load", { kind = "unread", page = 1 })
	requestRender()
end

local function showPicker()
	mode = "picker"
	pickerQuery = ""
	forgetClick()
	requestRender()
end

local function closePicker()
	mode = "list"
	pickerQuery = ""
	requestRender()
end

local function syncNow()
	if not signedIn() then
		return
	end
	client.send("sync.refresh", {})
	if mode == "list" and page.kind ~= nil and page.fetchedAt ~= nil and page.fetchedAt > 0 then
		client.send("page.load", { kind = page.kind, feedId = page.feedId, folderId = page.folderId, page = 1 })
	end
	requestRender()
end

local function switchTab(kind)
	mode = "list"
	cancelDwell()
	forgetClick()
	loadPage(kind)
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
			requestRender()
			return
		end
		index = index + direction
	end
end

local function move(delta)
	selected = selected + delta
	forgetClick()
	clampSelection()
	-- Walking past the last row pulls the next page instead of stopping dead.
	if delta > 0 and selected >= storiesCount() and page.hasMore == true and page.loading ~= true then
		client.send("page.more", {})
	end
	requestRender()
end

local function openArticleAction(actionId)
	if actionId == "m" then
		local story = selectedStory()
		if story == nil then
			return
		end
		if story.read then
			client.send("story.unread", { hash = story.hash, score = story.score, feedId = story.feedId })
			noteStoryRead(story, false)
		else
			client.send("story.read", { hash = story.hash, score = story.score, feedId = story.feedId })
			noteStoryRead(story, true)
		end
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

-- ── pieces ──────────────────────────────────────────────────────
local function header()
	local counts = meta.counts or {}
	local unread = tonumber(counts.unread) or 0
	return ui.row({ gap = 6, align = "center" }, {
		ui.label({
			text = noctalia.tr("panel.quick.title"),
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
			glyph = "help",
			variant = "ghost",
			controlSize = "sm",
			tooltip = noctalia.tr("help.title"),
			onClick = function()
				mode = mode == "help" and "list" or "help"
				requestRender()
			end,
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
		return states.skeletons(3)
	end
	if type(page.error) == "string" and page.error ~= "" then
		return states.error(page.error, function()
			loadPage(page.kind or "unread")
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

local function pickerBody()
	local feeds = feedsLib.search(feedModel, pickerQuery)
	-- v0.1 lists feeds only: folder rivers arrive with the launcher in 0.2.
	return picker.render({
		query = pickerQuery,
		feeds = feeds,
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

local function helpBody()
	return states.card({
		glyph = "help",
		title = noctalia.tr("help.title"),
		body = noctalia.tr("help.keys"),
		action = noctalia.tr("help.close"),
		onAction = backToList,
	})
end

local function confirmOlderBody()
	if confirmOlder == nil then
		return listBody()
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

local function body()
	if not signedIn() and meta.auth ~= "expired" then
		return states.signedOut(signIn)
	end
	if meta.auth == "expired" then
		return states.expired(signIn)
	end
	if mode == "confirm" then
		return confirmOlderBody()
	end
	if mode == "help" then
		return helpBody()
	end
	if mode == "picker" then
		return pickerBody()
	end
	if mode == "read" then
		return articleView.render({ article = article, onAction = openArticleAction })
	end
	return listBody()
end

local function footerHints()
	if mode == "read" then
		return noctalia.tr("footer.hints_reading")
	end
	return noctalia.tr("footer.hints")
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
		footer.render(footerHints(), meta),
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

noctalia.state.watch("nb.page.quick", function(value)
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
			end
		end
		requestRender()
	end
end)

noctalia.state.watch("nb.article.quick", function(value)
	if type(value) == "table" then
		article = value
		requestRender()
	end
end)

-- Launcher navigation while this panel is already open: apply it in place
-- instead of toggling the panel closed. A reader promotion leaves it alone.
noctalia.state.watch("nb.nav", function(value)
	if type(value) ~= "table" or not open or value.target == "reader" then
		return
	end
	noctalia.state.set("nb.nav", nil)
	mode = "list"
	pickerQuery = ""
	cancelDwell()
	forgetClick()
	selected = 1
	pendingHash = value.hash
	if signedIn() then
		client.send("page.load", { kind = value.kind or "unread", feedId = value.feedId, page = 1 })
	end
	requestRender()
end)

-- ── keys ────────────────────────────────────────────────────────
local held = nil
local MOVE_CHORDS = { j = true, k = true, g = true, ["shift+g"] = true, ["shift+j"] = true, ["shift+k"] = true }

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
	if mode == "help" then
		if chord == "h" then
			backToList()
		end
		return
	end

	if chord == "j" then
		if mode == "list" then
			move(1)
		end
	elseif chord == "k" then
		if mode == "list" then
			move(-1)
		end
	elseif chord == "shift+j" then
		if mode == "list" then
			jumpFeed(1)
		end
	elseif chord == "shift+k" then
		if mode == "list" then
			jumpFeed(-1)
		end
	elseif chord == "g" then
		if mode == "list" then
			selected = 1
			requestRender()
		end
	elseif chord == "shift+g" then
		if mode == "list" then
			selected = storiesCount()
			clampSelection()
			requestRender()
		end
	elseif chord == "return" or chord == "space" then
		if mode == "list" then
			openStory(selectedStory())
		end
	elseif chord == "h" then
		if mode == "read" then
			backToList()
		end
	elseif chord == "m" then
		toggleRead()
	elseif chord == "u" then
		markUnread()
	elseif chord == "s" then
		toggleSave()
	elseif chord == "o" then
		if mode == "read" then
			openBrowser()
		else
			openStory(selectedStory())
		end
	elseif chord == "y" then
		copyLink()
	elseif chord == "t" then
		if mode == "read" then
			fetchFullText()
		end
	elseif chord == "f" then
		showPicker()
	elseif chord == "r" then
		openReader()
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
	noctalia.state.set("nb.open.quick", true)
	-- update() drives the dwell timer and the command watchdog; panels only tick
	-- after opting in, and at a fixed one-second cadence.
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
	local currentPage = noctalia.state.get("nb.page.quick")
	if type(currentPage) == "table" and currentPage.fetchedAt ~= nil then
		page = currentPage
	end
	local currentArticle = noctalia.state.get("nb.article.quick")
	if type(currentArticle) == "table" then
		article = currentArticle
	end

	mode = "list"
	selected = 1
	pickerQuery = ""
	confirmOlder = nil
	cancelDwell()
	forgetClick()
	pendingHash = nil

	local nav = noctalia.state.get("nb.nav")
	if type(nav) == "table" and nav.target ~= "reader" then
		noctalia.state.set("nb.nav", nil)
		mode = "list"
		selected = 1
		pendingHash = nav.hash
		if signedIn() then
			client.send("page.load", { kind = nav.kind or "unread", feedId = nav.feedId, page = 1 })
		end
		render()
		return
	end

	if signedIn() then
		-- Free accounts (PLAN 10.3): the All river is paywalled, so default to
		-- the first feed with unread instead of an unusable river page. A
		-- usable current page (feed, saved, or focus with stories) is kept.
		local freeAccount = meta.paywall == true or meta.premium == false
		local usablePage = page.kind ~= nil and page.kind ~= "unread" and #(page.stories or {}) > 0
		if freeAccount and not usablePage then
			local feed = feedsLib.firstUnread(feedModel)
			if feed ~= nil and feed.id ~= nil then
				client.send("page.load", { kind = "feed", feedId = feed.id, page = 1 })
				render()
				return
			end
		end
		local stale = page.fetchedAt == nil or page.fetchedAt == 0 or (noctalia.nowMs() - page.fetchedAt) > STALE_MS
		if stale and page.kind ~= nil then
			client.send("page.load", {
				kind = page.kind,
				feedId = page.feedId,
				folderId = page.folderId,
				page = 1,
			})
		end
	end

	render()
end

function onClose()
	open = false
	noctalia.state.set("nb.open.quick", false)
	noctalia.setUpdateInterval(1000)
	cancelDwell()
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

	if dwell ~= nil and not dwell.sent and mode == "read" and article.hash == dwell.hash then
		if noctalia.nowMs() - dwell.at >= DWELL_MS then
			local story = selectedStory()
			if story ~= nil and story.hash == dwell.hash and not story.read then
				client.send("story.read", { hash = story.hash, score = story.score, feedId = story.feedId })
				noteStoryRead(story, true)
			end
			dwell.sent = true
			dirty = true
		end
	end

	if dirty then
		render()
	end
end
