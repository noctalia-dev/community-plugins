--!nonstrict
-- Helpers shared by every entry (loaded with require).
--
-- State channel (all values are JSON):
--   nm.snapshot  service -> entries: connections, busy, errors, force, helper, ...
--   nm.cmd       entries -> service: { n, action, ... }
--   nm.event     service -> panel:   { n, kind = "toast" | "saved" | "test" | "log" | "check" |
--                                      "browse" | "add" | "key" | "trust", ... }
--   nm.panel     panel -> service:   "open" while the panel is showing

local shared = {}

shared.PANEL = "jgarza/netmounts:panel"
shared.GLYPH = "server-2"

-- Every entry is its own VM, so a counter would collide: time plus a random part.
function shared.nonce()
    return `{noctalia.nowMs()}-{math.random(1, 1000000000)}`
end

function shared.send(action, extra)
    local cmd = { n = shared.nonce(), action = action }
    for key, value in extra or {} do
        cmd[key] = value
    end
    noctalia.state.set("nm.cmd", noctalia.json.encode(cmd))
end

-- Builds and installs mountsctl from the sources that ship with this plugin.
function shared.installCommand()
    local script = (noctalia.pluginDir() or ".") .. "/helper/install.sh"
    return "sh '" .. script:gsub("'", "'\\''") .. "'"
end

function shared.open(toggle)
    if toggle then
        noctalia.togglePanel(shared.PANEL)
    else
        -- From the launcher, itself a panel: open ours by name rather than toggling.
        noctalia.runAsync({ "noctalia", "msg", "panel-open", shared.PANEL })
    end
end

function shared.decode(encoded)
    local value = type(encoded) == "string" and noctalia.json.decode(encoded) or nil
    return type(value) == "table" and value or nil
end

function shared.snapshot()
    return shared.decode(noctalia.state.get("nm.snapshot"))
end

function shared.mountedCount(list)
    local n = 0
    for _, c in list do
        if c.mounted then
            n += 1
        end
    end
    return n
end

-- JSON null and "" both mean "nothing".
function shared.text(value)
    return type(value) == "string" and value ~= "" and value or nil
end

-- The connections that are unmounted together with this one, as text, or nil.
function shared.others(c)
    local names = c.shared_with or {}
    return #names > 0 and table.concat(names, ", ") or nil
end

function shared.errorOf(snap, c)
    if c.mounted then
        return nil
    end
    return shared.text(snap.errors and snap.errors[c.id]) or shared.text(c.last_error)
end

-- What is happening with a connection right now: text and color.
function shared.stateOf(snap, c)
    local busy = snap.busy and snap.busy[c.id]
    if busy then
        return busy, "tertiary"
    elseif c.lost then
        local why = shared.text(c.waiting)
        return "Connection lost" .. (why and `: {why}. Trying again…` or ""), "error"
    elseif c.stale then
        return "Not answering. It may come back by itself, or use Remount.", "error"
    elseif c.mounted then
        return "Mounted", "primary"
    end
    local err = shared.errorOf(snap, c)
    if err then
        return `Failed: {err}`, "error"
    end
    return "Not mounted", "on_surface_variant"
end

return shared
