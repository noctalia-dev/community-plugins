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
-- bridge.luau — persistent service of the umbriel-fz/zones plugin
--
-- WHY IT EXISTS (workaround, see README.md):
-- a [[layer]] with visible=false has no runtime until shown, so it
-- CANNOT receive IPC events (`noctalia msg plugin` only reaches live
-- instances) nor poll the mailbox. The daemon has no way to call
-- `noctalia.layer.show()` from the outside. A [[service]] is instead always alive:
-- it receives events, shows/hides layers and forwards payloads to layers
-- through the plugin state channel (noctalia.state).
--
-- Expected event channel (daemon side):
--   noctalia msg plugin umbriel-fz/zones:bridge all <event> <payload-json>
-- with event ∈ {overlay.show, overlay.hide, layout.changed, editor.open,
-- editor.closed, cycle.state, error}.
-- Fallback: the service also polls mailbox/evt-*.json (same format
-- {"event":..., "payload":...}) in case the daemon cannot invoke the CLI.

local Transport = require("./transport.luau")

-- ---------------------------------------------------------------------------
-- Service state
-- ---------------------------------------------------------------------------

local pendingLayout = nil -- { layoutName = string } waiting for the debounce
local lastLayoutEventMs = 0
local LAYOUT_DEBOUNCE_MS = 300

-- ---------------------------------------------------------------------------
-- Event dispatch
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
		-- Interactive mode (mode == "editor") → click_through=false;
		-- display → click_through=true (windows underneath stay usable).
		local interactive = (payload.mode == "editor")
		noctalia.layer.configure("overlay", { clickThrough = interactive })
		noctalia.state.set("overlay.show", payload)
		noctalia.layer.show("overlay")
	elseif event == "overlay.hide" then
		noctalia.state.set("overlay.hide", payload or {})
		noctalia.layer.hide("overlay")
	elseif event == "layout.changed" then
		-- 300 ms debounce: rapid changes → show only the last one (update() below).
		pendingLayout = payload
		lastLayoutEventMs = noctalia.nowMs()
	elseif event == "editor.open" then
		noctalia.state.set("editor.open", payload or {})
		noctalia.layer.show("editor")
	elseif event == "editor.closed" then
		noctalia.state.set("editor.closed", payload or {})
		noctalia.layer.hide("editor")
	elseif event == "cycle.state" then
		-- Optional OSD with the current zone.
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

-- Mailbox fallback: the daemon can write evt-<n>.json instead of invoking
-- `noctalia msg plugin`. Polled in the same update() as the debounce.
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
-- update(): layout-change OSD debounce + fallback event polling
-- ---------------------------------------------------------------------------

function update()
	-- Debounce: show the OSD only when >= 300 ms have passed since the last
	-- layout.changed event (rapid changes → only the last name).
	if pendingLayout then
		local now = noctalia.nowMs()
		if now - lastLayoutEventMs >= LAYOUT_DEBOUNCE_MS then
			local p = pendingLayout
			pendingLayout = nil
			local name = tostring(p.layoutName or p.layoutId or "?")
			-- Plugin-level setting "osd_on_layout_change" (default true):
			-- if false, do not show the OSD on layout change.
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
-- PEFL Clause 3: EULA approval at startup (7-day persistence)
-- ---------------------------------------------------------------------------
--
-- PEFL Clause 3 requires the license to be visible and explicitly approved
-- by the user at every startup, or at most every 7 days if the approval date
-- is persisted locally.
--
-- Mechanism (documented: https://docs.noctalia.dev/noctalia/v5.8.0/plugins/
-- development/runtime-api/ §"Notification buttons", requires plugin_api 56,
-- covered by the 61 declared in plugin.toml):
--   - at service startup (top-level, executed once per runtime)
--     the approval file is read;
--   - if missing/expired (> 7 days) a Noctalia notification is shown with the
--     "Accetto" / "Rifiuto" buttons (onAction = "onEulaAction");
--   - "Accetto" writes the approval file atomically (tmp + rename);
--   - "Rifiuto" persists nothing and reports that use is not allowed.
--
-- Persistence: $XDG_STATE_HOME/umbriel-fancy-zones/eula-approval.json
-- (fallback $HOME/.local/state/umbriel-fancy-zones/eula-approval.json),
-- format {"accepted_at": <unix-secs>, "version": "PEFL-1.0"} — same file
-- used by scripts/accept-eula.sh and the Rust daemon logic in daemon/src/eula.rs.
--
-- NOTE: the prompt appears only at the NEXT natural plugin startup
-- (login/Noctalia restart): the copy installed in
-- ~/.local/share/noctalia/plugins/ is separate from this repo, so changes
-- here do not touch the running session.

local EULA_TTL_SECS = 7 * 24 * 60 * 60 -- 7 days (PEFL Clause 3)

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

--- An approval is valid if accepted at most 7 days ago.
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

--- Handler for the EULA notification buttons (global: required by Noctalia's
--- notification buttons, resolved by name at click time).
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
		-- Atomic write: tmp + rename (never overwrite in-place).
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
	-- Clause 3: the license must be visible in the foreground and explicitly
	-- approved. The Noctalia notification with actions is the native mechanism
	-- available for a prompt at plugin startup (see note in the header).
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
-- Startup: log that the bridge is alive (useful for end-to-end debugging)
-- ---------------------------------------------------------------------------

noctalia.log("bridge: service attivo, in attesa di eventi dal daemon")
