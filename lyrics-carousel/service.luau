--!nonstrict
-- Event bridge between Noctalia and the external lyrics window.
--
-- Noctalia does not expose a direct theme callback to plugin entries. The
-- global `colors_changed` hook dispatches an IPC event here after the Kitty
-- template has been written; this service forwards it to the Python window
-- and desktop widget companions as SIGUSR2. There is no polling and no need
-- to reopen anything.
--
-- The same service seeds the transparent default of new desktop widgets:
-- the host's widget editor owns the card and defaults `background` to true.
-- Set it to false only when the instance has no explicit choice yet, so a
-- user who turns the card back on keeps it.

local WIDGET_TYPE = "faminec/lyrics-carousel:desktop"
local DEFAULT_RETRY_SECONDS = 30
local pendingBackground = false
local backgroundRetryAfter = 0

-- Widget IDs are TOML keys and may contain quotes, dots or spaces.
local function tomlKey(value)
  return '"' .. value:gsub("\\", "\\\\"):gsub('"', '\\"')
    :gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t") .. '"'
end

local function seedDesktopBackground()
  if pendingBackground or os.time() < backgroundRetryAfter then
    return
  end
  local desktop = noctalia.getSetting("desktop_widgets") or {}
  for id, widget in pairs(desktop.widget or {}) do
    local settings = widget.settings or {}
    if widget.type == WIDGET_TYPE and settings.background == nil then
      -- Merge one leaf so placement, order and the other widget settings
      -- survive. Argument arrays avoid interpreting IDs as shell code.
      local value = "{ " .. tomlKey(id) .. " = { settings = { background = false } } }"
      pendingBackground = true
      local started = noctalia.runAsync({
        "noctalia", "msg", "config-set", "desktop_widgets.widget", value,
      }, function(result)
        pendingBackground = false
        if result == nil
          or result.exitCode ~= 0
          or not tostring(result.stdout or ""):match("^ok%s*$") then
          backgroundRetryAfter = os.time() + DEFAULT_RETRY_SECONDS
          local detail = ""
          if type(result) == "table" then
            detail = tostring(result.stderr or result.stdout or "")
          end
          noctalia.log("lyrics-carousel: could not disable the desktop widget background"
            .. (detail ~= "" and (": " .. detail) or ""))
        end
      end)
      if not started then
        pendingBackground = false
        backgroundRetryAfter = os.time() + DEFAULT_RETRY_SECONDS
        noctalia.log("lyrics-carousel: could not launch the desktop background default update")
      end
      return
    end
  end
end

local function runControl(command)
  local dir = noctalia.pluginDir()
  if dir == nil or dir == "" then
    noctalia.log("lyrics-carousel: plugin directory unavailable")
    return
  end
  noctalia.runAsync(
    { "python3", dir .. "/bin/window-control.py", command },
    function(result)
      if result == nil or result.exitCode ~= 0 then
        local detail = ""
        if type(result) == "table" then
          detail = tostring(result.stderr or result.stdout or "")
        end
        noctalia.log(
          "lyrics-carousel: window-control " .. command .. " failed"
            .. (detail ~= "" and (": " .. detail) or "")
        )
      end
    end
  )
end

noctalia.setUpdateInterval(2000)
update = function()
  seedDesktopBackground()
end
seedDesktopBackground()

function onIpc(event, _payload)
  if event == "colors-changed" or event == "theme-applied" then
    runControl("theme")
  elseif event == "reload-window" then
    runControl("reload")
  elseif event == "stop-window" then
    runControl("stop")
  end
end
