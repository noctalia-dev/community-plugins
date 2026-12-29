-- The named themes that can be given to a wallpaper: those built into Noctalia, the community
-- themes it has downloaded, and the user's own.
local themes = {}

-- What Noctalia's own themes look like, which plugins cannot ask for. The order of the colors:
local ROLES = { "primary", "secondary", "tertiary", "surface" }
local BUILTIN = {
  { "Ayu", { "#e6b450", "#aad94c", "#39bae6", "#0b0e14" }, { "#ff8f40", "#86b300", "#55b4d4", "#f8f9fa" } },
  { "Catppuccin", { "#cba6f7", "#fab387", "#94e2d5", "#1e1e2e" }, { "#8839ef", "#fe640b", "#40a02b", "#eff1f5" } },
  { "Dracula", { "#bd93f9", "#ff79c6", "#8be9fd", "#282a36" }, { "#8332f4", "#ff1399", "#0398b9", "#f8f8f2" } },
  { "Eldritch", { "#37f499", "#04d1f9", "#a48cf2", "#212337" }, { "#fb5bb6", "#0ad6ff", "#8a69f7", "#f0f3f4" } },
  { "Gruvbox", { "#b8bb26", "#fabd2f", "#83a598", "#282828" }, { "#98971a", "#d79921", "#458588", "#fbf1c7" } },
  { "Kanagawa", { "#76946a", "#c0a36e", "#7e9cd8", "#1f1f28" }, { "#6f894e", "#77713f", "#4d699b", "#f2ecbc" } },
  { "Noctalia", { "#f7e9a8", "#b3b8ed", "#a0ddc0", "#15162e" }, { "#5058b1", "#555e88", "#3b4168", "#dcddea" } },
  { "Nord", { "#8fbcbb", "#88c0d0", "#5e81ac", "#2e3440" }, { "#5e81ac", "#64adc2", "#6fa9a8", "#eceff4" } },
  { "Rosé Pine", { "#ebbcba", "#9ccfd8", "#31748f", "#191724" }, { "#d7827e", "#56949f", "#286983", "#fffaf3" } },
  { "Tokyo-Night", { "#7aa2f7", "#bb9af7", "#9ece6a", "#1a1b26" }, { "#2e7de9", "#9854f1", "#587539", "#e1e2e7" } },
}

local home = noctalia.getenv("HOME") or "~"

local function directory(own, general, default)
  for _, name in ipairs({ own, general }) do
    local value = noctalia.getenv(name)
    if value and value ~= "" then return value .. "/noctalia/" end
  end
  return home .. default .. "/noctalia/"
end

local FOLDERS = {
  community = directory("NOCTALIA_STATE_HOME", "XDG_STATE_HOME", "/.local/state") .. "community-palettes/",
  custom = directory("NOCTALIA_CONFIG_HOME", "XDG_CONFIG_HOME", "/.config") .. "palettes/",
}

local list = nil
local colorsOf = {} -- palette -> { dark, light }, or false when they cannot be read

for _, theme in ipairs(BUILTIN) do
  local colors = {}
  for variant, values in pairs({ dark = theme[2], light = theme[3] }) do
    colors[variant] = {}
    for i, role in ipairs(ROLES) do
      colors[variant][role] = values[i]
    end
  end
  colorsOf["builtin " .. theme[1]] = colors
end

-- Looks at the files afresh, for example each time the carousel opens.
function themes.refresh()
  list = nil
  for palette in pairs(colorsOf) do
    if not palette:match("^builtin ") then colorsOf[palette] = nil end
  end
end

-- Returns { palette, name, file } for every theme.
function themes.all()
  if list then return list end
  list = {}
  for _, theme in ipairs(BUILTIN) do
    table.insert(list, { palette = "builtin " .. theme[1], name = theme[1] })
  end
  for _, source in ipairs({ "community", "custom" }) do
    local found = {}
    for _, filename in ipairs(noctalia.listDir(FOLDERS[source]) or {}) do
      local name = filename:match("^([^.].*)%.json$")
      if name then
        if source == "community" then
          name = name:gsub("%%(%x%x)", function(digits) return string.char(tonumber(digits, 16)) end)
        end
        table.insert(found, { palette = source .. " " .. name, name = name, file = FOLDERS[source] .. filename })
      end
    end
    table.sort(found, function(a, b) return a.name:lower() < b.name:lower() end)
    table.move(found, 1, #found, #list + 1, list)
  end
  return list
end

-- Older files write "mPrimary" for "primary".
local function readVariant(values)
  if type(values) ~= "table" then return nil end
  local colors = {}
  for _, role in ipairs(ROLES) do
    local color = values[role] or values["m" .. role:sub(1, 1):upper() .. role:sub(2)]
    if type(color) ~= "string" or not color:match("^#%x%x%x%x%x%x") then return nil end
    colors[role] = color
  end
  return colors
end

-- Returns { dark = { [role] = color }, light = ... }, or nil when they cannot be read.
function themes.colors(theme)
  local known = colorsOf[theme.palette]
  if known == nil then
    local text = noctalia.readFile(theme.file)
    local palette = text and noctalia.json.decode(text)
    palette = type(palette) == "table" and palette or {}
    local dark = readVariant(palette.dark) or readVariant(palette)
    local light = readVariant(palette.light) or dark
    known = light and { dark = dark or light, light = light } or false
    colorsOf[theme.palette] = known
  end
  return known or nil
end

return themes
