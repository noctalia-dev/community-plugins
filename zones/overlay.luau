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
-- overlay.luau — zones overlay (entry [[layer]] "overlay")
--
-- Flow:
--   daemon → `noctalia msg plugin umbriel-fz/zones:bridge all overlay.show <json>`
--   bridge → noctalia.state.set("overlay.show", payload) + noctalia.layer.show("overlay")
--   this entry → reads the state (at runtime startup, because a hidden
--   layer does not exist) and draws the zones with layer.render(ui.*).
--
-- Zone drawing: the ui.* system is flexbox (no absolute positioning), so
-- each zone is a ui.column with explicit width/height and
-- translateX/translateY (plugin_api 52) that compensate the flow position:
-- in a column children stack vertically, so for each zone we
-- set translateY = z.y - (sum of previous heights). Hit-testing
-- follows the painted position (documented), so clicks
-- work even in interactive mode.
--
-- Live theming: noctalia.getColor(role) is re-read on every render (each show and
-- each 2 s tick), so shell theme changes are reflected without a restart.
--
-- Modes:
--   display   → the bridge sets click_through=true; windows underneath
--               stay usable; this entry receives no clicks.
--   editor    → click_through=false; clicking a zone sends
--               {"cmd":"snap","zone":"<id>"} to the daemon (mailbox, fire-and-forget)
--               and then hides the overlay. Daemon errors arrive as
--               `error` event → notifyError in the bridge.

local Transport = require("./transport.luau")

-- ---------------------------------------------------------------------------
-- Local state (a layer's runtime is born with show and dies with hide:
-- state lives in the noctalia.state channel, managed by the bridge)
-- ---------------------------------------------------------------------------

local zones = nil
local mode = "display"
local layoutName = ""

-- ---------------------------------------------------------------------------
-- Color helper
-- ---------------------------------------------------------------------------

-- Converts "#RRGGBB" to "#RRGGBBAA" with alpha 0..1.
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

	-- Live theming: palette re-read on every render.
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
					-- In display mode click_through=true: this handler
					-- is never called. In editor mode: snap + hide.
					if mode == "editor" then
						Transport.request("snap", { zone = zoneId })
						-- Notify the daemon (ipc-protocol.md §5: overlay.hide
						-- after snap from click); the local hide is immediate, the
						-- request keeps the daemon state aligned.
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

-- The runtime is born with show: it immediately reads the last available payload.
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

-- Slow tick: re-reads the palette (live theming) and redraws.
function update()
	if zones then
		render()
	end
end
noctalia.setUpdateInterval(2000)

noctalia.log("overlay: entry caricata (lazy, in attesa di overlay.show)")
