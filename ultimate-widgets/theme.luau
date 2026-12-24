--!nonstrict
local K = require("./lib/kit.luau")
local ROLES = { "primary", "secondary", "tertiary", "error", "surface_container_high", "on_surface" }
local NAMES = { "Noctalia", "Catppuccin", "Dracula", "Eldritch", "Gruvbox", "Kanagawa", "Nord", "Tokyo-Night" }
-- Remembers a wallpaper, community or custom palette, so there is always a way back to it.
local store = K.store("theme", { mine = "" })
local current, copied, job, render = "", nil, nil, nil

function render()
    local sw = {}
    for i, r in ipairs(ROLES) do
        sw[i] = ui.box({
            key = r,
            width = 42,
            height = 42,
            radius = K.r(12),
            fill = r,
            border = copied == r and "on_surface" or "outline_variant",
            borderWidth = copied == r and 2 or 1,
            onClick = function()
                copied = r
                noctalia.copyToClipboard(noctalia.getColor(r) or "", "text/plain")
                render()
            end,
        })
    end
    local chips = {}
    for i, n in ipairs(NAMES) do
        local on = current == "builtin " .. n
        chips[i] = ui.row({
            key = n,
            width = 96,
            height = 28,
            radius = K.r(10),
            align = "center",
            justify = "center",
            fill = on and K.accent or K.soft,
            onClick = function()
                current = "builtin " .. n
                K.msg("color-scheme-set", "builtin", n)
                render()
            end,
        }, { K.text((n:gsub("-", " ")), 11, on and K.on(K.accent) or "on_surface", on and "bold" or "normal") })
    end
    local source, own = store.data.mine:match("^(%S+) (.+)$")
    K.show("palette", "Theme", {
        K.row(sw, { justify = "space_between" }),
        K.note(copied and "Copied " .. (noctalia.getColor(copied) or "") or "Click a color to copy it"),
        K.chips(
            { { "dark", "Dark" }, { "light", "Light" }, { "auto", "Auto" } },
            noctalia.isDarkMode() and "dark" or "light",
            function(m)
                K.msg("theme-mode-set", m)
                job.soon(1)
            end,
            { grow = true }
        ),
        K.grid(chips, 3, 6),
        own and K.btn("My palette: " .. own, function()
            current = store.data.mine
            K.msg("color-scheme-set", source, own)
            render()
        end, { variant = current == store.data.mine and "primary" or "secondary" }) or nil,
    })
end

job = K.every(5, function()
    K.run({ "noctalia", "msg", "color-scheme-get" }, function(out)
        current = K.trim(out)
        if current ~= "" and current:sub(1, 8) ~= "builtin " and current ~= store.data.mine then
            store.data.mine = current
            store.save()
        end
        render()
    end)
end)
function update()
    K.tick()
end
