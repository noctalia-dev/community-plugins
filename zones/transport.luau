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
-- transport.luau — trasporto plugin → daemon per umbriel-fz/zones
--
-- STRATEGIA IMPLEMENTATA: mailbox su file (Fallback B di docs/ipc-protocol.md §7).
--
-- PERCHÉ: il runtime Luau di Noctalia 5.8.0 NON espone alcuna API di rete/socket.
-- Verificato il 2026-12-17 sulla documentazione ufficiale
-- (https://docs.noctalia.dev/noctalia/v5.8.0/plugins/development/runtime-api/):
-- le uniche capacità di I/O sono filesystem (readFile/writeFile/listDir/...),
-- subprocess (runAsync/runStream), HTTP (http/download) e noctalia.umbriel.action().
-- Non esistono funzioni per socket UNIX né per socket TCP: sia il transport
-- primario (UNIX socket) sia il Fallback A (TCP 127.0.0.1) sono quindi
-- impossibili dal lato plugin. Resta solo la mailbox su file.
--
-- PROTOCOLLO MAILBOX (richiede il supporto del daemon, lato Rust):
--   Directory: $XDG_RUNTIME_DIR/umbriel-fz/mailbox/
--   (override: env UMBRIEL_FZ_MAILBOX; se XDG_RUNTIME_DIR manca, /tmp/umbriel-fz/mailbox)
--
--   Plugin → daemon (richiesta):
--     il plugin scrive  mailbox/req-<id>.json  con  {"id":<id>,"cmd":...,...}
--     (scrittura atomica: req-<id>.json.tmp + renameFile).
--   Daemon → plugin (risposta):
--     il daemon scrive    mailbox/resp-<id>.json  con  {"id":<id>,"ok":{...}}
--     oppure              {"id":<id>,"err":"...","code":"..."}
--     Il plugin fa polling della directory (listDir) nel proprio update()
--     (intervallo ~100 ms) e smista le risposte alle callback pending.
--   Daemon → plugin (eventi push):
--     canale PRIMARIO: `noctalia msg plugin umbriel-fz/zones:bridge all <event> <payload>`
--     gestito dall'entry service "bridge" (onIpc). La mailbox NON è usata per gli
--     eventi; il bridge può comunque pollare mailbox/evt-*.json come fallback
--     (vedi bridge.luau).
--
-- LIMITI NOTI (documentati anche in README.md):
--   * Latenza: polling ~100 ms (accettabile per azioni utente, non per animazioni).
--   * Una layer nascosta non ha runtime: non può pollare. L'overlay in modalità
--     interattiva scrive la richiesta snap e si nasconde subito (fire-and-forget):
--     la risposta non è necessaria perché il daemon esegue lo snap comunque.
--   * Nessun exactly-once: se il plugin muore tra write e rename, la richiesta
--     non arriva (il daemon non la vede). Rinunciato in favore della semplicità.

local M = {}

-- ---------------------------------------------------------------------------
-- Percorso mailbox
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
-- Stato interno (per-VM: ogni entry ha la propria cache di moduli)
-- ---------------------------------------------------------------------------

local nextId = 0
local pending = {} -- id -> { cb = fn, sentMs = number }
local started = false

local TIMEOUT_MS = 2000 -- allineato al timeout di noctalia.umbriel.action()

-- ---------------------------------------------------------------------------
-- API
-- ---------------------------------------------------------------------------

--- Invia una richiesta al daemon.
--- @param cmd string es. "snap", "editor.save", "overlay.hide"
--- @param payload table|nil campi aggiuntivi fusi nel messaggio JSON
--- @param cb function|nil fn(resp) dove resp = { ok = table } oppure { err = string, code = string }
--- @return boolean true se la richiesta è stata accodata e scritta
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

	-- Scrittura atomica: tmp + rename (mai overwrite in-place).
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

--- Da chiamare nel proprio update(): smista le risposte arrivate e fa
--- scadere le richieste pending oltre il timeout.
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
				-- Rimuovi sempre il file, anche se illeggibile/corrotto.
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
					-- Se non c'è callback pending (es. layer già distrutta),
					-- la risposta è scartata: il daemon ha comunque eseguito l'azione.
				end
			end
		end
	end

	-- Timeout delle richieste senza risposta.
	local now = noctalia.nowMs()
	for id, entry in pairs(pending) do
		if now - entry.sentMs > TIMEOUT_MS then
			pending[id] = nil
			entry.cb({ err = noctalia.tr("transport.timeout"), code = "socket-unavailable" })
		end
	end
end

--- Attiva il polling: imposta l'intervallo di update() della entry chiamante.
--- Da chiamare una sola volta al top-level di ogni entry che usa il transport.
function M.start(intervalMs)
	if started then
		return
	end
	started = true
	noctalia.setUpdateInterval(intervalMs or 100)
end

--- Hook da chiamare dentro update() della entry.
function M.onUpdate()
	M.poll()
end

return M
