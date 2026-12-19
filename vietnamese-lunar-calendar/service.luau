--!nonstrict
-- Single owner of the checklist data. The panel and widgets run in separate
-- VMs, so they never touch the file: the panel sends commands through
-- noctalia.state ("command"), this service validates them, updates the single
-- calendar.json in the plugin data dir, and publishes the result as state
-- ("calendar").

local store = require("./store.luau")
local lunar = require("./lunar.luau")

local data = nil
local serial = 0
local rev = 0
local lastNonce = nil

local function dataPath()
    local dir = noctalia.pluginDataDir()
    if dir == nil or dir == "" then
        return nil
    end
    return dir .. "/calendar.json"
end

local function publish()
    rev += 1
    noctalia.state.set("calendar", { rev = rev, events = data.events })
end

local function save()
    local path = dataPath()
    if path == nil then
        noctalia.notifyError("Calendar", "No plugin data directory; changes are not saved")
        return
    end
    local encoded, encodeErr = noctalia.json.encode({ version = 1, events = data.events }, true)
    if encoded == nil then
        noctalia.notifyError("Calendar", "Could not encode data: " .. tostring(encodeErr))
        return
    end
    local ok, err = noctalia.writeFile(path, encoded)
    if not ok then
        noctalia.notifyError("Calendar", "Could not save calendar.json: " .. tostring(err))
    end
end

-- Old files (with categories, times, ...) still load: only the items matter.
local function load()
    local path = dataPath()
    if path ~= nil and noctalia.fileExists(path) then
        local raw = noctalia.readFile(path)
        if type(raw) == "string" and raw ~= "" then
            local decoded = noctalia.json.decode(raw)
            if type(decoded) == "table" and type(decoded.events) == "table" then
                return { version = 1, events = decoded.events }
            end
            noctalia.writeFile(path .. ".corrupt-" .. noctalia.formatTime("%s"), raw)
            noctalia.notifyError("Calendar", "calendar.json was unreadable; started fresh (copy kept)")
        end
    end
    return store.defaultData()
end

local function newId()
    serial += 1
    return "t" .. tostring(noctalia.nowMs()) .. "-" .. tostring(serial)
end

local function validDate(text)
    local y, m, d = string.match(tostring(text), "^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    y, m, d = tonumber(y), tonumber(m), tonumber(d)
    return y ~= nil and m >= 1 and m <= 12 and d >= 1 and d <= lunar.daysInSolarMonth(m, y)
end

local handlers = {}

function handlers.add_todo(a)
    local title = string.sub(store.trim(a.title), 1, 120)
    if title == "" or not validDate(a.date) then
        return false
    end
    table.insert(data.events, { id = newId(), title = title, date = a.date, done = false })
    return true
end

function handlers.toggle_done(a)
    for _, ev in ipairs(data.events) do
        if ev.id == a.id then
            ev.done = not (ev.done == true)
            return true
        end
    end
    return false
end

function handlers.delete_todo(a)
    for i, ev in ipairs(data.events) do
        if ev.id == a.id then
            table.remove(data.events, i)
            return true
        end
    end
    return false
end

function handlers.clear_done(a)
    if not validDate(a.date) then
        return false
    end
    local changed = false
    for i = #data.events, 1, -1 do
        local ev = data.events[i]
        if ev.date == a.date and ev.done == true then
            table.remove(data.events, i)
            changed = true
        end
    end
    return changed
end

local function onCommand(cmd)
    if type(cmd) ~= "table" or cmd.nonce == nil or cmd.nonce == lastNonce then
        return
    end
    lastNonce = cmd.nonce
    local handler = handlers[cmd.action]
    if handler == nil then
        return
    end
    if handler(cmd) then
        save()
        publish()
    end
end

data = load()
local previous = noctalia.state.get("command")
if type(previous) == "table" then
    lastNonce = previous.nonce
end
noctalia.state.watch("command", onCommand)
publish()
