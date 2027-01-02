--!nonstrict
-- menu-hud.luau - browse the focused application's menus as a tree
--
-- A launcher provider (default prefix /menuhud). With an empty query it
-- lists the top-level menus ("File ›", "Edit ›", ...). Choosing a menu
-- (Enter or click) opens it by setting the query to its path
-- ("File › "), which lists that menu's items and submenus, and so on
-- down. A "‹ Back" row goes up one level. Typing text searches: at the
-- top level it searches every item, like /hud; inside a menu
-- ("File › sav") it searches only that menu.

local hud = require("./entries/hudlib.luau")
local SEP = hud.SEP
local OPEN = "\1open:"

function onQuery(query)
    hud.remoteQuery(query, "browse")
end

function onActivate(id)
    if id == nil or id == "" then return end
    if id:sub(1, #OPEN) == OPEN then
        local path = id:sub(#OPEN + 1)
        -- stay in this provider: the host re-adds the prefix
        launcher.setQuery(path == "" and " " or (path .. SEP))
        return
    end
    hud.activate(id)
end
