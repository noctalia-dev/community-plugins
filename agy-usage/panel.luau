--!nonstrict
-- Details panel: every model group with its five-hour and weekly meters and
-- reset times. It reads the shared "usage" state; Refresh asks the service.

local util = require("./lib/util.luau")

local usage = noctalia.state.get("usage")
local busy = false

local function chip(text, color)
	return ui.row({ paddingH = 7, paddingV = 2, radius = 5, align = "center", justify = "center", fill = color .. "/0.12" }, {
		ui.label({ text = text, fontSize = 11, fontWeight = "bold", color = color }),
	})
end

local function kv(key, value)
	return ui.row({ align = "center", gap = 8 }, {
		ui.label({ text = key, fontSize = 12, color = "on_surface_variant", maxLines = 1 }),
		ui.spacer({ flexGrow = 1 }),
		ui.label({ text = value, fontSize = 12, fontWeight = "semibold", color = "on_surface", maxLines = 1 }),
	})
end

local function meter(bucket)
	local tint = util.severity(bucket.remaining)
	local displayMode = util.displayMode()
	local frac = util.displayFraction(bucket.remaining, displayMode)
	local pct = util.pct(frac)
	local chipText = displayMode == "used"
		and noctalia.tr("tooltip.used", { percent = pct })
		or noctalia.tr("tooltip.left", { percent = pct })

	return ui.column({ gap = 5, align = "stretch" }, {
		ui.row({ align = "center", gap = 8 }, {
			ui.label({ text = util.windowLabel(bucket.window), fontSize = 12, fontWeight = "semibold", color = "on_surface", maxLines = 1 }),
			ui.spacer({ flexGrow = 1 }),
			chip(chipText, tint),
		}),
		ui.progress({
			progress = frac,
			fill = tint,
			track = "on_surface/0.10",
			height = 5,
			radius = 2,
		}),
		kv(noctalia.tr("field.resets"), util.countdown(bucket.reset) or "—"),
	})
end

local function groupSection(group)
	local children = {
		ui.label({ text = group.name or "—", fontSize = 11, fontWeight = "bold", color = "on_surface_variant", maxLines = 1 }),
	}
	for _, bucket in ipairs(group.buckets or {}) do
		table.insert(children, meter(bucket))
	end
	if type(group.models) == "string" and group.models ~= "" then
		table.insert(children, ui.label({ text = group.models, fontSize = 11, color = "on_surface_variant", maxLines = 3 }))
	end
	return ui.column({ gap = 9, align = "stretch" }, children)
end

local function body()
	if type(usage) ~= "table" then
		return { ui.label({ text = noctalia.tr("status.loading"), color = "on_surface_variant" }) }
	end
	if not usage.ok then
		return { ui.label({ text = usage.message or "", color = usage.code == "loading" and "on_surface_variant" or "error", fontWeight = "medium" }) }
	end
	local groups = usage.groups or {}
	if #groups == 0 then
		return { ui.label({ text = noctalia.tr("status.empty"), color = "on_surface_variant" }) }
	end
	local out = {}
	for _, group in ipairs(groups) do
		if #out > 0 then
			table.insert(out, ui.separator({ spacing = 11, color = "outline_variant/0.35" }))
		end
		table.insert(out, groupSection(group))
	end
	return out
end

local function render()
	local header = ui.row({ align = "center", gap = 8 }, {
		ui.glyph({ name = "brand-google", size = 18, color = "primary" }),
		ui.label({ text = noctalia.tr("panel.title"), fontSize = 15, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
		ui.spacer({ flexGrow = 1 }),
		ui.button({
			glyph = "refresh",
			variant = "ghost",
			controlSize = "sm",
			width = 26,
			height = 26,
			glyphSize = 14,
			tooltip = noctalia.tr("panel.refresh"),
			enabled = not busy,
			onClick = "onRefresh",
		}),
	})
	panel.render(ui.column({ gap = 10, flexGrow = 1, align = "stretch" }, {
		header,
		ui.scroll({ flexGrow = 1, gap = 0, align = "stretch" }, body()),
	}))
end

function onRefresh()
	busy = true
	render()
	noctalia.state.set("usage.cmd", (noctalia.state.get("usage.cmd") or 0) + 1)
end

noctalia.state.watch("usage", function(value)
	usage = value
	busy = false
	render()
end)

function onOpen(_context)
	usage = noctalia.state.get("usage")
	busy = false
	noctalia.setUpdateInterval(60000)
	render()
end

function onClose()
	noctalia.setUpdateInterval(0)
end

function update()
	render()
end

function onConfigChanged()
	render()
end

render()
