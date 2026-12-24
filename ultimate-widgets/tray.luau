--!nonstrict
local K = require("./lib/kit.luau")
local items = {}

local function render()
    local cells = {}
    for i, it in ipairs(items) do
        local icon = it.icon ~= "" and (it.icon:sub(1, 1) == "/" and it.icon or noctalia.appIconPath(it.icon, 48))
            or it.id ~= "" and noctalia.appIconPath(it.id, 48)
        cells[i] = ui.column(
            {
                key = it.service .. it.path,
                width = 70,
                height = 66,
                radius = K.r(12),
                fill = it.status == "NeedsAttention" and "error/0.15" or K.soft,
                align = "center",
                justify = "center",
                gap = 4,
                onClick = function()
                    K.run({
                        "busctl",
                        "--user",
                        "call",
                        it.service,
                        it.path,
                        "org.kde.StatusNotifierItem",
                        "Activate",
                        "ii",
                        "0",
                        "0",
                    })
                end,
            },
            {
                icon and ui.image({ path = icon, width = 28, height = 28, fit = "contain" }) or K.glyph("apps", 26),
                K.line(it.title ~= "" and it.title or it.id, 64, 10),
            }
        )
    end
    K.show("apps", "Tray", { #cells > 0 and K.grid(cells, 4, 6) or K.empty("apps", "No apps are in the tray.") })
end

K.every(5, function()
    K.run(
        [[get() { busctl --user --json=short get-property "$1" "$2" org.kde.StatusNotifierItem "$3" 2>/dev/null || echo '{"data":""}'; }
busctl --user get-property org.kde.StatusNotifierWatcher /StatusNotifierWatcher org.kde.StatusNotifierWatcher RegisteredStatusNotifierItems 2>/dev/null | grep -o '"[^"]*"' | tr -d '"' | while read -r i; do
s=${i%%/*}; p=/${i#*/}; [ "$p" = "/$i" ] && p=/StatusNotifierItem
printf '["%s","%s"' "$s" "$p"; for k in Id Title IconName Status; do printf ',%s' "$(get "$s" "$p" $k)"; done; echo ']'; done]],
        function(out)
            items = {}
            for _, l in ipairs(K.lines(out)) do
                local d = noctalia.json.decode(l)
                if d then
                    local function s(n)
                        return type(d[n]) == "table" and type(d[n].data) == "string" and d[n].data or ""
                    end
                    if s(6) ~= "Passive" then
                        table.insert(
                            items,
                            { service = d[1], path = d[2], id = s(3), title = s(4), icon = s(5), status = s(6) }
                        )
                    end
                end
            end
            render()
        end
    )
end)
render()
function update()
    K.tick()
end
