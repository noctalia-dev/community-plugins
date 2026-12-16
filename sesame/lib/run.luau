--!nonstrict

local M = {}

function M.run(argv, done)
  local function finish(result)
    if done then
      local ok = result ~= nil
        and result.exitCode == 0
        and result.timedOut ~= true
        and result.stdoutTruncated ~= true
      done(result, ok)
    end
  end
  if not noctalia.runAsync(argv, finish) then finish(nil) end
end

return M
