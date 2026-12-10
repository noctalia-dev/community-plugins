--!nonstrict
-- Sends a command to the service, which owns the keyboard's visibility.

local count = 0

return function(action)
    -- The sequence makes a repeated command a new value, so the service sees it.
    count += 1
    noctalia.state.set("command", { action = action, seq = noctalia.nowMs() .. ":" .. count })
end
