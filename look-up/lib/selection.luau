--!nonstrict
-- Look Up - reads the text the user selected.
--
-- Wayland's primary selection holds the last text selected in any app, without copying it.
-- wl-paste reads it; when it is empty or wl-paste is missing, the clipboard is used instead
-- (unless clipboard_fallback is off). Calls cb(term) with the cleaned term, or nil.

local term = require("./term.luau")

local M = {}

local function fromClipboard(cb)
  if noctalia.getConfig("clipboard_fallback") == false then
    cb(nil)
    return
  end
  cb(term.clean(noctalia.clipboardText()))
end

function M.read(cb)
  if not noctalia.commandExists("wl-paste") then
    fromClipboard(cb)
    return
  end
  local started = noctalia.runAsync({ "wl-paste", "--primary", "--no-newline", "--type", "text" }, function(result)
    local selected = if result.exitCode == 0 then term.clean(result.stdout) else nil
    if selected ~= nil then
      cb(selected)
    else
      fromClipboard(cb)
    end
  end)
  if not started then
    fromClipboard(cb)
  end
end

return M
