--!nonstrict
-- Shared display tree: preserve real commands and their activation keys.
local M = {}
local function copy(node)
    local out = {}
    for k, v in pairs(node) do out[k] = v end
    return out
end

local function separator(node)
    return type(node) == "table" and node.separator == true
end

local function prune(nodes)
    local out = {}
    for _, node in ipairs(nodes or {}) do
        if separator(node) then
            if #out > 0 and not separator(out[#out]) then out[#out + 1] = node end
        elseif type(node) == "table" and (node.enabled ~= false or node.deferred == true) then
            if type(node.children) == "table" and #node.children > 0 then
                local children = prune(node.children)
                if #children > 0 then
                    local row = copy(node)
                    row.children = children
                    out[#out + 1] = row
                end
            else
                out[#out + 1] = node
            end
        end
    end
    if #out > 0 and separator(out[#out]) then table.remove(out) end
    return out
end

local lastTree, lastResult
function M.visible(tree, on)
    if tree == nil or not on then return tree end
    if tree ~= lastTree then
        lastTree, lastResult = tree, prune(tree)
    end
    return lastResult
end

local function word(label)
    return (string.lower(tostring(label or "")):gsub("[_&%s]", ""))
end

-- Only the known, built-in fallback rows are duplicates of our own controls.
-- Native labels alone never prove equivalence (e.g. Window > Zoom).
local fallbackKeys = {
    ["Window  »  Minimize"] = true,
    ["Window  »  Maximize"] = true,
}
function M.stripControls(children, source)
    if source ~= "fallback" or children == nil then return children end
    local out = {}
    for _, child in ipairs(children) do
        if type(child) == "table" and not fallbackKeys[child.key] then
            if not separator(child) or (#out > 0 and not separator(out[#out])) then
                out[#out + 1] = child
            end
        end
    end
    if #out > 0 and separator(out[#out]) then table.remove(out) end
    return out
end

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
          toggleType = "check", toggleState = state.maximized == true },
        { label = "Fullscreen", glyph = "arrows-maximize",
          action = { cmd = "window", action = "fullscreen" },
          enabled = tl and state.fullscreenSupported == true,
          toggleType = "check", toggleState = state.fullscreen == true },
    }
    local out, windowAt, helpAt = {}, nil, nil
    for _, node in ipairs(tree) do
        out[#out + 1] = node
        if type(node) == "table" and not separator(node) then
            local w = word(node.label)
            if w == "window" and windowAt == nil then windowAt = #out end
            if w == "help" and helpAt == nil then helpAt = #out end
        end
    end
    if windowAt ~= nil then
        local own = out[windowAt]
        local children = {}
        if state.source == "fallback" then
            for _, item in ipairs(controls) do children[#children + 1] = item end
        else
            -- A separate subgroup makes shell controls distinguishable from
            -- the application's own actions, even with identical labels.
            children[1] = { label = "Window Controls", children = controls, enabled = tl }
        end
        local rest = M.stripControls(own.children, state.source) or {}
        if #rest > 0 then
            children[#children + 1] = { separator = true }
            for _, item in ipairs(rest) do children[#children + 1] = item end
        end
        local row = copy(own)
        row.children = children
        out[windowAt] = row
    else
        table.insert(out, helpAt or (#out + 1), {
            label = "Window", key = "Window", enabled = tl, children = controls,
        })
    end
    return out
end

function M.forApp(menu, feats, win, availableOnly, opts)
    if menu == nil or menu.tree == nil then return nil end
    feats, win = feats or {}, win or {}
    local tree = menu.tree
    -- Presentation-only: the daemon retains the original tree for HUD and activation.
    opts = type(opts) == "table" and opts or {}
    local showWindow = opts.showWindow
    if showWindow == nil then showWindow = noctalia.getConfig("show_fallback_window") == true end
    local showSession = opts.showSession
    if showSession == nil then showSession = noctalia.getConfig("show_fallback_session") == true end
    if menu.source == "fallback" then
        local filtered = {}
        for _, node in ipairs(tree) do
            if not (type(node) == "table" and
                    ((node.key == "Window" and not showWindow) or
                     (node.key == "Session" and not showSession))) then
                filtered[#filtered + 1] = node
            end
        end
        tree = filtered
    end
    if showWindow and (menu.app or "") ~= "" then
        tree = M.withWindow(tree, {
            toplevels = feats.toplevels == true,
            fullscreenSupported = feats.fullscreen == true,
            maximized = win.maximized == true,
            minimized = win.minimized == true,
            fullscreen = win.fullscreen == true,
            source = menu.source,
        })
    end
    return M.visible(tree, availableOnly)
end

return M
