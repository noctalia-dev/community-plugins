--!nonstrict
-- Finder actions are local, never application activation keys.
local Desktop = require("./desktop.luau")
local M = {}
local function disabled(label) return { label = label, enabled = false } end
local function menu(label, children)
    return { label = label, key = label, enabled = true, children = children }
end
local function dir(label, id, glyph) return Desktop.row(label, glyph, "special", id) end
local function newWindow(label)
    local custom = Desktop.config().newWindow
    if custom then return Desktop.row(label, "folder", "argv", custom) end
    return Desktop.row(label, "folder", "file-manager")
end
local function preferences()
    local custom = Desktop.config().preferences
    if custom then return Desktop.row("File Manager Preferences...", "settings", "argv", custom) end
    return disabled("File Manager Preferences...")
end
local function go()
    return {
        dir("Home", "home", "home"), dir("Documents", "documents", "file"),
        dir("Downloads", "downloads", "download"), dir("Desktop", "desktop", "device-desktop"),
        Desktop.row("Trash", "trash", "trash"),
    }
end
function M.appMenu()
    local out = { newWindow("New " .. Desktop.name() .. " Window"), preferences(),
        { label = "Global Menu Settings...", glyph = "settings", run = { "noctalia", "msg", "settings-open" } },
        { separator = true } }
    for _, row in ipairs(go()) do out[#out + 1] = row end
    return out
end
local cached, cachedGo, cachedConfig, cachedRaw
function M.getMenus()
    local showGo = noctalia.getConfig("show_finder_go") == true
    local config = Desktop.config()
    local raw = noctalia.getConfig("desktop_customization")
    if cached and cachedGo == showGo and cachedConfig == config and cachedRaw == raw then return cached end
    cachedGo, cachedConfig, cachedRaw = showGo, config, raw
    cached = {
        menu("File", { newWindow("New Window"), disabled("New Folder"), disabled("New Tab"),
            { separator = true }, preferences() }),
        menu("Edit", { disabled("Undo"), disabled("Redo"), disabled("Cut"), disabled("Copy"), disabled("Paste") }),
        menu("View", { disabled("as Icons"), disabled("as List"), disabled("Show Path Bar") }),
        menu("Window", { disabled("Minimize"), disabled("Zoom"),
            { label = "Bring All to Front", enabled = true,
              action = { cmd = "window", action = "unminimize_all" } } }),
        menu("Help", { disabled("Finder Help") }),
    }
    if showGo then table.insert(cached, 4, menu("Go", go())) end
    return cached
end
function M.labels()
    local out = {}
    for _, node in ipairs(M.getMenus()) do out[#out + 1] = node.label end
    return out
end
return M
