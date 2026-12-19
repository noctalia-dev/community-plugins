--!nonstrict
-- Self-check for the block (no real noctalia or ui):
--   luajit pinboard/test.luau    (from the repo root)

local DIR = "pinboard"

local count = 0

local function eq(actual, expected, message)
  count = count + 1
  if actual ~= expected then
    error(string.format("%s: %s ~= %s", message, tostring(actual), tostring(expected)), 2)
  end
end

local function load(path)
  return assert(loadfile(path))()
end

local function read(path)
  local file = assert(io.open(path, "r"))
  local raw = file:read("*a")
  file:close()
  return raw
end

local desktop = load(DIR .. "/lib/desktop.luau")

-- ── user-dirs.dirs ──────────────────────────────────────────────────────────

eq(desktop.parseUserDirs(nil), nil, "missing file")
eq(desktop.parseUserDirs("# comment\nXDG_DESKTOP_DIR=\"$HOME/Escritorio\"\n"),
  "~/Escritorio", "$HOME becomes ~")
eq(desktop.parseUserDirs("XDG_DOWNLOAD_DIR=\"$HOME/Descargas\"\nXDG_DESKTOP_DIR=\"$HOME/Mi Escritorio\""),
  "~/Mi Escritorio", "first XDG_DESKTOP_DIR only, with spaces")
eq(desktop.parseUserDirs('XDG_DESKTOP_DIR="/srv/escritorio"'), "/srv/escritorio", "absolute path kept")
eq(desktop.parseUserDirs('XDG_DESKTOP_DIR=""'), nil, "empty value is ignored")

-- ── .desktop ────────────────────────────────────────────────────────────────

local FORTNITE = [==[
[Desktop Entry]
Type=Application
Version=1.0
Name=Fortnite
Exec=env VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains "/home/u/Applications/EpicGamesLauncher.AppImage" "com.epicgames.launcher://apps/fn:4fe75bbc5a674f4f9b356b5c90567da5:Fortnite?action=launch"
Icon=/home/u/.local/share/com.epicgames.eglv2/shortcut-icons/0d5d520074ffd7aa.png
Terminal=false
Categories=Game;
X-Epic-Games-Launcher-Link=com.epicgames.launcher://apps/fn:4fe75bbc5a674f4f9b356b5c90567da5:Fortnite?action=launch
]==]

local f = desktop.parseDesktopEntry(FORTNITE, "es")
eq(f.name, "Fortnite", "Fortnite name")
eq(f.terminal, false, "Terminal=false")
eq(f.hidden, false, "Hidden defaults to false")
eq(f.icon, "/home/u/.local/share/com.epicgames.eglv2/shortcut-icons/0d5d520074ffd7aa.png", "Icon")
eq(desktop.launchCommand(f),
  'env VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains "/home/u/Applications/EpicGamesLauncher.AppImage" "com.epicgames.launcher://apps/fn:4fe75bbc5a674f4f9b356b5c90567da5:Fortnite?action=launch"',
  "Fortnite Exec untouched (quotes and = inside the value)")

local LOCALIZED = [==[
# comment
[Desktop Entry]
Type=Application
Name=Files
Name[es]=Archivos
Name[es_MX]=Archivos MX
Exec=nautilus --new-window %U
Icon=folder
Terminal=false

[Desktop Action new]
Name=Nueva ventana
Exec=nautilus %u
]==]

local l = desktop.parseDesktopEntry(LOCALIZED, "es_MX")
eq(l.name, "Archivos MX", "exact Name[es_MX]")
local l2 = desktop.parseDesktopEntry(LOCALIZED, "es")
eq(l2.name, "Archivos", "Name[es] for locale es")
local l3 = desktop.parseDesktopEntry(LOCALIZED, "en")
eq(l3.name, "Files", "base Name when there is no translation")
eq(desktop.launchCommand(l2), "nautilus --new-window", "%U is removed")

local localizedPt = desktop.parseDesktopEntry(
  "[Desktop Entry]\nType=Application\nName=Files\nName[pt]=Arquivos PT\nName[pt_BR]=Arquivos BR\nExec=true\n", "pt-BR")
eq(localizedPt.name, "Arquivos BR", "Name[pt_BR] for code pt-BR (hyphen to underscore)")
local localizedDe = desktop.parseDesktopEntry(
  "[Desktop Entry]\nType=Application\nName=Dateien\nExec=true\n", "de")
eq(localizedDe.name, "Dateien", "Name without translation: base kept")

local LINK = "[Desktop Entry]\nType=Link\nName=Web\nURL=https://example.org\nIcon=web-browser\n"
local k = desktop.parseDesktopEntry(LINK, "es")
eq(k.type, "Link", "Type=Link")
eq(k.url, "https://example.org", "Link URL")
eq(k.exec, nil, "Link without Exec")

local HIDDEN = "[Desktop Entry]\nType=Application\nName=Hidden\nExec=true\nHidden=true\nNoDisplay=true\n"
local h = desktop.parseDesktopEntry(HIDDEN, "es")
eq(h.hidden, true, "Hidden=true")
eq(h.nodisplay, true, "NoDisplay=true")

local TERM = "[Desktop Entry]\nType=Application\nName=Terminal\nExec=htop\nTerminal=true\nPath=/home/u/Proyectos\n"
local t = desktop.parseDesktopEntry(TERM, "es")
eq(t.terminal, true, "Terminal=true")
eq(t.path, "/home/u/Proyectos", "Path")
eq(desktop.launchCommand(t), "cd '/home/u/Proyectos' && htop", "preceding cd, quoted")

eq(desktop.parseDesktopEntry("", "es"), nil, "empty file")
eq(desktop.parseDesktopEntry("[Other]\nName=X\n", "es"), nil, "no [Desktop Entry] section")

-- ── field codes ─────────────────────────────────────────────────────────────

eq(desktop.stripFieldCodes("app %f"), "app", "%f")
eq(desktop.stripFieldCodes("app %F %u %U"), "app", "several codes")
eq(desktop.stripFieldCodes("echo 100%%"), "echo 100%", "literal %%")
eq(desktop.stripFieldCodes("app %i --x"), "app  --x", "%i is removed")
eq(desktop.stripFieldCodes('"/opt/app" %U   '), '"/opt/app"', "trailing spaces dropped")
eq(desktop.stripFieldCodes("app @@u @@"), "app", "flatpak leftover")
eq(desktop.launchCommand({}), nil, "no Exec means no command")
eq(desktop.launchCommand({ exec = "%U" }), nil, "Exec that was only a code becomes empty")

-- ── quoting and ordering ────────────────────────────────────────────────────

eq(desktop.shellQuote("it's a test"), "'it'\\''s a test'", "single quote")

local sorted = {
  { label = "Outlast" },
  { label = "Concat" },
  { label = "atk hub" },
  { label = "Rocket League®" },
  { label = "Fortnite" },
}
desktop.sortItems(sorted)
local order = {}
for _, item in ipairs(sorted) do
  order[#order + 1] = item.label
end
eq(table.concat(order, "|"), "atk hub|Concat|Fortnite|Outlast|Rocket League®", "alphabetical, case-insensitive")

eq(desktop.extension("foto.PNG"), "png", "extension lowercased")
eq(desktop.extension("carpeta"), "", "no extension")
eq(desktop.extension(".oculto"), "oculto", "leading dot")

-- ── resolving the entry of a block ──────────────────────────────────────────
-- Same shape icons.luau builds: `file` = on-disk name, `label` = visible name.

local ESCR = "/home/u/Escritorio"
local available = {
  { file = "brave-mhjpomocnjdkdgnfpnpgknjpecdjigic-Default.desktop", label = "ATK HUB", path = ESCR .. "/brave-mhjpomocnjdkdgnfpnpgknjpecdjigic-Default.desktop" },
  { file = "Concat", label = "Concat", path = ESCR .. "/Concat" },
  { file = "Fortnite.desktop", label = "Fortnite", path = ESCR .. "/Fortnite.desktop" },
  { file = "Outlast.desktop", label = "Outlast", path = ESCR .. "/Outlast.desktop" },
  { file = "Rocket League®.desktop", label = "Rocket League®", path = ESCR .. "/Rocket League®.desktop" },
}

local function picked(target)
  local item, why = desktop.resolveTarget(available, target)
  return item and item.label or nil, why
end

eq(picked("Fortnite.desktop"), "Fortnite", "exact file name")
eq(picked("fortnite.DESKTOP"), "Fortnite", "file name, case-insensitive")
eq(picked("Concat"), "Concat", "folder by name")
eq(picked("ATK HUB"), "ATK HUB", "visible name (file is called brave-...)")
eq(picked("Rocket League®"), "Rocket League®", "visible name with symbol")
eq(picked("atk"), "ATK HUB", "unique fragment of the visible name")
eq(picked("Fort"), "Fortnite", "unique fragment of the file name")
eq(picked(ESCR .. "/Outlast.desktop"), "Outlast", "absolute path")
eq(picked("~/Escritorio/Outlast.desktop"), nil, "~ path is not absolute here: no match")
eq(picked(""), nil, "empty means no entry picked")
eq(picked("does not exist"), nil, "absent")

local ambiguous, whyAmbiguous = picked("o")
eq(ambiguous, nil, "shared fragment does not pick")
eq(whyAmbiguous, "ambiguous", "ambiguity is reported")

-- ── Translations ────────────────────────────────────────────────────────────
-- Same key set in every language file, and no key used by the block or
-- declared in the manifest without text: a typo shows in the log, not the GUI.

local PREFIXES = { ui = true, settings = true }
local FILES = { luau = true, toml = true, json = true }

-- Flattens the nested translation JSON into dotted keys ("settings.target.label").
local function keysOf(path)
  local raw = read(path)
  local out = {}
  local stack = {}
  local i = 1
  local len = #raw
  local function skipWs()
    while i <= len and raw:sub(i, i):match("%s") do
      i = i + 1
    end
  end
  local function readString()
    i = i + 1 -- opening quote
    local buf = {}
    while i <= len do
      local c = raw:sub(i, i)
      if c == "\\" then
        buf[#buf + 1] = raw:sub(i, i + 1)
        i = i + 2
      elseif c == '"' then
        i = i + 1
        break
      else
        buf[#buf + 1] = c
        i = i + 1
      end
    end
    return table.concat(buf)
  end
  while i <= len do
    skipWs()
    local c = raw:sub(i, i)
    if c == "{" then
      i = i + 1
    elseif c == "}" then
      stack[#stack] = nil
      i = i + 1
    elseif c == '"' then
      local str = readString()
      skipWs()
      if raw:sub(i, i) == ":" then
        i = i + 1
        stack[#stack + 1] = str
      else
        out[table.concat(stack, ".")] = true
        stack[#stack] = nil
      end
    else
      i = i + 1
    end
  end
  return out
end

local function translationFiles()
  local files = {}
  local pipe = assert(io.popen("ls " .. DIR .. "/translations 2>/dev/null"))
  for name in pipe:lines() do
    if name:match("%.json$") then
      files[#files + 1] = name
    end
  end
  pipe:close()
  table.sort(files)
  return files
end

local FILES_AVAILABLE = translationFiles()
eq(#FILES_AVAILABLE >= 1, true, "translation files present")

local english = keysOf(DIR .. "/translations/en.json")
local total = 0
for key in pairs(english) do
  total = total + 1
end
eq(total > 5, true, "the text catalog was not emptied")

-- Every language declares exactly the same keys as en.json: a half-done
-- translation shows English text halfway and nobody notices.
for _, file in ipairs(FILES_AVAILABLE) do
  local keys = keysOf(DIR .. "/translations/" .. file)
  for key in pairs(english) do
    eq(keys[key], true, file .. " has " .. key)
  end
  for key in pairs(keys) do
    eq(english[key], true, "en.json has " .. key .. " (extra in " .. file .. ")")
  end
end

local SOURCES = { DIR .. "/plugin.toml", DIR .. "/icons.luau", DIR .. "/lib/desktop.luau" }
local used = {}
for _, path in ipairs(SOURCES) do
  for key in read(path):gmatch('"([%a]+%.[%w%._]+)"') do
    if PREFIXES[key:match("^(%a+)%.")] and not FILES[key:match("%.(%a+)$")] then
      used[key] = true
    end
  end
end

local referenced = 0
for key in pairs(used) do
  referenced = referenced + 1
  eq(english[key], true, "en.json has used key " .. key)
end
eq(referenced > 3, true, "the block's keys were found")

-- Manifest keys: every label_key / description_key has text.
for key in read(DIR .. "/plugin.toml"):gmatch('label_key%s*=%s*"([^"]+)"') do
  eq(english[key], true, "en.json has " .. key .. " (manifest)")
end
for key in read(DIR .. "/plugin.toml"):gmatch('description_key%s*=%s*"([^"]+)"') do
  eq(english[key], true, "en.json has " .. key .. " (manifest)")
end

print(string.format("ok — %d checks", count))
