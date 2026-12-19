--!nonstrict
-- lib/ui/footer.luau
-- Key hints plus the honest status line. The status is chrome, not a toast:
-- "Offline · showing cache", "3 read marks waiting", "Slow down · retry 4m".
local theme = require("./theme.luau")

local M = {}

-- Kept local so this module needs no parent-directory require.
local function countdown(targetMs, nowMs)
	local seconds = math.max(0, math.floor(((tonumber(targetMs) or 0) - (tonumber(nowMs) or 0)) / 1000))
	if seconds < 60 then
		return tostring(seconds) .. "s"
	end
	return tostring(math.ceil(seconds / 60)) .. "m"
end

local function ago(stampMs, nowMs)
	local stamp = tonumber(stampMs)
	if stamp == nil or stamp <= 0 then
		return nil
	end
	local seconds = math.max(0, math.floor(((tonumber(nowMs) or 0) - stamp) / 1000))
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

-- meta = published nb.meta snapshot
function M.status(meta)
	if type(meta) ~= "table" then
		return nil, theme.muted
	end
	if meta.auth == "signed_out" then
		return noctalia.tr("empty.sign_in"), theme.muted
	end
	if meta.auth == "expired" then
		return noctalia.tr("status.expired"), theme.error
	end
	if meta.auth == "signing_in" then
		return noctalia.tr("status.signing_in"), theme.muted
	end
	if meta.status == "rate_limited" then
		local retry = nil
		if (tonumber(meta.retryAt) or 0) > 0 then
			retry = countdown(meta.retryAt, noctalia.nowMs())
		end
		if retry ~= nil then
			return noctalia.tr("status.rate_limited", { time = retry }), theme.warning
		end
		return noctalia.tr("error.rate_limit"), theme.warning
	end
	if meta.offline then
		return noctalia.tr("status.offline"), theme.warning
	end
	local queue = meta.queue or {}
	local reads = tonumber(queue.reads) or 0
	local stars = tonumber(queue.stars) or 0
	if reads > 0 or stars > 0 then
		return noctalia.tr("status.queued", { reads = reads, stars = stars }), theme.warning
	end
	if meta.status == "syncing" then
		return noctalia.tr("status.syncing"), theme.muted
	end
	if meta.status == "error" then
		return meta.message or noctalia.tr("status.error"), theme.error
	end
	if meta.syncedAt ~= nil and meta.syncedAt > 0 then
		local since = ago(meta.syncedAt, noctalia.nowMs())
		if since ~= nil then
			return noctalia.tr("status.synced", { time = since }), theme.muted
		end
	end
	return nil, theme.muted
end

function M.render(hints, meta)
	local status, color = M.status(meta)
	local right = {}
	if status ~= nil then
		right[#right + 1] = ui.label({
			text = status,
			fontSize = theme.metaSize,
			color = color,
			maxLines = 1,
			maxWidth = 210,
		})
	end
	return ui.column({ gap = 4, paddingV = 4 }, {
		ui.row({ gap = 8, align = "center", justify = "space_between" }, {
			ui.label({
				text = hints,
				fontSize = theme.metaSize,
				color = theme.muted,
				maxLines = 2,
				flexGrow = 1,
			}),
			ui.row({ gap = 6, align = "center" }, right),
		}),
		ui.label({
			text = noctalia.tr("attribution"),
			fontSize = 10,
			color = "outline_variant",
			maxLines = 1,
		}),
	})
end

return M
