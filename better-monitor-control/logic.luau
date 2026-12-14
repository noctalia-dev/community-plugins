-- Pure logic for monitor layout math and fast Umbriel config.toml patching.
local M = {}

M.SCALES = { 1, 1.25, 1.5, 2, 3 }

local function round(n)
	return math.floor(n + 0.5)
end

function M.logicalSize(mon)
	local s = mon.scaleFactor or mon.scale or 1
	if s <= 0 then s = 1 end
	if mon.pixelWidth and mon.pixelWidth > 0 and mon.pixelHeight and mon.pixelHeight > 0 then
		return round(mon.pixelWidth / s), round(mon.pixelHeight / s)
	end
	return round(mon.width or 1920), round(mon.height or 1080)
end

function M.normalize(monitors)
	local minX, minY = math.huge, math.huge
	for _, m in ipairs(monitors) do
		if m.x < minX then minX = m.x end
		if m.y < minY then minY = m.y end
	end
	if minX == math.huge then return end
	for _, m in ipairs(monitors) do
		m.x = round(m.x - minX)
		m.y = round(m.y - minY)
	end
end

-- Place `dragName` relative to `anchorName` ("left" | "right" | "top" | "bottom" | "swap").
function M.placeRelative(monitors, dragName, anchorName, dir)
	local dragged, anchor
	for _, m in ipairs(monitors) do
		if m.name == dragName then dragged = m end
		if m.name == anchorName then anchor = m end
	end
	if not dragged or not anchor or dragged == anchor then return false end

	if dir == "swap" then
		local ax, ay = anchor.x, anchor.y
		anchor.x, anchor.y = dragged.x, dragged.y
		dragged.x, dragged.y = ax, ay
		M.repackAfterScale(monitors)
		return true
	end

	local dw, dh = M.logicalSize(dragged)
	local aw, ah = M.logicalSize(anchor)

	if dir == "left" then
		dragged.x = anchor.x - dw
		dragged.y = anchor.y + round((ah - dh) / 2)
	elseif dir == "right" then
		dragged.x = anchor.x + aw
		dragged.y = anchor.y + round((ah - dh) / 2)
	elseif dir == "top" then
		dragged.x = anchor.x + round((aw - dw) / 2)
		dragged.y = anchor.y - dh
	elseif dir == "bottom" then
		dragged.x = anchor.x + round((aw - dw) / 2)
		dragged.y = anchor.y + ah
	else
		return false
	end

	M.normalize(monitors)
	return true
end

function M.layoutAxis(monitors)
	if #monitors < 2 then return "horizontal" end
	local dx = math.abs(monitors[2].x - monitors[1].x)
	local dy = math.abs(monitors[2].y - monitors[1].y)
	return (dy > dx) and "vertical" or "horizontal"
end

function M.repackAfterScale(monitors)
	if #monitors < 2 then return end
	local axis = M.layoutAxis(monitors)
	local sorted = {}
	for i, m in ipairs(monitors) do sorted[i] = m end
	if axis == "vertical" then
		table.sort(sorted, function(a, b) return a.y < b.y end)
		local y = 0
		for _, m in ipairs(sorted) do
			local _, h = M.logicalSize(m)
			m.y = y
			y = y + h
		end
	else
		table.sort(sorted, function(a, b) return a.x < b.x end)
		local x = 0
		for _, m in ipairs(sorted) do
			local w, _ = M.logicalSize(m)
			m.x = x
			x = x + w
		end
	end
	M.normalize(monitors)
end

function M.formatScale(s)
	if math.floor(s) == s then
		return string.format("%.1f", s)
	end
	return tostring(s)
end

-- Linear O(N) line split (avoids backtracking gmatch CPU timeouts in Luau).
local function splitLines(str)
	if string.split then
		local t = string.split(str, "\n")
		if #t > 0 and t[#t] == "" then
			table.remove(t)
		end
		return t
	end
	local lines = {}
	local pos = 1
	local len = #str
	while pos <= len do
		local nl = string.find(str, "\n", pos, true)
		if nl then
			table.insert(lines, string.sub(str, pos, nl - 1))
			pos = nl + 1
		else
			table.insert(lines, string.sub(str, pos, len))
			break
		end
	end
	return lines
end

local function trim(s)
	local a = string.find(s, "%S")
	if not a then return "" end
	local b = #s
	while b >= a do
		local c = string.byte(s, b)
		if c ~= 32 and c ~= 9 and c ~= 13 then break end
		b = b - 1
	end
	return string.sub(s, a, b)
end

-- Patch [output.<name>] sections in an Umbriel config.toml string.
function M.patchUmbrielConfig(content, updates)
	local lines = splitLines(content)

	for name, fields in pairs(updates) do
		local target1 = "[output." .. name .. "]"
		local target2 = '[output."' .. name .. '"]'
		local headerStart, sectionEnd = nil, nil

		for i = 1, #lines do
			local line = lines[i]
			if string.byte(line, 1) == 91 or string.find(line, "[", 1, true) then
				local t = trim(line)
				if t == target1 or t == target2 then
					headerStart = i
				elseif headerStart and string.byte(t, 1) == 91 then
					sectionEnd = i - 1
					break
				end
			end
		end

		if not headerStart then
			if #lines > 0 and lines[#lines] ~= "" then
				table.insert(lines, "")
			end
			table.insert(lines, target1)
			headerStart = #lines
			sectionEnd = #lines
		elseif not sectionEnd then
			sectionEnd = #lines
		end

		local function upsertKey(key, formattedValue)
			local keyLen = #key
			for i = headerStart + 1, sectionEnd do
				local t = trim(lines[i])
				if string.sub(t, 1, keyLen) == key then
					local rest = trim(string.sub(t, keyLen + 1))
					if string.byte(rest, 1) == 61 then -- '='
						lines[i] = key .. " = " .. formattedValue
						return
					end
				end
			end
			table.insert(lines, headerStart + 1, key .. " = " .. formattedValue)
			sectionEnd = sectionEnd + 1
		end

		if fields.scale ~= nil then
			upsertKey("scale", M.formatScale(fields.scale))
		end
		if fields.mode ~= nil then
			upsertKey("mode", '"' .. fields.mode .. '"')
		end
		if fields.position ~= nil then
			upsertKey("position", string.format("[%d, %d]", round(fields.position[1]), round(fields.position[2])))
		end
	end

	return table.concat(lines, "\n") .. "\n"
end

-- Parse `umbriel outputs` text into per-connector refresh-rate presets for the active resolution.
-- Returns { [connector] = { res = "1920x1080", currentHz = 144, rates = { 60, 100, 120, 144 } } }.
function M.parseOutputRates(stdout)
	local lines = splitLines(stdout or "")
	local raw = {}
	local curName = nil
	local inModes = false

	for i = 1, #lines do
		local line = lines[i]
		if line ~= "" and string.byte(line, 1) ~= 32 then
			local name = line:match("^(%S+)%s+")
			if name then
				curName = name
				inModes = false
				raw[curName] = { res = nil, currentHz = nil, byRes = {} }
			end
		elseif curName then
			local t = trim(line)
			if t == "Modes:" then
				inModes = true
			elseif inModes then
				local w, h, hzStr = t:match("^(%d+)x(%d+)%s*@%s*([%d%.]+)%s*Hz")
				if w and h and hzStr then
					local res = w .. "x" .. h
					local hz = round(tonumber(hzStr) or 60)
					local entry = raw[curName]
					entry.byRes[res] = entry.byRes[res] or {}
					entry.byRes[res][hz] = true
					if string.find(t, "current", 1, true) then
						entry.res = res
						entry.currentHz = hz
					end
				end
			end
		end
	end

	local result = {}
	for name, entry in pairs(raw) do
		local res = entry.res
		if res and entry.byRes[res] then
			local rates = {}
			for hz in pairs(entry.byRes[res]) do
				table.insert(rates, hz)
			end
			table.sort(rates)
			result[name] = {
				res = res,
				currentHz = entry.currentHz or rates[#rates],
				rates = rates,
			}
		end
	end
	return result
end

-- Parse `ddcutil detect` into a map of DRM connector name -> I2C bus number (e.g. { ["HDMI-A-1"] = "6" }).
function M.parseDdcBuses(stdout)
	local lines = splitLines(stdout or "")
	local map = {}
	local curBus = nil
	local valid = false
	for i = 1, #lines do
		local t = trim(lines[i])
		if t:match("^Display%s+%d+") then
			valid = true
			curBus = nil
		elseif t:match("^Invalid display") then
			valid = false
			curBus = nil
		elseif valid then
			local bus = t:match("^I2C bus:%s*/dev/i2c%-(%d+)")
			if bus then
				curBus = bus
			elseif curBus then
				local conn = t:match("^DRM_connector:%s*card%d+%-(%S+)")
				if conn then
					map[conn] = curBus
				end
			end
		end
	end
	return map
end

return M
