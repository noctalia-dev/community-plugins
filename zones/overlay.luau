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
-- overlay.luau — overlay delle zone (entry [[layer]] "overlay")
--
-- Flusso:
--   daemon → `noctalia msg plugin umbriel-fz/zones:bridge all overlay.show <json>`
--   bridge → noctalia.state.set("overlay.show", payload) + noctalia.layer.show("overlay")
--   questa entry → legge lo stato (all'avvio del runtime, perché una layer
--   nascosta non esiste) e disegna le zone con layer.render(ui.*).
--
-- Disegno delle zone: il sistema ui.* è flexbox (non ha posizionamento
-- assoluto), quindi ogni zona è un ui.column con width/height espliciti e
-- translateX/translateY (plugin_api 52) che compensa la posizione di flow:
-- in una colonna i figli si impilano verticalmente, quindi per la zona i
-- impostiamo translateY = z.y - (somma delle altezze precedenti). Il
-- hit-testing segue la posizione dipinta (documentato), quindi i click
-- funzionano anche in modalità interattiva.
--
-- Theming live: noctalia.getColor(role) è riletto a ogni render (ogni show e
-- ogni tick di 2 s), così il cambio tema shell si riflette senza riavvio.
--
-- Modalità:
--   display   → il bridge configura click_through=true; le finestre sotto
--               restano usabili; questa entry non riceve click.
--   editor    → click_through=false; il click su una zona invia
--               {"cmd":"snap","zone":"<id>"} al daemon (mailbox, fire-and-forget)
--               e poi nasconde l'overlay. Gli errori del daemon arrivano come
--               evento `error` → notifyError nel bridge.

local Transport = require("./transport.luau")

-- ---------------------------------------------------------------------------
-- Stato locale (il runtime di una layer nasce con lo show e muore con l'hide:
-- lo stato vive nel canale noctalia.state, gestito dal bridge)
-- ---------------------------------------------------------------------------

local zones = nil
local mode = "display"
local layoutName = ""

-- ---------------------------------------------------------------------------
-- Helper colore
-- ---------------------------------------------------------------------------

-- Converte "#RRGGBB" in "#RRGGBBAA" con alpha 0..1.
local function hexAlpha(hex, alpha)
	if type(hex) ~= "string" or #hex < 7 then
		return "#000000"
	end
	local a = math.clamp(math.floor((alpha or 0) * 255 + 0.5), 0, 255)
	return hex .. string.format("%02x", a)
end

-- ---------------------------------------------------------------------------
-- Render
-- ---------------------------------------------------------------------------

local function render()
	if not zones or #zones == 0 then
		layer.render(ui.column({ align = "start" }, {}))
		return
	end

	-- Theming live: palette riletta a ogni render.
	local primary = noctalia.getColor("primary") or "#4f9dde"
	local fill = hexAlpha(primary, 0.25)

	local children = {}
	local flowY = 0
	for i, z in ipairs(zones) do
		local zx = tonumber(z.x) or 0
		local zy = tonumber(z.y) or 0
		local zw = tonumber(z.w) or 0
		local zh = tonumber(z.h) or 0
		if zw > 0 and zh > 0 then
			local zoneId = tostring(z.id or i)
			local box = ui.column({
				key = "zone-" .. zoneId,
				width = zw,
				height = zh,
				translateX = zx,
				translateY = zy - flowY,
				fill = fill,
				border = primary,
				borderWidth = 2,
				align = "center",
				justify = "center",
				onClick = function()
					-- In modalità display click_through=true: questo handler
					-- non viene mai chiamato. In modalità editor snap + hide.
					if mode == "editor" then
						Transport.request("snap", { zone = zoneId })
						-- Notifica il daemon (ipc-protocol.md §5: overlay.hide
						-- dopo snap da click); il hide locale è immediato, la
						-- richiesta tiene allineato lo stato del daemon.
						Transport.request("overlay.hide", {})
						noctalia.layer.hide("overlay")
					end
				end,
			}, {
				ui.label({
					text = tostring(z.name or z.id or ""),
					color = "on_surface",
					fontSize = 16,
					fontWeight = "bold",
				}),
			})
			table.insert(children, box)
		end
		flowY = flowY + zh
	end

	layer.render(ui.column({ align = "start" }, children))
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

-- Il runtime nasce con lo show: legge subito l'ultimo payload disponibile.
do
	local initial = noctalia.state.get("overlay.show")
	if type(initial) == "table" then
		zones = initial.zones
		mode = initial.mode or "display"
		layoutName = initial.layoutName or ""
		render()
	end
end

noctalia.state.watch("overlay.show", function(payload)
	if type(payload) ~= "table" then
		return
	end
	zones = payload.zones
	mode = payload.mode or "display"
	layoutName = payload.layoutName or ""
	render()
end)

-- Tick lento: rilegge la palette (theming live) e ridisegna.
function update()
	if zones then
		render()
	end
end
noctalia.setUpdateInterval(2000)

noctalia.log("overlay: entry caricata (lazy, in attesa di overlay.show)")
