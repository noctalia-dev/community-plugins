--!nonstrict
-- runs a command once, cb gets the result or nil if it didn't start

local M = {}

function M.run(argv, timeout, cb)
    local called = false
    local function finish(...)
        if called then
            return
        end
        called = true
        cb(...)
    end
    local accepted = noctalia.runAsync(argv, function(result)
        finish(result)
    end, timeout)
    if not accepted then
        finish(nil)
    end
end

return M
