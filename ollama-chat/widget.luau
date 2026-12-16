local glyph = noctalia.getConfig("glyph") or "brain"
local label = noctalia.getConfig("label") or "Ollama Chat"
local showGlyph = noctalia.getConfig("show_glyph") ~= false

function onClick()
	noctalia.togglePanel("gonzobonzogit/ollama-chat:drawer")
end

local function applyPresentation()
	barWidget.setTooltip("Chat with a model")

	if showGlyph then
		barWidget.setGlyph(glyph)
	end

	if barWidget.isVertical() then
		barWidget.setText("")
	else
		barWidget.setText(label)
	end
end

function onIpc(event, payload)
	if event == "toggle" then
		noctalia.togglePanel("gonzobonzogit/ollama-chat:drawer")
	elseif event == "settings" then
		noctalia.openSettings()
	end
end

applyPresentation()
