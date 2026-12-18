--
-- Personal and Educational Free License (PEF License / PEFL)
-- Version 1.0 - 2026-05-26
-- Copyright (c) 2026 Rubens Rainelli
--
-- Contact Details:
--   Email: rubens@rainelli.it
--   GitHub: https://github.com/RubensRainelli/
--   Tel: (+39) 342 811 5882
--
-- Personal and educational free use permitted.
-- Corporate, business or enterprise use prohibited without written authorization and fee.
-- The full license can be found in the LICENSE file.
--
-- transport.luau — plugin → daemon transport for umbriel-fz/zones
--
-- IMPLEMENTED STRATEGY: file-based mailbox (Fallback B of docs/ipc-protocol.md §7).
--
-- WHY: Noctalia 5.8.0's Luau runtime exposes NO network/socket APIs.
-- Verified on 2026-12-17 against the official documentation
-- (https://docs.noctalia.dev/noctalia/v5.8.0/plugins/development/runtime-api/):
-- the only I/O capabilities are filesystem (readFile/writeFile/listDir/...),
-- subprocess (runAsync/runStream), HTTP (http/download) e noctalia.umbriel.action().
-- There are no UNIX socket nor TCP socket functions: both the primary
-- transport (UNIX socket) and Fallback A (TCP 127.0.0.1) are therefore
-- impossible from the plugin side. Only the file mailbox remains.
--
-- MAILBOX PROTOCOL (requires daemon support, Rust side):
--   Directory: $XDG_RUNTIME_DIR/umbriel-fz/mailbox/
--   (override: env UMBRIEL_FZ_MAILBOX; if XDG_RUNTIME_DIR is missing, /tmp/umbriel-fz/mailbox)
--
--   Plugin → daemon (request):
--     the plugin writes  mailbox/req-<id>.json  with  {"id":<id>,"cmd":...,...}
--     (atomic write: req-<id>.json.tmp + renameFile).
--   Daemon → plugin (response):
--     the daemon writes    mailbox/resp-<id>.json  with  {"id":<id>,"ok":{...}}
--     or                   {"id":<id>,"err":"...","code":"..."}
--     The plugin polls the directory (listDir) in its own update()
--     (~100 ms interval) and dispatches responses to pending callbacks.
--   Daemon → plugin (push events):
--     PRIMARY channel: `noctalia msg plugin umbriel-fz/zones:bridge all <event> <payload>`
--     handled by the "bridge" service entry (onIpc). The mailbox is NOT used for
--     events; the bridge can still poll mailbox/evt-*.json as a fallback
--     (see bridge.luau).
--
-- KNOWN LIMITS (also documented in README.md):
--   * Latency: ~100 ms polling (acceptable for user actions, not for animations).
--   * A hidden layer has no runtime: it cannot poll. The overlay in interactive
--     mode writes the snap request and hides immediately (fire-and-forget):
--     the response is not needed because the daemon performs the snap anyway.
--   * No exactly-once: if the plugin dies between write and rename, the request
--     never arrives (the daemon does not see it). Accepted in favor of simplicity.

local M = {}

-- ---------------------------------------------------------------------------
-- Mailbox path
-- ---------------------------------------------------------------------------

function M.mailboxDir()
	local override = noctalia.getenv("UMBRIEL_FZ_MAILBOX")
	if override and override ~= "" then
		return override
	end
	local xdg = noctalia.getenv("XDG_RUNTIME_DIR")
	if not xdg or xdg == "" then
		xdg = "/tmp"
	end
	return xdg .. "/umbriel-fz/mailbox"
end

local function mailboxDir()
	return M.mailboxDir()
end

-- ---------------------------------------------------------------------------
-- Internal state (per-VM: each entry has its own module cache)
-- ---------------------------------------------------------------------------

local nextId = 0
local pending = {} -- id -> { cb = fn, sentMs = number }
local started = false

local TIMEOUT_MS = 2000 -- aligned with noctalia.umbriel.action() timeout

-- ---------------------------------------------------------------------------
-- API
-- ---------------------------------------------------------------------------

--- Sends a request to the daemon.
--- @param cmd string e.g. "snap", "editor.save", "overlay.hide"
--- @param payload table|nil extra fields merged into the JSON message
--- @param cb function|nil fn(resp) where resp = { ok = table } or { err = string, code = string }
--- @return boolean true if the request was queued and written
function M.request(cmd, payload, cb)
	nextId = nextId + 1
	local id = nextId

	local msg = { id = id, cmd = cmd }
	if payload then
		for k, v in pairs(payload) do
			msg[k] = v
		end
	end

	local encoded = noctalia.json.encode(msg)
	if not encoded then
		noctalia.log("transport: json.encode fallito per cmd=" .. tostring(cmd))
		return false
	end

	local dir = mailboxDir()
	local ok = noctalia.mkdirAll(dir)
	if not ok then
		noctalia.log("transport: mkdirAll fallito per " .. dir)
		return false
	end

	-- Atomic write: tmp + rename (never overwrite in-place).
	local tmpPath = dir .. "/req-" .. id .. ".json.tmp"
	local finalPath = dir .. "/req-" .. id .. ".json"
	local wrote = noctalia.writeFile(tmpPath, encoded)
	if not wrote then
		noctalia.log("transport: writeFile fallito per " .. tmpPath)
		return false
	end
	local renamed = noctalia.renameFile(tmpPath, finalPath)
	if not renamed then
		noctalia.removeFile(tmpPath)
		noctalia.log("transport: renameFile fallito per " .. tmpPath)
		return false
	end

	if cb then
		pending[id] = { cb = cb, sentMs = noctalia.nowMs() }
	end

	noctalia.log("transport: richiesta #" .. id .. " cmd=" .. cmd .. " scritta in " .. finalPath)
	return true
end

--- To be called in your own update(): dispatches arrived responses and
--- expires pending requests past the timeout.
function M.poll()
	local dir = mailboxDir()
	local entries = noctalia.listDir(dir)
	if entries then
		for _, name in ipairs(entries) do
			local zid = name:match("^resp%-(%d+)%.json$")
			if zid then
				local id = tonumber(zid)
				local path = dir .. "/" .. name
				local content = noctalia.readFile(path)
				-- Always remove the file, even if unreadable/corrupt.
				noctalia.removeFile(path)
				local entry = pending[id]
				if content then
					local decoded = noctalia.json.decode(content)
					if entry then
						pending[id] = nil
						if type(decoded) == "table" then
							entry.cb(decoded)
						else
							entry.cb({ err = noctalia.tr("transport.invalid_response"), code = "internal" })
						end
					end
					-- If there is no pending callback (e.g. layer already destroyed),
					-- the response is discarded: the daemon performed the action anyway.
				end
			end
		end
	end

	-- Timeout for requests without a response.
	local now = noctalia.nowMs()
	for id, entry in pairs(pending) do
		if now - entry.sentMs > TIMEOUT_MS then
			pending[id] = nil
			entry.cb({ err = noctalia.tr("transport.timeout"), code = "socket-unavailable" })
		end
	end
end

--- Enables polling: sets the update() interval of the calling entry.
--- To be called once at the top level of every entry using the transport.
function M.start(intervalMs)
	if started then
		return
	end
	started = true
	noctalia.setUpdateInterval(intervalMs or 100)
end

--- Hook to be called inside the entry's update().
function M.onUpdate()
	M.poll()
end

return M
