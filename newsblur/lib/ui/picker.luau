--!nonstrict
-- lib/ui/picker.luau
-- A feed picker, not a sidebar: filter input plus result rows. Filtering is
-- local; the picker never touches the network.
local theme = require("./theme.luau")

local M = {}

local function feedRow(feed, onPick)
	return ui.row({
		key = "pick-feed:" .. tostring(feed.id),
		gap = 8,
		align = "center",
		paddingV = 6,
		paddingH = 8,
		radius = theme.rowRadius,
		onClick = function()
			onPick(feed)
		end,
	}, {
		ui.glyph({ name = "rss", size = 14, color = theme.muted }),
		ui.label({
			text = feed.title,
			fontSize = theme.titleSize,
			maxLines = 1,
			flexGrow = 1,
		}),
		ui.label({
			text = tostring(feed.unread or 0),
			fontSize = theme.metaSize,
			color = theme.muted,
		}),
	})
end

local function folderRow(folder, onPick)
	return ui.row({
		key = "pick-folder:" .. tostring(folder.id),
		gap = 8,
		align = "center",
		paddingV = 6,
		paddingH = 8,
		radius = theme.rowRadius,
		onClick = function()
			onPick(folder)
		end,
	}, {
		ui.glyph({ name = "folder", size = 14, color = theme.muted }),
		ui.label({
			text = folder.title,
			fontSize = theme.titleSize,
			maxLines = 1,
			flexGrow = 1,
		}),
		ui.label({
			text = tostring(folder.unread or 0),
			fontSize = theme.metaSize,
			color = theme.muted,
		}),
	})
end

-- opts = { query, feeds, folders, onQuery, onPickFeed, onPickFolder, onPickAll }
function M.render(opts)
	local rows = {}
	if opts.query == "" and opts.onPickAll ~= nil then
		rows[#rows + 1] = ui.row({
			key = "pick-all",
			gap = 8,
			align = "center",
			paddingV = 6,
			paddingH = 8,
			radius = theme.rowRadius,
			onClick = opts.onPickAll,
		}, {
			ui.glyph({ name = "rss", size = 14, color = theme.primary }),
			ui.label({ text = noctalia.tr("picker.all"), fontSize = theme.titleSize, flexGrow = 1, maxLines = 1 }),
		})
	end
	for _, folder in ipairs(opts.folders or {}) do
		rows[#rows + 1] = folderRow(folder, opts.onPickFolder)
	end
	for _, feed in ipairs(opts.feeds or {}) do
		rows[#rows + 1] = feedRow(feed, opts.onPickFeed)
	end
	if #rows == 0 then
		rows[#rows + 1] = ui.label({
			text = noctalia.tr("picker.empty"),
			fontSize = theme.metaSize,
			color = theme.muted,
			paddingV = 12,
		})
	end

	return ui.column({ gap = 8, flexGrow = 1 }, {
		ui.row({ gap = 6, align = "center" }, {
			ui.input({
				key = "feed-filter",
				value = opts.query,
				placeholder = noctalia.tr("picker.placeholder"),
				flexGrow = 1,
				controlSize = "md",
				focus = true,
				onChange = opts.onQuery,
			}),
			ui.button({
				glyph = "x",
				variant = "ghost",
				controlSize = "md",
				tooltip = noctalia.tr("help.close"),
				onClick = opts.onClose,
			}),
		}),
		ui.scroll({ flexGrow = 1, gap = 2 }, rows),
	})
end

return M
