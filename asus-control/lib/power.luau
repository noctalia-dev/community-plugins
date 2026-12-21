--!nonstrict
-- Shared AC/battery resolver for the service and the panel.
-- `host` is the noctalia host (listDir/readFile/string.trim).

local M = {}

local function trim(host, s)
  if host.string ~= nil and type(host.string.trim) == "function" then
    return host.string.trim(s or "")
  end
  return (string.gmatch(s or "", "%S+"))() or ""
end

-- Returns:
--   true  if any readable Mains/online is 1
--   false if one or more readable Mains/online values are 0 and none is 1
--   nil   if unknown (no readable Mains supply at all)
function M.pluggedIn(host)
  local supplies = host.listDir("/sys/class/power_supply") or {}
  local sawReadableOff = false
  for _, name in ipairs(supplies) do
    local base = `/sys/class/power_supply/{name}`
    if trim(host, host.readFile(`{base}/type`) or "") == "Mains" then
      local online = trim(host, host.readFile(`{base}/online`) or "")
      if online == "1" then
        return true
      elseif online == "0" then
        sawReadableOff = true
      end
    end
  end
  if sawReadableOff then
    return false
  end
  return nil
end

return M
