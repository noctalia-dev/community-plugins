--!nonstrict
-- Strata overview panel: a monitor-style dashboard (header, model state strip,
-- a grid of bordered metric tiles, recent requests) plus the profile selector
-- with Start/Stop. Everything is rendered from noctalia.state (written by the
-- service); re-renders happen on state change, and on second ticks while the
-- panel is open.

local shared = require("./shared.luau")

local state = noctalia.state
local K = shared.K

-- Headings, chips and bars use the desktop palette's accent role, so the panel
-- follows the active theme. ACCENT_DIM tones it down for rules.
local ACCENT = "primary"
local ACCENT_DIM = "primary/0.4"
local CARD_FILL = "surface_container/0.45"
local CARD_BORDER = "outline_variant"
local STATES = { "Idle", "Reading", "Generating", "Queued", "Error" }

local open = false
-- Manual profile selection for the selector; nil = auto (running, then default).
local selected: string? = nil
-- A preset waiting for the second delete click; nil = no delete pending.
local pendingDelete: string? = nil
local render -- forward declaration; the select handler re-renders on change
-- Position of the loading bar's moving fill (0..1), advanced by frame ticks.
local loadingPhase = 0
local animating = false

local function clamp01(v)
	if type(v) ~= "number" then
		return 0
	end
	if v < 0 then
		return 0
	elseif v > 1 then
		return 1
	end
	return v
end

local function fmtTime(secs)
	if type(secs) ~= "number" then
		return "-"
	end
	return noctalia.formatTime("%H:%M:%S", math.floor(secs))
end

-- One request's decode speed, in tokens per second.
local function requestSpeed(r)
	local out, ms = r.output_tokens, r.decode_ms
	if type(out) == "number" and type(ms) == "number" and ms > 0 and out >= 2 then
		return out / (ms / 1000)
	end
	return nil
end

-- Colour a 0..1 fill by how full it is (memory-style thresholds).
local function memColor(frac)
	if frac >= 0.97 then
		return "error"
	elseif frac >= 0.9 then
		return "warning"
	end
	return ACCENT
end

-- Colour a GPU temperature in °C.
local function tempColor(t)
	if t >= 85 then
		return "error"
	elseif t >= 75 then
		return "warning"
	end
	return ACCENT
end

local function caption(text, size)
	return ui.label({ text = text, color = "on_surface_variant", fontSize = size or 10, fontWeight = "semibold" })
end

local function bar(frac, color, height)
	return ui.progress({
		progress = clamp01(frac),
		fill = color or ACCENT,
		track = "on_surface/0.10",
		radius = 6,
		height = height or 12,
	})
end

-- Utilization bars run from white at no load to the theme's primary (accent)
-- color at full load, so a filling tile reads as pressure without a legend and
-- matches the rest of the shell. A single ui.progress control takes one fill
-- color and draws the cleanest bar, so the whole bar takes the color of its own
-- level.

local function hexParts(hex)
	hex = tostring(hex or ""):gsub("#", "")
	if #hex ~= 6 then
		return nil
	end
	return tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16)
end

local function mix(from, to, t)
	return math.floor(from + (to - from) * t + 0.5)
end

local function gradientBar(frac, height)
	local fill = clamp01(frac or 0)
	height = height or 12
	local lr, lg, lb = 255, 255, 255
	local hr, hg, hb = hexParts(noctalia.getColor("primary") or "#8aa6f0")
	if not hr then
		hr, hg, hb = 138, 166, 240
	end
	local color = string.format("#%02x%02x%02x", mix(lr, hr, fill), mix(lg, hg, fill), mix(lb, hb, fill))
	return ui.progress({
		progress = fill,
		fill = color,
		track = "on_surface/0.10",
		radius = math.floor(height / 2),
		height = height,
	})
end

-- The panel's title icon: the Strata mark (three stacked rounded bars) drawn from
-- boxes, so it keeps the logo shape and takes the theme accent color. Glyphs of
-- the same shape are thin lines at this size, and a PNG cannot be tinted with an
-- arbitrary palette role.
local function logo(size)
	local barHeight = math.max(3, math.floor(size * 0.19 + 0.5))
	local gap = math.max(2, math.floor(size * 0.125 + 0.5))
	local function slab(ratio)
		return ui.box({
			width = math.floor(size * ratio + 0.5),
			height = barHeight,
			radius = math.floor(barHeight / 2),
			fill = ACCENT,
		})
	end
	return ui.column({ key = "logo", gap = gap, align = "center" }, {
		slab(0.5),
		slab(1),
		slab(0.5),
	})
end

-- A saved launch preset is a profile named "launch-<slug>"; show the name the
-- preset was saved under (strata keeps its caps and spaces), not the slug.
local function isPreset(id)
	return type(id) == "string" and id:sub(1, 7) == "launch-"
end

local function presetName(id)
	local presets = state.get(K.presets)
	if presets and presets.ok and type(presets.data) == "table" then
		local name = presets.data[id]
		if type(name) == "string" and name ~= "" then
			return name
		end
	end
	return (tostring(id):gsub("^launch%-", ""))
end

-- A bordered tile, the reference dashboard's basic unit.
local function card(children, opts)
	opts = opts or {}
	return ui.column({
		key = opts.key,
		gap = 4,
		padding = 8,
		radius = 6,
		fill = CARD_FILL,
		border = CARD_BORDER,
		borderWidth = 1,
		flexGrow = opts.flexGrow,
	}, children)
end

-- A metric tile: dim name, big value, dim sub-line, optional bar.
local function tile(name, value, sub, frac, color, grow)
	local kids = {
		caption(name),
		ui.label({ text = value, color = "on_surface", fontSize = 15, fontWeight = "bold", maxLines = 1 }),
	}
	if sub then
		kids[#kids + 1] = ui.label({ text = sub, color = "on_surface_variant", fontSize = 10, maxLines = 1 })
	end
	if frac then
		kids[#kids + 1] = gradientBar(frac)
	end
	return card(kids, { flexGrow = if grow == false then nil else 1 })
end

-- Two tiles side by side, equal width.
local function tileRow(a, b)
	return ui.row({ gap = 8, align = "stretch" }, { a, b })
end

-- Sum the cards' memory and power, take the busiest load and the hottest card.
local function deviceTotals(snap)
	local devices = snap.data.devices
	if type(devices) ~= "table" or #devices == 0 then
		return nil
	end
	local t = {
		count = 0,
		mem_used = 0,
		mem_total = 0,
		util = nil,
		temp = nil,
		power = 0,
		power_limit = 0,
		gen = nil,
		width = nil,
		gen_max = nil,
		width_max = nil,
		name = nil,
	}
	for _, d in ipairs(devices) do
		if type(d) == "table" then
			t.count = t.count + 1
			t.name = t.name or d.name
			if type(d.mem_used) == "number" then
				t.mem_used = t.mem_used + d.mem_used
			end
			if type(d.mem_total) == "number" then
				t.mem_total = t.mem_total + d.mem_total
			end
			if type(d.util) == "number" and (t.util == nil or d.util > t.util) then
				t.util = d.util
			end
			if type(d.temp) == "number" and (t.temp == nil or d.temp > t.temp) then
				t.temp = d.temp
			end
			if type(d.power) == "number" then
				t.power = t.power + d.power
			end
			if type(d.power_limit) == "number" then
				t.power_limit = t.power_limit + d.power_limit
			end
			if type(d.pcie_gen) == "number" then
				t.gen = t.gen or d.pcie_gen
			end
			if type(d.pcie_gen_max) == "number" then
				t.gen_max = t.gen_max or d.pcie_gen_max
			end
			if type(d.pcie_width) == "number" then
				t.width = t.width or d.pcie_width
			end
			if type(d.pcie_width_max) == "number" then
				t.width_max = t.width_max or d.pcie_width_max
			end
		end
	end
	if t.count == 0 then
		return nil
	end
	return t
end

-- Idle / Reading / Generating / Queued / Error, as the reference strip shows them.
local function modelState(snap, inst, err)
	if err then
		return "Error"
	end
	if type(inst) ~= "table" then
		return nil
	end
	if inst.state ~= "ready" then
		return "Loading"
	end
	local work = snap.data.work
	if type(work) == "table" and (work.active or 0) > 0 then
		local rates = snap.data.rates
		if type(rates) == "table" and rates.answer_tok_s == nil and rates.prefill_tok_s ~= nil then
			return "Reading"
		end
		return "Generating"
	end
	if type(work) == "table" and (work.queued or 0) > 0 then
		return "Queued"
	end
	return "Idle"
end

-- Prompt + generated tokens of the last request, against the model's context.
local function contextFill(snap)
	local model = snap.data.model
	local total = (type(model) == "table") and model.context or nil
	if type(total) ~= "number" or total <= 0 then
		return nil, nil
	end
	local recent = snap.data.recent
	local used = nil
	if type(recent) == "table" and type(recent[1]) == "table" then
		local p, out = recent[1].prompt_tokens, recent[1].output_tokens
		if type(p) == "number" then
			used = p + ((type(out) == "number") and out or 0)
		end
	end
	return used, total
end

local function stateCard(snap, st)
	local chips = {}
	for _, name in ipairs(STATES) do
		local active = (name == st)
		chips[#chips + 1] = ui.label({
			text = if active then "[" .. name .. "]" else name,
			color = if active then ACCENT else "on_surface_variant",
			fontSize = 10,
			fontWeight = if active then "bold" else "normal",
		})
	end

	local used, total = contextFill(snap)
	local frac = (used and total) and used / total or 0
	local pct = (used and total) and shared.fmtPct(frac) or "-"
	local contextText
	if used and total then
		contextText = "context " .. shared.fmtContext(used) .. " / " .. shared.fmtContext(total) .. " · " .. pct
	elseif total then
		contextText = "context " .. shared.fmtContext(total)
	else
		contextText = "context -"
	end

	local counts = ""
	local totals = snap.data.totals
	if type(totals) == "table" then
		counts = shared.fmtInt(totals.prompt_tokens) .. " in · " .. shared.fmtInt(totals.output_tokens) .. " out tok"
	end

	local color = if st == "Error" then "error" elseif st == "Queued" then "warning" else ACCENT
	return card({
		ui.row({ gap = 6, align = "center" }, {
			caption("Model state", 10),
			ui.row({ gap = 6, align = "center" }, chips),
		}),
		bar(frac, color),
		ui.row({ gap = 8, align = "center", justify = "space_between" }, {
			ui.label({ text = contextText, color = "on_surface_variant", fontSize = 10, maxLines = 1 }),
			ui.label({ text = counts, color = "on_surface_variant", fontSize = 10, maxLines = 1 }),
		}),
	}, { key = "state-card" })
end

local function metricsGrid(snap)
	local d = deviceTotals(snap)
	local name = (d and d.name) and shared.shortModel(d.name, 20) or nil

	-- Speed: the live decode rate, else the last request's.
	local speed, speedSub = nil, "last request"
	local rates = snap.data.rates
	if type(rates) == "table" and type(rates.answer_tok_s) == "number" then
		speed = rates.answer_tok_s
		speedSub = "answer"
			.. (
				(type(rates.prefill_tok_s) == "number") and (" · prefill " .. shared.fmtRate(rates.prefill_tok_s))
				or ""
			)
	end
	local recent = snap.data.recent
	if speed == nil and type(recent) == "table" and type(recent[1]) == "table" then
		speed = requestSpeed(recent[1])
		speedSub = "last request"
	end
	local speedTile = tile("Speed", speed and string.format("%.1f tok/s", speed) or "-", speedSub)

	local util = (d and d.util) or nil
	local loadTile = tile(
		"GPU load",
		util ~= nil and (util .. "%") or "-",
		util ~= nil and name or "no reading",
		util and util / 100 or nil,
		ACCENT
	)

	local vramFrac = (d and d.mem_total > 0) and d.mem_used / d.mem_total or nil
	local vramTile = tile(
		"VRAM",
		vramFrac and shared.fmtBytes(d.mem_used) or "-",
		vramFrac and ("of " .. shared.fmtBytes(d.mem_total)) or "no reading",
		vramFrac,
		memColor(vramFrac or 0)
	)

	local temp = (d and d.temp) or nil
	local tempTile = tile(
		"GPU temp",
		temp ~= nil and (temp .. " °C") or "-",
		temp ~= nil and name or "no reading",
		temp and temp / 100 or nil,
		tempColor(temp or 0)
	)

	local powerFrac = (d and d.power_limit > 0) and d.power / d.power_limit or nil
	local powerTile = tile(
		"Power",
		powerFrac and string.format("%.0f W", d.power) or "-",
		powerFrac and string.format("of %.0f W limit", d.power_limit) or "no reading",
		powerFrac,
		ACCENT
	)

	local pcieFrac = (d and d.width_max and d.width_max > 0 and d.width) and d.width / d.width_max or nil
	local pcieTile = tile(
		"PCIe",
		(d and d.gen ~= nil and d.width ~= nil) and ("Gen" .. d.gen .. " x" .. d.width) or "-",
		(d and d.gen_max ~= nil and d.width_max ~= nil) and ("max Gen" .. d.gen_max .. " x" .. d.width_max)
			or "no reading",
		pcieFrac,
		ACCENT
	)

	local ram = snap.data.ram
	local ramFrac = (
		type(ram) == "table"
		and type(ram.used) == "number"
		and type(ram.total) == "number"
		and ram.total > 0
	)
			and ram.used / ram.total
		or nil
	local ramTile = tile(
		"System RAM",
		ramFrac and shared.fmtBytes(ram.used) or "-",
		ramFrac and ("of " .. shared.fmtBytes(ram.total) .. " · " .. shared.fmtPct(ramFrac)) or "no reading",
		ramFrac,
		memColor(ramFrac or 0),
		false
	)

	return ui.column({ gap = 8, align = "stretch" }, {
		tileRow(speedTile, loadTile),
		tileRow(vramTile, tempTile),
		tileRow(powerTile, pcieTile),
		ramTile,
	})
end

local function cell(text, width, color, align)
	return ui.label({
		text = tostring(text),
		width = width,
		color = color or "on_surface",
		fontSize = 10,
		maxLines = 1,
		textAlign = align,
	})
end

local function recentCard(snap)
	local kids = { caption("Recent requests") }
	local recent = snap.data.recent
	if type(recent) ~= "table" or #recent == 0 then
		kids[#kids + 1] = ui.label({ text = "no requests yet", color = "on_surface_variant", fontSize = 11 })
		return card(kids, { key = "recent-card" })
	end
	kids[#kids + 1] = ui.row({ gap = 6, align = "center" }, {
		cell("TIME", 60, "on_surface_variant"),
		cell("STATE", 56, "on_surface_variant"),
		cell("IN", 48, "on_surface_variant", "end"),
		cell("OUT", 48, "on_surface_variant", "end"),
		cell("TOK/S", 60, "on_surface_variant", "end"),
		cell("SEC", 44, "on_surface_variant", "end"),
	})
	local shown = 0
	for _, r in ipairs(recent) do
		if type(r) == "table" and shown < 6 then
			shown = shown + 1
			local finish = r.finish
			local stopped = finish == "error" or finish == "cancelled" or finish == "abort"
			local speed = requestSpeed(r)
			kids[#kids + 1] = ui.row({ key = "req-" .. tostring(r.id), gap = 6, align = "center" }, {
				cell(fmtTime(r.time), 60, "on_surface_variant"),
				cell(if stopped then "Stopped" else "Done", 56, if stopped then "error" else "success"),
				cell(shared.fmtInt(r.prompt_tokens), 48, "on_surface", "end"),
				cell(shared.fmtInt(r.output_tokens), 48, "on_surface", "end"),
				cell(speed and string.format("%.1f", speed) or "-", 60, "on_surface", "end"),
				cell(
					(type(r.duration_s) == "number") and string.format("%.1f", r.duration_s) or "-",
					44,
					"on_surface_variant",
					"end"
				),
			})
		end
	end
	return card(kids, { key = "recent-card" })
end

-- Loading bar while a start reads the model: the CLI reports no percentage, so
-- the bar shows progress without faking a number.
local function loadingCard(profile, elapsed)
	local secs = math.max(0, math.floor(elapsed or 0))
	return card({
		ui.row({ gap = 8, align = "center", justify = "space_between" }, {
			ui.row({ gap = 6, align = "center" }, {
				ui.glyph({ name = "loader", size = 14, color = ACCENT }),
				ui.label({ text = "Loading model", color = ACCENT, fontWeight = "semibold", fontSize = 12 }),
			}),
			ui.label({
				text = profile and presetName(profile) or "",
				color = "on_surface_variant",
				fontSize = 10,
				maxLines = 1,
			}),
		}),
		gradientBar(loadingPhase),
		ui.row({ gap = 8, align = "center", justify = "space_between" }, {
			ui.label({
				text = "starting the engine and reading the model",
				color = "on_surface_variant",
				fontSize = 10,
				maxLines = 1,
				flexGrow = 1,
			}),
			ui.label({ text = secs .. "s", color = "on_surface_variant", fontSize = 10 }),
			ui.button({
				key = "cancel-load",
				text = "Cancel",
				glyph = "x",
				variant = "default",
				controlSize = "sm",
				onClick = function()
					shared.sendCmd("cancel", profile)
					render()
				end,
			}),
		}),
	}, { key = "loading-card" })
end

-- 0-based selection index: keep a valid manual pick, else prefer the running
-- profile, then the configured default, then the first entry.
local function selectionIndex(ids, runningProfile)
	if selected then
		for i, id in ipairs(ids) do
			if id == selected then
				return i - 1
			end
		end
	end
	local def = noctalia.getConfig("default_profile") or ""
	for i, id in ipairs(ids) do
		if id == runningProfile or id == def then
			return i - 1
		end
	end
	return 0
end

local function profileCard(running, busy)
	local kids = { caption("Profile") }
	local prof = state.get(K.profiles)
	local runningProfile = (type(running) == "table") and running.profile or nil
	if prof and prof.ok and type(prof.data) == "table" and #prof.data > 0 then
		local idx = selectionIndex(prof.data, runningProfile)
		local selId = prof.data[idx + 1]
		-- The list shows the preset name only ("launch-" is not part of the name).
		local labels = {}
		for i, id in ipairs(prof.data) do
			labels[i] = presetName(id)
		end

		if pendingDelete ~= nil and pendingDelete == selId then
			-- Second step of the delete: the first click only armed it.
			kids[#kids + 1] = ui.row({ key = "profile-confirm", gap = 8, align = "center" }, {
				ui.label({
					text = "Delete " .. (isPreset(selId) and "preset " or "profile ") .. presetName(selId) .. "?",
					color = "error",
					fontSize = 11,
					fontWeight = "semibold",
					maxLines = 1,
					flexGrow = 1,
				}),
				ui.button({
					key = "delete-cancel",
					text = "Cancel",
					variant = "default",
					controlSize = "sm",
					onClick = function()
						pendingDelete = nil
						render()
					end,
				}),
				ui.button({
					key = "delete-confirm",
					text = "Delete",
					variant = "default",
					controlSize = "sm",
					enabled = not busy,
					onClick = function()
						local id = pendingDelete
						pendingDelete = nil
						if type(id) == "string" then
							shared.sendCmd("delete", id)
						end
						render()
					end,
				}),
			})
			kids[#kids + 1] = ui.label({
				text = "the model files and tuning results stay",
				color = "on_surface_variant",
				fontSize = 10,
				maxLines = 1,
			})
		else
			kids[#kids + 1] = ui.row({ key = "pselect-row", gap = 8, align = "center" }, {
				ui.select({
					key = "profile-select",
					options = labels,
					selectedIndex = idx,
					flexGrow = 1,
					enabled = not busy,
					onChange = function(index, text)
						-- (index: string, text: string), 0-based; map back by label, then index.
						local newIdx
						if type(text) == "string" and text ~= "" then
							for i, label in ipairs(labels) do
								if label == text then
									newIdx = i - 1
									break
								end
							end
						end
						if newIdx == nil then
							local n = tonumber(index)
							if n ~= nil and prof.data[n + 1] ~= nil then
								newIdx = n
							end
						end
						if newIdx ~= nil then
							selected = prof.data[newIdx + 1]
							pendingDelete = nil
							render()
						end
					end,
				}),
				ui.button({
					key = "profile-action",
					text = if selId == runningProfile then "Stop" else "Start",
					variant = "default",
					controlSize = "sm",
					enabled = not busy and selId ~= nil,
					onClick = function()
						-- Read fresh state so a stale render cannot send the wrong action.
						local sel = selected or selId
						if sel == nil then
							return
						end
						local run = state.get(K.running)
						local runId = (type(run) == "table") and run.profile or nil
						shared.sendCmd(if sel == runId then "stop" else "start", sel)
					end,
				}),
				ui.button({
					key = "profile-delete",
					glyph = "trash",
					variant = "default",
					controlSize = "sm",
					tooltip = isPreset(selId) and "Delete this preset" or "Delete this profile",
					enabled = not busy and selId ~= nil and selId ~= runningProfile,
					onClick = function()
						-- First click arms the delete; the confirm row asks again.
						pendingDelete = selId
						render()
					end,
				}),
			})
		end
	elseif prof and not prof.ok then
		kids[#kids + 1] = ui.label({
			text = "profile list failed: " .. tostring(prof.error),
			color = "error",
			fontSize = 11,
			maxLines = 2,
		})
	else
		kids[#kids + 1] = ui.label({ text = "no profiles found", color = "on_surface_variant", fontSize = 11 })
	end
	return card(kids, { key = "profile-card" })
end

local function headerBlock(running, busy)
	local badgeText, badgeColor
	if busy then
		badgeText, badgeColor = "working...", "warning"
	else
		local snap = state.get(K.snapshot)
		local inst = (snap and snap.ok and snap.data) and snap.data.instance or nil
		if type(inst) == "table" then
			badgeText = tostring(inst.state or "?")
			badgeColor = if inst.state == "ready" then "success" else "warning"
		else
			badgeText, badgeColor = "stopped", "on_surface_variant"
		end
	end

	local right = { ui.label({ text = badgeText, color = badgeColor, fontSize = 10, fontWeight = "semibold" }) }
	if noctalia.getSetting("shell.show_close_buttons") ~= false then
		right[#right + 1] = ui.button({
			key = "close",
			glyph = "x",
			variant = "default",
			controlSize = "sm",
			tooltip = "Close",
			onClick = function()
				panel.close()
			end,
		})
	end

	local apiUrl = (type(running) == "table" and running.api_url) or "-"
	local profile = (type(running) == "table" and running.profile) and presetName(running.profile)
		or "not a saved profile"

	return ui.column({ gap = 2, align = "stretch" }, {
		ui.row({ gap = 8, align = "center", justify = "space_between" }, {
			ui.row({ gap = 8, align = "center" }, {
				logo(22),
				ui.label({ text = "Strata", color = "on_surface", fontWeight = "bold", fontSize = 20 }),
			}),
			ui.row({ gap = 8, align = "center" }, right),
		}),
		ui.row({ gap = 8, align = "center" }, {
			ui.label({ text = apiUrl, color = ACCENT, fontSize = 10, maxLines = 1, flexGrow = 1 }),
			ui.label({ text = tostring(profile), color = "on_surface_variant", fontSize = 10, maxLines = 1 }),
		}),
	})
end

render = function()
	if not open then
		return
	end
	local snap = state.get(K.snapshot)
	local running = state.get(K.running)
	local busy = state.get(K.busy)
	local err = state.get(K.error)
	local data = (snap and snap.ok and snap.data) or nil
	local inst = data and data.instance or nil

	-- A model is being read: from our own start, or an instance that is not ready yet.
	local loading = state.get(K.loading)
	local loadingProfile, loadingElapsed = nil, nil
	if type(loading) == "table" and type(loading.started_at) == "number" then
		loadingProfile = loading.profile
		loadingElapsed = (noctalia.nowMs() - loading.started_at) / 1000
	elseif type(inst) == "table" and inst.state ~= "ready" and inst.state ~= "draining" then
		loadingElapsed = (type(inst.boot_time) == "number") and (noctalia.nowMs() / 1000 - inst.boot_time) or 0
	end
	local isLoading = loadingElapsed ~= nil
	animating = isLoading
	panel.setNeedsFrameTick(isLoading)

	local body = {}
	if err then
		body[#body + 1] = ui.label({ text = err, color = "error", maxLines = 3 })
	end
	if isLoading then
		body[#body + 1] = loadingCard(loadingProfile, loadingElapsed)
	end
	if type(inst) == "table" then
		local st = modelState(snap, inst, err)
		body[#body + 1] = stateCard(snap, st)
	end
	if type(data) == "table" then
		body[#body + 1] = metricsGrid(snap)
		body[#body + 1] = recentCard(snap)
	elseif not isLoading then
		body[#body + 1] = card({
			ui.label({
				text = "no strata instance running",
				color = "on_surface",
				fontWeight = "medium",
				fontSize = 12,
			}),
			ui.label({
				text = "pick a profile below, then press Start",
				color = "on_surface_variant",
				fontSize = 10,
				maxLines = 2,
			}),
		}, { key = "stopped-card" })
	end
	body[#body + 1] = profileCard(running, busy)

	-- Footer: freshness + manual refresh.
	local snapAt = (type(snap) == "table") and snap.at or nil
	local prof = state.get(K.profiles)
	local profAt = (type(prof) == "table") and prof.at or nil
	local newest = math.max(snapAt or 0, profAt or 0)
	local footer = ui.row({ gap = 8, align = "center" }, {
		ui.label({ text = "updated " .. shared.fmtAge(newest), color = "on_surface_variant", fontSize = 10 }),
		ui.spacer({ flexGrow = 1 }),
		ui.button({
			key = "refresh",
			glyph = "refresh",
			variant = "default",
			controlSize = "sm",
			tooltip = "Refresh now",
			enabled = not busy,
			onClick = function()
				shared.sendCmd("refresh")
			end,
		}),
	})

	panel.render(ui.column({ flexGrow = 1, gap = 8, align = "stretch" }, {
		headerBlock(running, busy),
		ui.separator({ spacing = 2, color = ACCENT_DIM, thickness = 1 }),
		ui.scroll({ flexGrow = 1, gap = 8 }, body),
		footer,
	}))
end

function onOpen(_context)
	open = true
	panel.setWantsSecondTicks(true)
	render()
end

function onClose()
	open = false
	animating = false
	pendingDelete = nil
	panel.setNeedsFrameTick(false)
end

function update()
	-- Second ticks keep "updated Xs ago" fresh; render() is a no-op while closed.
	render()
end

function onFrameTick(deltaMs)
	if not open or not animating then
		return
	end
	loadingPhase = (loadingPhase + (tonumber(deltaMs) or 16) / 2600) % 1
	render()
end

state.watch(K.snapshot, render)
state.watch(K.running, render)
state.watch(K.profiles, render)
state.watch(K.busy, render)
state.watch(K.error, render)
state.watch(K.loading, render)
