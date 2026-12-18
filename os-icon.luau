local os_symbols = {
	-- Linux distributions
	alpaquita = { icon = "", name = "Alpaquita" },
	alpine = { icon = "", name = "Alpine Linux" },
	almalinux = { icon = "", name = "AlmaLinux" },
	amzn = { icon = "", name = "Amazon Linux" },
	aosc = { icon = "", name = "AOSC OS" },
	arch = { icon = "", name = "Arch Linux" },
	artix = { icon = "", name = "Artix Linux" },
	bazzite = { icon = "", name = "Bazzite" },
	cachyos = { icon = "", name = "CachyOS" },
	centos = { icon = "", name = "CentOS" },
	debian = { icon = "", name = "Debian" },
	elementary = { icon = "", name = "elementary OS" },
	endeavouros = { icon = "", name = "EndeavourOS" },
	fedora = { icon = "", name = "Fedora Linux" },
	garuda = { icon = "󰛓", name = "Garuda Linux" },
	gentoo = { icon = "", name = "Gentoo Linux" },
	kali = { icon = "", name = "Kali Linux" },
	linuxmint = { icon = "", name = "Linux Mint" },
	mabox = { icon = "", name = "Mabox Linux" },
	manjaro = { icon = "", name = "Manjaro Linux" },
	["cbl-mariner"] = { icon = "", name = "Azure Linux" },
	nobara = { icon = "", name = "Nobara Linux" },
	nixos = { icon = "", name = "NixOS" },
	opensuse = { icon = "", name = "openSUSE" },
	["opensuse-leap"] = { icon = "", name = "openSUSE Leap" },
	["opensuse-tumbleweed"] = { icon = "", name = "openSUSE Tumbleweed" },
	ol = { icon = "󰌷", name = "Oracle Linux" },
	pop = { icon = "", name = "Pop!_OS" },
	raspbian = { icon = "", name = "Raspberry Pi OS" },
	rhel = { icon = "", name = "Red Hat Enterprise Linux" },
	rocky = { icon = "", name = "Rocky Linux" },
	solus = { icon = "󰠳", name = "Solus" },
	ubuntu = { icon = "", name = "Ubuntu" },
	void = { icon = "", name = "Void Linux" },
	zorin = { icon = "", name = "Zorin OS" },

	-- Generic Linux fallback
	linux = { icon = "", name = "Linux" },
}

local fallback_icon = ""

local function trim(s)
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function unquote(s)
	s = trim(s)
	local first = s:sub(1, 1)
	if #s >= 2 and (first == '"' or first == "'") and s:sub(-1) == first then
		s = s:sub(2, -2)
	end
	return trim(s)
end

local fields = {}
local os_release = noctalia.readFile("/etc/os-release")
if os_release then
	for line in os_release:gmatch("[^\r\n]+") do
		local key, value = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
		if key and value then
			fields[key] = unquote(value)
		end
	end
end

local os_id = fields.ID or ""
local os_like = fields.ID_LIKE or ""

local display_name = fields.PRETTY_NAME or fields.NAME or (os_id ~= "" and os_id or nil)

local info = os_symbols[os_id]
if not info then
	for token in os_like:gmatch("%S+") do
		local match = os_symbols[unquote(token)]
		if match then
			info = { icon = match.icon, name = display_name or match.name }
			break
		end
	end
end

if not info then
	info = {
		icon = fallback_icon,
		name = display_name or "Unknown",
	}
end

barWidget.setText(info.icon)
barWidget.setTooltip(info.name)
