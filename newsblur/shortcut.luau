--!nonstrict
--!nolint FunctionUnused
-- shortcut.luau
-- Control-center tile: the unread state at a glance. Click opens the quick
-- panel (right-click, like the bar widget, opens the reader). The tile is lit
-- while there is unread news; it never talks to the network itself.

local function paint(meta)
	meta = type(meta) == "table" and meta or {}
	local counts = meta.counts or {}
	local unread = tonumber(counts.unread) or 0
	shortcut.setLabel(noctalia.tr("panel.quick.title"))
	shortcut.setIcon("rss")
	shortcut.setActive(meta.auth == "signed_in" and unread > 0)
	shortcut.setEnabled(meta.auth == "signed_in" or meta.auth == "expired")
end

paint(noctalia.state.get("nb.meta"))
noctalia.state.watch("nb.meta", paint)

function onClick()
	noctalia.togglePanel("snowballons/newsblur:quick")
end

function onRightClick()
	noctalia.togglePanel("snowballons/newsblur:reader")
end
