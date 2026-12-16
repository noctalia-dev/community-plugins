--!nonstrict

local M = {}

function M.show_entry_argv(name)
  return { "gopass", "show", "-n", "--password=false", name }
end

return M
