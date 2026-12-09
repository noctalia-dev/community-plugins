--!nonstrict
-- Bar widget entry: Antigravity quota for one model group. It owns no polling:
-- it reads the shared "usage" state, a left click opens the panel and a right
-- click asks the service for a fresh reading.

local util = require("./lib/util.luau")

local usage = noctalia.state.get("usage")

local function mode()
	local value = noctalia.getConfig("bar_mode")
	if value == "5h" or value == "weekly" or value == "tightest" or value == "none" then
		return value
	end
	return "both"
end

-- The group whose name contains the widget's `group` setting, else the first.
local function pickGroup(groups)
	local wanted = noctalia.getConfig("group")
	if type(wanted) == "string" and wanted ~= "" then
		for _, group in ipairs(groups) do
			if type(group.name) == "string" and string.find(string.lower(group.name), string.lower(wanted), 1, true) then
				return group
			end
		end
	end
	return groups[1]
end

local function bucket(group, window)
	for _, b in ipairs(group.buckets or {}) do
		if b.window == window then
			return b
		end
	end
	return nil
end

local function tooltipRows(groups, displayMode)
	local rows = {}
	for _, group in ipairs(groups) do
		for _, b in ipairs(group.buckets or {}) do
			local frac = util.displayFraction(b.remaining, displayMode)
			local pct = util.pct(frac)
			local val = displayMode == "used"
				and noctalia.tr("tooltip.used", { percent = pct })
				or noctalia.tr("tooltip.left", { percent = pct })
			if b.remaining < 0.995 then
				local cd = util.countdownShort(b.reset)
				if cd then
					val = val .. " (↻ " .. cd .. ")"
				end
			end
			table.insert(rows, {
				key = util.groupShort(group.name) .. " " .. util.windowShort(b.window),
				value = val,
			})
		end
	end
	return rows
end

local function selectWindows(group, m)
	if m == "none" then
		return {}
	end
	local five, weekly = bucket(group, "5h"), bucket(group, "weekly")
	-- "tightest" picks the window with the least left: the one that stops work first.
	local tightest = five
	if weekly and (tightest == nil or weekly.remaining < tightest.remaining) then
		tightest = weekly
	end
	if m == "5h" then
		return five and { five } or {}
	elseif m == "weekly" then
		return weekly and { weekly } or {}
	elseif m == "tightest" then
		return tightest and { tightest } or {}
	end
	local out = {}
	if five then
		table.insert(out, five)
	end
	if weekly then
		table.insert(out, weekly)
	end
	return out
end

local function windowView(b, opts, isVertical)
	local lvl = util.level(b.remaining)
	local tint = util.levelColor(lvl)
	local pctColor = (lvl == "ok") and "on_surface" or tint
	local frac = util.displayFraction(b.remaining, opts.displayMode)

	if isVertical then
		local vItems = {}
		if opts.showWindowLabels then
			table.insert(vItems, ui.label({ text = util.windowShort(b.window), fontSize = 9, fontWeight = "medium", color = "on_surface_variant" }))
		end
		if opts.showPercent or not opts.showBar then
			table.insert(vItems, ui.label({ text = util.pct(frac), fontSize = 11, fontWeight = "semibold", color = pctColor }))
		end
		if opts.showBar then
			table.insert(vItems, ui.progress({
				progress = frac,
				fill = tint,
				track = "on_surface/0.16",
				width = 24,
				height = 3,
				radius = 2,
			}))
		end
		return ui.column({ gap = 2, align = "center" }, vItems)
	end

	local items = {}
	if opts.showWindowLabels then
		table.insert(items, ui.label({ text = util.windowShort(b.window), fontSize = 11, fontWeight = "medium", color = "on_surface_variant" }))
	end
	if opts.showBar then
		table.insert(items, ui.progress({
			progress = frac,
			fill = tint,
			track = "on_surface/0.16",
			width = opts.barWidth,
			height = 6,
			radius = 3,
		}))
	end
	if opts.showPercent then
		table.insert(items, ui.label({ text = util.pct(frac), fontSize = 12, fontWeight = "semibold", color = pctColor }))
	end
	if opts.showReset and b.remaining < 0.995 then
		local cd = util.countdownShort(b.reset)
		if cd then
			table.insert(items, ui.label({ text = "↻ " .. cd, fontSize = 11, color = "on_surface_variant" }))
		end
	end
	return ui.row({ gap = 5, align = "center" }, items)
end

local function render()
	local isVertical = barWidget.isVertical()
	local m = mode()
	local displayMode = util.displayMode()
	local showIcon = noctalia.getConfig("show_icon") ~= false
	local showWindowLabels = noctalia.getConfig("show_window_labels") ~= false
	local showBar = noctalia.getConfig("show_bar") ~= false
	local showPercent = noctalia.getConfig("show_percent") ~= false
	local showReset = noctalia.getConfig("show_reset") ~= false
	local barWidth = math.clamp(tonumber(noctalia.getConfig("bar_width")) or 44, 24, 80)

	-- Keep at least one element visible if all per-window parts are turned off.
	if not showWindowLabels and not showBar and not showPercent and not showReset then
		showPercent = true
	end
	if not showIcon and m == "none" then
		showIcon = true
	end

	if type(usage) ~= "table" or not usage.ok then
		local tip = type(usage) ~= "table" and noctalia.tr("bar.title")
			or noctalia.tr("bar.tooltip_text", { text = usage.message or "" })
		barWidget.setTooltip(tip)
		local children = {}
		if showIcon then
			table.insert(children, ui.glyph({ name = "brand-google", size = 15, color = "on_surface_variant" }))
		end
		if m ~= "none" or not showIcon then
			table.insert(children, ui.label({ text = noctalia.tr("bar.empty"), fontWeight = "semibold", color = "on_surface_variant" }))
		end
		local container = isVertical and ui.column or ui.row
		barWidget.render(container({ gap = 6, align = "center" }, children))
		return
	end

	local group = pickGroup(usage.groups or {})
	local windows = group and selectWindows(group, m) or {}
	local lowest = nil
	if group then
		for _, b in ipairs(group.buckets or {}) do
			if lowest == nil or b.remaining < lowest then
				lowest = b.remaining
			end
		end
	end
	local lowestTint = util.severity(lowest)

	local rows = tooltipRows(usage.groups or {}, displayMode)
	barWidget.setTooltip(#rows > 0 and rows or noctalia.tr("bar.title"))

	local children = {}
	if showIcon then
		table.insert(children, ui.glyph({ name = "brand-google", size = 15, color = lowestTint }))
	end
	if #windows > 0 then
		local opts = {
			displayMode = displayMode,
			showWindowLabels = showWindowLabels,
			showBar = showBar,
			barWidth = barWidth,
			showPercent = showPercent,
			showReset = showReset,
		}
		for i, b in ipairs(windows) do
			if i > 1 then
				if isVertical then
					table.insert(children, ui.box({ width = 18, height = 1, radius = 1, fill = "outline_variant/0.35" }))
				else
					table.insert(children, ui.box({ width = 1, height = 12, radius = 1, fill = "outline_variant/0.40" }))
				end
			end
			table.insert(children, windowView(b, opts, isVertical))
		end
	elseif m ~= "none" then
		table.insert(children, ui.label({ text = noctalia.tr("bar.empty"), fontWeight = "semibold", color = "on_surface_variant" }))
	end

	local container = isVertical and ui.column or ui.row
	barWidget.render(container({ gap = isVertical and 4 or 7, align = "center" }, children))
end

noctalia.state.watch("usage", function(value)
	usage = value
	render()
end)

-- The tooltip's reset countdown is recomputed on each render.
noctalia.setUpdateInterval(60000)

function update()
	render()
end

function onConfigChanged()
	render()
end

local function refresh()
	noctalia.state.set("usage.cmd", (noctalia.state.get("usage.cmd") or 0) + 1)
end

function onClick()
	noctalia.togglePanel("omertahaoztop/agy-usage:usage")
end

function onRightClick()
	refresh()
end

render()
