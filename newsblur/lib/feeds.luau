--!nonstrict
-- lib/feeds.luau
-- Normalizes /reader/feeds: feeds keyed by id, nested folders as flat records
-- with aggregate counts, and the unread total. Unread is ps + nt; ng is hidden
-- and never inflates a badge or a folder.
local M = {}

function M.empty()
	return {
		schema = 1,
		fetchedAt = 0,
		starredCount = 0,
		order = {},
		feeds = {},
		folders = {},
	}
end

local function sortTitle(a, b)
	return (a.title or ""):lower() < (b.title or ""):lower()
end

-- Keys must be strings: the host's JSON encoder drops integer-keyed tables, so
-- a numeric map saves as {} and every feed disappears on the next restore.
local function keyOf(id)
	if id == nil then
		return nil
	end
	return tostring(id)
end

-- Returns a model, or nil plus a reason when the payload must not be shown.
function M.normalize(data)
	if type(data) ~= "table" or type(data.feeds) ~= "table" then
		return nil, "malformed"
	end

	local model = M.empty()
	model.fetchedAt = os.time()
	model.starredCount = tonumber(data.starred_count) or 0

	local anonymous = false
	for rawId, rawFeed in pairs(data.feeds) do
		local id = tostring(rawId)
		if id:sub(1, 2) == "0:" then
			-- The anonymous dummy user's feeds are placeholders, not subscriptions.
			anonymous = true
		elseif type(rawFeed) == "table" then
			local numericId = tonumber(id) or id
			local ps = tonumber(rawFeed.ps) or 0
			local nt = tonumber(rawFeed.nt) or 0
			local ng = tonumber(rawFeed.ng) or 0
			model.feeds[keyOf(numericId)] = {
				id = numericId,
				title = rawFeed.feed_title or rawFeed.title or id,
				address = rawFeed.feed_address,
				ps = ps,
				nt = nt,
				ng = ng,
				unread = ps + nt,
				active = rawFeed.active ~= false,
				folderPath = {},
				updatedSeconds = tonumber(rawFeed.updated_seconds_ago),
				lastStorySeconds = tonumber(rawFeed.last_story_seconds_ago),
				faviconColor = rawFeed.favicon_color,
			}
		end
	end

	if anonymous then
		return nil, "auth"
	end

	-- Feeds are recorded first, so folder aggregation can sum their counts.
	local function walk(node, path, depth, into)
		local ids = {}
		for _, item in ipairs(node or {}) do
			if type(item) == "number" or type(item) == "string" then
				local id = tonumber(item) or item
				if model.feeds[keyOf(id)] ~= nil then
					ids[#ids + 1] = id
					into[#into + 1] = id
					if #path > 0 then
						model.feeds[keyOf(id)].folderPath = path
					end
				end
			elseif type(item) == "table" then
				for name, children in pairs(item) do
					local childPath = {}
					for i, part in ipairs(path) do
						childPath[i] = part
					end
					childPath[#childPath + 1] = name
					local childIds = {}
					walk(children, childPath, depth + 1, childIds)
					local unread = 0
					for _, id in ipairs(childIds) do
						unread = unread + (model.feeds[keyOf(id)].unread or 0)
					end
					model.folders[#model.folders + 1] = {
						id = table.concat(childPath, "/"),
						title = name,
						path = childPath,
						depth = depth,
						feedIds = childIds,
						unread = unread,
					}
					for _, id in ipairs(childIds) do
						ids[#ids + 1] = id
						into[#into + 1] = id
					end
				end
			end
		end
		return ids
	end

	walk(data.folders or {}, {}, 0, {})

	-- Shallow folders first, then alphabetical: the picker reads top-down.
	table.sort(model.folders, function(a, b)
		if a.depth ~= b.depth then
			return a.depth < b.depth
		end
		return (a.title or ""):lower() < (b.title or ""):lower()
	end)

	local order = {}
	for id, _ in pairs(model.feeds) do
		order[#order + 1] = id
	end
	table.sort(order, function(a, b)
		return sortTitle(model.feeds[keyOf(a)], model.feeds[keyOf(b)])
	end)
	model.order = order

	return model
end

-- Refresh payloads carry counts only. Merge them and leave the rest alone.
function M.applyRefresh(model, data)
	if type(model) ~= "table" or type(data) ~= "table" or type(data.feeds) ~= "table" then
		return model
	end
	for rawId, rawFeed in pairs(data.feeds) do
		local id = tonumber(rawId) or tostring(rawId)
		local feed = model.feeds[keyOf(id)]
		if feed ~= nil and type(rawFeed) == "table" then
			local ps = tonumber(rawFeed.ps)
			local nt = tonumber(rawFeed.nt)
			local ng = tonumber(rawFeed.ng)
			if ps ~= nil then
				feed.ps = ps
			end
			if nt ~= nil then
				feed.nt = nt
			end
			if ng ~= nil then
				feed.ng = ng
			end
			feed.unread = feed.ps + feed.nt
			if rawFeed.feed_title ~= nil then
				feed.title = rawFeed.feed_title
			end
			if rawFeed.active ~= nil then
				feed.active = rawFeed.active ~= false
			end
		end
	end
	for _, folder in ipairs(model.folders) do
		local unread = 0
		for _, id in ipairs(folder.feedIds) do
			local feed = model.feeds[keyOf(id)]
			if feed ~= nil then
				unread = unread + feed.unread
			end
		end
		folder.unread = unread
	end
	return model
end

function M.unreadTotal(model)
	if type(model) ~= "table" or type(model.feeds) ~= "table" then
		return 0
	end
	local total = 0
	for _, feed in pairs(model.feeds) do
		total = total + (feed.unread or 0)
	end
	return total
end

function M.count(model)
	local n = 0
	if type(model) == "table" and type(model.feeds) == "table" then
		for _ in pairs(model.feeds) do
			n = n + 1
		end
	end
	return n
end

function M.get(model, id)
	if type(model) ~= "table" or type(model.feeds) ~= "table" then
		return nil
	end
	return model.feeds[keyOf(id)]
end

function M.firstUnread(model)
	if type(model) ~= "table" then
		return nil
	end
	local best = nil
	for _, id in ipairs(model.order or {}) do
		local feed = model.feeds[keyOf(id)]
		if feed ~= nil and feed.unread > 0 then
			if best == nil or feed.unread > best.unread then
				best = feed
			end
		end
	end
	return best
end

-- Match a feed or folder by a fuzzy query; used by the picker, never the net.
function M.search(model, query)
	if type(model) ~= "table" then
		return {}, {}
	end
	local q = (query or ""):lower()
	local feeds, folders = {}, {}
	if q == "" then
		for _, id in ipairs(model.order or {}) do
			feeds[#feeds + 1] = model.feeds[keyOf(id)]
		end
	else
		for _, id in ipairs(model.order or {}) do
			local feed = model.feeds[keyOf(id)]
			local haystack = (feed.title or "") .. " " .. (feed.address or "")
			if haystack:lower():find(q, 1, true) or noctalia.fuzzyScore(q, haystack) ~= nil then
				feeds[#feeds + 1] = feed
			end
		end
	end
	for _, folder in ipairs(model.folders or {}) do
		if q == "" or (folder.title or ""):lower():find(q, 1, true) then
			folders[#folders + 1] = folder
		end
	end
	return feeds, folders
end

return M
