-- Thin bridge so the pure lib modules can use the host translation catalog.
local M = {}
local translator = nil
function M.set(fn)
  translator = type(fn) == "function" and fn or nil
end
function M.tr(key: string, subst: table?)
  if translator ~= nil then
    return translator(key, subst)
  end
  local out = key
  if type(subst) == "table" then
    for name, value in pairs(subst) do
      out = out:gsub("{" .. name .. "}", tostring(value))
    end
  end
  return out
end
return M
