--!nonstrict
-- Names of installed applications by desktop-entry id.
local DIRS = {
    "~/.local/share/applications/",
    "~/.local/share/flatpak/exports/share/applications/",
    "/var/lib/flatpak/exports/share/applications/",
    "/usr/local/share/applications/",
    "/usr/share/applications/",
}
return function(id)
    for _, dir in ipairs(DIRS) do
        local text = noctalia.fileExists(dir .. id .. ".desktop") and noctalia.readFile(dir .. id .. ".desktop")
        if text then
            local at = text:find("\nName=", 1, true)
            local stop = at and text:find("\n", at + 1, true)
            return at and text:sub(at + 6, (stop or #text + 1) - 1) or id
        end
    end
end
