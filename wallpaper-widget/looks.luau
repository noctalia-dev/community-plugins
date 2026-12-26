-- Light or dark mode and the color style that belong to single wallpapers. Everything without a
-- look of its own gets the user's general theme back.
local looks = {}

looks.MODES = { "dark", "light" }
looks.STYLES = {
  "soft", "muted", "vibrant", "faithful", "dysfunctional",
  "m3-content", "m3-tonal-spot", "m3-fruit-salad", "m3-rainbow", "m3-monochrome",
}

-- For this long after a change the reported theme may still be the previous one.
local SETTLE_MS = 2000

-- The setting that names the palette of each source.
local PALETTE_SETTINGS = {
  builtin = "theme.builtin",
  wallpaper = "theme.wallpaper_scheme",
  community = "theme.community_palette",
  custom = "theme.custom_palette",
}

local function readJson(name)
  local dir = noctalia.pluginDataDir()
  local file = dir and dir .. "/" .. name
  local text = file and noctalia.fileExists(file) and noctalia.readFile(file)
  local value = text and noctalia.json.decode(text)
  return type(value) == "table" and value or {}
end

local function writeJson(name, value)
  local dir = noctalia.pluginDataDir()
  -- An empty table would be encoded as a list.
  if dir then noctalia.writeFile(dir .. "/" .. name, next(value) and noctalia.json.encode(value) or "{}") end
end

local lookOf = nil -- path -> { mode = ..., style = ... }, both optional

-- The bar widget runs on its own and reads afresh what the carousel saved.
function looks.refresh()
  lookOf = readJson("looks.json")
end

-- Returns { mode, style }; what is missing follows the general theme.
function looks.of(path)
  if not lookOf then looks.refresh() end
  local look = lookOf[path]
  return type(look) == "table" and look or {}
end

-- key is "mode" or "style"; a value of nil goes back to the general theme.
function looks.set(path, key, value)
  local look = table.clone(looks.of(path))
  look[key] = value
  lookOf[path] = if next(look) then look else nil
  writeJson("looks.json", lookOf)
end

-- The theme as { mode, palette }, where palette is what `color-scheme-set` takes.
local function currentTheme()
  local source = noctalia.getSetting("theme.source")
  local setting = PALETTE_SETTINGS[source]
  local name = setting and noctalia.getSetting(setting)
  return {
    mode = noctalia.getSetting("theme.mode"),
    palette = name and name ~= "" and source .. " " .. name or nil,
  }
end

-- Whether wallpapers without a mode of their own are shown in dark mode. The theme in use can
-- belong to a single wallpaper, or still be changing.
function looks.isDarkByDefault()
  local saved = readJson("theme.json")
  local mode = noctalia.getSetting("theme.mode")
  local applied = saved.applied and saved.applied.mode
  local isSettling = saved.at ~= nil and math.abs(noctalia.nowMs() - saved.at) < SETTLE_MS
  if saved.general and (isSettling or mode == applied) then mode = saved.general.mode end
  if mode == "dark" or mode == "light" then return mode == "dark" end
  return noctalia.isDarkMode()
end

local queue = {} -- pairs of a command and its value
local isRunning = false

-- One after another, so that quick changes end with the last one.
local function runNext()
  local command = table.remove(queue, 1)
  isRunning = command ~= nil
  if not command then return end
  local argv = { "noctalia", "msg", command[1] }
  -- The source and the name of a palette are separate arguments.
  local source, name = command[2]:match("^(%S+) (.+)$")
  for _, argument in ipairs(source and { source, name } or { command[2] }) do
    table.insert(argv, argument)
  end
  if not noctalia.runAsync(argv, runNext) then runNext() end
end

-- Switches to the theme of a wallpaper that was just put up. What the user chose in the
-- meantime counts as the general theme from then on.
function looks.follow(path)
  if not path or path == "" then return end
  looks.refresh()
  local look = looks.of(path)
  local saved = readJson("theme.json")
  if not next(look) and not saved.general then return end

  local current = currentTheme()
  local applied, general = saved.applied or {}, saved.general or {}
  local isSettling = saved.at ~= nil and math.abs(noctalia.nowMs() - saved.at) < SETTLE_MS
  local wanted = {
    mode = look.mode,
    palette = look.style and "wallpaper " .. look.style or nil,
  }
  local commands = {}
  for _, key in ipairs({ "mode", "palette" }) do
    local now = isSettling and applied[key] or current[key]
    if general[key] == nil or now ~= applied[key] then general[key] = now end
    wanted[key] = wanted[key] or general[key]
    if wanted[key] and wanted[key] ~= now then
      table.insert(commands, { key == "mode" and "theme-mode-set" or "color-scheme-set", wanted[key] })
    end
  end
  if #commands == 0 and saved.general then return end

  writeJson("theme.json", { general = general, applied = wanted, at = noctalia.nowMs() })
  for _, command in ipairs(commands) do
    table.insert(queue, command)
  end
  if not isRunning then runNext() end
end

return looks
