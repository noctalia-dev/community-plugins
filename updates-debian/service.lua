--!nonstrict
-- JoseloFlores/updates-debian:service
-- Logica para aplicar actualizaciones .deb (sistema + backports) y Flatpak.
-- Singleton: sobrevive a rebuilds del widget/panel.

local checking = false
local lastResult = {
    ok = false,
    message = "listo",
    deb = 0,
    backports = 0,
    flat = 0,
    total = 0,
}

local function cfg(key) return noctalia.getConfig(key) end
local function log(msg) noctalia.log(`updates-debian: {msg}`) end

local function publish()
	noctalia.state.set("status", lastResult)
end

-- Recibe comandos del panel via noctalia.state.set("command", ...)
function onCommand(cmd)
	if cmd.action == "check" then
		doCheck()
	elseif cmd.action == "upgrade_system" then
		doUpgrade("system")
	elseif cmd.action == "upgrade_backports" then
		doUpgrade("backports")
	elseif cmd.action == "upgrade_flatpak" then
		doUpgrade("flatpak")
	elseif cmd.action == "upgrade_all" then
		doUpgrade("all")
	end
end

function doCheck()
	if checking then return end
	checking = true
	local script = (noctalia.pluginDir() or "") .. "/scripts/check-updates.sh"
	local noFlat = cfg("enable_flatpak") == false and " --no-flatpak" or ""
	local noBp = cfg("enable_backports") == false and " --no-backports" or ""
	noctalia.runAsync("bash '" .. script .. "'" .. noFlat .. noBp, function(res)
		checking = false
		if res.exitCode == 0 then
			local d, b, f, t = string.match(res.stdout or "", "(%d+)%s+(%d+)%s+(%d+)%s+(%d+)")
			lastResult = {
				ok = true,
				message = "Actualizaciones verificadas",
				deb = tonumber(d) or 0,
				backports = tonumber(b) or 0,
				flat = tonumber(f) or 0,
				total = tonumber(t) or 0,
			}
		else
			lastResult = {
				ok = false,
				message = "Error al verificar: rc=" .. tostring(res.exitCode),
				deb = 0, backports = 0, flat = 0, total = 0,
			}
		end
		publish()
	end)
end

function doUpgrade(target)
	-- Variable de entorno TERMINAL tiene prioridad sobre el setting de Noctalia,
	-- así usas tu emulador preferido para escribir la contraseña de sudo.
	local term = os.getenv("TERMINAL") or cfg("terminal") or "alacritty"
	if not noctalia.commandExists(term) then
		lastResult = {
			ok = false,
			message = "Terminal no encontrada: " .. tostring(term),
			deb = 0, backports = 0, flat = 0, total = 0,
		}
		publish()
		return
	end
	local autoYes = cfg("auto_yes")
	local yesFlag = autoYes == false and " --no-yes" or ""
	local noBp = cfg("enable_backports") == false and " --no-backports" or ""
	local noFlat = cfg("enable_flatpak") == false and " --no-flatpak" or ""
	local script = (noctalia.pluginDir() or "") .. "/scripts/upgrade.sh"
	local cmd = term .. " -e bash '" .. script .. "'" .. yesFlag .. noBp .. noFlat .. " " .. tostring(target)
	noctalia.runAsync(cmd, function(res)
		lastResult = {
			ok = res.exitCode == 0,
			message = res.exitCode == 0 and "Actualizaciones aplicadas" or "Error aplicando actualizaciones (rc=" .. tostring(res.exitCode) .. ")",
			deb = 0, backports = 0, flat = 0, total = 0,
		}
		publish()
		-- Re-check silencioso para ocultar el widget si ya no hay pendientes
		doCheck()
	end)
end

function update()
	doCheck()
end
