-- Whether the buttons and the list of shortcuts are shown. Both are settings that also have a key.
local visibility = {}

local PLUGIN_ID = "ashur-d/wallpaper-widget"
local SAVE_SCRIPT = [[
then=$1; shift
while [ $# -ge 2 ]; do noctalia msg config-set "$1" "$2"; shift 2; done
[ "$then" = settings ] && noctalia msg settings-open-plugin ]] .. PLUGIN_ID

local chosen = {} -- setting -> value
local saving = {} -- the same for those on their way to the settings

local function saved(key)
  if saving[key] ~= nil then return saving[key] end
  return noctalia.getConfig(key) ~= false
end

function visibility.shown(key)
  if chosen[key] ~= nil then return chosen[key] end
  return saved(key)
end

function visibility.toggle(key)
  chosen[key] = not visibility.shown(key)
end

function visibility.isSaved()
  for key, value in pairs(chosen) do
    if value ~= saved(key) then return false end
  end
  return true
end

-- Only for after closing: Noctalia starts a panel over when a setting changes, which closes it.
-- The settings open once they are up to date, because they do not notice changes while open.
function visibility.save(opensSettings)
  if visibility.isSaved() and not opensSettings then return end
  local argv = { "/bin/sh", "-c", SAVE_SCRIPT, "sh", opensSettings and "settings" or "" }
  for key, value in pairs(chosen) do
    if value ~= saved(key) then
      saving[key] = value
      table.insert(argv, ('plugin_settings."%s".%s'):format(PLUGIN_ID, key))
      table.insert(argv, tostring(value))
    end
  end
  -- Without a callback it goes on when the panel starts over.
  noctalia.runAsync(argv)
end

return visibility
