--!nonstrict
-- widget.luau (Phase 1)
-- Bar glyph that opens the manager panel and carries the overdue count. The bar
-- never takes keyboard focus, so this only toggles the panel; the count is the
-- companion signal for reminders, which are toast-only.
barWidget.setGlyph("checklist")
barWidget.setTooltip(noctalia.tr("widget.tooltip"))

local function paint(snap)
	local n = 0
	if type(snap) == "table" and type(snap.counts) == "table" then
		n = tonumber(snap.counts.overdue) or 0
	end
	barWidget.setText(n > 0 and tostring(n) or "")
end

-- state.watch only fires on later changes; seed from the published snapshot so
-- the badge is correct as soon as the widget loads.
paint(noctalia.state.get("todoist"))
noctalia.state.watch("todoist", paint)

function onClick()
	noctalia.togglePanel("snowballons/todoist-manager:manager")
end
