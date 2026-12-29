--!nonstrict
-- Bar widget for Instagram Direct Messages (DM-only popup).
-- Left-click: toggle popup window (closes automatically when clicking outside).
-- Right-click: open menu with Open Instagram / Close Instagram / Remove Login options.
-- Supports hiding the bar widget and configuring a custom Niri shortcut key in settings.

local MENU_PANEL_ID = "amvzen/instagram-dm:menu"
local HOME = noctalia.getenv("HOME") or ""
local STATE_HOME = noctalia.getenv("XDG_STATE_HOME") or (HOME .. "/.local/state")
local DATA_HOME = noctalia.getenv("XDG_DATA_HOME") or (HOME .. "/.local/share")
local CTL_CMD = "for d in "
  .. "'" .. STATE_HOME:gsub("'", "'\\''") .. "/noctalia/plugins/materialized/community/instagram-dm' "
  .. "'" .. DATA_HOME:gsub("'", "'\\''") .. "/noctalia-plugins/instagram-dm'; "
  .. "do if [ -x \"$d/dm_ctl\" ]; then exec \"$d/dm_ctl\" " .. " "

local lastShortcutKey = nil

local function shellQuote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function cfgNumber(key, fallback)
  local v = tonumber(noctalia.getConfig(key))
  if v and v > 0 then
    return math.floor(v)
  end
  return fallback
end

local function cfgString(key, fallback)
  local v = noctalia.getConfig(key)
  if type(v) == "string" and v ~= "" then
    return v
  end
  return fallback
end

local function cfgBool(key, fallback)
  local v = noctalia.getConfig(key)
  if type(v) == "boolean" then
    return v
  end
  return fallback
end

local function runCtl(action, extra)
  local width = cfgNumber("width", 460)
  local height = cfgNumber("height", 680)
  local browser = cfgString("browser", "auto")
  local args = shellQuote(action)
    .. " --width " .. tostring(width)
    .. " --height " .. tostring(height)
    .. " --browser " .. shellQuote(browser)
  if extra and extra ~= "" then
    args = args .. " " .. extra
  end
  local cmd = CTL_CMD .. args .. "; elif [ -f \"$d/dm_ctl.py\" ]; then exec python3 \"$d/dm_ctl.py\" " .. args .. "; fi; done"
  noctalia.runAsync(cmd)
end

local function syncShortcut()
  local shortcut = cfgString("shortcut", "")
  local width = cfgNumber("width", 460)
  local height = cfgNumber("height", 680)
  local browser = cfgString("browser", "auto")
  local signature = shortcut .. "|" .. tostring(width) .. "|" .. tostring(height) .. "|" .. browser
  if lastShortcutKey == signature then
    return
  end
  lastShortcutKey = signature
  runCtl("set-shortcut", "--shortcut " .. shellQuote(shortcut))
end

local function render()
  local hidden = cfgBool("hide_widget", false)
  barWidget.setVisible(not hidden)

  local glyph = cfgString("glyph", "brand-instagram")
  barWidget.setGlyph(glyph)

  local shortcut = cfgString("shortcut", "")
  local tooltip = "Instagram DM\nLeft-click: Toggle popup\nRight-click: Menu"
  if shortcut ~= "" then
    tooltip = tooltip .. "\nShortcut: " .. shortcut
  end
  barWidget.setTooltip(tooltip)
  syncShortcut()
end

function update()
  render()
end

function onClick()
  runCtl("toggle")
end

function onRightClick()
  noctalia.togglePanel(MENU_PANEL_ID)
end

function onIpc(event, _payload)
  if event == "toggle" or event == "click" then
    runCtl("toggle")
  elseif event == "open" then
    runCtl("open")
  elseif event == "close" then
    runCtl("close")
  elseif event == "logout" then
    runCtl("logout")
  end
end

render()
