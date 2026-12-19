--!nonstrict
-- Bar widget: renders the service's snapshot, nothing more.
-- Click opens the review panel.

local snapshot = nil

local function render()
	barWidget.setGlyph("cards")
	if not snapshot then
		barWidget.setText("Anki…")
		return
	end
	if snapshot.status == "ok" and snapshot.text then
		barWidget.setText(snapshot.text)
		local tip = snapshot.deckName or "Anki"
		if snapshot.remaining and snapshot.remaining > 0 then
			tip = tip .. " · " .. tostring(snapshot.remaining) .. " left"
		end
		if snapshot.message then
			tip = tip .. "\n" .. snapshot.message
		end
		barWidget.setTooltip(tip)
	elseif snapshot.status == "offline" then
		barWidget.setText("Anki offline")
		barWidget.setTooltip(snapshot.message or "AnkiConnect unreachable. Is Anki running?")
	elseif snapshot.status == "unconfigured" then
		barWidget.setText("Anki: pick decks")
		barWidget.setTooltip(snapshot.message or "Choose decks in the plugin settings")
	elseif snapshot.status == "error" then
		barWidget.setText("Anki error")
		barWidget.setTooltip(snapshot.message or "Unknown error")
	else
		barWidget.setText(noctalia.getConfig("idle_text") or "No reviews")
		barWidget.setTooltip(snapshot.message or "Nothing due in the configured decks")
	end
end

noctalia.state.watch("anki_snapshot", function(value)
	snapshot = value
	render()
end)

function update()
	noctalia.setUpdateInterval(5000)
	if not snapshot then
		snapshot = noctalia.state.get("anki_snapshot")
	end
	render()
end

function onClick()
	noctalia.togglePanel("soundofthesky/anki-reviewer:review")
end
