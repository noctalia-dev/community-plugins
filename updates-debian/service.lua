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

-- Detecta la terminal predeterminada del usuario de forma automatica.
-- Prioridad:
--   1. Variable de entorno TERMINAL
--   2. Setting de Noctala 'terminal'
--   3. xdg-mime (application/x-terminal-emulator)
--   4. gsettings (GNOME default terminal)
--   5. Lista de terminales comunes en PATH (foot, alacritty, kitty, etc.)
--   6. Fallback 'alacritty'
local function detect_terminal()
	-- 1. Variable de entorno TERMINAL
	local env_term = os.getenv("TERMINAL")
	if env_term and env_term ~= "" and noctalia.commandExists(env_term) then
		return env_term
	end

	-- 2. Setting de Noctalia
	local cfg_term = cfg("terminal")
	if cfg_term and cfg_term ~= "" and noctalia.commandExists(cfg_term) then
		return cfg_term
	end

	-- 3. xdg-mime (estándar freedesktop)
	local xdg_term = os.capture("xdg-mime query default application/x-terminal-emulator 2>/dev/null | sed 's/.desktop//'")
	if xdg_term and xdg_term ~= "" and noctalia.commandExists(xdg_term) then
		return xdg_term
	end

	-- 4. gsettings (GNOME)
	local gsettings_term = os.capture("gsettings get org.gnome.desktop.default-applications.terminal executable 2>/dev/null | tr -d \"'\"")
	if gsettings_term and gsettings_term ~= "" and noctalia.commandExists(gsettings_term) then
		return gsettings_term
	end

	-- 5. Lista de terminales comunes
	local common = {"foot", "alacritty", "kitty", "gnome-terminal", "konsole", "terminator", "tilix", "xterm", "st", "rxvt-unicode", "wezterm"}
	for _, t in ipairs(common) do
		if noctalia.commandExists(t) then
			return t
		end
	end

	-- 6. Fallback
	return "alacritty"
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
	-- Detecta la terminal automaticamente; el usuario no necesita configurar nada.
	local term = detect_terminal()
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
	-- Pasa la terminal detectada para que upgrade.sh pueda usarla si necesita relanzarse.
	local cmd = term .. " -e bash '" .. script .. "'" .. yesFlag .. noBp .. noFlat .. " " .. tostring(target) .. " --term " .. term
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
