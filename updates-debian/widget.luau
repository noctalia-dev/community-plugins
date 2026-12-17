--!nonstrict
-- JoseloFlores/updates-debian:widget
-- Shows the number of pending Debian .deb updates (system + backports + Flatpak).
-- Visible only when there are updates. Click opens the panel.
-- Right-click forces a manual re-check.

local checking = false
local debCount = 0
local backportsCount = 0
local flatCount = 0
local totalCount = 0
local lastNotified = -1

local function cfg(key)
	return noctalia.getConfig(key)
end

local function checkScript()
	return (noctalia.pluginDir() or "") .. "/scripts/check-updates.sh"
end

local function render()
	if totalCount > 0 then
		barWidget.setVisible(true)
		barWidget.setGlyph("cloud-download")
		if cfg("show_count") ~= false then
			barWidget.setText(tostring(totalCount))
		else
			barWidget.setText("")
		end
		barWidget.setTooltip({
			{ key = "system", value = tostring(debCount) },
			{ key = "backports", value = tostring(backportsCount) },
			{ key = "flatpak", value = tostring(flatCount) },
		})
	else
		barWidget.setText("")
		barWidget.clearTooltip()
		barWidget.setVisible(false)
	end
end

local function parseCounts(stdout)
	-- Expects "DEB BACKPORTS FLAT TOTAL", e.g. "3 1 2 6".
	local d, b, f, t = string.match(stdout or "", "(%d+)%s+(%d+)%s+(%d+)%s+(%d+)")
	if d == nil then
		return
	end
	debCount = tonumber(d) or 0
	backportsCount = tonumber(b) or 0
	flatCount = tonumber(f) or 0
	totalCount = tonumber(t) or 0
	local calc = debCount + backportsCount + flatCount
	if totalCount ~= calc then
		totalCount = calc
	end
	render()
	if totalCount > 0 and cfg("notify_on_updates") ~= false and totalCount ~= lastNotified then
		lastNotified = totalCount
		noctalia.notify(
			noctalia.tr("notification.updates_available"),
			"system: " .. tostring(debCount) .. " / backports: " .. tostring(backportsCount) .. " / flatpak: " .. tostring(flatCount)
		)
	elseif totalCount == 0 then
		lastNotified = 0
	end
end

local function runCheck()
	if checking then
		return
	end
	checking = true
	local interval = cfg("interval_minutes") or 30
	local noFlat = cfg("enable_flatpak") == false and " --no-flatpak" or ""
	local noBp = cfg("enable_backports") == false and " --no-backports" or ""
	local cmd = "bash '" .. checkScript() .. "'" .. noFlat .. noBp .. " " .. tostring(interval)
	noctalia.runAsync(cmd, function(res)
		checking = false
		if res.exitCode == 0 then
			parseCounts(res.stdout)
		else
			noctalia.log("check-updates failed rc=" .. tostring(res.exitCode))
		end
	end)
end

local intervalMin = cfg("interval_minutes") or 30
noctalia.setUpdateInterval(intervalMin * 60 * 1000)

-- show_count (widget-level setting, default true)
local showCount = cfg("show_count")
if showCount == nil then showCount = true end

barWidget.setText("")
barWidget.setVisible(false)
runCheck()

function update()
	runCheck()
end

function onClick()
	-- Open the updates panel of this plugin via noctalia CLI
	noctalia.runAsync("noctalia msg panel-toggle joseloflores/updates-debian:panel")
end

function onRightClick()
	checking = false
	runCheck()
end
