--!nonstrict

local inFlight = false
local pendingRefresh = false
local streamStarted = false
local lastSignature = nil
local currentVpns = {}

local function getExcludeSet()
	local set = {}
	local list = noctalia.getConfig("exclude")
	if type(list) == "table" then
		for _, name in ipairs(list) do
			if type(name) == "string" and name ~= "" then
				set[name] = true
			end
		end
	end
	return set
end

-- Properly unescapes nmcli terse (-t) fields where ':' and '\' are backslash-escaped
local function splitNmcliFields(line)
	local fields = {}
	local buf = {}
	local i = 1
	local len = #line
	while i <= len do
		local ch = string.sub(line, i, i)
		if ch == "\\" and i < len then
			table.insert(buf, string.sub(line, i + 1, i + 1))
			i += 2
		elseif ch == ":" then
			table.insert(fields, table.concat(buf))
			buf = {}
			i += 1
		else
			table.insert(buf, ch)
			i += 1
		end
	end
	table.insert(fields, table.concat(buf))
	return fields
end

local function truncateLabel(text, maxChars)
	local charCount = utf8.len(text)
	if not charCount then
		return string.sub(text, 1, maxChars)
	end
	if charCount <= maxChars then
		return text
	end
	local cut = utf8.offset(text, maxChars + 1)
	if not cut then
		return text
	end
	return string.sub(text, 1, cut - 1)
end

local function parseActiveVpns(stdout)
	local includeTun = noctalia.getConfig("include_tun") == true
	local excluded = getExcludeSet()
	local vpns = {}

	for rawLine in string.gmatch(stdout or "", "[^\n]+") do
		local line = string.gsub(rawLine, "\r$", "")
		if line ~= "" then
			local f = splitNmcliFields(line)
			local name = f[1] or ""
			local uuid = f[2] or ""
			local connType = f[3] or ""
			local state = f[4] or ""
			local device = f[5] or ""

			local isVpn = (connType == "vpn" or connType == "wireguard" or (includeTun and connType == "tun"))
			if isVpn and state == "activated" and name ~= "" and not excluded[name] then
				table.insert(vpns, {
					name = name,
					uuid = uuid,
					connType = connType,
					device = device,
				})
			end
		end
	end

	table.sort(vpns, function(a, b)
		local al = string.lower(a.name)
		local bl = string.lower(b.name)
		if al ~= bl then
			return al < bl
		end
		return a.uuid < b.uuid
	end)

	return vpns
end

local function vpnSignature(vpns)
	local parts = {
		tostring(barWidget.isVertical()),
		tostring(noctalia.getConfig("show_label")),
		tostring(noctalia.getConfig("glyph")),
		tostring(noctalia.getConfig("hide_when_empty")),
	}
	for _, v in ipairs(vpns) do
		table.insert(parts, v.uuid .. "\0" .. v.name .. "\0" .. v.connType .. "\0" .. v.device)
	end
	return table.concat(parts, "\1")
end

local function renderVpns(vpns)
	local sig = vpnSignature(vpns)
	if sig == lastSignature then
		return
	end
	lastSignature = sig

	local glyphName = noctalia.getConfig("glyph")
	if type(glyphName) ~= "string" or glyphName == "" then
		glyphName = "shield-check"
	end
	local showLabel = noctalia.getConfig("show_label") == true
	local hideWhenEmpty = noctalia.getConfig("hide_when_empty") ~= false
	local vertical = barWidget.isVertical()
	local container = vertical and ui.column or ui.row

	if #vpns == 0 then
		if hideWhenEmpty then
			barWidget.setVisible(false)
			barWidget.clearTooltip()
			return
		end
		barWidget.setVisible(true)
		barWidget.setTooltip("No active VPN")
		barWidget.render(container({ gap = 4, align = "center", opacity = 0.45 }, {
			ui.glyph({ name = glyphName }),
		}))
		return
	end

	local items = {}
	local tooltipRows = {}

	for _, vpn in ipairs(vpns) do
		local meta = vpn.connType
		if vpn.device ~= "" and vpn.device ~= "--" then
			meta = meta .. " (" .. vpn.device .. ")"
		end
		local tip = vpn.name .. " · " .. meta

		table.insert(tooltipRows, { key = vpn.name, value = meta })

		local itemChildren = {
			ui.glyph({ name = glyphName }),
		}
		if showLabel then
			local text = vertical and truncateLabel(vpn.name, 3) or vpn.name
			table.insert(itemChildren, ui.label({ text = text }))
		end

		table.insert(
			items,
			ui.row({
				key = vpn.uuid ~= "" and vpn.uuid or (vpn.name .. ":" .. vpn.connType),
				gap = 4,
				align = "center",
				tooltip = tip,
			}, itemChildren)
		)
	end

	barWidget.setVisible(true)
	barWidget.setTooltip(tooltipRows)
	barWidget.render(container({ gap = 8, align = "center" }, items))
end

local function refresh()
	if inFlight then
		pendingRefresh = true
		return
	end
	inFlight = true

	local started = noctalia.runAsync(
		{ "nmcli", "-t", "-f", "NAME,UUID,TYPE,STATE,DEVICE", "connection", "show", "--active" },
		function(res)
			inFlight = false
			if res and res.exitCode == 0 then
				currentVpns = parseActiveVpns(res.stdout)
				renderVpns(currentVpns)
			end
			if pendingRefresh then
				pendingRefresh = false
				refresh()
			end
		end
	)

	if not started then
		inFlight = false
	end
end

function update()
	local interval = noctalia.getConfig("interval_ms")
	if type(interval) ~= "number" or interval < 500 then
		interval = 3000
	end
	noctalia.setUpdateInterval(interval)

	if not streamStarted then
		streamStarted = noctalia.runStream("nmcli monitor", function(_line)
			refresh()
		end)
	end

	refresh()
end
