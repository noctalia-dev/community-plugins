--!nonstrict
-- Bar widget: shows the focused workspace's Umbriel layout.
-- view  = "single": one icon for the current layout; click cycles (same as Super+Ctrl+L).
--         "all":    every layout icon; click an icon to switch to it.
-- style = "minimal":   plain icons, the active one larger and in the accent color.
--         "pill":      a rounded track; the active layout sits in a filled accent pill.
--         "chips":     each icon in its own outlined tile; the active tile is filled.
--         "indicator": equal icons; a small accent bar marks the active one.

local ORDER = { "scrolling", "master", "stacking" }
local MODES = {
    scrolling = { glyph = "layout-columns",       label = "Scrolling" },
    master    = { glyph = "layout-sidebar-right", label = "Master" },
    stacking  = { glyph = "squares",              label = "Floating" },
    dwindle   = { glyph = "layout-grid",          label = "Dwindle" },
}

local ACTIVE_COLOR = "primary"
local INACTIVE_COLOR = "on_surface_variant"
local ICON = 16 -- glyph size for the boxed styles

local current = nil
local rendered = nil

local function view()
    return noctalia.getConfig("view") or "single"
end

local function style()
    return noctalia.getConfig("style") or "minimal"
end

local function modeOf(layout)
    return MODES[layout] or { glyph = "layout-board", label = tostring(layout or "?") }
end

local function setLayout(layout)
    noctalia.runAsync("umbriel msg workspace-set-layout " .. layout)
end

-- One icon, drawn in the given style. `onClick` is the handler name.
local function item(key, m, active, st, onClick, tooltip)
    local vertical = barWidget.isVertical()

    if st == "pill" then
        return ui.row({
            key = "mode-" .. key, align = "center", padding = 5, radius = 999,
            fill = active and ACTIVE_COLOR or "primary/0",
            onClick = onClick, tooltip = tooltip,
        }, {
            ui.glyph({ key = "glyph-" .. key, name = m.glyph, size = ICON,
                color = active and "on_primary" or INACTIVE_COLOR }),
        })

    elseif st == "chips" then
        return ui.row({
            key = "mode-" .. key, align = "center", padding = 5, radius = 8,
            fill = active and ACTIVE_COLOR or "surface_container/0.35",
            border = active and ACTIVE_COLOR or "outline_variant/0.4",
            borderWidth = 1,
            onClick = onClick, tooltip = tooltip,
        }, {
            ui.glyph({ key = "glyph-" .. key, name = m.glyph, size = ICON,
                color = active and "on_primary" or INACTIVE_COLOR }),
        })

    elseif st == "indicator" then
        -- Bar sits beside the icon on a vertical bar, under it on a horizontal one.
        local mark = ui.box({
            key = "mark-" .. key, radius = 2,
            width = vertical and 3 or 12, height = vertical and 12 or 3,
            fill = active and ACTIVE_COLOR or "primary/0",
        })
        local inner = vertical and ui.row or ui.column
        return inner({
            key = "mode-" .. key, align = "center", gap = 3, padding = 2,
            onClick = onClick, tooltip = tooltip,
        }, {
            ui.glyph({ key = "glyph-" .. key, name = m.glyph, size = ICON,
                color = active and ACTIVE_COLOR or INACTIVE_COLOR }),
            mark,
        })
    end

    -- minimal
    return ui.row({
        key = "mode-" .. key, align = "center", padding = 2,
        onClick = onClick, tooltip = tooltip,
    }, {
        ui.glyph({ key = "glyph-" .. key, name = m.glyph,
            size = active and 18 or 14,
            color = active and ACTIVE_COLOR or INACTIVE_COLOR }),
    })
end

local function renderSingle(layout, st)
    local m = modeOf(layout)
    local tip = "Layout: " .. m.label .. "\nClick to cycle"
    if st == "minimal" then
        barWidget.setGlyph(m.glyph)
        barWidget.setText("")
        barWidget.setTooltip(tip)
        return
    end
    barWidget.setTooltip(tip)
    barWidget.render(item(layout or "unknown", m, true, st, "onCycle", tip))
end

local function renderAll(layout, st)
    local items = {}
    local list = table.clone(ORDER)
    -- Show a layout outside the cycle (e.g. dwindle) only while it is active.
    if layout and MODES[layout] and not table.find(list, layout) then
        table.insert(list, layout)
    end
    for _, key in ipairs(list) do
        local m = MODES[key]
        local active = key == layout
        table.insert(items, item(key, m, active, st, "onPick_" .. key,
            m.label .. (active and " (active)" or "")))
    end

    local container = barWidget.isVertical() and ui.column or ui.row
    if st == "pill" then
        -- The track behind the pills.
        barWidget.render(container({
            gap = 2, align = "center", padding = 3, radius = 999,
            fill = "surface_container/0.6",
            border = "outline_variant/0.3", borderWidth = 1,
        }, items))
    else
        barWidget.render(container({ gap = st == "chips" and 4 or 6, align = "center" }, items))
    end
end

local function render(layout)
    local v, st = view(), style()
    local sig = v .. "/" .. st
    if layout == current and sig == rendered then return end
    current, rendered = layout, sig
    if v == "all" then renderAll(layout, st) else renderSingle(layout, st) end
end

local function pick(key)
    setLayout(key)
    render(key)
end
function onPick_scrolling() pick("scrolling") end
function onPick_master() pick("master") end
function onPick_stacking() pick("stacking") end
function onPick_dwindle() pick("dwindle") end

local function fromList(list)
    if type(list) ~= "table" then return end
    for _, ws in ipairs(list) do
        if ws.focused then render(ws.layout) return end
    end
end

-- Snapshot via one-shot query (startup + periodic safety net).
local function poll()
    noctalia.runAsync("umbriel workspaces", function(result)
        if result.exitCode ~= 0 then return end
        for line in (result.stdout or ""):gmatch("[^\n]+") do
            if line:match("%(focused%)") then
                local layout = line:match("%[(%w+)%]")
                if layout then render(layout) end
                return
            end
        end
    end)
end

-- Live updates: the compositor streams a full workspace list on every change.
local function subscribe()
    noctalia.runStream("umbriel subscribe workspaces", function(line)
        local ok, msg = pcall(noctalia.json.decode, line)
        if ok and type(msg) == "table" and msg.event == "workspaces" then
            fromList(msg.data)
        end
    end)
end

noctalia.setUpdateInterval(3000)
function update()
    poll()
    -- Pick up a changed view/style setting even when the layout didn't change.
    if current then render(current) end
end

local function cycle()
    noctalia.runAsync("umbriel msg workspace-set-layout toggle scrolling master stacking")
    poll()
end

-- Single view, styled: the rendered icon handles the click.
function onCycle() cycle() end

-- Single view, minimal: the bar's own click handler. (In "all" view each icon handles its own click.)
function onClick()
    if view() == "all" or style() ~= "minimal" then return end
    cycle()
end

render("scrolling")
poll()
subscribe()
