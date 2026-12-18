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
-- bridge.luau — service persistente del plugin umbriel-fz/zones
--
-- PERCHÉ ESISTE (workaround, vedi README.md):
-- una [[layer]] con visible=false non ha runtime finché non è mostrata, quindi
-- NON può ricevere eventi IPC (`noctalia msg plugin` raggiunge solo le istanze
-- vive) né pollare la mailbox. Il daemon non ha modo di chiamare
-- `noctalia.layer.show()` dall'esterno. Un [[service]] è invece sempre vivo:
-- riceve gli eventi, mostra/nasconde le layer e inoltra i payload alle layer
-- tramite il canale di stato del plugin (noctalia.state).
--
-- Canale eventi atteso (lato daemon):
--   noctalia msg plugin umbriel-fz/zones:bridge all <event> <payload-json>
-- con event ∈ {overlay.show, overlay.hide, layout.changed, editor.open,
-- editor.closed, cycle.state, error}.
-- Fallback: il service polla anche mailbox/evt-*.json (stesso formato
-- {"event":..., "payload":...}) nel caso il daemon non possa invocare CLI.

local Transport = require("./transport.luau")

-- ---------------------------------------------------------------------------
-- Stato del service
-- ---------------------------------------------------------------------------

local pendingLayout = nil -- { layoutName = string } in attesa del debounce
local lastLayoutEventMs = 0
local LAYOUT_DEBOUNCE_MS = 300

-- ---------------------------------------------------------------------------
-- Dispatch eventi
-- ---------------------------------------------------------------------------

local function decodePayload(payload)
	if payload == nil then
		return {}
	end
	if type(payload) == "table" then
		return payload
	end
	if type(payload) == "string" then
		local decoded = noctalia.json.decode(payload)
		if type(decoded) == "table" then
			return decoded
		end
	end
	return {}
end

local function handleEvent(event, payload)
	if event == "overlay.show" then
		-- payload: {output, layoutId, layoutName, mode, zones, spacing}
		-- Modalità interattiva (mode == "editor") → click_through=false;
		-- display → click_through=true (le finestre sotto restano usabili).
		local interactive = (payload.mode == "editor")
		noctalia.layer.configure("overlay", { clickThrough = interactive })
		noctalia.state.set("overlay.show", payload)
		noctalia.layer.show("overlay")
	elseif event == "overlay.hide" then
		noctalia.state.set("overlay.hide", payload or {})
		noctalia.layer.hide("overlay")
	elseif event == "layout.changed" then
		-- Debounce 300 ms: cambi rapidi → mostra solo l'ultimo (update() sotto).
		pendingLayout = payload
		lastLayoutEventMs = noctalia.nowMs()
	elseif event == "editor.open" then
		noctalia.state.set("editor.open", payload or {})
		noctalia.layer.show("editor")
	elseif event == "editor.closed" then
		noctalia.state.set("editor.closed", payload or {})
		noctalia.layer.hide("editor")
	elseif event == "cycle.state" then
		-- OSD opzionale con la zona corrente.
		local zoneId = tostring(payload.zoneId or payload.zoneIndex or "?")
		local count = payload.zoneCount
		local text = zoneId
		if count then
			text = zoneId .. "/" .. tostring(count)
		end
		noctalia.osd.show("target", text)
	elseif event == "error" then
		local code = tostring(payload.code or "?")
		local message = tostring(payload.message or payload.err or noctalia.tr("bridge.unknown_error"))
		noctalia.notifyError("Umbriel FancyZones", code .. ": " .. message)
	else
		noctalia.log("bridge: evento sconosciuto " .. tostring(event))
	end
end

function onIpc(event, payload)
	handleEvent(event, decodePayload(payload))
end

-- Fallback mailbox: il daemon può scrivere evt-<n>.json invece di invocare
-- `noctalia msg plugin`. Pollato nello stesso update() del debounce.
local function pollEventFiles()
	local dir = Transport.mailboxDir and Transport.mailboxDir() or nil
	if not dir then
		return
	end
	local entries = noctalia.listDir(dir)
	if not entries then
		return
	end
	for _, name in ipairs(entries) do
		local n = name:match("^evt%-(%d+)%.json$")
		if n then
			local path = dir .. "/" .. name
			local content = noctalia.readFile(path)
			noctalia.removeFile(path)
			if content then
				local decoded = noctalia.json.decode(content)
				if type(decoded) == "table" and decoded.event then
					handleEvent(decoded.event, decoded.payload)
				end
			end
		end
	end
end

-- ---------------------------------------------------------------------------
-- update(): debounce OSD cambio layout + polling eventi fallback
-- ---------------------------------------------------------------------------

function update()
	-- Debounce: mostra l'OSD solo quando sono passati >= 300 ms dall'ultimo
	-- evento layout.changed (cambi rapidi → solo l'ultimo nome).
	if pendingLayout then
		local now = noctalia.nowMs()
		if now - lastLayoutEventMs >= LAYOUT_DEBOUNCE_MS then
			local p = pendingLayout
			pendingLayout = nil
			local name = tostring(p.layoutName or p.layoutId or "?")
			-- Setting a livello plugin "osd_on_layout_change" (default true):
			-- se false, non mostrare l'OSD al cambio layout.
			local osdEnabled = noctalia.getConfig("osd_on_layout_change")
			if osdEnabled ~= false then
				noctalia.osd.show("layout-cards", name)
			end
			noctalia.log("bridge: OSD layout.changed → " .. name)
		end
	end
	pollEventFiles()
end

noctalia.setUpdateInterval(100)

-- ---------------------------------------------------------------------------
-- Clausola 3 PEFL: approvazione EULA all'avvio (persistenza 7 giorni)
-- ---------------------------------------------------------------------------
--
-- La Clausola 3 PEFL richiede che la licenza sia visibile e approvata
-- esplicitamente dall'utente a ogni avvio, oppure al massimo ogni 7 giorni se
-- esiste persistenza locale della data di approvazione.
--
-- Meccanismo (documentato: https://docs.noctalia.dev/noctalia/v5.8.0/plugins/
-- development/runtime-api/ §"Notification buttons", richiede plugin_api 56,
-- coperto dal 61 dichiarato in plugin.toml):
--   - all'avvio del service (top-level, eseguito una sola volta per runtime)
--     si legge il file di approvazione;
--   - se assente/scaduto (> 7 giorni) si mostra una notifica Noctalia con i
--     pulsanti "Accetto" / "Rifiuto" (onAction = "onEulaAction");
--   - "Accetto" scrive il file di approvazione in modo atomico (tmp + rename);
--   - "Rifiuto" non persiste nulla e segnala che l'uso non è consentito.
--
-- Persistenza: $XDG_STATE_HOME/umbriel-fancy-zones/eula-approval.json
-- (fallback $HOME/.local/state/umbriel-fancy-zones/eula-approval.json),
-- formato {"accepted_at": <unix-secs>, "version": "PEFL-1.0"} — stesso file
-- usato da scripts/accept-eula.sh e dalla logica Rust daemon/src/eula.rs.
--
-- NOTA: il prompt compare solo al PROSSIMO avvio naturale del plugin
-- (login/riavvio Noctalia): la copia installata in
-- ~/.local/share/noctalia/plugins/ è separata da questa repo, quindi le
-- modifiche qui non toccano la sessione in esecuzione.

local EULA_TTL_SECS = 7 * 24 * 60 * 60 -- 7 giorni (Clausola 3 PEFL)

local function eulaApprovalPath()
	local base = noctalia.getenv("XDG_STATE_HOME")
	if not base or base == "" then
		local home = noctalia.getenv("HOME")
		if not home or home == "" then
			return nil
		end
		base = home .. "/.local/state"
	end
	return base .. "/umbriel-fancy-zones/eula-approval.json"
end

--- Un'approvazione è valida se accettata al massimo 7 giorni fa.
local function eulaApproved(path)
	local content = noctalia.readFile(path)
	if not content then
		return false
	end
	local decoded = noctalia.json.decode(content)
	if type(decoded) ~= "table" then
		return false
	end
	local acceptedAt = tonumber(decoded.accepted_at)
	if not acceptedAt then
		return false
	end
	local age = os.time() - acceptedAt
	return age >= 0 and age < EULA_TTL_SECS
end

--- Handler dei pulsanti della notifica EULA (global: richiesto dalle
--- notification button di Noctalia, risolto per nome al click).
function onEulaAction(id, _context)
	local path = eulaApprovalPath()
	if not path then
		noctalia.notifyError("Umbriel FancyZones", "Impossibile salvare l'approvazione EULA: percorso di stato non risolvibile.")
		return
	end
	if id == "accept" then
		local dir = path:match("^(.*)/[^/]+$")
		if dir then
			noctalia.mkdirAll(dir)
		end
		-- Scrittura atomica: tmp + rename (mai overwrite in-place).
		local tmpPath = path .. ".tmp"
		local body = noctalia.json.encode({ accepted_at = os.time(), version = "PEFL-1.0" })
		local wrote = body and noctalia.writeFile(tmpPath, body)
		local renamed = wrote and noctalia.renameFile(tmpPath, path)
		if not renamed then
			if wrote then
				noctalia.removeFile(tmpPath)
			end
			noctalia.notifyError("Umbriel FancyZones", "Impossibile salvare l'approvazione EULA: scrittura del file di stato fallita.")
			return
		end
		noctalia.log("bridge: EULA PEFL accettata (valida 7 giorni)")
	elseif id == "decline" then
		noctalia.notifyError("Umbriel FancyZones", "Licenza PEFL non approvata: l'uso del software non è consentito senza approvazione esplicita (Clausola 3).")
	end
end

local function checkEulaApproval()
	local path = eulaApprovalPath()
	if not path then
		noctalia.log("bridge: EULA — percorso di stato non risolvibile, prompt non mostrato")
		return
	end
	if eulaApproved(path) then
		noctalia.log("bridge: EULA PEFL già approvata entro 7 giorni, nessun prompt")
		return
	end
	-- Clausola 3: la licenza deve essere visibile in primo piano e approvata
	-- esplicitamente. La notifica Noctalia con azioni è il meccanismo nativo
	-- disponibile per un prompt all'avvio di un plugin (vedi nota in testa).
	noctalia.notify(
		"Umbriel FancyZones — Licenza PEFL v1.0",
		"Questa licenza d'uso (Personal and Educational Free License) deve essere approvata esplicitamente. "
			.. "Uso personale/educativo gratuito; uso corporate/aziendale vietato senza autorizzazione scritta e corrispettivo "
			.. "(contatto: rubens@rainelli.it). L'approvazione è valida 7 giorni. Testo completo: file LICENSE.",
		{
			actions = {
				{ id = "accept", label = "Accetto" },
				{ id = "decline", label = "Rifiuto" },
			},
			onAction = "onEulaAction",
		}
	)
	noctalia.log("bridge: EULA PEFL non approvata/scaduta → prompt mostrato")
end

checkEulaApproval()

-- ---------------------------------------------------------------------------
-- Avvio: segnala al log che il bridge è vivo (utile per il debug end-to-end)
-- ---------------------------------------------------------------------------

noctalia.log("bridge: service attivo, in attesa di eventi dal daemon")
