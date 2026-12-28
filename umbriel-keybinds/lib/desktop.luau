--!nonstrict
-- Read-only freedesktop desktop-entry index.
-- Builds a small program -> Tabler glyph cache from .desktop files.
-- Never writes; only uses noctalia.listDir / readFile / readFileAsync / getenv.

local shell = require("./shell.luau")

local M = {}

local ready = false
local byProgram = {}
local scanning = false
local asyncPending = 0
local asyncOnDone = nil

-- ---------- small helpers ----------
local trim = shell.trim
local stripQuotes = shell.stripQuotes
local baseName = shell.baseName
local tokenize = shell.tokenize

local function lower(text)
  return trim(text):lower()
end

local function isEnv(name)
  if noctalia and noctalia.getenv then return noctalia.getenv(name) end
  return nil
end

local function firstExecutableToken(exec)
  local tokens = tokenize(exec)
  local index = 1
  while tokens[index] do
    local token = stripQuotes(tokens[index])
    local name = lower(baseName(token))
    if name == "env" then
      index = index + 1
      while tokens[index] and (tokens[index]:sub(1, 1) == "-"
        or tokens[index]:match("^[%w_]+=")) do
        index = index + 1
      end
    elseif token == "--" then
      index = index + 1
      return tokens[index] and stripQuotes(tokens[index]) or ""
    elseif name == "flatpak" or name == "snap" then
      while tokens[index] do
        if lower(stripQuotes(tokens[index])) == "run" then
          index = index + 1
          while tokens[index] and tokens[index]:sub(1, 1) == "-" do index = index + 1 end
          return tokens[index] and stripQuotes(tokens[index]) or ""
        end
        index = index + 1
      end
      return ""
    elseif name == "sh" or name == "bash" or name == "zsh" or name == "fish" then
      return ""
    elseif token:sub(1, 1) == "-" or token:match("^[%w_]+=") then
      index = index + 1
    else
      return token
    end
  end
  return ""
end

-- ---------- desktop-entry parsing ----------
local function hasCategory(entry, category)
  return entry.categories[category:lower()] == true
end

local function boolean(value)
  value = lower(value)
  return value == "true" or value == "1" or value == "yes"
end

local CATEGORY_RULES = {
  -- app categories, most specific first
  { "WebBrowser", "browser" },
  { "Email", "mail" },
  { "InstantMessaging", "message" },
  { "Chat", "message" },
  { "IRCClient", "message" },
  { "FileManager", "folder-open" },
  { "FileTools", "folder" },
  { "Game", "device-gamepad-2" },
  { "ActionGame", "device-gamepad-2" },
  { "AdventureGame", "device-gamepad-2" },
  { "ArcadeGame", "device-gamepad-2" },
  { "Emulator", "device-gamepad-2" },
  { "Music", "music" },
  { "Audio", "music" },
  { "Player", "player-play" },
  { "Video", "movie" },
  { "TV", "movie" },
  { "AudioVideo", "movie" },
  { "Recorder", "video" },
  { "IDE", "code" },
  { "TextEditor", "file-text" },
  { "Development", "code" },
  { "Graphics", "photo" },
  { "Photography", "camera" },
  { "2DGraphics", "palette" },
  { "RasterGraphics", "photo" },
  { "VectorGraphics", "palette" },
  { "3DGraphics", "cube" },
  { "ImageProcessing", "photo" },
  { "Spreadsheet", "table" },
  { "Presentation", "presentation" },
  { "WordProcessor", "file-text" },
  { "Office", "file-text" },
  { "Calendar", "calendar" },
  { "Settings", "settings" },
  { "DesktopSettings", "settings" },
  { "HardwareSettings", "settings" },
  { "PackageManager", "package" },
  { "Archiving", "file-zip" },
  { "Calculator", "calculator" },
  { "Monitor", "activity" },
  { "Security", "shield" },
  { "Education", "school" },
  { "Science", "flask" },
  { "Engineering", "flask" },
  { "Languages", "book" },
  { "Database", "database" },
  { "Network", "cloud" },
  { "FileTransfer", "cloud-download" },
  { "System", "device-desktop" },
  { "Utility", "apps" },
  -- terminal apps
  { "TerminalEmulator", "terminal" },
  { "ConsoleOnly", "terminal" },
  { "Shell", "terminal" },
}

local function glyphForEntry(entry)
  if entry.terminal then return "terminal" end
  for _, rule in ipairs(CATEGORY_RULES) do
    if hasCategory(entry, rule[1]) then return rule[2] end
  end
  return "apps"
end

local function parseDesktop(text, sourcePath)
  local inEntry = false
  local entry = { categories = {}, hasEntry = false }
  local id = baseName(sourcePath or ""):gsub("%.desktop$", "")

  -- Match only plain key names. Localised keys such as Name[de] are skipped
  -- immediately, which matters on large files with hundreds of translations.
  for line in tostring(text or ""):gmatch("[^\r\n]+") do
    local section = line:match("^%s*%[([^%]]+)%s*%]%s*$")
    if section then
      if entry.hasEntry then break end
      inEntry = section == "Desktop Entry"
      if inEntry then entry.hasEntry = true end
    elseif inEntry then
      local key, value = line:match("^%s*([%w_%-]+)%s*=%s*(.-)%s*$")
      if key then
        if key == "Type" then
          entry.type = value
        elseif key == "Exec" then
          entry.exec = value
        elseif key == "TryExec" then
          entry.tryExec = value
        elseif key == "Categories" then
          for category in value:gmatch("[^;]+") do
            category = trim(category)
            if category ~= "" then entry.categories[category:lower()] = true end
          end
        elseif key == "Terminal" then
          entry.terminal = boolean(value)
        elseif key == "NoDisplay" then
          entry.noDisplay = boolean(value)
        elseif key == "Hidden" then
          entry.hidden = boolean(value)
        elseif key == "StartupWMClass" then
          entry.startupWMClass = value
        end
      end
    end
  end

  entry.id = id
  return entry
end

local function index(key, glyph)
  key = lower(baseName(tostring(key or ""))):gsub("%.desktop$", "")
  if key == "" then return end
  -- first writer wins; applicationDirs() is in priority order
  if byProgram[key] == nil then byProgram[key] = glyph end
end

local function addAlias(alias, glyph)
  alias = trim(tostring(alias or ""))
  if alias == "" then return end
  index(alias, glyph)
end

local function indexEntry(entry)
  if not entry.hasEntry then return end
  if entry.hidden or entry.noDisplay then return end
  if entry.type and entry.type ~= "Application" then return end

  local glyph = glyphForEntry(entry)
  addAlias(entry.id, glyph)
  addAlias(entry.startupWMClass, glyph)
  addAlias(entry.tryExec, glyph)

  local executable = firstExecutableToken(entry.exec or "")
  if executable ~= "" then
    addAlias(baseName(executable), glyph)
    -- Flatpak app id and reverse-DNS short name both match common keybinds.
    addAlias(executable, glyph)
    local short = executable:match("([^%.]+)$")
    if short then addAlias(short, glyph) end
  end
end

-- ---------- XDG directories ----------
local function addDir(list, seen, dir)
  dir = trim(tostring(dir or ""))
  if dir == "" then return end
  if dir ~= "/" then dir = dir:gsub("[/\\]+$", "") end
  if seen[dir] then return end
  seen[dir] = true
  list[#list + 1] = dir
end

local function applicationDirs()
  local list, seen = {}, {}
  local home = isEnv("HOME") or ""

  local dataHome = isEnv("XDG_DATA_HOME")
  if not dataHome or dataHome == "" then dataHome = home .. "/.local/share" end
  addDir(list, seen, dataHome .. "/applications")

  local dataDirs = isEnv("XDG_DATA_DIRS")
  if not dataDirs or dataDirs == "" then dataDirs = "/usr/local/share:/usr/share" end
  for dir in dataDirs:gmatch("[^:]+") do
    addDir(list, seen, trim(dir) .. "/applications")
  end

  -- Flatpak / Snap fallbacks when XDG_DATA_DIRS does not already include them.
  if home ~= "" then
    addDir(list, seen, home .. "/.local/share/flatpak/exports/share/applications")
  end
  addDir(list, seen, "/var/lib/flatpak/exports/share/applications")
  addDir(list, seen, "/var/lib/snapd/desktop/applications")

  return list
end

local function listDir(dir)
  if not (noctalia and noctalia.listDir) then return {} end
  local entries, _err = noctalia.listDir(dir)
  return type(entries) == "table" and entries or {}
end

local function readFile(path)
  if not (noctalia and noctalia.readFile) then return nil end
  local contents, _err = noctalia.readFile(path)
  return contents
end

-- ---------- public ----------
function M.ready()
  return ready
end

-- Collect .desktop paths in priority order (first writer wins).
local function desktopPaths()
  local paths = {}
  for _, dir in ipairs(applicationDirs()) do
    for _, entry in ipairs(listDir(dir)) do
      if type(entry) == "string" then
        local name = baseName(entry)
        if name:match("%.desktop$") then
          local path = entry
          if not (entry:sub(1, 1) == "/" or entry:match("^%a:")) then
            path = dir .. "/" .. entry
          end
          paths[#paths + 1] = path
        end
      end
    end
  end
  return paths
end

local function indexPath(path)
  local contents = readFile(path)
  if contents then
    indexEntry(parseDesktop(contents, path))
  end
end

-- Synchronous fallback used by tests and hosts without readFileAsync.
function M.ensure()
  if ready then return true end
  scanning = true
  byProgram = {}
  for _, path in ipairs(desktopPaths()) do indexPath(path) end
  ready = true
  scanning = false
  return true
end

function M.glyphForProgram(program)
  if not ready then return nil end
  local key = lower(baseName(tostring(program or ""))):gsub("%.desktop$", "")
  if key == "" then return nil end
  return byProgram[key]
end

-- Async build using noctalia.readFileAsync (API 23). `onDone` fires once when
-- every queued .desktop read has completed. The host allows at most four
-- outstanding reads per runtime, so start the next one as each accepted read
-- finishes instead of submitting the whole directory and losing rejections.
local MAX_IN_FLIGHT = 4

function M.ensureAsync(onDone)
  if ready then
    if onDone then onDone() end
    return true
  end
  if scanning then return false end

  scanning = true
  byProgram = {}
  asyncOnDone = onDone

  local paths = desktopPaths()
  asyncPending = #paths

  local function finish()
    ready = true
    scanning = false
    asyncPending = 0
    local callback = asyncOnDone
    asyncOnDone = nil
    if callback then callback() end
  end

  if asyncPending == 0 then
    finish()
    return true
  end

  if not (noctalia and noctalia.readFileAsync) then
    scanning = false
    asyncPending = 0
    asyncOnDone = nil
    local done = M.ensure()
    if done and onDone then onDone() end
    return done
  end

  local nextIndex = 1
  local inFlight = 0

  local pump
  pump = function()
    while inFlight < MAX_IN_FLIGHT and nextIndex <= #paths do
      local path = paths[nextIndex]
      local started = noctalia.readFileAsync(path, function(contents, _err)
        inFlight = inFlight - 1
        asyncPending = asyncPending - 1
        if contents then
          indexEntry(parseDesktop(contents, path))
        end
        if asyncPending <= 0 then
          finish()
        else
          pump()
        end
      end)
      if started then
        nextIndex = nextIndex + 1
        inFlight = inFlight + 1
      elseif inFlight > 0 then
        -- A slot is still occupied; its completion will call pump again.
        break
      else
        -- Nothing is in flight, so waiting cannot make progress. Skip this
        -- path rather than stalling the whole index.
        nextIndex = nextIndex + 1
        asyncPending = asyncPending - 1
      end
    end
    if asyncPending <= 0 then finish() end
  end

  pump()
  return true
end

return M
