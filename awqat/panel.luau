--!nonstrict
-- Panel: today's times with a live countdown, the Hijri date, the location, and
-- the calculation method AlAdhan applied.

local common = require("./lib/common.luau")
local view = require("./lib/view.luau")

local data = noctalia.state.get(common.STATE_KEY)
local isOpen = false

local function header()
	return ui.row({ key = "header", align = "center", justify = "space_between", height = 32 }, {
		ui.row({ align = "center", gap = 8 }, {
			ui.glyph({ name = "building-mosque", size = 18, color = "primary" }),
			ui.label({ text = noctalia.tr("panel.title"), fontSize = 15, fontWeight = "bold", color = "on_surface" }),
		}),
		ui.row({ align = "center", gap = 2 }, {
			ui.button({
				key = "refresh",
				glyph = "refresh",
				variant = "ghost",
				controlSize = "sm",
				tooltip = noctalia.tr("panel.refresh"),
				onClick = "onRefresh",
			}),
			ui.button({
				key = "settings",
				glyph = "settings",
				variant = "ghost",
				controlSize = "sm",
				tooltip = noctalia.tr("panel.settings"),
				onClick = "onSettings",
			}),
			ui.button({ key = "close", glyph = "x", variant = "ghost", controlSize = "sm", onClick = "onClosePanel" }),
		}),
	})
end

local function details(day)
	local lines = {}
	local dateParts = {}
	local hijri = common.hijriLabel(day)
	if hijri ~= "" then
		table.insert(dateParts, hijri)
	end
	table.insert(dateParts, day.date)
	table.insert(
		lines,
		view.line(22, {
			text = table.concat(dateParts, " · "),
			fontSize = 12,
			color = "on_surface_variant",
			textAlign = "center",
		})
	)
	if type(data.location) == "string" and data.location ~= "" then
		table.insert(
			lines,
			view.line(22, {
				text = data.location,
				fontSize = 12,
				color = "on_surface_variant",
				textAlign = "center",
			})
		)
	end
	return ui.column({ key = "details", align = "center" }, lines)
end

local function render()
	if not isOpen then
		return
	end
	local children = { header() }
	local day = common.today(data)
	if day then
		table.insert(children, details(day))
	end
	table.insert(children, ui.separator({ spacing = 2, color = "on_surface_variant/0.2" }))
	table.insert(children, view.hero(data, true, 30))
	if day then
		table.insert(children, view.timesList(data, day, false))
	end
	if data and data.method ~= nil then
		table.insert(
			children,
			view.line(20, {
				key = "method",
				text = noctalia.tr("panel.method", { method = common.methodLabel(data.method) }),
				fontSize = 11,
				color = "on_surface_variant",
				textAlign = "center",
			})
		)
	end
	panel.render(ui.column({ flexGrow = 1, gap = 8 }, children))
end

noctalia.state.watch(common.STATE_KEY, function(value)
	data = value
	render()
end)

function onOpen(_context)
	isOpen = true
	panel.setWantsSecondTicks(true)
	data = noctalia.state.get(common.STATE_KEY)
	render()
end

function onClose()
	isOpen = false
end

function update()
	render()
end

function onRefresh()
	noctalia.state.set("awqat.command", { action = "refresh", nonce = os.time() })
end

function onSettings()
	noctalia.openSettings()
end

function onClosePanel()
	panel.close()
end
