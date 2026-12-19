--!nonstrict
-- desktop.luau — pure reading of the Desktop folder: user-dirs, .desktop
-- entries, launch command assembly and target resolution.
-- `noctalia` and `ui` are never touched here: the module loads (and is tested)
-- without Noctalia.

local M = {}

-- Exec field codes (Desktop Entry specification): %f %F %u %U %d %D %n %N %i
-- %c %k %v %m are replaced by nothing; %% is a literal %.
local FIELD_CODES = {
  f = true, F = true, u = true, U = true, d = true, D = true,
  n = true, N = true, i = true, c = true, k = true, v = true, m = true,
}

-- "XDG_DESKTOP_DIR=\"$HOME/Escritorio\"" -> "~/Escritorio".
-- Noctalia expands `~` in its paths, but not `$HOME`.
function M.parseUserDirs(text)
  if not text then
    return nil
  end
  for line in text:gmatch("[^\r\n]+") do
    if not line:match("^%s*#") then
      local value = line:match('^%s*XDG_DESKTOP_DIR%s*=%s*"(.-)"%s*$')
      if value and value ~= "" then
        value = value:gsub("^%$HOME/?", "~/")
        return value
      end
    end
  end
  return nil
end

-- Candidate `Name[...]` keys for a Noctalia language code: `es`, `es_MX`,
-- `es-MX` and the base language (`pt-BR` -> `pt`). .desktop files use
-- underscores (`Name[pt_BR]`) while Noctalia uses hyphens (`pt-BR`).
local function nameCandidates(lang)
  local out = {}
  local function add(value)
    if value and value ~= "" then
      for _, seen in ipairs(out) do
        if seen == value then
          return
        end
      end
      out[#out + 1] = value
    end
  end
  add(lang)
  add((lang:gsub("-", "_")))
  add((lang:gsub("_", "-")))
  add(lang:match("^([^_%.%-]+)"))
  return out
end

-- Localized name: first candidate present, otherwise the base `Name`.
local function pickName(localized, fallback, lang)
  if lang and lang ~= "" then
    for _, candidate in ipairs(nameCandidates(lang)) do
      if localized[candidate] then
        return localized[candidate]
      end
    end
  end
  return fallback
end

-- Returns the table of the [Desktop Entry] section, or nil when the file has
-- none. Only the first Desktop Entry section is read.
function M.parseDesktopEntry(content, lang)
  if not content then
    return nil
  end

  local data = {
    terminal = false,
    hidden = false,
    nodisplay = false,
  }
  local defaultName = nil
  local localized = {}
  local inEntry = false

  for line in content:gmatch("[^\r\n]+") do
    local section = line:match("^%s*%[(.-)%]%s*$")
    if section then
      if inEntry then
        break
      end
      inEntry = (section == "Desktop Entry")
    elseif inEntry then
      local key, value = line:match("^%s*([^=]+)%s*=%s*(.-)%s*$")
      if key then
        if key == "Name" then
          defaultName = value
        elseif key == "Exec" then
          data.exec = value
        elseif key == "Icon" then
          data.icon = value
        elseif key == "Path" then
          data.path = value
        elseif key == "URL" then
          data.url = value
        elseif key == "Type" then
          data.type = value
        elseif key == "Terminal" then
          data.terminal = (value == "true")
        elseif key == "Hidden" then
          data.hidden = (value == "true")
        elseif key == "NoDisplay" then
          data.nodisplay = (value == "true")
        else
          local lname = key:match("^Name%[(.+)%]$")
          if lname then
            localized[lname] = value
          end
        end
      end
    end
  end

  data.name = pickName(localized, defaultName, lang)

  if not inEntry then
    return nil
  end
  return data
end

function M.stripFieldCodes(exec)
  if not exec then
    return nil
  end
  local out = exec:gsub("%%(.)", function(code)
    if code == "%" then
      return "%"
    elseif FIELD_CODES[code] then
      return ""
    end
    -- An unknown % is left as is.
    return "%" .. code
  end)
  out = out:gsub("@@[%w_]*%s*@@", "") -- flatpak leftovers (@@u @@)
  out = out:gsub("%s+$", "")
  out = out:gsub("^%s+", "")
  return out
end

function M.shellQuote(value)
  return "'" .. value:gsub("'", "'\\''") .. "'"
end

-- Line passed to `sh -c`: the Exec without field codes and, when the entry
-- declares Path, a preceding cd.
function M.launchCommand(entry)
  if not entry then
    return nil
  end
  local cmd = M.stripFieldCodes(entry.exec)
  if not cmd or cmd == "" then
    return nil
  end
  if entry.path and entry.path ~= "" then
    cmd = "cd " .. M.shellQuote(entry.path) .. " && " .. cmd
  end
  return cmd
end

-- Alphabetical, case-insensitive.
function M.sortItems(items)
  table.sort(items, function(a, b)
    local la = tostring(a.label or ""):lower()
    local lb = tostring(b.label or ""):lower()
    if la ~= lb then
      return la < lb
    end
    return tostring(a.label or "") < tostring(b.label or "")
  end)
  return items
end

-- Split "file.txt" into name and extension (to pick a fallback icon).
function M.extension(name)
  if not name then
    return ""
  end
  local ext = name:match("%.([%w]+)$")
  return ext and ext:lower() or ""
end

-- Resolves the entry a desktop block asks for. Each block carries its own
-- `target`, which can be:
--   * an absolute path (or one starting with ~) to the file or folder,
--   * the file name inside the folder (Fortnite.desktop, Concat),
--   * the visible name (ATK HUB, Rocket League®),
--   * a fragment of either, as long as two entries do not share it.
-- Returns the item found; nil when there is none, and nil, "ambiguous" when
-- several match.
function M.resolveTarget(items, target)
  if not target or target == "" then
    return nil
  end
  local needle = target
  if needle:sub(1, 1) == "/" or needle:sub(1, 2) == "~/" then
    for _, item in ipairs(items) do
      if item.path == needle then
        return item
      end
    end
    return nil
  end

  local lower = needle:lower()
  for _, item in ipairs(items) do
    local file = tostring(item.file or ""):lower()
    local label = tostring(item.label or ""):lower()
    if file == lower or label == lower then
      return item
    end
  end

  local matches = {}
  for _, item in ipairs(items) do
    local file = tostring(item.file or ""):lower()
    local label = tostring(item.label or ""):lower()
    if label:find(lower, 1, true) ~= nil or file:find(lower, 1, true) ~= nil then
      matches[#matches + 1] = item
    end
  end
  if #matches == 1 then
    return matches[1]
  end
  if #matches > 1 then
    return nil, "ambiguous"
  end
  return nil
end

return M
