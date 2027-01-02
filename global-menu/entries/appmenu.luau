--!nonstrict
-- appmenu.luau - recognises the application's own top-level menu
--
-- Apps put their app-level items (Preferences, Relaunch, Quit, ...) in a
-- top-level menu named after themselves, the macOS convention, and GTK
-- exports it as a separate unlabelled app menu (appMenu = true). The bar
-- already shows the application name, so the bar widget hides this menu
-- and the popup merges its items into the application-name menu. Both
-- entries use this one predicate so they never disagree.

local M = {}

local function norm(text)
    -- Strip mnemonic prefixes and spacing, not arbitrary Unicode bytes or
    -- punctuation: unrelated names must not collapse to the same identifier.
    local out = string.lower(tostring(text or "")):gsub("^[_&]", ""):gsub("%s+", " ")
    return out
end

function M.isAppMenu(node, data)
    if type(node) ~= "table" or node.separator == true then return false end
    if node.appMenu == true then return true end
    if data == nil then return false end
    local label = norm(node.label)
    if label == "" then return false end
    return label == norm(data.appName) or label == norm(data.app)
end

function M.displayLabel(node, data)
    if type(node) ~= "table" then return "" end
    local label = tostring(node.label or "")
    if label == "" and node.appMenu == true then
        return tostring((data and (data.appName ~= "" and data.appName or data.app)) or "Application")
    end
    return label
end

return M
