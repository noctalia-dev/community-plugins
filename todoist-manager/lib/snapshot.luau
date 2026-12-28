--!nonstrict
-- lib/snapshot.luau
-- Shared read-only helpers for inspecting the published Todoist snapshot and
-- formatting error messages across panel, launcher, and service.
local M = {}

local projectIndexCache = setmetatable({}, { __mode = "k" })

local function projectIndex(projects)
	if type(projects) ~= "table" then
		return nil
	end
	local count = #projects
	local cached = projectIndexCache[projects]
	if cached ~= nil and cached.count == count then
		return cached.byId
	end
	local byId = {}
	for _, p in ipairs(projects) do
		if type(p) == "table" and p.id ~= nil then
			byId[p.id] = p.name
		end
	end
	projectIndexCache[projects] = { count = count, byId = byId }
	return byId
end

function M.projectName(snap, id)
	if type(snap) ~= "table" or id == nil then
		return nil
	end
	local byId = projectIndex(snap.projects)
	return byId and byId[id] or nil
end

-- Every task the service has cached, de-duplicated across views (excluding
-- any non-view entries such as search).
function M.candidates(snap)
	local seen, out = {}, {}
	if type(snap) ~= "table" then
		return out
	end
	for key, v in pairs(snap.views or {}) do
		if key ~= "search" and type(v) == "table" then
			for _, t in ipairs(v.tasks or {}) do
				if not seen[t.id] then
					seen[t.id] = true
					out[#out + 1] = t
				end
			end
		end
	end
	return out
end

function M.errText(err)
	local kind = (type(err) == "table" and err.kind) or "server"
	local key = "err." .. tostring(kind)
	local s = noctalia.tr(key)
	-- noctalia.tr falls back to the key itself when unknown
	if s == key then
		return noctalia.tr("err.server")
	end
	return s
end

return M
