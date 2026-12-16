--!nonstrict
-- Shared by every entry: the shared-state keys, the state icons, the empty snapshot and small helpers.
-- service.luau owns the snapshot and runs every command; the widget, the panel and the launcher only read
-- the snapshot and send commands through `noctalia.state`.

local M = {}

M.STATE_KEY = "nb_snapshot"
M.COMMAND_KEY = "nb_command"
M.RESULT_KEY = "nb_result"
M.PANEL_ID = "tensae8/netbird:manager"

M.COLOR_OK = "#73c936" -- NetBird's "connected" green, matches the logo badge

-- Official NetBird tray icons (client/ui/assets in netbirdio/netbird, BSD-3-Clause, see assets/LICENSE).
M.ICONS = {
  connected = "assets/connected.png",
  connecting = "assets/connecting.png",
  disconnected = "assets/disconnected.png",
  -- NetBird ships no sign-in icon (its "needs login" one is the error badge): plain logo, plus a lock glyph
  -- drawn next to it by the widget
  login = "assets/disconnected.png",
  error = "assets/error.png",
}

-- Snapshot shape before the service has published anything.
function M.emptySnapshot()
  return {
    installed = false,
    loading = true,
    busy = false,
    busyLabel = "",
    state = "disconnected", -- connected | connecting | disconnected | login | error
    error = "",
    fqdn = "",
    name = "",
    ip = "",
    ipv6 = "",
    peers = {},
    connectedCount = 0,
    totalCount = 0,
    networks = {},
    exitNode = "",
    profiles = {},
    config = {},
    configKnown = false,
    health = {},
    events = {},
    updatedAt = 0,
  }
end

-- The current snapshot, or the empty one.
function M.snapshot()
  local value = noctalia.state.get(M.STATE_KEY)
  return type(value) == "table" and value or M.emptySnapshot()
end

function M.trim(value)
  return noctalia.string.trim(tostring(value or ""))
end

function M.lower(value)
  return string.lower(tostring(value or ""))
end

function M.isUp(snapshot)
  return snapshot.state == "connected" or snapshot.state == "connecting"
end

function M.icon(state)
  return M.ICONS[state] or M.ICONS.error
end

function M.findById(list, id)
  for _, item in ipairs(list or {}) do
    if item.id == id then
      return item
    end
  end
  return nil
end

-- Returns send(action, values): writes a command for the service. `prefix` tags the request id, so the
-- service knows who asked (the panel shows results inline, everything else gets a notification).
function M.sender(prefix)
  local counter = 0
  return function(action, values)
    counter += 1
    local command = { action = action, requestId = `{prefix}-{counter}-{noctalia.nowMs()}` }
    for key, value in pairs(values or {}) do
      command[key] = value
    end
    noctalia.state.set(M.COMMAND_KEY, command)
  end
end

return M
