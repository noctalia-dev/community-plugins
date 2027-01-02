--!nonstrict
-- Desktop commands are registered by identity, never inferred from app labels.
local M = {}
local AppMenu = require("./appmenu.luau")
local owned = setmetatable({}, { __mode = "k" })
local function text(v, n)
    return type(v) == "string" and #v > 0 and #v <= n and not v:find("[%c]")
end
local function array(v, limit)
    if type(v) ~= "table" or #v > limit then return false end
    local count = 0
    for k in pairs(v) do
        if type(k) ~= "number" or k < 1 or k > #v or k % 1 ~= 0 then return false end
        count = count + 1
    end
    return count == #v
end
local function argv(v)
    if not array(v, 24) or #v == 0 then return nil end
    local out = {}
    for i, s in ipairs(v) do
        if type(s) ~= "string" or #s > 4096 or s:find("%z") or
                (i == 1 and not text(s, 4096)) then return nil end
        out[i] = s
    end
    return out
end
function M.row(label, glyph, kind, value)
    local row = { label = label, glyph = glyph, enabled = true }
    owned[row] = { kind = kind, value = value,
        raw = noctalia and noctalia.getConfig("desktop_customization") }
    return row
end
function M.isLocal(row) return owned[row] ~= nil end
function M.command(row)
    local spec = owned[row]
    if not spec then return nil end
    if spec.raw ~= noctalia.getConfig("desktop_customization") then return nil end
    if spec.kind == "recent-document" and noctalia.getConfig("show_recent_items") ~= true then return nil end
    if spec.kind == "argv" then return argv(spec.value) end
    local out = { "python3", noctalia.pluginDir() .. "/daemon/desktop_actions.py", spec.kind }
    if spec.value then out[#out + 1] = spec.value end
    return out
end
local function hasItems(rows)
    for _, row in ipairs(rows) do if row.separator ~= true and row.enabled ~= false then return true end end
    return false
end
local function parseRows(list, depth, budget)
    if depth > 4 or not array(list, 48) then return nil end
    local out = {}
    for _, item in ipairs(list) do
        budget.left = budget.left - 1
        if budget.left < 0 or type(item) ~= "table" then return nil end
        if item.separator == true then
            out[#out + 1] = { separator = true }
        else
            if not text(item.label, 120) then return nil end
            local glyph = item.icon
            if glyph ~= nil and (not text(glyph, 80) or not glyph:match("^[%w_-]+$")) then return nil end
            local row
            if item.items ~= nil then
                if item.action ~= nil then return nil end
                local children = parseRows(item.items, depth + 1, budget)
                if children == nil then return nil end
                row = { label = item.label, glyph = glyph, children = children, enabled = hasItems(children) }
            else
                local a = item.action
                if type(a) ~= "table" then return nil end
                local kind, value = a.type, a.value
                if kind == "argv" then value = argv(value)
                elseif kind == "url" then
                    if not text(value, 2048) or not value:match("^https?://[^%s]+$") then return nil end
                elseif kind == "directory" then
                    if not text(value, 4096) or value:sub(1, 1) ~= "/" then return nil end
                elseif kind == "application" then
                    if not text(value, 255) or not value:match("^[%w_.-]+%.desktop$") then return nil end
                else return nil end
                if value == nil then return nil end
                row = M.row(item.label, glyph, kind, value)
            end
            if item.enabled ~= false then out[#out + 1] = row end
        end
    end
    return out
end
function M.validate(value)
    if type(value) ~= "table" then return nil end
    local menus, hidden = {}, {}
    local budget = { left = 192 }
    local names = {}
    if not array(value.menus or {}, 12) or not array(value.hidden or {}, 60) then return nil end
    for _, menu in ipairs(value.menus or {}) do
        if type(menu) ~= "table" or not text(menu.name, 60) or
                menu.name:sub(1, 2) == "__" or names[menu.name] then return nil end
        names[menu.name] = true
        local rows = parseRows(menu.items, 1, budget)
        if rows == nil then return nil end
        local apps = menu.apps
        if apps ~= nil then
            if not array(apps, 32) then return nil end
            for _, app in ipairs(apps) do if not text(app, 255) then return nil end end
        end
        if menu.icon ~= nil and (not text(menu.icon, 80) or not menu.icon:match("^[%w_-]+$")) then return nil end
        if menu.enabled ~= false and hasItems(rows) then
            menus[#menus + 1] = { label = menu.name, children = rows, apps = apps, glyph = menu.icon, enabled = true }
        end
    end
    local system = parseRows(value.system or {}, 1, budget)
    if system == nil then return nil end
    local tools = {}
    local definitions = {
        {"launcher", "Application Launcher", "apps"},
        {"terminal", "Terminal", "terminal"},
        {"monitor", "System Monitor", "activity"},
        {"softwareCenter", "Software Center", "shopping-bag"},
    }
    if value.systemTools ~= nil then
        if type(value.systemTools) ~= "table" then return nil end
        local known = {}
        for _, def in ipairs(definitions) do
            known[def[1]] = true
            local action = value.systemTools[def[1]]
            if action ~= nil then
                local rows = parseRows({{label = def[2], icon = def[3], action = action}}, 1, budget)
                if not rows or not rows[1] then return nil end
                tools[#tools + 1] = rows[1]
            end
        end
        for key in pairs(value.systemTools) do if not known[key] then return nil end end
    end
    for _, name in ipairs(value.hidden or {}) do
        if not text(name, 120) then return nil end
        hidden[name] = true
    end
    local placement = value.placement or "after"
    if placement ~= "before" and placement ~= "after" then return nil end
    local newWindow, preferences
    if value.finderNewWindow ~= nil then
        newWindow = argv(value.finderNewWindow)
        if not newWindow then return nil end
    end
    if value.finderPreferences ~= nil then
        preferences = argv(value.finderPreferences)
        if not preferences then return nil end
    end
    return { menus = menus, system = system, tools = tools, hidden = hidden, placement = placement,
        newWindow = newWindow, preferences = preferences }
end
local lastRaw, lastConfig
local empty = { menus = {}, system = {}, tools = {}, hidden = {}, placement = "after" }
function M.config()
    local raw = noctalia.getConfig("desktop_customization")
    if raw == lastRaw then return lastConfig or empty end
    lastRaw, lastConfig = raw, nil
    if type(raw) == "string" and #raw <= 32768 and raw ~= "" then
        local ok, decoded = pcall(noctalia.json.decode, raw)
        if ok then lastConfig = M.validate(decoded) end
    end
    return lastConfig or empty
end
function M.menuGlyph(node)
    for _, menu in ipairs(M.config().menus) do
        if node == menu then return menu.glyph end
    end
    return nil
end
function M.name()
    local name = noctalia.getConfig("desktop_name")
    return text(name, 60) and name or "Finder"
end
function M.compose(tree, data, finder)
    local config = M.config()
    if #config.menus == 0 and next(config.hidden) == nil then return tree end
    local native, custom, names = {}, {}, {}
    for _, node in ipairs(tree or {}) do
        local label = AppMenu.displayLabel(node, data)
        names[label] = true
        -- Never hide the native app menu: it is also the recovery entry.
        if AppMenu.isAppMenu(node, data) or not config.hidden[label] then native[#native + 1] = node end
    end
    for _, menu in ipairs(config.menus) do
        local visible = menu.apps == nil
        if not finder and data and data.app then
            for _, app in ipairs(menu.apps or {}) do if app == data.app then visible = true end end
        end
        if visible and not names[menu.label] and not config.hidden[menu.label] and
                not AppMenu.isAppMenu(menu, data) then
            custom[#custom + 1] = menu
        end
    end
    local first, second = native, custom
    if config.placement == "before" then first, second = custom, native end
    local out = {}
    for _, node in ipairs(first) do out[#out + 1] = node end
    for _, node in ipairs(second) do out[#out + 1] = node end
    return out
end
return M
