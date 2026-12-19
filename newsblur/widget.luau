--!nonstrict
--!nolint FunctionUnused
-- widget.luau
-- Bar glyph with the unread count (ps + nt, never ng), plus a tooltip with the
-- three counts and the honest sync status. Click opens the quick panel.
barWidget.setGlyph("rss")

local function countText(meta)
	if meta.auth == "expired" then
		return "!"
	end
	if meta.auth == "signed_out" then
		return ""
	end
	if noctalia.getConfig("show_badge") == false then
		return ""
	end
	local counts = meta.counts or {}
	local unread = tonumber(counts.unread) or 0
	if unread <= 0 then
		return ""
	end
	if unread > 999 then
		return "999+"
	end
	return tostring(unread)
end

local function statusText(meta)
	if meta.auth == "signed_out" then
		return noctalia.tr("widget.tooltip.signed_out")
	end
	if meta.auth == "expired" then
		return noctalia.tr("status.expired")
	end
	if meta.offline then
		return noctalia.tr("status.offline")
	end
	if meta.status == "rate_limited" then
		return noctalia.tr("status.rate_limited", { time = "…" })
	end
	if meta.syncedAt ~= nil and meta.syncedAt > 0 then
		local minutes = math.floor((noctalia.nowMs() - meta.syncedAt) / 60000)
		if minutes < 1 then
			return noctalia.tr("widget.tooltip.synced", { time = "0m" })
		end
		return noctalia.tr("widget.tooltip.synced", { time = tostring(minutes) .. "m" })
	end
	if meta.auth == "signed_in" then
		return noctalia.tr("status.idle")
	end
	return noctalia.tr("widget.tooltip.unknown")
end

local function paint(snapshot)
	local meta = type(snapshot) == "table" and snapshot or {}
	local counts = meta.counts or {}

	barWidget.setText(countText(meta))
	if meta.auth == "expired" then
		barWidget.setGlyphColor("error")
	elseif (tonumber(counts.unread) or 0) > 0 then
		barWidget.setGlyphColor("primary")
	else
		barWidget.setGlyphColor("on_surface_variant")
	end

	barWidget.setTooltip({
		{ key = noctalia.tr("widget.tooltip.unread"), value = tostring(tonumber(counts.unread) or 0) },
		{ key = noctalia.tr("widget.tooltip.focus"), value = tostring(tonumber(counts.focus) or "—") },
		{ key = noctalia.tr("widget.tooltip.saved"), value = tostring(tonumber(counts.saved) or 0) },
		{ key = noctalia.tr("widget.tooltip.status"), value = statusText(meta) },
	})
end

paint(noctalia.state.get("nb.meta"))
noctalia.state.watch("nb.meta", paint)

-- The tooltip's "Synced 2m ago" goes stale on its own; repaint once a minute,
-- not on every tick.
local lastMinute = nil
function update()
	local minute = math.floor(noctalia.nowMs() / 60000)
	if minute == lastMinute then
		return
	end
	lastMinute = minute
	paint(noctalia.state.get("nb.meta"))
end

function onClick()
	noctalia.togglePanel("snowballons/newsblur:quick")
end

function onRightClick()
	noctalia.togglePanel("snowballons/newsblur:reader")
end
