--!nonstrict
-- Bar widget: strata icon + short model id while an instance is up.
-- Click opens the overview panel, which doubles as the profile selector;
-- right-click is bound to the same panel in the manifest ([widget.actions]).

local shared = require("./shared.luau")

local state = noctalia.state
local K = shared.K

local function buildTooltip()
	local busy = state.get(K.busy)
	if busy then
		return { { key = "strata", value = "operation in progress..." } }
	end
	local snap = state.get(K.snapshot)
	local running = state.get(K.running)
	local inst = (snap and snap.ok and snap.data and snap.data.instance) or nil
	if type(inst) ~= "table" then
		return { { key = "strata", value = "stopped - click to open the panel" } }
	end
	local rows = {}
	rows[#rows + 1] = { key = "state", value = tostring(inst.state or "?") }
	local model = snap.data.model
	if type(model) == "table" and type(model.id) == "string" then
		rows[#rows + 1] = { key = "model", value = model.id }
	end
	local work = snap.data.work
	if type(work) == "table" then
		rows[#rows + 1] = {
			key = "work",
			value = tostring(work.active or 0) .. " active, " .. tostring(work.queued or 0) .. " queued",
		}
	end
	local devices = snap.data.devices
	if type(devices) == "table" and type(devices[1]) == "table" then
		local d = devices[1]
		if type(d.mem_used) == "number" and type(d.mem_total) == "number" then
			rows[#rows + 1] =
				{ key = "vram", value = shared.fmtBytes(d.mem_used) .. " / " .. shared.fmtBytes(d.mem_total) }
		end
	end
	if type(running) == "table" and type(running.profile) == "string" then
		rows[#rows + 1] = { key = "profile", value = running.profile }
	end
	return rows
end

-- The bar icon is the plugin's own PNG (three stacked bars), drawn at the text
-- height so it sits level with the model name.
local ICON_SIZE = 16
local iconSet = false

local function render()
	local snap = state.get(K.snapshot)
	local inst = (snap and snap.ok and snap.data and snap.data.instance) or nil
	-- Set once: the shell keeps the image and reloads it when the file changes.
	if not iconSet then
		local path = shared.iconPath()
		if path then
			barWidget.setImage(path, true, ICON_SIZE, ICON_SIZE)
			iconSet = true
		end
	end
	if type(inst) ~= "table" then
		barWidget.clearTooltip()
		barWidget.setText("")
		barWidget.setGlyphColor("on_surface_variant")
		return
	end
	local model = snap.data.model
	local id = (type(model) == "table") and model.id or nil
	-- Opt-in setting: hide the model name so the bar shows only the icon.
	if noctalia.getConfig("hide_model_name") then
		barWidget.setText("")
	else
		barWidget.setText(shared.shortModel(id, 18))
	end
	barWidget.setTooltip(buildTooltip())
	-- Glyph color carries the state; text keeps the theme default.
	barWidget.setGlyphColor(if inst.state == "ready" then "primary" else "warning")
end

function onClick()
	-- Always open the panel; start/stop lives there (profile selector).
	noctalia.togglePanel("nakedlittlezombie/strata:panel")
end

function onIpc(event, _payload)
	if event == "refresh" then
		render()
	end
end

noctalia.state.watch(K.snapshot, render)
noctalia.state.watch(K.running, render)
noctalia.state.watch(K.busy, render)
noctalia.setUpdateInterval(1000)
render()
