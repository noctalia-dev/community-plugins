--!nonstrict
--!nolint FunctionUnused
-- launcher.luau
-- `/nb` — jump straight to a feed or a tab. Ranks the feed model the service
-- already published; this entry never touches the network.
local feedsLib = require("./lib/feeds.luau")

local TOP_FEEDS = 5
local MAX_FEEDS = 8

local function model()
	local published = noctalia.state.get("nb.feeds")
	return type(published) == "table" and published or feedsLib.empty()
end

local function counts()
	local meta = noctalia.state.get("nb.meta")
	if type(meta) ~= "table" or type(meta.counts) ~= "table" then
		return {}
	end
	return meta.counts
end

local function folderLabel(feed)
	local path = feed.folderPath or {}
	if #path == 0 then
		return nil
	end
	return table.concat(path, " / ")
end

local function feedRow(feed, score)
	local folder = folderLabel(feed)
	local subtitle = nil
	if folder ~= nil then
		subtitle = noctalia.tr("launcher.feed_subtitle", { folder = folder, count = feed.unread or 0 })
	else
		subtitle = noctalia.tr("launcher.feed_subtitle_plain", { count = feed.unread or 0 })
	end
	return {
		id = "feed:" .. tostring(feed.id),
		title = feed.title or tostring(feed.id),
		subtitle = subtitle,
		glyph = "rss",
		score = score,
	}
end

local function feedScore(text, feed)
	local title = feed.title or ""
	local haystack = title
		.. " "
		.. table.concat(feed.folderPath or {}, " ")
		.. " "
		.. (feed.address or "")
	local best = noctalia.fuzzyScore(text, title)
	local loose = noctalia.fuzzyScore(text, haystack)
	if loose ~= nil and (best == nil or loose > best) then
		best = loose
	end
	return best
end

-- The five feeds with the most unread, for an empty query.
local function busiestFeeds(feedModel)
	local list = {}
	for _, id in ipairs(feedModel.order or {}) do
		local feed = feedsLib.get(feedModel, id)
		if feed ~= nil and (feed.unread or 0) > 0 then
			list[#list + 1] = feed
		end
	end
	table.sort(list, function(a, b)
		if (a.unread or 0) ~= (b.unread or 0) then
			return (a.unread or 0) > (b.unread or 0)
		end
		return (a.title or ""):lower() < (b.title or ""):lower()
	end)
	local top = {}
	for index = 1, math.min(TOP_FEEDS, #list) do
		top[#top + 1] = list[index]
	end
	return top
end

function onQuery(text)
	local query = text or ""
	local meta = noctalia.state.get("nb.meta")
	if type(meta) ~= "table" or (meta.auth ~= "signed_in" and meta.auth ~= "expired") then
		launcher.setResults(query, {})
		return
	end
	local feedModel = model()
	local tabCounts = counts()
	local rows = {}

	if query == "" then
		local unread = tonumber(tabCounts.unread) or 0
		rows[#rows + 1] = {
			id = "unread",
			title = noctalia.tr("tabs.unread"),
			subtitle = noctalia.tr("launcher.unread_subtitle", { count = unread }),
			glyph = "rss",
		}
		rows[#rows + 1] = {
			id = "focus",
			title = noctalia.tr("tabs.focus"),
			subtitle = noctalia.tr("launcher.focus_subtitle"),
			glyph = "bolt",
		}
		rows[#rows + 1] = {
			id = "saved",
			title = noctalia.tr("tabs.saved"),
			subtitle = noctalia.tr("launcher.saved_subtitle", { count = tonumber(tabCounts.saved) or 0 }),
			glyph = "bookmark",
		}
		for _, feed in ipairs(busiestFeeds(feedModel)) do
			rows[#rows + 1] = feedRow(feed, nil)
		end
		launcher.setResults(query, rows)
		return
	end

	local matches = {}
	for _, id in ipairs(feedModel.order or {}) do
		local feed = feedsLib.get(feedModel, id)
		if feed ~= nil then
			local score = feedScore(query, feed)
			if score ~= nil then
				matches[#matches + 1] = { feed = feed, score = score }
			end
		end
	end
	table.sort(matches, function(a, b)
		if a.score ~= b.score then
			return a.score > b.score
		end
		return (a.feed.title or ""):lower() < (b.feed.title or ""):lower()
	end)
	for index = 1, math.min(MAX_FEEDS, #matches) do
		rows[#rows + 1] = feedRow(matches[index].feed, matches[index].score)
	end
	launcher.setResults(query, rows)
end

-- The quick panel reads nb.nav on open, or from its watcher when it is already
-- open. `target` keeps the panel from consuming a reader promotion.
local function navigate(nav)
	noctalia.state.set("nb.nav", nav)
	if noctalia.state.get("nb.open.quick") == true then
		return
	end
	noctalia.togglePanel("snowballons/newsblur:quick")
end

function onActivate(id)
	if type(id) ~= "string" then
		return
	end
	if id == "unread" or id == "focus" or id == "saved" then
		navigate({ target = "quick", kind = id })
		return
	end
	local feedId = id:match("^feed:(.+)$")
	if feedId ~= nil then
		navigate({ target = "quick", kind = "feed", feedId = tonumber(feedId) or feedId })
	end
end
