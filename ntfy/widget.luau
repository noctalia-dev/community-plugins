--!nonstrict

local unreadByTopic = {}

local function render()
	local total = 0
	for _, count in pairs(unreadByTopic) do
		total += tonumber(count) or 0
	end

	barWidget.setGlyph("message-circle")
	barWidget.setText(total > 0 and tostring(math.min(total, 99)) or "")
	barWidget.setTooltip(total > 0
		and noctalia.tr("widget.unread", { count = total })
		or noctalia.tr("widget.tooltip"))
end

noctalia.setUpdateInterval(60000)
noctalia.state.watch("ntfy.unread", function(value)
	unreadByTopic = type(value) == "table" and value or {}
	render()
end)

function update()
	render()
end

function onClick()
	noctalia.togglePanel("plucafs/ntfy:chat")
end
