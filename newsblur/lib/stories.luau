--!nonstrict
-- lib/stories.luau
-- Story summaries and page merging. Never carries HTML: the article is fetched
-- separately, so a page stays small enough to publish.
local time = require("./time.luau")

local M = {}

function M.emptyPage(kind, title)
	return {
		schema = 1,
		key = kind .. ":all:1:30",
		kind = kind,
		title = title,
		feedId = nil,
		folderId = nil,
		page = 1,
		stories = {},
		hasMore = false,
		loading = false,
		error = nil,
		paywall = false,
		fetchedAt = 0,
	}
end

local function feedTitleOf(raw, feeds)
	local id = tonumber(raw.story_feed_id)
	if feeds ~= nil and id ~= nil then
		-- Feeds are keyed by string so the snapshot survives JSON; accept both.
		local feed = feeds[id] or feeds[tostring(id)]
		if feed ~= nil and feed.title ~= nil then
			return feed.title
		end
	end
	if type(raw.feed_title) == "string" and raw.feed_title ~= "" then
		return raw.feed_title
	end
	return "NewsBlur"
end

function M.normalize(raw, feeds, now)
	if type(raw) ~= "table" then
		return nil
	end
	local timestamp = tonumber(raw.story_timestamp) or 0
	local tags = {}
	if type(raw.story_tags) == "table" then
		for _, tag in ipairs(raw.story_tags) do
			tags[#tags + 1] = tostring(tag)
		end
	end
	return {
		hash = raw.story_hash,
		title = raw.story_title or "",
		feedId = tonumber(raw.story_feed_id),
		feedTitle = feedTitleOf(raw, feeds),
		authors = raw.story_authors,
		timestamp = timestamp,
		relative = time.relativeFor(timestamp, now),
		read = tonumber(raw.read_status) == 1,
		starred = raw.starred == true,
		score = tonumber(raw.score) or 0,
		tags = tags,
		url = raw.story_permalink,
		content = type(raw.story_content) == "string" and raw.story_content or "",
	}
end

-- Page payload -> list of summaries plus the paging flags. `code == 0` on the
-- river is the free-tier paywall, not "no more stories".
function M.fromResponse(data, feeds, now)
	if type(data) ~= "table" then
		return {}, { hasMore = false, paywall = false }
	end
	local stories = {}
	if type(data.stories) == "table" then
		for _, raw in ipairs(data.stories) do
			local story = M.normalize(raw, feeds, now)
			if story ~= nil and type(story.hash) == "string" and story.hash ~= "" then
				stories[#stories + 1] = story
			end
		end
	end

	local paywall = false
	local message = nil
	if tonumber(data.code) == 0 and type(data.message) == "string" and data.message ~= "" then
		paywall = true
		message = data.message
	end

	-- has_more means "this page came back full"; a full last page can still be
	-- followed by an empty one.
	local hasMore = data.has_more == true
	if data.has_more == nil and type(data.stories) == "table" then
		hasMore = #data.stories >= 30
	end

	return stories, {
		hasMore = hasMore,
		paywall = paywall,
		message = message,
		hiddenRemoved = tonumber(data.hidden_stories_removed) or 0,
		readContext = data.read_context,
	}
end

function M.merge(existing, incoming)
	local seen = {}
	local merged = {}
	for _, story in ipairs(existing or {}) do
		if type(story.hash) == "string" and not seen[story.hash] then
			seen[story.hash] = true
			merged[#merged + 1] = story
		end
	end
	for _, story in ipairs(incoming or {}) do
		if type(story.hash) == "string" and not seen[story.hash] then
			seen[story.hash] = true
			merged[#merged + 1] = story
		end
	end
	return merged
end

function M.find(page, hash)
	if type(page) ~= "table" or type(page.stories) ~= "table" then
		return nil
	end
	for _, story in ipairs(page.stories) do
		if story.hash == hash then
			return story
		end
	end
	return nil
end

function M.applyRead(page, hash, read)
	if type(page) ~= "table" then
		return
	end
	for _, story in ipairs(page.stories or {}) do
		if story.hash == hash then
			story.read = read
		end
	end
end

function M.applyStar(page, hash, starred)
	if type(page) ~= "table" then
		return
	end
	for _, story in ipairs(page.stories or {}) do
		if story.hash == hash then
			story.starred = starred
		end
	end
end

return M
