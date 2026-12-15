--!nonstrict
-- lib/utils.luau
-- Shared helpers for Linuwu-Sense sysfs paths, serialized async file I/O, logging,
-- and standard UI widgets (slider, tile, card). Imported by both page modules and
-- by service.luau (via lib/keyboard.luau).

local utils = {}

-- Sysfs Paths

local WMI_ROOT: string = "/sys/module/linuwu_sense/drivers/platform:acer-wmi/acer-wmi"
local cachedSenseDir: string? = nil

-- Linuwu-Sense exposes either predator_sense or nitro_sense depending on laptop model.
function utils.sensePath(attr: string): string
	if not cachedSenseDir then
		if noctalia.fileExists(WMI_ROOT .. "/predator_sense") then
			cachedSenseDir = WMI_ROOT .. "/predator_sense"
		elseif noctalia.fileExists(WMI_ROOT .. "/nitro_sense") then
			cachedSenseDir = WMI_ROOT .. "/nitro_sense"
		end
	end
	return (cachedSenseDir or (WMI_ROOT .. "/nitro_sense")) .. "/" .. attr
end

-- Resolves a 4-zone RGB keyboard sysfs attribute under Linuwu-Sense.
function utils.kbPath(attr: string): string
	return WMI_ROOT .. "/four_zoned_kb/" .. attr
end

-- Logging

function utils.log(message: string)
	if noctalia.getConfig("debug_logging") == true then
		noctalia.log("[tinted-sense] " .. message)
	end
end

-- Parsing & Async Sysfs I/O

function utils.parseFlag(raw: string?): boolean?
	local trimmed = noctalia.string.trim(raw or "")
	if trimmed == "1" then
		return true
	elseif trimmed == "0" then
		return false
	end
	return nil
end

-- Reads `{ key = sysfsPath }` one file at a time (no shell forks).
-- Keeping only 1 request in flight avoids overflowing Noctalia's bounded readFileAsync queue.
function utils.readFilesAsync(paths: { [string]: string }, onDone: (results: { [string]: string? }) -> ())
	local queue: { { key: string, path: string } } = {}
	for key, path in pairs(paths) do
		if noctalia.fileExists(path) then
			table.insert(queue, { key = key, path = path })
		else
			utils.log("readFilesAsync missing: " .. path)
		end
	end

	local results: { [string]: string? } = {}
	local idx = 1

	local function readNext()
		if idx > #queue then
			onDone(results)
			return
		end

		local item = queue[idx]
		idx += 1

		local accepted = noctalia.readFileAsync(item.path, function(contents: string?, err: string?)
			if err then
				utils.log(string.format("readFileAsync error (%s): %s", item.path, tostring(err)))
			else
				results[item.key] = contents
			end
			readNext()
		end)

		if not accepted then
			utils.log("readFileAsync rejected: " .. item.path)
			readNext()
		end
	end

	readNext()
end

-- Writes payload via positional argv parameters (never shell-interpolated).
-- Use silent = true for background startup restores so permission errors don't spam toasts.
function utils.writeSysfs(
	path: string,
	payload: string,
	label: string,
	onDone: ((success: boolean) -> ())?,
	silent: boolean?
)
	local argv: { string } = { "sh", "-c", 'printf "%s\n" "$1" > "$2"', "_", payload, path }
	local accepted = noctalia.runAsync(argv, function(result)
		local success = (result.exitCode == 0)
		if not success then
			local err = noctalia.string.trim(result.stderr or "")
			local detail = if err ~= "" then err else "write failed (check sysfs permissions)"
			utils.log(string.format("%s (%s): %s", label, path, detail))
			if not silent then
				noctalia.notifyError("Tinted Sense", label .. ": " .. detail)
			end
		end
		if onDone then
			onDone(success)
		end
	end)

	if not accepted then
		utils.log(string.format("%s (%s): runAsync rejected", label, path))
		if not silent then
			noctalia.notifyError("Tinted Sense", label .. ": async runner busy")
		end
		if onDone then
			onDone(false)
		end
	end
end

-- Skip the shell spawn if the sysfs attribute already holds the target state.
function utils.writeFlag(
	name: string,
	path: string,
	enabled: boolean,
	current: boolean,
	onDone: (success: boolean) -> ()
)
	if enabled == current then
		onDone(true)
		return
	end

	local payload = if enabled then "1" else "0"
	utils.writeSysfs(path, payload, name, function(success: boolean)
		utils.log(string.format("%s: %s -> %s (%s)", name, tostring(current), payload, tostring(success)))
		onDone(success)
	end)
end

-- UI Helpers

function utils.slider(
	key: string,
	label: string,
	valueText: string,
	minVal: number,
	maxVal: number,
	value: number,
	onLiveChange: (rounded: number) -> (),
	onRelease: () -> ()
): UiNode
	return ui.column({ gap = 5 }, {
		ui.row({ align = "center", justify = "space_between" }, {
			ui.label({ text = label, fontSize = 13, fontWeight = "medium", color = "on_surface" }),
			ui.label({ text = valueText, fontSize = 13, fontWeight = "semibold", color = "primary" }),
		}),
		ui.slider({
			key = key,
			min = minVal,
			max = maxVal,
			step = 1,
			value = value,
			onChange = function(rawValue: string)
				local parsed = tonumber(rawValue)
				if parsed then
					local rounded = math.floor(parsed + 0.5)
					if rounded ~= value then
						onLiveChange(rounded)
					end
				end
			end,
			onDragEnd = onRelease,
		}),
	})
end

function utils.tile(
	key: string,
	glyph: string,
	label: string,
	status: string,
	supported: boolean,
	active: boolean,
	onClick: () -> (),
	height: number?
): UiNode
	return ui.column({
		key = key,
		flexGrow = 1,
		height = height,
		paddingV = 12,
		paddingH = 12,
		gap = 5,
		align = "center",
		justify = "center",
		radius = 14,
		fill = if active then "primary/0.14" else "surface_container/0.55",
		border = if active then "primary/0.45" else "outline_variant/0.35",
		borderWidth = 1,
		onClick = function()
			if supported then
				onClick()
			end
		end,
	}, {
		ui.glyph({ name = glyph, size = 18, color = if active then "primary" else "on_surface_variant" }),
		ui.label({ text = label, fontSize = 12, fontWeight = "medium", color = "on_surface" }),
		ui.label({
			text = if not supported then "N/A" else status,
			fontSize = 11,
			color = if active then "primary" else "on_surface_variant",
		}),
	})
end

function utils.card(
	glyph: string,
	title: string,
	subtitle: string,
	body: UiNode,
	footer: string?,
	flexGrow: number?,
	headerAction: UiNode?
): UiNode
	local titleGroup = ui.row({ gap = 12, align = "center" }, {
		ui.column({
			width = 36,
			height = 36,
			radius = 10,
			align = "center",
			justify = "center",
			fill = "primary/0.15",
		}, {
			ui.glyph({ name = glyph, size = 18, color = "primary" }),
		}),
		ui.column({ gap = 2 }, {
			ui.label({ text = title, fontSize = 15, fontWeight = "semibold", color = "on_surface" }),
			ui.label({ text = subtitle, fontSize = 12, color = "on_surface_variant" }),
		}),
	})

	local headerChildren: { UiNode } = { titleGroup }
	if headerAction then
		table.insert(headerChildren, headerAction)
	end

	local children: { UiNode } = {
		ui.row({ align = "center", justify = "space_between" }, headerChildren),
		body,
	}

	if footer and footer ~= "" then
		table.insert(children, ui.label({ text = footer, fontSize = 11, color = "on_surface_variant" }))
	end

	return ui.column({
		flexGrow = flexGrow,
		gap = 14,
		padding = 16,
		radius = 16,
		fill = "surface_container/0.55",
		border = "outline_variant/0.35",
		borderWidth = 1,
	}, children)
end

return utils
