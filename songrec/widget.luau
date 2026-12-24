--!nonstrict
-- Bar widget: a music note plus the last recognized song.
-- Click asks the service to listen and opens the panel with the cover art.

local shared = require("./shared.luau")

local state = noctalia.state
local K = shared.K

local function tooltip()
	local result = state.get(K.result)
	if state.get(K.busy) then
		return { { key = "songrec", value = "listening..." } }
	end
	if type(result) ~= "table" then
		return { { key = "songrec", value = "click to identify the playing song" } }
	end
	local rows = { { key = shared.trackLabel(result), value = "" } }
	if result.album and result.album ~= "" then
		rows[#rows + 1] = { key = "album", value = result.album }
	end
	if result.genre and result.genre ~= "" then
		rows[#rows + 1] = { key = "genre", value = result.genre }
	end
	return rows
end

local function render()
	local result = state.get(K.result)
	local busy = state.get(K.busy)
	local err = state.get(K.error)

	local text = ""
	if noctalia.getConfig("show_title") ~= false and type(result) == "table" then
		text = shared.short(result.title or "", 22)
	end
	barWidget.setText(text)

	if busy then
		barWidget.setGlyphColor("warning")
	elseif err and type(result) ~= "table" then
		barWidget.setGlyphColor("on_surface_variant")
	elseif type(result) == "table" then
		barWidget.setGlyphColor("primary")
	else
		barWidget.setGlyphColor("on_surface_variant")
	end

	barWidget.setTooltip(tooltip())
end

function onClick()
	-- Listen first, then show the panel: the service publishes the result and
	-- the panel re-renders from shared state.
	shared.sendCmd("recognize")
	noctalia.togglePanel("nakedlittlezombie/songrec:panel")
end

function onIpc(event, _payload)
	if event == "refresh" then
		render()
	end
end

noctalia.state.watch(K.result, render)
noctalia.state.watch(K.busy, render)
noctalia.state.watch(K.error, render)
noctalia.setUpdateInterval(1000)
barWidget.setGlyph("music")
render()
