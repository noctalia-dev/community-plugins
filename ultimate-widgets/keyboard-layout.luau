--!nonstrict
local K = require("./lib/kit.luau")
local names, current = {}, 0

local function render()
    local rows = {}
    for i, n in ipairs(names) do
        local on = i - 1 == current
        table.insert(
            rows,
            K.tile(
                {
                    K.badge(n:sub(1, 2):upper()),
                    K.line(n, 210, 13, "on_surface", on and "bold" or "normal"),
                    K.space(),
                    on and K.glyph("check", 16) or nil,
                },
                { key = "l" .. i, fill = on and K.alpha(K.accent, 0.14) or K.soft }
            )
        )
    end
    if #names > 1 then
        table.insert(
            rows,
            K.btn("Next layout", function()
                K.msg("keyboard-layout-cycle")
            end, { variant = "primary" })
        )
    end
    if #names == 0 then
        rows = {
            K.empty("keyboard", "Shows layouts on Umbriel, niri and Hyprland.", "Next layout", function()
                K.msg("keyboard-layout-cycle")
            end),
        }
    end
    K.show("keyboard", "Keyboard Layout", rows, { gap = 6 })
end

noctalia.compositor.subscribe({ events = { "keyboard_layout" } }, function(event, d)
    if event == "keyboard_layout" then
        names, current = d.names, d.current_index
    elseif event == "KeyboardLayoutsChanged" then
        names, current = d.keyboard_layouts.names, d.keyboard_layouts.current_idx
    elseif event == "KeyboardLayoutSwitched" then
        current = d.idx
    elseif event == "activelayout" then
        names, current = { d:match(",(.+)$") or d }, 0
    else
        return
    end
    render()
end)
render()
