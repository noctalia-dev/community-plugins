--!nonstrict
local view = require("./view.luau")
function onOpen() view.onOpen() end
function onKey(chord, pressed) view.onKey(chord, pressed) end
