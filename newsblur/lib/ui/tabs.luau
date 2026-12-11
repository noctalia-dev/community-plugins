--!nonstrict
--!nolint FunctionUnused
-- lib/ui/tabs.luau
-- Unread / Focus / Saved. Focus has no exact count until its first page loads,
-- so it stays a bare label until then.

local M = {}

local function tabLabel(text, count)
	if type(count) == "number" and count > 0 then
		return text .. " " .. tostring(count)
	end
	return text
end

-- counts = { unread = n, focus = n|nil, saved = n }
function M.render(active, counts, onSelect)
	local list = counts or {}
	return ui.row({ gap = 4, align = "center" }, {
		ui.button({
			text = tabLabel(noctalia.tr("tabs.unread"), list.unread),
			variant = "ghost",
			controlSize = "sm",
			selected = active == "unread",
			onClick = function()
				onSelect("unread")
			end,
		}),
		ui.button({
			text = tabLabel(noctalia.tr("tabs.focus"), list.focus),
			variant = "ghost",
			controlSize = "sm",
			selected = active == "focus",
			onClick = function()
				onSelect("focus")
			end,
		}),
		ui.button({
			text = tabLabel(noctalia.tr("tabs.saved"), list.saved),
			variant = "ghost",
			controlSize = "sm",
			selected = active == "saved",
			onClick = function()
				onSelect("saved")
			end,
		}),
	})
end

M.tabLabel = tabLabel

return M
