--!nonstrict
-- lib/ui/states.luau
-- Shared cards for the states the plan enumerates: signed out, expired,
-- loading, empty, zero subscriptions, offline, rate limited, paywall, error.
local theme = require("./theme.luau")

local M = {}

-- opts = { title, body, action, onAction, color, glyph }
function M.card(opts)
	local children = {}
	if opts.glyph ~= nil then
		children[#children + 1] = ui.glyph({ name = opts.glyph, size = 22, color = opts.color or theme.muted })
	end
	children[#children + 1] = ui.label({
		text = opts.title or "",
		fontSize = theme.titleSize,
		fontWeight = "medium",
		color = opts.color or theme.text,
		textAlign = "center",
		maxLines = 3,
	})
	if opts.body ~= nil and opts.body ~= "" then
		children[#children + 1] = ui.label({
			text = opts.body,
			fontSize = theme.metaSize,
			color = theme.muted,
			textAlign = "center",
			maxLines = 4,
		})
	end
	if opts.action ~= nil then
		children[#children + 1] = ui.button({
			text = opts.action,
			variant = "primary",
			controlSize = "sm",
			onClick = opts.onAction,
		})
	end
	return ui.column({
		gap = 8,
		padding = theme.pad,
		align = "center",
		justify = "center",
		flexGrow = 1,
	}, children)
end

function M.skeletons(count)
	local rows = {}
	for i = 1, count or 3 do
		rows[#rows + 1] = ui.column({ key = "skeleton:" .. tostring(i), gap = 6, paddingV = 6 }, {
			ui.box({ height = 12, width = 260, radius = 4, fill = "surface_container_high" }),
			ui.box({ height = 10, width = 160, radius = 4, fill = "surface_container_high" }),
		})
	end
	return ui.column({ gap = 8, padding = theme.pad, flexGrow = 1 }, rows)
end

function M.signedOut(onSignIn)
	return M.card({
		glyph = "rss",
		title = noctalia.tr("empty.sign_in"),
		body = noctalia.tr("auth.privacy"),
		action = noctalia.tr("auth.sign_in"),
		onAction = onSignIn,
	})
end

function M.expired(onSignIn)
	return M.card({
		glyph = "alert-triangle",
		title = noctalia.tr("status.expired"),
		body = noctalia.tr("auth.expired"),
		action = noctalia.tr("auth.sign_in"),
		onAction = onSignIn,
		color = theme.error,
	})
end

function M.empty(message, onSync)
	return M.card({
		glyph = "check",
		title = message or noctalia.tr("empty.caught_up"),
		action = onSync ~= nil and noctalia.tr("empty.sync") or nil,
		onAction = onSync,
	})
end

function M.noFeeds(onOpen)
	return M.card({
		glyph = "rss",
		title = noctalia.tr("empty.no_feeds"),
		action = noctalia.tr("empty.open_newsblur"),
		onAction = onOpen,
	})
end

function M.paywall(onChooseFeed)
	return M.card({
		glyph = "star",
		title = noctalia.tr("paywall.title"),
		body = noctalia.tr("paywall.body"),
		action = noctalia.tr("paywall.choose_feed"),
		onAction = onChooseFeed,
	})
end

function M.error(message, onRetry)
	return M.card({
		glyph = "alert-circle",
		title = message or noctalia.tr("error.unexpected"),
		action = onRetry ~= nil and noctalia.tr("error.retry") or nil,
		onAction = onRetry,
		color = theme.error,
	})
end

return M
