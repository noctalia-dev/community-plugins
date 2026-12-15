--!nonstrict
-- panel.luau
-- Owns the popup shell (header, System/Keyboard tabs, refresh/close actions) and routes
-- panel lifecycle events to lib/system.luau or lib/keyboard.luau. Runs in Noctalia's
-- panel VM, separate from service.luau, and stays mounted while closed.

local system = require("./lib/system.luau")
local keyboard = require("./lib/keyboard.luau")

local activePage: "system" | "keyboard" = "system"
local isPanelOpen: boolean = false

local render: () -> ()

-- Only the System tab needs 1 Hz polling (for discrete GPU runtime_status).
local function syncTicks()
	panel.setWantsSecondTicks(isPanelOpen and activePage == "system")
end

-- Gate async re-renders by active tab so a slow sysfs callback from the other tab
-- cannot rebuild the UI while the user is dragging a slider or color picker.
local function renderIfSystem()
	if isPanelOpen and activePage == "system" then
		render()
	end
end

local function renderIfKeyboard()
	if isPanelOpen and activePage == "keyboard" then
		render()
	end
end

local function pageTab(key: string, glyph: string, label: string, selected: boolean, onSelect: () -> ()): UiNode
	return ui.row({
		key = key,
		width = 112,
		height = 34,
		gap = 7,
		align = "center",
		justify = "center",
		radius = 12,
		fill = if selected then "primary/0.14" else "surface_container/0.55",
		border = if selected then "primary/0.45" else "outline_variant/0.35",
		borderWidth = 1,
		onClick = onSelect,
	}, {
		ui.glyph({ name = glyph, size = 15, color = if selected then "primary" else "on_surface_variant" }),
		ui.label({
			text = label,
			fontSize = 13,
			fontWeight = if selected then "semibold" else "medium",
			color = if selected then "on_surface" else "on_surface_variant",
		}),
	})
end

render = function()
	if not isPanelOpen then
		return
	end

	local header = ui.row({ align = "center", justify = "space_between" }, {
		ui.column({ gap = 2 }, {
			ui.label({ text = "Tinted Sense", fontSize = 18, fontWeight = "bold", color = "on_surface" }),
			ui.label({ text = "Predator / Nitro control center", fontSize = 12, color = "on_surface_variant" }),
		}),
		ui.row({ gap = 8, align = "center" }, {
			pageTab("tab-system", "cpu", "System", activePage == "system", function()
				if activePage ~= "system" then
					keyboard.onClose()
					activePage = "system"
					syncTicks()
					render()
					system.onOpen(renderIfSystem)
				end
			end),
			pageTab("tab-keyboard", "keyboard", "Keyboard", activePage == "keyboard", function()
				if activePage ~= "keyboard" then
					system.onClose()
					activePage = "keyboard"
					syncTicks()
					render()
					keyboard.onOpen(renderIfKeyboard)
				end
			end),
			ui.button({
				glyph = "refresh",
				variant = "ghost",
				controlSize = "sm",
				onClick = function()
					if activePage == "system" then
						system.onRefresh(renderIfSystem)
					else
						keyboard.onRefresh(renderIfKeyboard)
					end
				end,
			}),
			ui.button({
				glyph = "x",
				variant = "ghost",
				controlSize = "sm",
				onClick = function()
					panel.close()
				end,
			}),
		}),
	})

	local contentItems = if activePage == "system"
		then system.render(renderIfSystem)
		else keyboard.render(renderIfKeyboard)

	panel.render(ui.column({ height = 500, gap = 12, padding = 14 }, {
		header,
		ui.column({ flexGrow = 1, gap = 14 }, contentItems),
	}))
end

function onOpen(_context: any)
	isPanelOpen = true
	syncTicks()
	render()
	if activePage == "system" then
		system.onOpen(renderIfSystem)
	else
		keyboard.onOpen(renderIfKeyboard)
	end
end

function update()
	if isPanelOpen and activePage == "system" then
		system.onTick(renderIfSystem)
	end
end

function onClose()
	isPanelOpen = false
	syncTicks()
	system.onClose()
	keyboard.onClose()
end
