--!nonstrict
--!nolint FunctionUnused
-- auth.luau
-- Dedicated sign-in panel. A stray click must not discard a password, so this
-- panel does not dismiss on outside clicks; Escape still closes it (the host).
local clientLib = require("./lib/client.luau")
local signin = require("./lib/ui/signin.luau")

noctalia.setUpdateInterval(500)

local open = false
local meta = {}
local mode = "password"
local username = ""
local password = ""
local cookie = ""
local errorText = nil
local busy = false
local dirty = false

local render

-- Panels repaint only from callbacks and update(); ticks are opt-in, so draw
-- busy and error states right away instead of waiting for a tick.
local function requestRender()
	dirty = true
	if open then
		render()
	end
end

local function errorFor(code)
	if code == "credentials" then
		return noctalia.tr("error.unauthorized")
	elseif code == "no_curl" then
		return noctalia.tr("auth.curl_missing")
	elseif code == "missing_fields" then
		return noctalia.tr("auth.missing_fields")
	elseif code == "bad_server" then
		return noctalia.tr("error.server_config")
	elseif code == "server_changed" then
		return noctalia.tr("auth.server_changed")
	elseif code == "network" then
		return noctalia.tr("error.network")
	elseif code == "rate_limit" then
		return noctalia.tr("error.rate_limit")
	end
	return noctalia.tr("error.unexpected")
end

local function openQuick()
	if noctalia.state.get("nb.open.quick") ~= true then
		noctalia.togglePanel("snowballons/newsblur:quick")
	end
end

local client = clientLib.new("auth", function(msg, op)
	busy = false
	if msg.ok ~= true then
		errorText = errorFor(msg.error)
		requestRender()
		return
	end
	if op == "auth.password" or op == "auth.cookie" then
		password = ""
		cookie = ""
		errorText = nil
		panel.close()
		openQuick()
	elseif op == "auth.logout" then
		errorText = nil
	end
	requestRender()
end)

local function submit()
	if busy then
		return
	end
	if mode == "password" then
		if noctalia.commandExists("curl") == false then
			errorText = noctalia.tr("auth.curl_missing")
			requestRender()
			return
		end
		if noctalia.string.trim(username) == "" or password == "" then
			errorText = noctalia.tr("auth.missing_fields")
			requestRender()
			return
		end
		errorText = nil
		busy = true
		client.send("auth.password", { username = noctalia.string.trim(username), password = password })
		password = ""
	else
		if noctalia.string.trim(cookie) == "" then
			errorText = noctalia.tr("auth.missing_fields")
			requestRender()
			return
		end
		errorText = nil
		busy = true
		client.send("auth.cookie", { cookie = noctalia.string.trim(cookie) })
	end
	requestRender()
end

render = function()
	if not open then
		return
	end
	dirty = false
	local signedInName = meta.auth == "signed_in" and meta.username or nil
	panel.render(ui.column({ gap = 8, padding = 12, flexGrow = 1 }, {
		signin.render({
			mode = mode,
			username = username,
			password = password,
			cookie = cookie,
			error = errorText,
			busy = busy,
			curlAvailable = noctalia.commandExists("curl"),
			signedInAs = signedInName,
			onMode = function(next)
				mode = next
				errorText = nil
				requestRender()
			end,
			onUsername = function(text)
				username = text or ""
			end,
			onPassword = function(text)
				password = text or ""
			end,
			onCookie = function(text)
				cookie = text or ""
			end,
			onSubmit = submit,
			onSignOut = function()
				if busy then
					return
				end
				busy = true
				client.send("auth.logout", {})
				requestRender()
			end,
		}),
	}))
end

noctalia.state.watch("nb.meta", function(value)
	if type(value) == "table" then
		meta = value
		requestRender()
	end
end)

function onOpen(_context)
	open = true
	busy = false
	errorText = nil
	password = ""
	cookie = ""
	local current = noctalia.state.get("nb.meta")
	if type(current) == "table" then
		meta = current
	end
	mode = noctalia.commandExists("curl") and "password" or "cookie"
	-- The watchdog in update() needs ticks; panels only tick after opting in.
	panel.setWantsSecondTicks(true)
	render()
end

function onClose()
	open = false
	password = ""
	cookie = ""
	busy = false
	client.abandon()
end

function update()
	if not open then
		return
	end
	if client.tick() then
		busy = false
		errorText = noctalia.tr("error.unexpected")
		requestRender()
	end
	if dirty then
		render()
	end
end
