--!nonstrict
-- Copy goes through Noctalia's clipboard. Insert also sends a paste shortcut
-- with wtype after the panel closes and the previous window has focus again.
local M = {}

local SHORTCUTS = {
  ctrl_v = { "-M", "ctrl", "-k", "v", "-m", "ctrl" },
  ctrl_shift_v = { "-M", "ctrl", "-M", "shift", "-k", "v", "-m", "shift", "-m", "ctrl" },
  shift_insert = { "-M", "shift", "-k", "Insert", "-m", "shift" },
}

-- Paste is off unless the user picks a shortcut. "follow" mirrors Noctalia's own [shell] clipboard_auto_paste setting, whose
-- "auto" mode pastes text with Ctrl+Shift+V.
function M.shortcut()
  local choice = noctalia.getConfig("paste_shortcut") or "follow"
  if choice == "follow" then
    choice = noctalia.getSetting("shell.clipboard_auto_paste") or "off"
    if choice == "auto" then choice = "ctrl_shift_v" end
  end
  return SHORTCUTS[choice] and choice or nil
end

local supported = nil
local probing = false

-- wtype exits non-zero when the compositor lacks the virtual keyboard protocol.
-- Nothing runs while paste is off.
function M.probe(onDone)
  if M.shortcut() == nil then onDone(false); return end
  if supported ~= nil then onDone(supported); return end
  if not noctalia.commandExists("wtype") then supported = false; onDone(false); return end
  if probing then return end
  probing = true
  local started = noctalia.runAsync({ "wtype", "-s", "1" }, function(result)
    probing = false
    supported = result.exitCode == 0
    onDone(supported)
  end)
  if not started then probing = false; supported = false; onDone(false) end
end

function M.insertAvailable()
  return supported == true and M.shortcut() ~= nil
end

function M.copy(text)
  return noctalia.copyToClipboard(text, "text/plain")
end

-- The helper is detached, so it outlives the panel that started it.
function M.insert(text)
  local shortcut = M.shortcut()
  if not shortcut or not M.copy(text) then return false end
  local delay = tonumber(noctalia.getConfig("paste_delay_ms")) or 150
  local argv = { "sh", "-c", 'sleep "$0"; exec wtype "$@"', string.format("%.3f", math.max(delay, 0) / 1000) }
  for _, arg in ipairs(SHORTCUTS[shortcut]) do table.insert(argv, arg) end
  -- Some apps read the clipboard asynchronously, so Enter waits briefly
  -- after the paste shortcut.
  if noctalia.getConfig("insert_press_enter") == true then
    for _, arg in ipairs({ "-s", "150", "-k", "Return" }) do table.insert(argv, arg) end
  end
  panel.close()
  return noctalia.runAsync(argv)
end

return M
