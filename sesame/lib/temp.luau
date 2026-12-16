--!nonstrict

local M = {}
local seq = 0

M.PANEL_PREFIXES = { "copy-", "type-", "type.txt", "new-secret-", "add-field-", "password-" }
M.SERVICE_PREFIXES = { "history.tmp", "history.dec", "history.enc.bin", "history.enc.tmp" }

function M.path(dir, prefix, ext)
  seq = seq + 1
  return dir .. "/" .. prefix .. "-" .. tostring(noctalia.nowMs()) .. "-" .. tostring(seq) .. (ext or ".txt")
end

function M.write(dir, prefix, content, ext)
  local path = M.path(dir, prefix, ext)
  if not noctalia.writeFile(path, content) then return nil end
  return path
end

function M.remove(path)
  if path then noctalia.removeFile(path) end
end

function M.sweep(dir, names)
  if dir == nil then return end
  for _, name in ipairs(noctalia.listDir(dir) or {}) do
    for _, prefix in ipairs(names) do
      if name == prefix or name:sub(1, #prefix) == prefix then
        noctalia.removeFile(dir .. "/" .. name)
        break
      end
    end
  end
end

return M
