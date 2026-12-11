--!nonstrict
-- lib/api.luau
-- Endpoint builders. Each returns a spec for lib/http.luau and nothing else, so
-- the service names a call once and the panel never learns a URL.
local M = {}

local function pairsOf(values)
	local list = {}
	for _, pair in ipairs(values or {}) do
		list[#list + 1] = { pair[1], pair[2] }
	end
	return list
end

function M.logout()
	return { method = "POST", path = "/api/logout", form = {} }
end

function M.isPremium()
	return { method = "GET", path = "/profile/is_premium" }
end

function M.feeds()
	return { method = "GET", path = "/reader/feeds", query = { { "flat", "false" }, { "include_favicons", "false" } } }
end

function M.refreshFeeds()
	return { method = "GET", path = "/reader/refresh_feeds" }
end

function M.starredCounts()
	return { method = "GET", path = "/reader/starred_counts" }
end

-- kind: "unread" | "focus" | "saved" | "feed"
-- opts: { page, limit, feedId, filter }
function M.page(kind, opts)
	local page = tonumber(opts and opts.page) or 1
	local limit = tonumber(opts and opts.limit) or 30
	limit = math.max(10, math.min(50, limit))

	if kind == "saved" then
		return {
			method = "GET",
			path = "/reader/starred_stories",
			query = {
				{ "page", tostring(page) },
				{ "limit", tostring(limit) },
				{ "order", "newest" },
			},
		}
	end

	if kind == "feed" and opts and opts.feedId ~= nil then
		local filter = opts.filter or "unread"
		return {
			method = "GET",
			path = "/reader/feed/" .. tostring(opts.feedId),
			query = {
				{ "page", tostring(page) },
				{ "limit", tostring(limit) },
				{ "read_filter", filter },
				{ "order", "newest" },
			},
		}
	end

	local query = {
		{ "page", tostring(page) },
		{ "limit", tostring(limit) },
		{ "order", "newest" },
	}
	if kind == "focus" then
		query[#query + 1] = { "read_filter", "focus" }
	elseif kind == "unread" then
		query[#query + 1] = { "read_filter", "unread" }
	end
	if opts and opts.feedId ~= nil then
		query[#query + 1] = { "feeds", tostring(opts.feedId) }
	end
	return { method = "GET", path = "/reader/river_stories", query = query }
end

-- Fetch one known story by hash; used when a cached page has no HTML left.
function M.byHash(hash)
	return {
		method = "GET",
		path = "/reader/river_stories",
		query = { { "h", hash }, { "limit", "1" } },
	}
end

function M.riverByHashes(hashes)
	local query = {}
	for i, hash in ipairs(hashes or {}) do
		if i > 100 then
			break
		end
		query[#query + 1] = { "h", hash }
	end
	if #query == 0 then
		query[#query + 1] = { "h", "" }
	end
	query[#query + 1] = { "limit", "100" }
	return { method = "GET", path = "/reader/river_stories", query = query }
end

function M.unreadHashes(filter)
	return {
		method = "GET",
		path = "/reader/unread_story_hashes",
		query = { { "read_filter", filter or "focus" } },
	}
end

function M.markRead(hashes)
	local form = {}
	for _, hash in ipairs(hashes or {}) do
		form[#form + 1] = { "story_hash", hash }
	end
	return { method = "POST", path = "/reader/mark_story_hashes_as_read", form = form }
end

function M.markUnread(hashes)
	local form = {}
	for _, hash in ipairs(hashes or {}) do
		form[#form + 1] = { "story_hash", hash }
	end
	return { method = "POST", path = "/reader/mark_story_hash_as_unread", form = form }
end

function M.star(hash)
	return { method = "POST", path = "/reader/mark_story_hash_as_starred", form = { { "story_hash", hash } } }
end

function M.unstar(hash)
	return { method = "POST", path = "/reader/mark_story_hash_as_unstarred", form = { { "story_hash", hash } } }
end

function M.markFeedRead(feedId, cutoff)
	return {
		method = "POST",
		path = "/reader/mark_feed_as_read",
		form = {
			{ "feed_id", tostring(feedId) },
			{ "cutoff_timestamp", tostring(cutoff) },
			{ "direction", "older" },
		},
	}
end

function M.originalText(hash)
	return {
		method = "GET",
		path = "/rss_feeds/original_text",
		query = { { "story_hash", hash } },
	}
end

M.pairsOf = pairsOf

return M
