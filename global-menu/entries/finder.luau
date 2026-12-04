--!nonstrict
-- finder.luau - the menu bar shown when no window is activated
--
-- macOS-style File/Edit/View/Window/Help menus for the empty desktop. They
-- are decorative: items are disabled, because an enabled item would be
-- sent to the daemon, which still holds the last focused app's menu and
-- could activate a same-named item there. Bring All to Front is the
-- exception: it carries its own window command. Shared by the bar widget (the
-- labels) and the popup panel (the menu contents).

local M = {}

local function item(label)
    return { label = label, enabled = false,
             toggleType = "", toggleState = false }
end

local SEP = { separator = true }

local function menu(label, children)
    return { label = label, key = label, enabled = true,
             toggleType = "", toggleState = false, children = children }
end

M.menus = {
    menu("File", {
        item("New Window"),
        item("New Folder"),
        item("New Tab"),
        item("Open"),
        item("Close Window"),
        SEP,
        item("Get Info"),
        item("Rename"),
        SEP,
        item("Find"),
    }),
    menu("Edit", {
        item("Undo"),
        item("Redo"),
        SEP,
        item("Cut"),
        item("Copy"),
        item("Paste"),
        item("Select All"),
        SEP,
        item("Emoji & Symbols"),
    }),
    menu("View", {
        item("as Icons"),
        item("as List"),
        item("as Columns"),
        SEP,
        item("Show Path Bar"),
        item("Show Status Bar"),
        item("Show Sidebar"),
        SEP,
        item("Enter Full Screen"),
    }),
    menu("Window", {
        item("Minimize"),
        item("Zoom"),
        SEP,
        -- the one live Finder item: an explicit window command (never a menu
        -- key, which the daemon would resolve against the last app's menu)
        { label = "Bring All to Front", enabled = true, toggleType = "", toggleState = false,
          action = { cmd = "window", action = "unminimize_all" } },
    }),
    menu("Help", {
        item("Search"),
        item("Finder Help"),
    }),
}

function M.labels()
    local out = {}
    for _, node in ipairs(M.menus) do
        out[#out + 1] = node.label
    end
    return out
end

return M
