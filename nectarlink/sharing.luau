--!nonstrict
local M = {}

function M.recipient(devices, id, addressed)
  if type(id) ~= "string" or id == "" then return nil end
  if addressed then
    -- Desktop also accepts names and prefixes. Only a complete 32-byte
    -- z-base-32 ID (one significant bit in the last symbol) is unambiguous.
    if #id ~= 52 or not id:match("^[ybndrfg8ejkmcpqxot1uwisza345h769]+[yo]$") then return nil end
  elseif #devices ~= 1 then
    return nil
  end
  for _, device in ipairs(devices) do
    if type(device) == "table" and device.id == id and device.online == true then return device end
  end
end

function M.name(devices, device)
  local name = type(device.name) == "string" and device.name ~= "" and device.name or device.id
  for _, other in ipairs(devices) do
    if other.id ~= device.id and other.name == name then
      return "[" .. device.id:sub(1, 8) .. "] " .. name:gsub("%c", " ")
    end
  end
  return (name:gsub("%c", " "))
end

return M
