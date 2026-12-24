--!nonstrict
local K = require("./lib/kit.luau")
-- Lives in memory only: clipboards often hold passwords, so nothing is written to disk.
local list, max, last, render = noctalia.state.get("clips") or {}, K.cfg("count", 6), nil, nil
local hidden = K.cfg("hide", false)
local function publish()
    noctalia.state.set("clips", list)
    render()
end

function render()
    local rows = {}
    for i, t in ipairs(list) do
        if i > max then
            break
        end
        local url, color = t:match("^https?://%S+$"), t:match("^#%x%x%x%x%x%x$")
        table.insert(
            rows,
            K.tile(
                {
                    color and ui.box({ width = 18, height = 18, radius = 6, fill = color })
                        or K.glyph(url and "link" or "clipboard-text", 16, i == 1 and K.accent or K.muted),
                    K.wrap(hidden and ("•"):rep(math.min(24, #t)) or t:sub(1, 160):gsub("%s+", " "), 220, 2, 12),
                    K.space(),
                    url and K.icon("external-link", function()
                        K.open(t)
                    end, { width = 24, height = 24, glyphSize = 12 }) or nil,
                },
                {
                    key = "c" .. i,
                    onClick = function()
                        table.remove(list, i)
                        table.insert(list, 1, t)
                        last = t
                        noctalia.copyToClipboard(t, "text/plain")
                        publish()
                    end,
                }
            )
        )
    end
    if #rows == 0 then
        rows = { K.empty("clipboard", "Text you copy shows up here until you log out.") }
    end
    K.show(
        "clipboard",
        "Clipboard",
        rows,
        {
            gap = 5,
            right = {
                K.icon(hidden and "eye-off" or "eye", function()
                    hidden = not hidden
                    render()
                end),
                #list > 0 and K.icon("trash", function()
                    list = {}
                    publish()
                end) or nil,
            },
        }
    )
end

noctalia.state.watch("clips", function(v)
    if v then
        list = v
        render()
    end
end)
K.every(1.5, function()
    local t = noctalia.clipboardText()
    if t and t ~= last and #t <= 20000 and K.trim(t) ~= "" then
        last = t
        if list[1] ~= t then
            for i, x in ipairs(list) do
                if x == t then
                    table.remove(list, i)
                    break
                end
            end
            table.insert(list, 1, t)
            while #list > 20 do
                table.remove(list)
            end
            publish()
        end
    end
end)
render()
function update()
    K.tick()
end
