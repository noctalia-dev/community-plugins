--!nonstrict
-- Review panel, two steps like Anki itself:
--   front + Bury/Suspend + one big "Show answer" button
--   back  + Bury/Suspend + Wrong / Hard / Good / Easy
-- Buttons send a command to the queue service, the only entry that
-- talks to AnkiConnect. Commands carry the card id they were pressed
-- for, so a stale panel can never grade the wrong card.

local snapshot = nil
local seq = 0
local revealedFor = nil -- cardId whose back is currently shown

local function send(action, ease)
	if not snapshot or not snapshot.cardId or snapshot.busy then
		return
	end
	seq = seq + 1
	noctalia.state.set("anki_command", {
		seq = os.time() * 1000 + seq,
		at = os.time(),
		action = action,
		ease = ease,
		cardId = snapshot.cardId,
	})
end

function showAnswer()
	if snapshot and snapshot.cardId then
		revealedFor = snapshot.cardId
		render()
	end
end

function bury()
	send("bury", nil)
end

function suspend()
	send("suspend", nil)
end

function wrong()
	send("answer", 1)
end

function hard()
	send("answer", 2)
end

function good()
	send("answer", 3)
end

function easy()
	send("answer", 4)
end

local function button(text, variant, onClick, enabled)
	return ui.button({
		text = text,
		variant = variant,
		enabled = enabled,
		onClick = onClick,
		flexGrow = 1,
		controlSize = "lg",
	})
end

function render()
	local children = {}

	if snapshot and snapshot.status == "ok" and snapshot.cardId then
		local enabled = not snapshot.busy
		local revealed = revealedFor == snapshot.cardId

		table.insert(children, ui.label({
			text = revealed and (snapshot.answer or snapshot.text or "") or (snapshot.text or ""),
			fontSize = 22,
			textAlign = "center",
			maxLines = 4,
		}))
		if snapshot.remaining and snapshot.remaining > 0 then
			table.insert(children, ui.label({
				text = tostring(snapshot.remaining) .. " left"
					.. (snapshot.deckName and (" · " .. snapshot.deckName) or ""),
				textAlign = "center",
			}))
		end
		table.insert(children, ui.row({ gap = 8 }, {
			button("Bury", "secondary", "bury", enabled),
			button("Suspend", "destructive", "suspend", enabled),
		}))
		if revealed then
			table.insert(children, ui.row({ gap = 8 }, {
				button("Wrong", "destructive", "wrong", enabled),
				button("Hard", "outline", "hard", enabled),
				button("Good", "primary", "good", enabled),
				button("Easy", "default", "easy", enabled),
			}))
		else
			table.insert(children, ui.row({ gap = 8 }, {
				button("Show answer", "primary", "showAnswer", enabled),
			}))
		end
	else
		local message = "Nothing due."
		if snapshot and snapshot.message then
			message = snapshot.message
		elseif snapshot and snapshot.status == "offline" then
			message = "AnkiConnect unreachable. Is Anki running?"
		elseif snapshot and snapshot.status == "unconfigured" then
			message = "Choose decks in Settings → Plugins → Anki Reviewer."
		end
		table.insert(children, ui.label({ text = message, textAlign = "center", maxLines = 4 }))
	end

	if snapshot and snapshot.message and snapshot.status == "ok" then
		table.insert(children, ui.label({ text = snapshot.message, textAlign = "center", maxLines = 2 }))
	end

	-- No align="center" on the column: children stretch to full width,
	-- which is what makes the buttons span the panel. Panel height is
	-- content-sized in the manifest, so there is no dead space below.
	panel.render(ui.column({ gap = 10, padding = 12 }, children))
end

noctalia.state.watch("anki_snapshot", function(value)
	snapshot = value
	-- revealedFor holds a card id, so a new card automatically starts
	-- on its front; no reset needed here.
	render()
end)

function onOpen(_context)
	snapshot = noctalia.state.get("anki_snapshot") or snapshot
	revealedFor = nil
	render()
end

function update()
	render()
end
