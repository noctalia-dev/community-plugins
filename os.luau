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
    cachyos = { icon = "", name = "CachyOS" },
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
    redox = { icon = "󰀘", name = "Redox OS" },
    solus = { icon = "󰠳", name = "Solus" },
    ubuntu = { icon = "", name = "Ubuntu" },
    void = { icon = "", name = "Void Linux" },
    zorin = { icon = "", name = "Zorin OS" },

    -- BSD and Unix-like systems
    dragonfly = { icon = "", name = "DragonFly BSD" },
    freebsd = { icon = "", name = "FreeBSD" },
    hardenedbsd = { icon = "󰞌", name = "HardenedBSD" },
    illumos = { icon = "󰈸", name = "illumos" },
    midnights = { icon = "", name = "MidnightBSD" },
    netbsd = { icon = "", name = "NetBSD" },
    openbsd = { icon = "󰈺", name = "OpenBSD" },

    -- Other systems
    android = { icon = "", name = "Android" },
    emscripten = { icon = "", name = "Emscripten" },
    ios = { icon = "󰀷", name = "iOS" },
    macos = { icon = "", name = "macOS" },
    windows = { icon = "󰍲", name = "Windows" },
    linux = { icon = "", name = "Linux" },
}


local os_release = noctalia.readFile("/etc/os-release")

local lines = string.split(os_release, '\n')

local id_line = ""
for _, line in ipairs(lines) do
	if string.match(line, "^ID=") then
		id_line = line
		break
	end
end

local os_name = id_line:sub(4)

local info = os_symbols[os_name] or
	{
		icon = "",
		name = os_name or "Unknown",
	}

barWidget.setText(info.icon)
barWidget.setTooltip(info.name)
