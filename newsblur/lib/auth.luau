--!nonstrict
-- lib/auth.luau
-- Sign-in modes and the only place the password exists. The password is written
-- to an owner-only form file (never argv), passed to curl, and deleted on every
-- path. The session cookie is the only credential that survives.
local http = require("./http.luau")
local cache = require("./cache.luau")
local sessionLib = require("./session.luau")

local M = {}

M.UA = http.UA
M.DEFAULT_SERVER = http.DEFAULT_SERVER

-- The server rules live in lib/http.luau, the layer that sends the request, so
-- the auth, session and request layers cannot drift apart.
M.normalizeServer = http.normalizeServer
M.isHttps = http.isHttpsUrl

function M.curlAvailable()
	return noctalia.commandExists("curl")
end

function M.cookieHeader(cookieValue)
	if type(cookieValue) ~= "string" or cookieValue == "" then
		return nil
	end
	return sessionLib.COOKIE_NAME .. "=" .. cookieValue
end

local function removeQuietly(path)
	if path ~= nil and noctalia.fileExists(path) then
		noctalia.removeFile(path)
	end
end

local function parseCookieJar(text)
	if type(text) ~= "string" then
		return nil
	end
	for line in text:gmatch("[^\n]+") do
		local clean = line:gsub("\r$", "")
		if clean:sub(1, 10) == "#HttpOnly_" then
			clean = clean:sub(11)
		end
		if clean:sub(1, 1) ~= "#" then
			local fields = {}
			local index = 1
			while true do
				local value, nextIndex = clean:match("([^\t]*)\t()", index)
				if value == nil then
					fields[#fields + 1] = clean:sub(index)
					break
				end
				fields[#fields + 1] = value
				index = nextIndex
			end
			if fields[6] == sessionLib.COOKIE_NAME and type(fields[7]) == "string" and fields[7] ~= "" then
				return fields[7]
			end
		end
	end
	return nil
end

-- Password sign-in through curl. cb(ok, result) where result is a session
-- shaped table on success, or { error = kind, message = text } on failure.
function M.loginPassword(server, username, password, cb)
	if not M.isHttps(server) then
		cb(false, { error = "bad_server" })
		return
	end
	if not M.curlAvailable() then
		cb(false, { error = "no_curl" })
		return
	end
	if type(username) ~= "string" or username == "" or type(password) ~= "string" or password == "" then
		cb(false, { error = "missing_fields" })
		return
	end

	cache.ensurePrivateDirs()
	local bodyPath = cache.tmpFile("login")
	local jarPath = cache.tmpFile("jar")
	local responsePath = cache.tmpFile("resp")
	if bodyPath == nil or jarPath == nil or responsePath == nil then
		cb(false, { error = "local" })
		return
	end

	local body = "username=" .. noctalia.string.urlEncode(username)
		.. "&password=" .. noctalia.string.urlEncode(password)
	if not noctalia.writeFile(bodyPath, body) then
		removeQuietly(bodyPath)
		cb(false, { error = "local" })
		return
	end
	if noctalia.commandExists("chmod") then
		pcall(noctalia.runAsync, { "chmod", "600", bodyPath })
	end

	local argv = {
		"curl",
		"-sS",
		"--max-time",
		"30",
		"--connect-timeout",
		"10",
		"-A",
		M.UA,
		"-H",
		"Content-Type: application/x-www-form-urlencoded",
		"-H",
		"Accept: application/json",
		"-c",
		jarPath,
		"-o",
		responsePath,
		"-w",
		"%{http_code}",
		"--data-binary",
		"@" .. bodyPath,
		server .. "/api/login",
	}

	local finished = false
	local function finish(ok, result)
		if finished then
			return
		end
		finished = true
		removeQuietly(bodyPath)
		removeQuietly(jarPath)
		removeQuietly(responsePath)
		cb(ok, result)
	end

	local function onDone(result)
		local status = tonumber(result and result.stdout) or 0
		if result == nil or result.exitCode ~= 0 then
			finish(false, { error = status == 0 and "network" or "curl" })
			return
		end
		local raw = noctalia.readFile(responsePath)
		local decodedOk, data = pcall(noctalia.json.decode, type(raw) == "string" and raw or "")
		if not decodedOk or type(data) ~= "table" then
			finish(false, { error = "unexpected" })
			return
		end
		if tonumber(data.code) ~= 1 then
			local message = nil
			if type(data.errors) == "table" and type(data.errors.__all__) == "table" then
				message = data.errors.__all__[1]
			elseif type(data.errors) == "table" and type(data.errors.__all__) == "string" then
				message = data.errors.__all__
			elseif type(data.message) == "string" then
				message = data.message
			end
			finish(false, { error = "credentials", message = message })
			return
		end
		local jarText = noctalia.readFile(jarPath)
		local cookie = parseCookieJar(jarText)
		if cookie == nil then
			finish(false, { error = "no_cookie" })
			return
		end
		finish(true, {
			schema = sessionLib.SCHEMA,
			server = server,
			username = data.username or username,
			cookie = cookie,
			userId = data.user_id,
			savedAt = os.time(),
		})
	end

	-- A refused or throwing dispatch never runs onDone. Clean up here so the
	-- body file cannot outlive the attempt.
	local invoked, dispatched = pcall(noctalia.runAsync, argv, onDone, 40000)
	if not invoked or dispatched == false then
		finish(false, { error = "curl" })
	end
end

-- Validate a cookie against /reader/feeds. Success requires authenticated data
-- and a real feed map; a 200 with the anonymous dummy user is a failure.
function M.validateCookie(server, cookie, cb)
	if not M.isHttps(server) then
		cb(false, { kind = http.KIND.server, status = 0, config = true })
		return
	end
	local finished = false
	local function finish(valid, result)
		if finished then
			return
		end
		finished = true
		cb(valid, result)
	end
	local accepted = noctalia.http({
		url = server .. "/reader/feeds?flat=false&include_favicons=false",
		method = "GET",
		headers = http.headers(M.cookieHeader(cookie)),
		follow_redirects = false,
		allow_insecure_tls = false,
	}, function(response)
		local result = http.classify(response, true)
		if result.kind ~= http.KIND.ok then
			finish(false, result)
			return
		end
		if type(result.data) ~= "table" or type(result.data.feeds) ~= "table" then
			finish(false, { kind = http.KIND.parse })
			return
		end
		finish(true, result)
	end)
	if not accepted then
		finish(false, { kind = http.KIND.network, status = 0 })
	end
end

function M.logout(server, cookie, cb)
	if not M.isHttps(server) then
		if cb ~= nil then
			cb()
		end
		return
	end
	local finished = false
	local function finish()
		if finished then
			return
		end
		finished = true
		if cb ~= nil then
			cb()
		end
	end
	local accepted = noctalia.http({
		url = server .. "/api/logout",
		method = "POST",
		headers = http.headers(M.cookieHeader(cookie), { "Content-Type: application/x-www-form-urlencoded" }),
		body = "",
		follow_redirects = false,
		allow_insecure_tls = false,
	}, finish)
	if not accepted then
		finish()
	end
end

return M
