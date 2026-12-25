--!nonstrict
-- Settings panel: switches for the touchpad options and a pointer speed
-- slider. It reads the niri config directly and sends every change to the
-- service, which is the only entry that writes (see service.luau).

local touchpad = require("./touchpad.luau")
local tr = noctalia.tr

local s = nil
local err = ""
local pending = nil -- id of the request we are waiting for
local closeButton = true

-- Rows shown in the panel. `invert` shows "off" as "Touchpad enabled".
local ROWS = {
	{ key = "off", label = "panel.enabled", invert = true },
	{ key = "disabled-on-external-mouse", label = "panel.disable_with_mouse" },
	{ key = "tap", label = "panel.tap" },
	{ key = "natural-scroll", label = "panel.natural_scroll" },
	{ key = "dwt", label = "panel.dwt" },
	{ key = "middle-emulation", label = "panel.middle_emulation" },
	{ key = "left-handed", label = "panel.left_handed" },
}

local render
local savedSpeed = nil -- pointer speed in the config (or last sent), percent
local sliderPct = nil -- slider value while the user changes it, percent

local function reload()
	local st, e = touchpad.read()
	s = st
	if st then
		savedSpeed = math.floor(st.speed * 100 + 0.5)
	else
		err = e or ""
	end
end

local function send(op, a, b)
	if pending then
		return false
	end
	err = ""
	pending = touchpad.request(op, a, b)
	render()
	return true
end

-- Send the slider value (whole percent, so no decimal separator is involved)
-- unless it is already what the config holds.
local function saveSpeed()
	if not s then
		return
	end
	local pct = sliderPct
	if pct == nil or pct == savedSpeed then
		sliderPct = nil
		return
	end
	if send("speed", tostring(pct)) then
		savedSpeed = pct
	end
end

-- Re-read the config outside of a watch callback (those run under a tight
-- budget): an async read calls back once the watcher has returned.
local function later(fn)
	if not noctalia.readFileAsync(touchpad.configPath(), function()
		fn()
	end) then
		fn()
	end
end

-- The service reports back when a request is done (ours or anyone's);
-- re-read the config so the panel also follows changes made elsewhere.
noctalia.state.watch(touchpad.KEY_RESULT, function(value)
	local id, e = touchpad.parseResult(value)
	if id and id == pending then
		pending = nil
		if e and e ~= "" then
			err = e
			sliderPct = nil
		end
	end
	later(function()
		reload()
		-- A slider value skipped while the request was in flight is sent now.
		if not pending and sliderPct ~= nil then
			saveSpeed()
		end
		render()
	end)
end)

noctalia.state.watch(touchpad.KEY_ENABLED, function()
	if not pending then
		later(function()
			reload()
			render()
		end)
	end
end)

render = function()
	local busy = pending ~= nil
	local body = {}
	if s == nil then
		table.insert(body, ui.label({ text = err ~= "" and err or tr("panel.loading"), color = "on_surface_variant" }))
	else
		for _, row in ipairs(ROWS) do
			local on = s[row.key] == true
			if row.key == "disabled-on-external-mouse" and s.suspended then
				on = true -- paused by a manual "turn on", comes back with the next "turn off"
			end
			if row.invert then
				on = not on
			end
			table.insert(
				body,
				ui.row({ gap = 12, align = "center" }, {
					ui.label({ text = tr(row.label), flexGrow = 1 }),
					ui.toggle({
						checked = on,
						enabled = not busy,
						onChange = function(v)
							local want = v == "true"
							if row.invert then
								want = not want
							end
							send("flag", row.key, want and "on" or "off")
						end,
					}),
				})
			)
		end
		if s.suspended then
			table.insert(body, ui.label({ text = tr("panel.mouse_paused"), color = "on_surface_variant" }))
		elseif s["disabled-on-external-mouse"] and s.mouse and not s.off then
			table.insert(body, ui.label({ text = tr("panel.mouse_active"), color = "on_surface_variant" }))
		end
		local pct = sliderPct or math.floor(s.speed * 100 + 0.5)
		table.insert(
			body,
			ui.column({ gap = 8 }, {
				ui.row({ align = "center", gap = 8 }, {
					ui.label({ text = tr("panel.speed", { value = pct }), flexGrow = 1 }),
					pct ~= 0 and ui.button({
						text = tr("panel.reset"),
						glyph = "restore",
						variant = "ghost",
						tooltip = tr("panel.reset_tooltip"),
						onClick = function()
							sliderPct = 0
							saveSpeed()
							render()
						end,
					}) or nil,
				}),
				ui.slider({
					min = -100,
					max = 100,
					step = 5,
					value = pct,
					onChange = function(v)
						sliderPct = math.floor(tonumber(v) or 0)
						render()
						-- Covers clicks on the track and the keyboard. While a
						-- request is in flight further values are skipped;
						-- onDragEnd sends the final one.
						saveSpeed()
					end,
					onDragEnd = function(_v)
						saveSpeed()
					end,
				}),
			})
		)
		if err ~= "" then
			table.insert(body, ui.label({ text = err, color = "error", maxLines = 6 }))
		end
	end

	local header = {
		ui.glyph({ name = "pointer" }),
		ui.label({ text = tr("name"), fontSize = 16, fontWeight = "bold", flexGrow = 1 }),
	}
	if closeButton then
		table.insert(header, ui.button({
			glyph = "close",
			variant = "ghost",
			onClick = function()
				panel.close()
			end,
		}))
	end

	panel.render(ui.column({ flexGrow = 1, gap = 16, align = "stretch" }, {
		ui.row({ align = "center", gap = 8 }, header),
		ui.scroll({ flexGrow = 1, gap = 14, align = "stretch" }, body),
	}))
end

function onOpen(_context)
	closeButton = noctalia.getSetting("shell.show_close_buttons") ~= false
	err = ""
	pending = nil
	sliderPct = nil
	reload()
	render()
end
