--!nonstrict
-- Panel: pending updates like `apt list --upgradable` - changed flake inputs
-- with their revisions, the package versions that change with them, and
-- Flatpak updates - plus buttons to check again and to run the update command.
-- One section is open at a time and shows at most its number of ROWS; one
-- button opens the details window with everything, whenever an update is
-- pending. The panel does not scroll: ROWS keeps the worst case (errors,
-- restart, estimate, all Nix facts) below max_height.

local diff = require("./lib/diff.luau")
local view = require("./lib/view.luau")

-- Flatpak and input rows have two lines, so fewer of them fit. An error takes
-- the room of ERROR_ROWS rows.
local ROWS = { packages = 7, flatpak = 5, inputs = 5 }
local ERROR_ROWS = 2
local MIN_ROWS = 2

local result = noctalia.state.get(view.RESULT_KEY) or {}
local system = noctalia.state.get(view.SYSTEM_KEY) or {}
-- The open section: nil for the first one with rows, false for none.
local openSection = nil

local function openDetails()
	panel.close()
	noctalia.togglePanel(view.DETAILS_ID)
end

local function row(key, title, meta, right, onClick, tooltip)
	return ui.row({
		key = key,
		align = "center",
		gap = 10,
		paddingH = 8,
		paddingV = 5,
		radius = 8,
		tooltip = tooltip,
		onClick = onClick,
	}, {
		ui.column({ flexGrow = 1, gap = 1 }, {
			ui.label({ text = title, fontSize = 13, fontWeight = "medium", color = "on_surface", maxLines = 1 }),
			meta ~= "" and ui.label({ text = meta, fontSize = 11, color = "on_surface_variant", maxLines = 1 }) or nil,
		}),
		right ~= "" and ui.label({ text = right, fontSize = 12, color = "on_surface", textAlign = "end", maxLines = 1 }) or nil,
	})
end

-- Name on its own line, revisions and source below, dates on the right.
local function inputRow(input)
	local meta = input.oldRev .. "  →  " .. input.newRev
	if input.source ~= "" then
		meta = meta .. "  ·  " .. input.source
	end
	local dates = ""
	if view.date(input.oldDate) ~= "" and view.date(input.newDate) ~= "" then
		dates = view.date(input.oldDate) .. "  →  " .. view.date(input.newDate)
	end
	local onClick = nil
	local tooltip = nil
	if input.url ~= nil then
		onClick = function()
			view.openUrl(input.url)
		end
		tooltip = noctalia.tr("panel.open_compare")
	end
	return row("input-" .. input.name, input.name, meta, dates, onClick, tooltip)
end

local function packageRow(pkg)
	local onClick = pkg.changes ~= nil and function()
		view.openUrl(pkg.changes)
	end or nil
	return row("pkg-" .. pkg.name, pkg.name, "", view.change(pkg.old, pkg.new), onClick, pkg.changes)
end

local function flatpakRow(fp)
	local meta = fp.app .. " · " .. fp.branch .. " · " .. fp.installation
	local onClick = fp.changes ~= nil and function()
		view.openUrl(fp.changes)
	end or nil
	return row("fp-" .. fp.installation .. fp.app .. fp.branch, fp.name, meta, view.flatpakChange(fp), onClick, fp.changes)
end

local function moreButton(text)
	return ui.button({
		text = text,
		glyph = "list-details",
		fontSize = 12,
		glyphSize = 12,
		variant = "outline",
		controlSize = "sm",
		onClick = openDetails,
	})
end

-- Collapsible section; nil when the check did not cover it. `shown` is the
-- number of rows it lists, 0 while closed; `footer` follows the rows.
local function section(id, glyph, labelKey, rows, makeRow, isOpen, shown, footer)
	local children = {
		ui.row({ align = "center", gap = 6 }, {
			ui.glyph({ name = glyph, size = 16, color = "primary" }),
			ui.button({
				text = noctalia.tr(labelKey, { count = #rows }),
				glyph = #rows == 0 and "check" or (isOpen and "chevron-up" or "chevron-down"),
				fontSize = 12,
				glyphSize = 12,
				variant = "ghost",
				controlSize = "sm",
				contentAlign = "start",
				onClick = function()
					openSection = if isOpen then false else id
					render()
				end,
			}),
		}),
	}
	local list = {}
	for i = 1, shown do
		table.insert(list, makeRow(rows[i]))
	end
	if footer ~= nil then
		table.insert(list, footer)
	end
	if #list > 0 then
		table.insert(children, ui.column({ gap = 2 }, list))
	end
	return ui.column({ gap = 4 }, children)
end

function render()
	local body = {}
	for _, e in ipairs(result.errors or {}) do
		table.insert(body, ui.label({ text = e.message, fontSize = 12, color = "error", maxLines = 4 }))
	end

	-- Nothing pending at all: one line instead of three empty sections.
	local empty = result.checkedAt ~= nil and not result.running and #(result.errors or {}) == 0 and diff.pendingCount(result) == 0
	if empty then
		table.insert(body, ui.row({ align = "center", gap = 8 }, {
			ui.glyph({ name = "circle-check", size = 18, color = "primary" }),
			ui.label({ text = view.status(result), fontSize = 13, color = "on_surface", flexGrow = 1 }),
		}))
	else
		table.insert(body, ui.label({ text = view.status(result), fontSize = 12, color = "on_surface_variant" }))
	end

	for _, row in ipairs(view.noteRows(view.notes(result, system))) do
		table.insert(body, row)
	end
	local estimateButton = view.estimateButton(result)
	if estimateButton ~= nil then
		table.insert(body, estimateButton)
	end

	if result.checkedAt ~= nil and not empty then
		local kinds = {
			{ "packages", "package", "panel.packages", result.packages, packageRow },
			{ "flatpak", "box", "panel.flatpak", result.flatpak, flatpakRow },
			{ "inputs", "snowflake", "panel.inputs", result.inputs, inputRow },
		}
		local count = tonumber(result.count) or 0
		local openId = openSection
		if openId == nil then
			for _, k in ipairs(kinds) do
				if type(k[4]) == "table" and #k[4] > 0 then
					openId = k[1]
					break
				end
			end
		end
		local buttonPlaced = false
		for _, k in ipairs(kinds) do
			local id, rows = k[1], k[4]
			if type(rows) == "table" then
				local isOpen = id == openId and #rows > 0
				local shown = 0
				local footer = nil
				if isOpen then
					local budget = math.max(ROWS[id] - ERROR_ROWS * #(result.errors or {}), MIN_ROWS)
					shown = math.min(#rows, budget)
					-- Every row not listed counts, so the numbers add up to the
					-- count above.
					if shown < #rows then
						buttonPlaced = true
						footer = moreButton(noctalia.tr("panel.more_updates", { hidden = count - shown, count = count }))
					end
				end
				table.insert(body, section(id, k[2], k[3], rows, k[5], isOpen, shown, footer))
			end
		end
		-- Nothing cut in the open section: the details window stays one click
		-- away, not only behind the maximize button.
		if not buttonPlaced and count > 0 then
			table.insert(body, moreButton(noctalia.trp("panel.show_all", count)))
		end
		if type(result.inputs) == "table" and type(result.packages) ~= "table" and #result.inputs > 0 then
			table.insert(body, ui.label({ text = noctalia.tr("panel.no_package_list"), fontSize = 11, color = "on_surface_variant", maxLines = 3 }))
		end
	end

	-- No scroll area and no flexGrow: at most ROWS rows fit anyway, and the
	-- panel (height = "content") then takes only the height it needs.
	panel.render(ui.column({ gap = 12 }, {
		ui.row({ align = "center", justify = "space_between", gap = 8 }, {
			ui.glyph({ name = "snowflake", size = 20, color = "primary" }),
			ui.label({ text = noctalia.tr("panel.title"), fontSize = 16, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
			ui.button({ glyph = "arrows-maximize", variant = "ghost", tooltip = noctalia.tr("panel.open_details"), onClick = openDetails }),
			ui.button({ glyph = "close", variant = "ghost", onClick = "onCloseClicked" }),
		}),
		ui.column({ gap = 10 }, body),
		view.storage(system),
		ui.row({ align = "center", gap = 8 }, view.actions(result, function()
			panel.close()
		end)),
	}))
end

-- Frame ticks only while the estimate runs: they move its seconds and progress
-- bar. Frames are coalesced; drawing every 100 ms is smooth enough.
local ticking = false
local sinceDraw = 0

local function updateTicks()
	local want = result.estimating == true
	if want ~= ticking then
		ticking = want
		sinceDraw = 0
		panel.setNeedsFrameTick(want)
	end
end

function onFrameTick(deltaMs)
	sinceDraw += tonumber(deltaMs) or 0
	if sinceDraw >= 100 then
		sinceDraw = 0
		render()
	end
end

noctalia.state.watch(view.RESULT_KEY, function(value)
	if type(value) == "table" then
		result = value
		updateTicks()
		render()
	end
end)

noctalia.state.watch(view.SYSTEM_KEY, function(value)
	if type(value) == "table" then
		system = value
		render()
	end
end)

function onOpen(_context)
	ticking = false
	updateTicks()
	render()
end

function onCloseClicked()
	panel.close()
end

render()
