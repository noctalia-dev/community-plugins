--!nonstrict
-- Workspaces and windows from Umbriel, niri or Hyprland, in one shape.
local K = require("./kit.luau")
local M = { workspaces = {}, windows = {}, name = noctalia.compositor.name() }

local function num(v)
    return tonumber(v) or v
end

local function hypr(done)
    K.run(
        "hyprctl -j workspaces; echo ---; hyprctl -j clients; echo ---; hyprctl -j activeworkspace; echo ---; hyprctl -j activewindow",
        function(out)
            local p = string.split(out, "---\n")
            if #p < 4 then
                return
            end
            local ws, cl, aw, win =
                noctalia.json.decode(p[1]) or {},
                noctalia.json.decode(p[2]) or {},
                noctalia.json.decode(p[3]) or {},
                noctalia.json.decode(p[4]) or {}
            M.workspaces, M.windows = {}, {}
            for _, w in ipairs(ws) do
                table.insert(
                    M.workspaces,
                    {
                        id = w.id,
                        index = w.id,
                        name = w.name,
                        output = w.monitor,
                        focused = w.id == aw.id,
                        active = w.id == aw.id,
                        count = w.windows,
                    }
                )
            end
            for _, c in ipairs(cl) do
                table.insert(
                    M.windows,
                    {
                        id = c.address,
                        title = c.title,
                        app = c.class,
                        workspace = c.workspace.id,
                        focused = c.address == win.address,
                    }
                )
            end
            done()
        end
    )
end

function M.watch(changed)
    local function done()
        table.sort(M.workspaces, function(a, b)
            if a.output ~= b.output then
                return tostring(a.output) < tostring(b.output)
            end
            return (num(a.index) or 0) < (num(b.index) or 0)
        end)
        changed()
    end
    local id = noctalia.compositor.subscribe({ events = { "workspaces", "windows" } }, function(event, d)
        if event == "workspaces" then -- Umbriel
            M.workspaces = {}
            for _, w in ipairs(d or {}) do
                table.insert(
                    M.workspaces,
                    {
                        id = w.id,
                        index = w.index,
                        name = w.named and w.name or tostring(w.index),
                        output = w.output,
                        focused = w.focused,
                        active = w.active,
                        count = w.window_count,
                        urgent = w.urgent,
                    }
                )
            end
        elseif event == "windows" then
            M.windows = {}
            for _, w in ipairs(d or {}) do
                table.insert(
                    M.windows,
                    {
                        id = w.id,
                        title = w.title,
                        app = w.app_id,
                        workspace = w.workspace,
                        focused = w.focused,
                        urgent = w.urgent,
                    }
                )
            end
        elseif event == "WorkspacesChanged" then -- niri
            M.workspaces = {}
            for _, w in ipairs(d.workspaces) do
                table.insert(
                    M.workspaces,
                    {
                        id = w.id,
                        index = w.idx,
                        name = w.name or tostring(w.idx),
                        output = w.output,
                        focused = w.is_focused,
                        active = w.is_active,
                        urgent = w.is_urgent,
                    }
                )
            end
        elseif event == "WorkspaceActivated" then
            local out
            for _, w in ipairs(M.workspaces) do
                if w.id == d.id then
                    out = w.output
                end
            end
            for _, w in ipairs(M.workspaces) do
                if w.output == out then
                    w.active = w.id == d.id
                end
                if d.focused then
                    w.focused = w.id == d.id
                end
            end
        elseif event == "WindowsChanged" or event == "WindowOpenedOrChanged" then
            if d.windows then
                M.windows = {}
            end
            for _, w in ipairs(d.windows or { d.window }) do
                local e = {
                    id = w.id,
                    title = w.title,
                    app = w.app_id,
                    workspace = w.workspace_id,
                    focused = w.is_focused,
                    urgent = w.is_urgent,
                }
                local found
                for i, x in ipairs(M.windows) do
                    if x.id == w.id then
                        M.windows[i] = e
                        found = true
                    elseif w.is_focused then
                        x.focused = false
                    end
                end
                if not found then
                    table.insert(M.windows, e)
                end
            end
        elseif event == "WindowClosed" then
            for i, x in ipairs(M.windows) do
                if x.id == d.id then
                    table.remove(M.windows, i)
                    break
                end
            end
        elseif event == "WindowFocusChanged" then
            for _, x in ipairs(M.windows) do
                x.focused = x.id == d.id
            end
        elseif event == "reset" then
            M.workspaces, M.windows = {}, {}
        elseif M.name == "hyprland" then
            return hypr(done)
        else
            return
        end
        if M.name == "niri" then
            local n = {}
            for _, x in ipairs(M.windows) do
                if x.workspace then
                    n[x.workspace] = (n[x.workspace] or 0) + 1
                end
            end
            for _, w in ipairs(M.workspaces) do
                w.count = n[w.id] or 0
            end
        end
        done()
    end)
    if M.name == "hyprland" then
        hypr(done)
    end
    return id ~= nil
end

function M.go(w)
    if M.name == "umbriel" then
        noctalia.umbriel.action({ action = "workspace-switch", workspace = w.index, output = w.output })
    elseif M.name == "niri" then
        K.run({ "niri", "msg", "action", "focus-workspace", tostring(w.index) })
    else
        K.run({ "hyprctl", "dispatch", "workspace", tostring(w.id) })
    end
end

function M.focus(w)
    if M.name == "umbriel" then
        K.run({ "umbriel", "msg", "window-focus", tostring(w.id) })
    elseif M.name == "niri" then
        K.run({ "niri", "msg", "action", "focus-window", "--id", tostring(w.id) })
    else
        K.run({ "hyprctl", "dispatch", "focuswindow", "address:" .. w.id })
    end
end

function M.close(w)
    if M.name == "umbriel" then
        K.run({ "umbriel", "msg", "window-close", tostring(w.id) })
    elseif M.name == "niri" then
        K.run({ "niri", "msg", "action", "close-window", "--id", tostring(w.id) })
    else
        K.run({ "hyprctl", "dispatch", "closewindow", "address:" .. w.id })
    end
end

local icons = {}
function M.icon(app, size)
    if icons[app] == nil then
        icons[app] = noctalia.appIconPath(app, size * 2) or false
    end
    return icons[app] and ui.image({ path = icons[app], width = size, height = size, fit = "contain" })
        or K.glyph("app-window", size - 4, K.muted)
end

return M
