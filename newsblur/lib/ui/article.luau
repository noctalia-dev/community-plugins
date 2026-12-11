--!nonstrict
-- lib/ui/article.luau
-- Reading view shared by the quick panel (and the reader panel in v0.2):
-- header, meta line, Markdown body, action row.
local theme = require("./theme.luau")

local M = {}

local function relativeFor(timestamp)
	local ts = tonumber(timestamp)
	if ts == nil or ts <= 0 then
		return ""
	end
	local seconds = math.max(0, os.time() - ts)
	if seconds < 60 then
		return "now"
	end
	local minutes = math.floor(seconds / 60)
	if minutes < 60 then
		return tostring(minutes) .. "m"
	end
	local hours = math.floor(minutes / 60)
	if hours < 24 then
		return tostring(hours) .. "h"
	end
	return tostring(math.floor(hours / 24)) .. "d"
end

local function metaLine(article)
	local parts = {}
	if type(article.feedTitle) == "string" and article.feedTitle ~= "" then
		parts[#parts + 1] = article.feedTitle
	end
	local relative = relativeFor(article.publishedAt)
	if relative ~= "" then
		parts[#parts + 1] = relative
	end
	if type(article.authors) == "string" and article.authors ~= "" then
		parts[#parts + 1] = article.authors
	end
	return table.concat(parts, " · ")
end

-- opts = { article, onAction(actionId) }
function M.render(opts)
	local article = opts.article or {}

	if article.loading then
		return ui.column({ gap = 8, padding = theme.pad, flexGrow = 1 }, {
			ui.label({ text = noctalia.tr("story.loading"), fontSize = theme.metaSize, color = theme.muted }),
		})
	end
	if type(article.error) == "string" and article.error ~= "" then
		return ui.column({ gap = 8, padding = theme.pad, flexGrow = 1 }, {
			ui.label({ text = article.error, fontSize = theme.bodySize, color = theme.error, maxLines = 3 }),
		})
	end

	local meta = metaLine(article)
	local header = {
		ui.label({
			text = article.title or "",
			fontSize = theme.panelTitleSize,
			fontWeight = "bold",
			maxLines = 3,
		}),
		ui.label({ text = meta, fontSize = theme.metaSize, color = theme.muted, maxLines = 2 }),
	}
	if article.source == "original" then
		header[#header + 1] = ui.label({
			text = noctalia.tr("article.extracted"),
			fontSize = 10,
			color = theme.primary,
		})
	end
	if type(article.message) == "string" and article.message ~= "" then
		header[#header + 1] = ui.label({
			text = article.message,
			fontSize = 10,
			color = theme.warning,
			maxLines = 2,
		})
	end

	local actions = ui.row({ gap = 4, align = "center" }, {
		ui.button({
			text = article.read and noctalia.tr("story.mark_unread") or noctalia.tr("story.mark_read"),
			variant = "ghost",
			controlSize = "sm",
			onClick = function()
				opts.onAction("m")
			end,
		}),
		ui.button({
			text = article.starred and noctalia.tr("story.unsave") or noctalia.tr("story.save"),
			variant = "ghost",
			controlSize = "sm",
			onClick = function()
				opts.onAction("s")
			end,
		}),
		ui.button({
			text = noctalia.tr("story.open_browser"),
			variant = "ghost",
			controlSize = "sm",
			onClick = function()
				opts.onAction("o")
			end,
		}),
		ui.button({
			text = noctalia.tr("story.copy_link"),
			variant = "ghost",
			controlSize = "sm",
			onClick = function()
				opts.onAction("y")
			end,
		}),
	})

	local body = {}
	if type(article.markdown) == "string" and article.markdown ~= "" then
		body[#body + 1] = ui.markdown({ text = article.markdown })
	else
		body[#body + 1] = ui.label({
			text = noctalia.tr("error.unexpected"),
			fontSize = theme.bodySize,
			color = theme.muted,
		})
	end

	return ui.column({ gap = 8, flexGrow = 1 }, {
		ui.column({ gap = 4 }, header),
		ui.separator({ spacing = 2 }),
		ui.scroll({
			key = "article:" .. tostring(article.hash),
			flexGrow = 1,
			stickToBottom = false,
		}, body),
		actions,
	})
end

return M
