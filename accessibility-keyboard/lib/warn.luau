--!nonstrict
-- Warns that wtype is missing, once per Noctalia session: the flag lives in
-- noctalia.state, so reloads and every show of the keyboard share it.

local KEY = "wtype_warned"

return function()
    if noctalia.state.get(KEY) == true or noctalia.commandExists("wtype") then
        return
    end
    noctalia.state.set(KEY, true)
    noctalia.notifyError(noctalia.tr("title"), noctalia.tr("wtype_missing"))
end
