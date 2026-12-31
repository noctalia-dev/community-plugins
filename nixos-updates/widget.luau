--!nonstrict
-- Bar widget: glyph plus the number of pending updates (package changes,
-- Flatpak updates and flake inputs with new commits). Left-click opens the
-- panel through the manifest action.

local RESULT_KEY = "nixos_updates"

local SYSTEM_KEY = "nixos_updates_system"

local result = noctalia.state.get(RESULT_KEY) or {}
local system = noctalia.state.get(SYSTEM_KEY) or {}

local function config(key, fallback)
	local value = noctalia.getConfig(key)
	if value == nil then
		return fallback
	end
	return value
end

local function tooltip()
	local rows = {}
	if result.running then
		table.insert(rows, { key = noctalia.tr("widget.title"), value = noctalia.tr("panel.checking") })
	end
	for _, e in ipairs(result.errors or {}) do
		table.insert(rows, { key = noctalia.tr("widget.error"), value = e.message })
	end
	if result.checkedAt == nil then
		if #rows == 0 then
			table.insert(rows, { key = noctalia.tr("widget.title"), value = noctalia.tr("panel.never_checked") })
		end
		return rows
	end
	if type(system.reboot) == "table" then
		table.insert(rows, { key = noctalia.tr("widget.reboot"), value = noctalia.tr("widget.reboot_value") })
	end
	if type(result.packages) == "table" then
		table.insert(rows, { key = noctalia.tr("widget.packages"), value = tostring(#result.packages) })
	end
	if type(result.inputs) == "table" then
		table.insert(rows, { key = noctalia.tr("widget.inputs"), value = tostring(#result.inputs) })
	end
	if type(result.flatpak) == "table" then
		table.insert(rows, { key = noctalia.tr("widget.flatpak"), value = tostring(#result.flatpak) })
	end
	table.insert(rows, {
		key = noctalia.tr("widget.checked"),
		value = noctalia.formatTime("{:%Y-%m-%d %H:%M}", result.checkedAt),
	})
	return rows
end

-- barWidget.setCapsuleFill and hasCapsule exist only in Noctalia versions with
-- the capsule-fill plugin API; older ones keep the colored glyph and count.
local canFillCapsule = barWidget.setCapsuleFill ~= nil and barWidget.hasCapsule ~= nil
local capsuleSeen = nil

local function render()
	local n = tonumber(result.count) or 0
	local hasErrors = #(result.errors or {}) > 0
	local reboot = type(system.reboot) == "table"
	barWidget.setVisible(n > 0 or hasErrors or reboot or result.running or config("hide_when_up_to_date", false) ~= true)

	local name = tostring(config("glyph", "package"))
	if name == "" then
		name = "package"
	end
	local text = ""
	if config("show_count", true) == true and (n > 0 or config("show_zero", false) == true) then
		text = tostring(n)
	end

	-- Pending updates or an error: glyph and count in the highlight color, or,
	-- with fill_capsule, the whole capsule. The widget draws no surface of its
	-- own: a second surface inside the capsule never matches the capsule's shape,
	-- padding and radius, which the user configures per bar and per widget.
	local highlight = nil
	if hasErrors then
		highlight = "error"
	elseif n > 0 or reboot then
		highlight = config("highlight_color", "tertiary")
	end
	local foreground = highlight
	if canFillCapsule then
		-- Only a capsule of the widget's own can take the fill (not a capsule
		-- group, not capsule = false); elsewhere color glyph and count instead.
		local filled = highlight ~= nil and config("fill_capsule", false) == true and barWidget.hasCapsule()
		barWidget.setCapsuleFill(filled and highlight or nil)
		if filled then
			foreground = "surface"
		end
		capsuleSeen = barWidget.hasCapsule()
	end
	-- The error color can be close to the update color in a wallpaper theme, so
	-- an error also changes the glyph. A custom glyph has no crossed-out form.
	if hasErrors then
		name = name == "package" and "package-off" or "alert-triangle"
	elseif reboot and n == 0 then
		-- Nothing to update, but the last one needs a restart to take effect.
		name = "refresh-alert"
	end

	-- Separate keys: a dropped prop does not reset on a retained node, so
	-- highlighted and plain state must not share nodes.
	local state = foreground ~= nil and "highlight" or "plain"
	local parts = { ui.glyph({ key = state .. "-glyph", name = name, color = foreground }) }
	if text ~= "" then
		table.insert(parts, ui.label({ key = state .. "-label", text = text, color = foreground, fontWeight = foreground ~= nil and "bold" or nil }))
	end
	local container = barWidget.isVertical() and ui.column or ui.row
	barWidget.render(container({ key = state, gap = 4, align = "center" }, parts))
	barWidget.setTooltip(tooltip())
end

-- Whether the widget has a capsule of its own can change without any update
-- state changing (bar settings, capsule groups, the first layout after load).
if canFillCapsule and config("fill_capsule", false) == true then
	noctalia.setUpdateInterval(2000)
	function update()
		if barWidget.hasCapsule() ~= capsuleSeen then
			render()
		end
	end
else
	-- Everything else arrives through state.watch; without an interval of its own
	-- the bar would wake up for this widget four times a second.
	noctalia.setUpdateInterval(60 * 60 * 1000)
end

noctalia.state.watch(RESULT_KEY, function(value)
	if type(value) == "table" then
		result = value
		render()
	end
end)

noctalia.state.watch(SYSTEM_KEY, function(value)
	if type(value) == "table" then
		system = value
		render()
	end
end)

render()
