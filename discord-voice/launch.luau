--!nonstrict
-- Shell command that starts the Discord desktop client, shared by the bar
-- widget and the panel. Extra arguments (such as a deep link) are appended by
-- the caller; both the native binary and `flatpak run` pass them to Discord.

local FLATPAK_APP_ID = "com.discordapp.Discord"

local M = {}

function M.quote(value)
  return "'" .. value:gsub("'", "'\\''") .. "'"
end

function M.command()
  if noctalia.getConfig("use_flatpak") == true then
    return "flatpak run " .. FLATPAK_APP_ID
  end
  local binary = noctalia.getConfig("discord_binary")
  if type(binary) ~= "string" or binary == "" then
    binary = "/usr/bin/discord"
  end
  return M.quote(binary)
end

return M
