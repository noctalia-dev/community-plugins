--!nonstrict
local K = require("./lib/kit.luau")
local ACTIONS = {
    { "Region", "crop", { "screenshot-region" } },
    { "Window", "app-window", { "screenshot-window" } },
    { "Screen", "device-desktop", { "screenshot-fullscreen" } },
    { "Annotate", "pencil", { "screenshot-annotate" } },
}
local cells = {}
for i, a in ipairs(ACTIONS) do
    cells[i] = K.box({ K.glyph(a[2], 24), K.text(a[1], 11, "on_surface", "medium") }, {
        width = 70,
        height = 66,
        align = "center",
        justify = "center",
        gap = 6,
        onClick = function()
            K.msg(table.unpack(a[3]))
        end,
    })
end
local dir = noctalia.getSetting("shell.screenshot.directory")
K.show(
    "camera",
    "Screenshot",
    { K.row(cells, { gap = 6 }) },
    {
        right = {
            K.icon("folder", function()
                K.run({ "xdg-open", noctalia.expandPath(dir and dir ~= "" and dir or "~/Pictures") })
            end),
        },
    }
)
