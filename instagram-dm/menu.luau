--!nonstrict
-- Right-click context menu panel for Instagram DM widget.
-- Provides Open Instagram, Close Instagram, and Remove Login actions.

local HOME = noctalia.getenv("HOME") or ""
local STATE_HOME = noctalia.getenv("XDG_STATE_HOME") or (HOME .. "/.local/state")
local DATA_HOME = noctalia.getenv("XDG_DATA_HOME") or (HOME .. "/.local/share")
local CTL_DIRS = "'" .. STATE_HOME:gsub("'", "'\\''") .. "/noctalia/plugins/materialized/community/instagram-dm' "
  .. "'" .. DATA_HOME:gsub("'", "'\\''") .. "/noctalia-plugins/instagram-dm'"

local isRunning = false

local function shellQuote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function buildCtlCmd(args)
  return "for d in " .. CTL_DIRS .. "; do "
    .. "if [ -x \"$d/dm_ctl\" ]; then exec \"$d/dm_ctl\" " .. args .. "; "
    .. "elif [ -f \"$d/dm_ctl.py\" ]; then exec python3 \"$d/dm_ctl.py\" " .. args .. "; fi; done"
end

local function runCtl(action)
  noctalia.runAsync(buildCtlCmd(shellQuote(action)))
end

local render

local function refreshStatus()
  local cmd = buildCtlCmd("status")
  noctalia.runAsync(cmd, function(out)
    local text = ""
    if type(out) == "string" then
      text = out
    elseif type(out) == "table" then
      text = out.stdout or ""
    end
    isRunning = text:find("open", 1, true) ~= nil
    render()
  end)
end

function onOpenInstagram()
  runCtl("open")
  panel.close()
end

function onCloseInstagram()
  runCtl("close")
  panel.close()
end

function onRemoveLogin()
  runCtl("logout")
  panel.close()
end

render = function()
  local statusText = isRunning and "Open" or "Closed"
  local statusColor = isRunning and "primary" or "on_surface_variant"

  panel.render(ui.column({ flexGrow = 1, gap = 6, padding = 4, align = "stretch" }, {
    ui.row({ align = "center", justify = "space_between", gap = 6 }, {
      ui.label({ text = "Instagram DM", fontSize = 13, fontWeight = "bold" }),
      ui.label({ text = statusText, fontSize = 11, color = statusColor }),
    }),
    ui.button({
      text = "Open Instagram",
      glyph = "message-circle",
      variant = "primary",
      onClick = "onOpenInstagram",
    }),
    ui.button({
      text = "Close Instagram",
      glyph = "x",
      variant = "outline",
      onClick = "onCloseInstagram",
    }),
    ui.button({
      text = "Remove Login",
      glyph = "logout",
      variant = "outline",
      onClick = "onRemoveLogin",
    }),
  }))
end

function onOpen(_context)
  render()
  refreshStatus()
end

render()
