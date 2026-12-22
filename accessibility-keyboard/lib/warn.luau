--!nonstrict
-- Warns that python3, which types the keys, is missing. It does so once per
-- Noctalia session: the flag lives in noctalia.state, so reloads and every show
-- of the keyboard share it.

local KEY = "python_warned"

return function()
    if noctalia.state.get(KEY) == true or noctalia.commandExists("python3") then
        return
    end
    noctalia.state.set(KEY, true)
    noctalia.notifyError(noctalia.tr("title"), noctalia.tr("python_missing"))
end
