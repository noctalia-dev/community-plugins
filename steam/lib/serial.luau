-- Each step either stops or requests another step, synchronously or via a callback.
-- Inline completions must not grow the call stack for every cached or skipped item.
return function(step)
  local running, again = false, false
  local function advance()
    if running then
      again = true
      return
    end
    running = true
    repeat
      again = false
      step(advance)
    until not again
    running = false
  end
  return advance
end
