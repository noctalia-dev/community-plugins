--!nonstrict
-- ui.* building blocks shared by the panel and the desktop widget.

local common = require("./common.luau")

local M = {}

-- Wraps a label in a fixed-height box. Labels size to their text and ignore
-- `height`, and Arabic lines are taller, so fixed boxes keep layouts identical.
function M.line(height: number, props)
	return ui.column({ height = height, justify = "center", align = "center" }, { ui.label(props) })
end

-- The countdown block: "Next: Asr", the time left, and the adhan time.
function M.hero(data, withSeconds: boolean, size: number)
	local problem = common.problem(data)
	if problem then
		return ui.column({ key = "hero", align = "center", gap = 4, paddingV = 10 }, {
			ui.label({
				text = problem,
				fontSize = 13,
				color = if data and data.error ~= "" then "error" else "on_surface_variant",
				textAlign = "center",
			}),
		})
	end

	local nextPrayer, remaining = common.nextPrayer(data, os.time())
	if not nextPrayer then
		return ui.column({ key = "hero", align = "center", paddingV = 10 }, {
			ui.label({ text = noctalia.tr("status.loading"), fontSize = 13, color = "on_surface_variant" }),
		})
	end

	-- Fixed line heights keep the block the same size in every script. They match
	-- the Arabic font, whose line metrics are the tallest of the shipped languages.
	return ui.column({ key = "hero", align = "center", paddingV = 2 }, {
		M.line(26, {
			text = noctalia.tr("panel.next", { name = common.name(nextPrayer.id, nextPrayer.friday) }),
			fontSize = 13,
			color = "on_surface_variant",
		}),
		M.line(math.floor(size * 2.25), {
			text = common.formatCountdown(remaining, withSeconds),
			fontSize = size,
			fontWeight = "bold",
			color = "primary",
		}),
		M.line(24, {
			text = noctalia.tr("panel.at", { time = common.formatClock(nextPrayer.clock) }),
			fontSize = 12,
			color = "on_surface_variant",
		}),
	})
end

-- One row per time of `day`; the next prayer is highlighted, past ones dimmed.
function M.timesList(data, day, compact: boolean)
	local nextPrayer = common.nextPrayer(data, os.time())
	local now = os.time()
	local rows = {}
	for _, id in ipairs(common.ORDER) do
		local isNext = nextPrayer ~= nil and nextPrayer.id == id and nextPrayer.at == day.times[id]
		local passed = day.times[id] <= now
		local color = if isNext then "primary" elseif passed then "on_surface_variant" else "on_surface"
		local weight = if isNext then "bold" else "normal"
		table.insert(
			rows,
			ui.row({
				key = "row-" .. id,
				align = "center",
				justify = "space_between",
				paddingH = 12,
				-- A fixed row height keeps the list the same size in every language;
				-- Arabic glyphs are taller and would otherwise overflow the panel.
				height = if compact then 30 else 34,
				fill = if isNext then "primary/0.14" else nil,
				radius = 10,
			}, {
				ui.row({ align = "center", gap = 10 }, {
					ui.glyph({ name = common.GLYPHS[id], size = 15, color = color }),
					ui.label({ text = common.name(id, day.friday), fontSize = 13, fontWeight = weight, color = color }),
				}),
				ui.label({
					text = common.formatClock(day.clocks[id]),
					fontSize = 13,
					fontWeight = weight,
					color = color,
				}),
			})
		)
	end
	return ui.column({ key = "times", gap = 2 }, rows)
end

return M
