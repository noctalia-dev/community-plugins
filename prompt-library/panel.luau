--!nonstrict
local view = require("./view.luau")
function onOpen() view.onOpen() end
function onKey(chord, pressed) view.onKey(chord, pressed) end
function onFrameTick(deltaMs) view.onFrameTick(deltaMs) end
function onRowMenu(action, id) view.onMenu(action, id) end
