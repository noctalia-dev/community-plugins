--!nonstrict
-- menutree.luau - the "Available menus only" view of a menu tree
--
-- With the available_menus_only plugin setting on, disabled items are left
-- out, a submenu left with nothing usable goes too (so a top-level menu
-- whose items are all disabled disappears from the bar), and separators
-- stranded at an edge or doubled are dropped. Off, the tree is returned as
-- is. The bar widget (labels) and the popup panel (items) both read menus
-- through here, so they always agree.

local M = {}

local function isSeparator(node)
    return type(node) == "table" and node.separator == true
end

local function prune(nodes)
    local out = {}
    for _, node in ipairs(nodes) do
        if isSeparator(node) then
            -- only between two kept items
            if #out > 0 and not isSeparator(out[#out]) then
                out[#out + 1] = node
            end
        elseif type(node) == "table" and node.enabled ~= false then
            if node.children ~= nil and #node.children > 0 then
                local children = prune(node.children)
                if #children > 0 then
                    local copy = table.clone(node)
                    copy.children = children
                    out[#out + 1] = copy
                end
            else
                out[#out + 1] = node
            end
        end
    end
    if #out > 0 and isSeparator(out[#out]) then
        table.remove(out)
    end
    return out
end

-- one pruned copy per tree and setting value: the tree is replaced on every
-- daemon publish, and a long menu (bookmarks) would otherwise be walked on
-- each render against the callback CPU budget
local lastTree, lastOn, lastResult = nil, nil, nil

-- on: the entry's available_menus_only setting (read there, so the
-- manifest linter sees it used)
function M.visible(tree, on)
    if tree == nil then return nil end
    if not on then return tree end
    if tree ~= lastTree or on ~= lastOn then
        lastTree, lastOn, lastResult = tree, on, prune(tree)
    end
    return lastResult
end

-- ---------------------------------------------------------- Window menu

local function word(label)
    -- "_Window", "&Window", "Full Screen" -> "window", "fullscreen"
    return (string.lower(tostring(label or "")):gsub("[^%a]", ""))
end

local OURS = { minimize = true, maximize = true, fullscreen = true, zoom = true }

-- the controls the Window menu owns; dropped from every other menu. "Zoom"
-- is not one of them there: outside Window it means content zoom.
local CONTROLS = { minimize = true, maximize = true, fullscreen = true }

-- children without window controls (the same table when there were none),
-- with separators left at an edge or doubled tidied away
function M.stripControls(children)
    if children == nil then return nil end
    local kept, removed = {}, false
    for _, child in ipairs(children) do
        if type(child) == "table" and child.separator ~= true and CONTROLS[word(child.label)] then
            removed = true
        else
            kept[#kept + 1] = child
        end
    end
    if not removed then return children end
    local out = {}
    for _, child in ipairs(kept) do
        local sep = type(child) == "table" and child.separator == true
        if not sep or (#out > 0 and not out[#out].separator) then
            out[#out + 1] = child
        end
    end
    if #out > 0 and out[#out].separator == true then table.remove(out) end
    return out
end

-- Like macOS every app gets a Window menu holding the window controls:
-- they go on top of the app's own Window menu (replacing its same-named
-- items, e.g. the fallback menu's), or a new Window menu is put before Help.
-- state: { toplevels, fullscreenSupported, maximized, minimized, fullscreen }
-- Returns a new top-level list; the input tree is not changed.
function M.withWindow(tree, state)
    if tree == nil then return nil end
    state = state or {}
    local tl = state.toplevels == true
    local controls = {
        { label = "Minimize", glyph = "minimize",
          action = { cmd = "window", action = "minimize" },
          enabled = tl and state.minimized ~= true },
        { label = "Maximize", glyph = "maximize",
          action = { cmd = "window", action = "maximize" }, enabled = tl,
          toggleType = state.maximized and "check" or "",
          toggleState = state.maximized == true },
        { label = "Fullscreen", glyph = "arrows-maximize",
          action = { cmd = "window", action = "fullscreen" },
          enabled = tl and state.fullscreenSupported == true,
          toggleType = state.fullscreen and "check" or "",
          toggleState = state.fullscreen == true },
    }

    local out, windowAt, helpAt = {}, nil, nil
    for _, node in ipairs(tree) do
        local w = (type(node) == "table" and node.separator ~= true) and word(node.label) or nil
        if w ~= nil and w ~= "window" and node.children ~= nil then
            -- the app's own copies (Telegram's File > Minimize) live in Window only
            local stripped = M.stripControls(node.children)
            if stripped ~= node.children then
                if #stripped == 0 then
                    node = nil
                else
                    node = table.clone(node)
                    node.children = stripped
                end
            end
        end
        if node ~= nil then
            out[#out + 1] = node
            if w == "window" and windowAt == nil then windowAt = #out end
            if w == "help" and helpAt == nil then helpAt = #out end
        end
    end

    if windowAt ~= nil then
        local own = out[windowAt]
        local children = table.clone(controls)
        local rest = {}
        for _, child in ipairs(own.children or {}) do
            if not (type(child) == "table" and OURS[word(child.label)]) then
                rest[#rest + 1] = child
            end
        end
        -- drop separators the removed items left at the top
        while #rest > 0 and rest[1].separator == true do table.remove(rest, 1) end
        if #rest > 0 then
            children[#children + 1] = { separator = true }
            for _, child in ipairs(rest) do children[#children + 1] = child end
        end
        local copy = table.clone(own)
        copy.children = children
        out[windowAt] = copy
    else
        table.insert(out, helpAt or (#out + 1),
                     { label = "Window", key = "Window", enabled = true,
                       toggleType = "", toggleState = false, children = controls })
    end
    return out
end

return M
