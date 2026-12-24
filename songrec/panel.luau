--!nonstrict
-- Panel: the recognition result (cover art, artist, album) and the history.
-- Open it with: noctalia msg panel-toggle nakedlittlezombie/songrec:panel
--
-- Every string the service publishes arrives through noctalia.state, so the
-- panel holds no recognition state of its own.

local shared = require("./shared.luau")

local state = noctalia.state
local K = shared.K

local COVER = 128
local showClose = true

-- Forward declaration: the control callbacks below re-render the panel.
local render

local function caption(text)
	return ui.label({ text = text, color = "on_surface_variant", fontSize = 10, fontWeight = "semibold" })
end

local function card(children, key)
	return ui.column({
		key = key,
		gap = 8,
		padding = 10,
		radius = 8,
		fill = "surface_container",
		border = "outline_variant",
		borderWidth = 1,
	}, children)
end

local function openUrl(url)
	if type(url) == "string" and url ~= "" then
		noctalia.runAsync({ "xdg-open", url })
	end
end

local function searchYouTube(result)
	local url = shared.youtubeUrl(result)
	if url then
		openUrl(url)
	end
end

local function coverBox(result)
	if type(result) == "table" and type(result.cover_path) == "string" then
		return ui.image({
			key = "cover",
			path = result.cover_path,
			width = COVER,
			height = COVER,
			radius = 6,
			fit = "cover",
		})
	end
	return nil
end

-- A missing cover keeps the layout steady with a glyph in the same box.
local function coverSlot(result)
	local image = coverBox(result)
	if image then
		return image
	end
	return ui.column({
		key = "cover-slot",
		width = COVER,
		height = COVER,
		align = "center",
		justify = "center",
		fill = "surface_container_high",
		radius = 6,
	}, {
		ui.glyph({ name = "disc", size = 40, color = "on_surface_variant" }),
	})
end

local function resultCard(busy, result, err)
	if busy then
		return card({
			ui.row({ gap = 10, align = "center" }, {
				ui.glyph({ name = "loader", size = 18, color = "primary" }),
				ui.label({ text = "Listening…", fontSize = 14, fontWeight = "semibold", flexGrow = 1 }),
			}),
			ui.label({
				text = "Keep the song playing for a few seconds while SongRec records it.",
				color = "on_surface_variant",
				fontSize = 11,
				maxLines = 2,
			}),
		}, "result-listening")
	end

	if type(result) ~= "table" then
		local kids = {
			ui.label({
				text = err or "Press Listen to identify the song playing on your speakers.",
				color = err and "error" or "on_surface_variant",
				fontSize = 12,
				maxLines = 3,
			}),
			ui.row({ gap = 8, align = "center" }, {
				ui.button({
					key = "listen-empty",
					text = "Listen",
					glyph = "music",
					variant = "default",
					controlSize = "sm",
					onClick = function()
						shared.sendCmd("recognize")
						render()
					end,
				}),
			}),
		}
		return card(kids, "result-empty")
	end

	local details = {
		ui.label({ text = result.title, fontSize = 15, fontWeight = "bold", maxLines = 2 }),
		ui.label({ text = result.artist, color = "primary", fontSize = 12, maxLines = 1 }),
	}
	if result.album and result.album ~= "" then
		details[#details + 1] = ui.label({
			text = result.album,
			color = "on_surface_variant",
			fontSize = 11,
			maxLines = 1,
		})
	end
	if result.genre and result.genre ~= "" then
		details[#details + 1] = caption(result.genre)
	end
	-- The buttons sit below the cover, on their own full-width row: next to the
	-- text they are wider than the space the cover leaves.
	local actions = ui.row({ gap = 8, align = "center" }, {
		ui.button({
			key = "search-youtube",
			text = "Search on YouTube",
			glyph = "brand-youtube",
			variant = "secondary",
			controlSize = "sm",
			onClick = function()
				searchYouTube(result)
			end,
		}),
		ui.button({
			key = "listen-again",
			text = "Listen again",
			glyph = "refresh",
			variant = "ghost",
			controlSize = "sm",
			onClick = function()
				shared.sendCmd("recognize")
				render()
			end,
		}),
	})

	return card({
		ui.row({ gap = 12, align = "start" }, {
			coverSlot(result),
			ui.column({ gap = 6, align = "stretch", flexGrow = 1 }, details),
		}),
		actions,
	}, "result-card")
end

-- The audio input list is published by the service; the first option is the
-- default output monitor, so speakers work without any setup.
local function deviceRow()
	local devices = state.get(K.devices)
	local current = state.get(K.device) or ""
	local labels = { "Default output monitor" }
	local ids = { "" }
	if type(devices) == "table" then
		for _, device in ipairs(devices) do
			if type(device) == "table" and type(device.id) == "string" then
				labels[#labels + 1] = device.label ~= "" and device.label or device.id
				ids[#ids + 1] = device.id
			end
		end
	end
	local selectedIndex = 0
	for index, id in ipairs(ids) do
		if id == current then
			selectedIndex = index - 1
		end
	end
	return ui.row({ key = "device-row", gap = 8, align = "center" }, {
		ui.glyph({ name = "microphone", size = 14, color = "on_surface_variant" }),
		ui.select({
			key = "device-select",
			options = labels,
			selectedIndex = selectedIndex,
			flexGrow = 1,
			onChange = function(index, _text)
				local picked = ids[(tonumber(index) or 0) + 1]
				if picked ~= nil then
					shared.sendCmd("device", picked)
				end
				render()
			end,
		}),
	})
end

local function historyRow(item, index)
	local when = ""
	if type(item.at) == "number" then
		when = noctalia.formatTime("%H:%M", math.floor(item.at / 1000))
	end
	return ui.row({
		key = "history-" .. tostring(index),
		gap = 10,
		align = "center",
		onClick = function()
			searchYouTube(item)
			render()
		end,
	}, {
		ui.label({ text = when, color = "on_surface_variant", fontSize = 10, width = 42 }),
		ui.label({
			text = shared.trackLabel(item),
			fontSize = 12,
			maxLines = 1,
			flexGrow = 1,
		}),
		ui.glyph({ name = "brand-youtube", size = 13, color = "on_surface_variant" }),
	})
end

local function historyCard(history)
	local kids = {}
	if type(history) == "table" and #history > 0 then
		for index, item in ipairs(history) do
			if index > 1 then
				kids[#kids + 1] =
					ui.separator({ key = "hist-sep-" .. tostring(index), thickness = 1, color = "outline_variant" })
			end
			kids[#kids + 1] = historyRow(item, index)
		end
		kids[#kids + 1] = ui.button({
			key = "clear-history",
			text = "Clear history",
			glyph = "trash",
			variant = "ghost",
			controlSize = "sm",
			onClick = function()
				shared.sendCmd("clear")
				render()
			end,
		})
	else
		kids[#kids + 1] = ui.label({
			text = "Nothing recognized yet.",
			color = "on_surface_variant",
			fontSize = 12,
		})
	end
	return card(kids, "history-card")
end

render = function()
	local result = state.get(K.result)
	local history = state.get(K.history)
	local busy = state.get(K.busy)
	local err = state.get(K.error)

	local header = {
		ui.row({ gap = 8, align = "center", flexGrow = 1 }, {
			ui.glyph({ name = "disc", size = 22, color = "primary" }),
			ui.label({ text = "SongRec", fontSize = 20, fontWeight = "bold" }),
		}),
	}
	if showClose then
		header[#header + 1] = ui.button({
			key = "close",
			glyph = "x",
			variant = "ghost",
			controlSize = "sm",
			onClick = function()
				panel.close()
			end,
		})
	end

	panel.render(ui.column({ flexGrow = 1, gap = 12 }, {
		ui.row({ gap = 8, align = "center", justify = "space_between" }, header),
		deviceRow(),
		ui.scroll({ flexGrow = 1, gap = 10 }, {
			caption("Recognition results"),
			resultCard(busy, result, err),
			caption("Recognition history"),
			historyCard(history),
		}),
	}))
end

function onOpen(_context)
	showClose = noctalia.getSetting("shell.show_close_buttons") ~= false
	-- Ask for a fresh device list: a headset plugged in since boot shows up here.
	shared.sendCmd("devices")
	render()
end

function onClose()
	-- Nothing to persist: the service owns the history.
end

noctalia.state.watch(K.result, render)
noctalia.state.watch(K.busy, render)
noctalia.state.watch(K.error, render)
noctalia.state.watch(K.history, render)
noctalia.state.watch(K.devices, render)
noctalia.state.watch(K.device, render)
