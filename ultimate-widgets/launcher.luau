--!nonstrict
local K = require("./lib/kit.luau")
local appName = require("./lib/apps.luau")
local columns = K.cfg("columns", 4)
local ids = K.cfg("apps", {})
if #ids == 0 then
    ids = noctalia.getSetting("dock.pinned") or {}
end

local cells = {}
for i, id in ipairs(ids) do
    id = id:gsub("%.desktop$", "")
    local icon = noctalia.appIconPath(id, 96)
    table.insert(
        cells,
        ui.column(
            {
                key = "a" .. i,
                width = 70,
                height = 76,
                radius = K.r(12),
                align = "center",
                justify = "center",
                gap = 5,
                fill = K.soft,
                onClick = function()
                    K.run({ "gtk-launch", id })
                end,
            },
            {
                icon and ui.image({ path = icon, width = 38, height = 38, fit = "contain" })
                    or K.glyph("app-window", 34),
                K.line(appName(id) or id, 64, 10),
            }
        )
    )
end
K.show(
    "rocket",
    "Apps",
    {
        #cells > 0 and K.grid(cells, columns, 6)
            or K.empty("rocket", "Add apps in this widget's settings, or pin some to the dock and they show up here."),
    },
    { width = columns * 76 - 6, right = { K.icon("search", function()
        K.msg("panel-toggle", "launcher")
    end) } }
)
