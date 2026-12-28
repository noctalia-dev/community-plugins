--!nonstrict
local util = require("./lib/util.luau")
local ipc = require("./lib/ipc.luau")

local send = ipc.newSender("tile")

local enabled = false
-- A preset changed while paused shows its name this long, then Paused again (report 11, S19).
local FLASH_MS = 3000
local lastPreset, flashUntil = nil, 0

-- Always clickable: with rotation off, left click opens the Rotation screen (which has the
-- rotation switch) and right click still cycles the preset.
local function render()
  local st = noctalia.state.get("status") or {}
  enabled = st.enabled == true
  local running = enabled and st.paused ~= true
  if st.preset ~= nil and lastPreset ~= nil and st.preset ~= lastPreset then
    flashUntil = util.nowMs() + FLASH_MS
  end
  lastPreset = st.preset or lastPreset
  local label
  if not enabled then
    label = util.tr("tile.rotation_off")
  elseif st.paused and util.nowMs() >= flashUntil then
    -- The tile fits about ten characters; the inactive state already shows it is paused.
    label = util.tr("status.paused")
  else
    label = util.tr("preset." .. tostring(st.preset or "local"))
  end
  shortcut.setLabel(label)
  shortcut.setIcon("photo", "photo-off")
  shortcut.setActive(running)
  shortcut.setEnabled(true)
end

noctalia.state.watch("status", render)

function update()
  if flashUntil > 0 and util.nowMs() >= flashUntil then
    flashUntil = 0
    render()
  end
end

function onClick()
  if enabled then
    send("toggle-pause", {})
  else
    send("open", { layout = "grid", tab = "rotation" })
  end
end

function onRightClick()
  send("cycle-preset", {})
end

noctalia.setUpdateInterval(1000)
render()
