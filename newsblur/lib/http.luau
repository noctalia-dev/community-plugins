--!nonstrict
-- lib/http.luau
-- The only place a request is assembled. Adds the session cookie, a real User
-- Agent and Accept header, refuses HTTP, never follows redirects (the cookie
-- must not travel to another host) and classifies every response.
local M = {}

M.UA = "noctalia-newsblur/0.2.0 (+https://github.com/snowballons/newsblur)"

M.DEFAULT_SERVER = "https://www.newsblur.com"

local function validateServer(raw)
	raw = raw:gsub("/+$", "")
	local scheme, rest = raw:match("^(%a[%w+.-]*)://(.+)$")
	if scheme == nil or scheme:lower() ~= "https" then
		return nil, "invalid_server"
	end
	if rest == "" or rest:sub(1, 1) == "/" then
		return nil, "invalid_server"
	end
	-- Only printable ASCII, and never a credential, query or fragment. The
	-- value is joined with API paths, so "https://u:p@h", "...?q=1" and
	-- "...#f" would build a request nobody intended.
	for index = 1, #rest do
		local byte = rest:byte(index)
		if byte < 0x21 or byte > 0x7e or byte == 0x3f or byte == 0x23 or byte == 0x40 then
			return nil, "invalid_server"
		end
	end
	return "https://" .. rest, nil
end

-- The one definition of a usable server for a user setting. Returns
-- (server, nil) for a valid value, (DEFAULT_SERVER, nil) when the setting is
-- blank, and (nil, "invalid_server") for anything else. Callers must not
-- replace the nil case with the default: that would send a self-hosted user's
-- credential to the hosted service.
function M.normalizeServer(value)
	local raw = noctalia.string.trim(type(value) == "string" and value or "")
	if raw == "" then
		return M.DEFAULT_SERVER, nil
	end
	return validateServer(raw)
end

-- A stored credential must name the origin that issued it. Unlike a user
-- setting, a missing or blank value is refused, never mapped to the default.
function M.normalizeStoredServer(value)
	if type(value) ~= "string" then
		return nil, "missing_server"
	end
	local raw = noctalia.string.trim(value)
	if raw == "" then
		return nil, "missing_server"
	end
	return validateServer(raw)
end

-- True only for a value already in the shape M.normalizeServer returns.
function M.isHttpsUrl(server)
	return type(server) == "string" and M.normalizeServer(server) == server
end

-- Kinds match the plan's error taxonomy.
M.KIND = {
	ok = "ok",
	auth = "auth",
	ua = "ua",
	rate_limit = "rate_limit",
	network = "network",
	server = "server",
	not_found = "not_found",
	api = "api",
	too_old = "too_old",
	paywall = "paywall",
	parse = "parse",
}

-- params is an array of { key, value } pairs so repeated keys stay possible
-- (story_hash is sent once per story).
function M.encode(params)
	if type(params) ~= "table" then
		return ""
	end
	local parts = {}
	for _, pair in ipairs(params) do
		if type(pair) == "table" and pair[1] ~= nil and pair[2] ~= nil then
			parts[#parts + 1] = noctalia.string.urlEncode(tostring(pair[1]))
				.. "="
				.. noctalia.string.urlEncode(tostring(pair[2]))
		end
	end
	return table.concat(parts, "&")
end

function M.url(server, path, query)
	local base = server or M.DEFAULT_SERVER
	local encoded = M.encode(query)
	if encoded == "" then
		return base .. path
	end
	return base .. path .. "?" .. encoded
end

function M.headers(cookie, extra)
	local headers = {
		"User-Agent: " .. M.UA,
		"Accept: application/json",
	}
	if type(cookie) == "string" and cookie ~= "" then
		headers[#headers + 1] = "Cookie: " .. cookie
	end
	if type(extra) == "table" then
		for _, header in ipairs(extra) do
			headers[#headers + 1] = header
		end
	end
	return headers
end

local function sanitizeMessage(message)
	if type(message) ~= "string" then
		return nil
	end
	local text = message:gsub("%s+", " ")
	text = noctalia.string.trim(text)
	if text == "" then
		return nil
	end
	if #text > 180 then
		text = text:sub(1, 177) .. "..."
	end
	return text
end

-- response: { ok, status, body }
function M.classify(response, protected)
	local status = tonumber(response and response.status) or 0
	local body = (response and response.body) or ""

	if status == 0 then
		return { kind = M.KIND.network, status = status }
	end
	if status == 401 then
		return { kind = M.KIND.auth, status = status }
	end
	if status == 403 then
		if body:lower():find("user agent banned", 1, true) then
			return { kind = M.KIND.ua, status = status, message = "User agent banned" }
		end
		return { kind = M.KIND.auth, status = status }
	end
	if status == 429 then
		return { kind = M.KIND.rate_limit, status = status }
	end
	if status == 404 then
		return { kind = M.KIND.not_found, status = status }
	end
	if status >= 500 then
		return { kind = M.KIND.server, status = status }
	end
	if status < 200 or status >= 300 then
		return { kind = M.KIND.server, status = status }
	end

	local ok, data = pcall(noctalia.json.decode, body)
	if not ok or type(data) ~= "table" then
		return { kind = M.KIND.parse, status = status }
	end

	-- A 200 with authenticated:false is a signed-out state, not empty data.
	if protected ~= false and data.authenticated == false then
		return { kind = M.KIND.auth, status = status, data = nil, silent = true }
	end

	if tonumber(data.code) == -1 then
		local message = sanitizeMessage(data.message)
		local kind = M.KIND.api
		if message ~= nil and message:lower():find("too old", 1, true) then
			kind = M.KIND.too_old
		end
		return { kind = kind, status = status, data = data, message = message }
	end

	return { kind = M.KIND.ok, status = status, data = data }
end

-- spec: { server, path, method, query, form, cookie, protected }
-- cb(result) runs once, with a classified result.
function M.send(spec, cb)
	-- Refuse anything but a plain HTTPS origin. This is the last guard before a
	-- credential-bearing request leaves the process.
	if not M.isHttpsUrl(spec.server) then
		cb({ kind = M.KIND.server, status = 0, config = true })
		return false
	end
	local method = spec.method or "GET"
	local headers = M.headers(spec.cookie)
	local body = nil
	if method == "POST" then
		body = M.encode(spec.form or spec.query or {})
		headers[#headers + 1] = "Content-Type: application/x-www-form-urlencoded"
	end
	local url = method == "POST" and M.url(spec.server, spec.path, nil)
		or M.url(spec.server, spec.path, spec.query)

	local accepted = noctalia.http({
		url = url,
		method = method,
		headers = headers,
		body = body,
		follow_redirects = false,
		allow_insecure_tls = false,
	}, function(response)
		local result = M.classify(response, spec.protected)
		cb(result)
	end)

	if not accepted then
		cb({ kind = M.KIND.network, status = 0 })
		return false
	end
	return true
end

return M
