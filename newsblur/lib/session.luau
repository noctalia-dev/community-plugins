--!nonstrict
-- lib/session.luau
-- The session file holds the NewsBlur session cookie and nothing else that can
-- act as a credential. It is written 0600, never published to noctalia.state,
-- and removed by sign-out.
local cache = require("./cache.luau")
local http = require("./http.luau")

local M = {}

M.FILE = "session.json"
M.SCHEMA = 1
M.COOKIE_NAME = "newsblur_sessionid"

local function stripPrefix(value)
	if type(value) ~= "string" then
		return nil
	end
	local trimmed = noctalia.string.trim(value)
	if trimmed == "" then
		return nil
	end
	local prefix = M.COOKIE_NAME .. "="
	if trimmed:sub(1, #prefix) == prefix then
		trimmed = trimmed:sub(#prefix + 1)
	end
	if trimmed == "" or trimmed:find("[%s;]") then
		return nil
	end
	return trimmed
end

function M.cookieValue(session)
	if type(session) ~= "table" then
		return nil
	end
	return stripPrefix(session.cookie)
end

function M.cookieHeader(session)
	local value = M.cookieValue(session)
	if value == nil then
		return nil
	end
	return M.COOKIE_NAME .. "=" .. value
end

function M.load()
	local data = cache.load(M.FILE, M.SCHEMA)
	if type(data) ~= "table" then
		return nil
	end
	local cookie = stripPrefix(data.cookie)
	if cookie == nil then
		return nil
	end
				-- A credential is only meaningful for the origin that issued it. Refuse a
		-- session with no usable server instead of guessing one later, and store
		-- the value in the one shape the request layer accepts. A blank server is
		-- refused here; only user settings may fall back to the hosted default.
	local server = http.normalizeStoredServer(data.server)
	if server == nil then
		noctalia.log("newsblur: session has no usable server, discarded")
		return nil
	end
	return {
	schema = M.SCHEMA,
	server = server,
		username = data.username,
		cookie = cookie,
		userId = data.userId,
		savedAt = data.savedAt,
	}
end

function M.save(session)
	local cookie = M.cookieValue(session)
	if cookie == nil then
		return false
	end
	local server = http.normalizeStoredServer(type(session) == "table" and session.server or nil)
	if server == nil then
		return false
	end
	return cache.save(M.FILE, {
	schema = M.SCHEMA,
	server = server,
		username = session.username,
		cookie = cookie,
		userId = session.userId,
		savedAt = os.time(),
	})
end

function M.remove()
	cache.remove(M.FILE)
end

return M
