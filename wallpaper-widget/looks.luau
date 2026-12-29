-- The theme that belongs to a single wallpaper: light or dark mode, and a palette. Noctalia keeps
-- them with its wallpaper favorites and switches to them by itself, whatever changes the wallpaper.
local toml = require("./toml.luau")

local looks = {}

looks.MODES = { "dark", "light" }
-- Ways to make colors from the wallpaper.
looks.STYLES = {
  "soft", "muted", "vibrant", "faithful", "dysfunctional",
  "m3-content", "m3-tonal-spot", "m3-fruit-salad", "m3-rainbow", "m3-monochrome",
}

local TIMEOUT_MS = 10000

-- The key that names the palette of each source.
local PALETTE_KEYS = {
  builtin = "builtin_palette",
  wallpaper = "wallpaper_scheme",
  community = "community_palette",
  custom = "custom_palette",
}

local favorites = {} -- as in Noctalia's configuration, with the changes that are being saved
local changes = {} -- what is still to be saved: { path, mode or palette, value }
local isSaving = false
local saveCount = 0
local added = nil -- paths of the favorites that exist only because of their theme

local function addedFile()
  local dir = noctalia.pluginDataDir()
  return dir and dir .. "/themed.json" or nil
end

local function isAdded(path)
  if not added then
    local file = addedFile()
    local text = file and noctalia.fileExists(file) and noctalia.readFile(file)
    local saved = text and noctalia.json.decode(text)
    added = {}
    for _, known in ipairs(type(saved) == "table" and saved or {}) do
      added[known] = true
    end
  end
  return added[path] == true
end

local function setAdded(path, value)
  if isAdded(path) == value then return end
  added[path] = if value then true else nil
  local paths = {}
  for known in pairs(added) do
    table.insert(paths, known)
  end
  local file = addedFile()
  if file then noctalia.writeFile(file, noctalia.json.encode(paths)) end
end

-- Forgets those whose star was removed elsewhere: a star that comes back is the user's own.
local function checkAdded(list)
  isAdded("") -- loads them
  local starred = {}
  for _, favorite in ipairs(list) do
    starred[favorite.path] = true
  end
  for path in pairs(table.clone(added)) do
    if not starred[path] then setAdded(path, false) end
  end
end

-- Like Noctalia reads the path of a favorite.
local function expand(path)
  if path:sub(1, 6) == "color:" then return path end
  path = path:gsub("%${([^}]*)}", function(name) return noctalia.getenv(name) or "" end)
  path = path:gsub("%$([%a_][%w_]*)", function(name) return noctalia.getenv(name) or "" end)
  path = noctalia.expandPath(path):gsub("/+", "/")
  local count
  repeat
    path, count = path:gsub("/%./", "/")
  until count == 0
  return path
end

local function find(list, path)
  for i, favorite in ipairs(list) do
    if favorite.path == path or expand(favorite.path) == path then return favorite, i end
  end
  return nil
end

-- stars collects which favorites exist only because of their theme, as path -> true or false.
local function change(list, item, stars)
  local favorite, index = find(list, item.path)
  if not favorite then
    if not item.value then return end
    favorite = { path = item.path }
    table.insert(list, favorite)
    index = #list
    if stars then stars[item.path] = true end
  end
  if item.key == "mode" then
    favorite.theme_mode = item.value
  else
    favorite.palette_source = nil
    for _, key in pairs(PALETTE_KEYS) do
      favorite[key] = nil
    end
    if item.value then
      local source, name = item.value:match("^(%S+) (.+)$")
      favorite.palette_source = source
      favorite[PALETTE_KEYS[source]] = name
    end
  end
  -- A star that the user set stays.
  local isOurs = stars and (stars[item.path] or isAdded(item.path))
  if isOurs and next(favorite, next(favorite)) == nil then
    table.remove(list, index)
    stars[item.path] = false
  end
end

-- The export leaves out configuration for the whole system. Its favorites count as long as the
-- user has none, and would be lost by saving others.
local function hasSystemFavorites()
  local folders = noctalia.getenv("XDG_CONFIG_DIRS")
  if not folders or folders == "" then folders = "/etc/xdg" end
  for folder in folders:gmatch("[^:]+") do
    for _, name in ipairs(noctalia.listDir(folder .. "/noctalia") or {}) do
      local text = name:match("%.toml$") and noctalia.readFile(folder .. "/noctalia/" .. name)
      if text and text:find("favorite", 1, true) then return true end
    end
  end
  return false
end

-- Calls onDone with the favorites, or with nil unless every one of them is understood, because
-- they can only be saved all together.
local function read(onDone)
  return noctalia.runAsync({ "noctalia", "config", "export", "merged", "--credentials", "omit" }, function(result)
    local isComplete = result and result.exitCode == 0 and not result.stdoutTruncated
    local config = isComplete and toml.decode(result.stdout or "")
    if not config then return onDone(nil) end
    local list = config.wallpaper and config.wallpaper.favorite or {}
    if next(list) and #list == 0 then return onDone(nil) end
    for _, favorite in ipairs(list) do
      if type(favorite) ~= "table" or type(favorite.path) ~= "string" then return onDone(nil) end
      for _, value in pairs(favorite) do
        if type(value) == "table" and not value.literal then return onDone(nil) end
      end
    end
    if #list == 0 and hasSystemFavorites() then return onDone(nil) end
    onDone(list)
  end, TIMEOUT_MS)
end

local function encode(list)
  local items = {}
  for _, favorite in ipairs(list) do
    local fields = {}
    for key, value in pairs(favorite) do
      table.insert(fields, toml.encodeString(key) .. " = " .. (value.literal or toml.encodeString(value)))
    end
    table.sort(fields)
    table.insert(items, "{ " .. table.concat(fields, ", ") .. " }")
  end
  return "[" .. table.concat(items, ", ") .. "]"
end

-- Loads the themes; onReady runs once they are known.
function looks.refresh(onReady)
  local savesBefore = saveCount
  read(function(list)
    -- What was read before a change is out of date.
    if isSaving or saveCount ~= savesBefore then return end
    favorites = list or {}
    if list then checkAdded(list) end
    onReady()
  end)
end

local function save(onDone)
  if isSaving or #changes == 0 then return end
  local function finish(isSaved)
    isSaving = false
    if not isSaved then
      changes = {}
      noctalia.notifyError(noctalia.tr("panel.title"), noctalia.tr("look.save_failed"))
      looks.refresh(onDone)
      return
    end
    onDone()
    save(onDone)
  end
  isSaving = true
  saveCount = saveCount + 1
  -- Afresh, because Noctalia's own wallpaper panel changes them as well.
  local isReading = read(function(list)
    if not list then return finish(false) end
    checkAdded(list)
    local stars = {}
    for _, item in ipairs(changes) do
      change(list, item, stars)
    end
    changes = {}
    local argv = { "noctalia", "msg", "config-set", "wallpaper.favorite", encode(list) }
    local isWriting = noctalia.runAsync(argv, function(result)
      local isSaved = result ~= nil and result.exitCode == 0 and (result.stdout or ""):match("^ok") ~= nil
      if isSaved then
        for path, value in pairs(stars) do
          setAdded(path, value)
        end
        favorites = list
        -- Those made in the meantime are saved next.
        for _, item in ipairs(changes) do
          change(favorites, item)
        end
      end
      finish(isSaved)
    end, TIMEOUT_MS)
    if not isWriting then finish(false) end
  end)
  if not isReading then finish(false) end
end

-- Returns { mode, palette }; what is missing follows the general theme. The palette is a source
-- and a name, like "wallpaper soft" or "builtin Nord".
function looks.of(path)
  local favorite = find(favorites, path)
  if not favorite then return {} end
  local source = favorite.palette_source
  local name = favorite[PALETTE_KEYS[source] or ""]
  return { mode = favorite.theme_mode, palette = name and source .. " " .. name or nil }
end

-- key is "mode" or "palette"; a value of nil goes back to the general theme. Noctalia switches at
-- once when the wallpaper is in use.
function looks.set(path, key, value, onDone)
  local item = { path = path, key = key, value = value }
  table.insert(changes, item)
  change(favorites, item)
  save(onDone)
end

-- Whether wallpapers without a mode of their own are shown in dark mode.
function looks.isDarkByDefault()
  local mode = noctalia.getSetting("theme.mode")
  if mode == "dark" or mode == "light" then return mode == "dark" end
  return noctalia.isDarkMode()
end

return looks
