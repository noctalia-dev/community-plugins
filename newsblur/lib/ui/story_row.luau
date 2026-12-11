--!nonstrict
-- lib/ui/story_row.luau
-- One two-line row: unread dot, title, feed and relative time, saved and Focus
-- markers. Read rows stay in the page with a dimmed style so triage does not
-- jump the selection.
local theme = require("./theme.luau")

local M = {}

local function metaText(story)
	local feed = story.feedTitle or "NewsBlur"
	if type(story.relative) == "string" and story.relative ~= "" then
		return feed .. " · " .. story.relative
	end
	return feed
end

-- onSelect: click on the row (or its menu glyph); onContext: right-click on
-- that glyph. The host only delivers a context menu from a ui.button's
-- onRightClick, so the row carries a small ghost button as the right-click
-- target rather than the whole row.
function M.render(story, selected, onSelect, onContext)
	local rowFill = selected and "surface_container_high" or nil
	local titleColor = story.read and theme.muted or theme.text

	-- The host rejects non-table children, so optional markers are appended
	-- only when present instead of using `condition and ui.glyph(...)`.
	local rowChildren = {
		ui.box({
			width = 6,
			height = 6,
			radius = 3,
			fill = story.read and "outline_variant" or "primary",
		}),
		ui.label({
			text = story.title,
			fontSize = theme.titleSize,
			fontWeight = story.read and "normal" or "medium",
			color = titleColor,
			maxLines = 2,
			flexGrow = 1,
		}),
	}
	if story.starred then
		rowChildren[#rowChildren + 1] = ui.glyph({ name = "bookmark-filled", size = 12, color = theme.primary })
	end
	if story.score ~= nil and story.score > 0 then
		rowChildren[#rowChildren + 1] = ui.glyph({ name = "bolt", size = 12, color = theme.primary })
	end
	if onContext ~= nil then
		rowChildren[#rowChildren + 1] = ui.button({
			key = "story-menu:" .. tostring(story.hash),
			glyph = "dots-vertical",
			glyphSize = 14,
			variant = "ghost",
			width = 22,
			height = 22,
			tooltip = noctalia.tr("story.actions"),
			onClick = function()
				onSelect(story)
			end,
			onRightClick = function()
				onContext(story)
			end,
		})
	end

	return ui.column({
		key = "story:" .. tostring(story.hash),
		gap = 2,
		paddingV = 6,
		paddingH = 8,
		radius = theme.rowRadius,
		fill = rowFill,
		onClick = function()
			onSelect(story)
		end,
	}, {
		ui.row({ gap = 6, align = "start" }, rowChildren),
		ui.label({
			text = metaText(story),
			fontSize = theme.metaSize,
			color = theme.muted,
			maxLines = 1,
		}),
	})
end

return M
