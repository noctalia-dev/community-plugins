--!nonstrict
-- storage — todo.json persistence, shared by the panel, the bar widget and the
-- launcher via require() (plugin_api >= 22). No UI state and no closures over
-- the caller's `items`/`sortMode`: every call takes and returns plain values,
-- so the panel's editing state can never drift from what got written to disk.
--
-- A task may carry `due` (unix seconds) and `allDay` (bool); see dates.luau.
-- File format is an object { version, sort, hideCompleted, showCount, tasks }:
-- `tasks` is the array, ALWAYS in manual order, `sort` records the chosen
-- display mode, `hideCompleted` the header toggle that hides done rows, and
-- `showCount` the header toggle for the bar widget's task-count label. A
-- legacy plain-array file (no `tasks` key) is still read, treated as manual
-- order with sort defaulting to "priority", hideCompleted to false and
-- showCount to true.

local dates = require("./dates.luau")

local FILE_NAME = "todo.json"
local MAX_QUICK_CHARS = 500
local MAX_QUICK_BYTES = 8192 -- enough for 500 characters and their blanks
local RANK = { important = 1, medium = 2, low = 3 }

local function isBlank(text)
    return noctalia.string.trim(text or "") == ""
end

local function normalizePriority(value)
    return RANK[value] ~= nil and value or "medium"
end

local storage = {}

function storage.newTask(id, text)
    return { id = id, text = text, priority = "medium", done = false }
end

-- Reads filePath and returns { items, sortMode, nextId, hideCompleted,
-- showCount }. Never errors on a missing/empty/malformed file — callers get a
-- fresh empty list instead.
function storage.load(filePath)
    local items = {}
    local nextId = 1
    local sortMode = "priority"
    local hideCompleted = false
    local showCount = true
    local raw = noctalia.readFile(filePath)
    if raw ~= nil and raw ~= "" then
        local decoded = noctalia.json.decode(raw)
        local list = nil
        if type(decoded) == "table" then
            if decoded.tasks ~= nil then
                if decoded.sort == "manual" or decoded.sort == "priority" then
                    sortMode = decoded.sort
                end
                hideCompleted = decoded.hideCompleted == true
                showCount = decoded.showCount ~= false
                list = decoded.tasks
            else
                list = decoded
            end
        end
        if type(list) == "table" then
            for _, entry in ipairs(list) do
                if type(entry) == "table" then
                    local id = tonumber(entry.id) or nextId
                    local due, allDay = dates.normalizeDue(entry)
                    table.insert(items, {
                        id = id,
                        text = type(entry.text) == "string" and entry.text or "",
                        priority = normalizePriority(entry.priority),
                        done = entry.done == true,
                        due = due,
                        allDay = allDay or nil,
                    })
                    if id >= nextId then
                        nextId = id + 1
                    end
                end
            end
        end
    end
    return {
        items = items,
        sortMode = sortMode,
        nextId = nextId,
        hideCompleted = hideCompleted,
        showCount = showCount,
    }
end

-- Writes filePath. Blank (in-progress) tasks are dropped before they ever
-- reach disk. Returns ok, err — the caller decides how to surface a failure.
function storage.save(filePath, items, sortMode, hideCompleted, showCount)
    local toStore = {}
    for _, item in ipairs(items) do
        if not isBlank(item.text) then
            table.insert(toStore, item)
        end
    end
    local encoded = noctalia.json.encode({
        version = 2,
        sort = sortMode,
        hideCompleted = hideCompleted == true,
        showCount = showCount ~= false,
        tasks = toStore,
    }, true)
    if encoded == nil then
        return false, nil
    end
    return noctalia.writeFile(filePath, encoded)
end

-- One clean line out of arbitrary text (a clipboard); nil when there is
-- nothing usable.
function storage.cleanText(raw)
    if type(raw) ~= "string" then
        return nil
    end
    -- A clipboard can hold megabytes: cut first (between characters) so the
    -- work below stays inside the host's CPU budget.
    if #raw > MAX_QUICK_BYTES then
        local cut = MAX_QUICK_BYTES
        while cut > 0 and bit32.band(raw:byte(cut + 1), 0xC0) == 0x80 do
            cut -= 1
        end
        raw = raw:sub(1, cut)
    end
    if utf8.len(raw) == nil then
        return nil
    end
    local text = noctalia.string.trim((raw:gsub("[%c%s]+", " ")))
    if utf8.len(text) > MAX_QUICK_CHARS then
        text = text:sub(1, utf8.offset(text, MAX_QUICK_CHARS + 1) - 1)
    end
    return text ~= "" and text or nil
end

-- Adds a task at the top of filePath, for callers that do not hold the list in
-- memory. A file that exists but cannot be read back is left alone: saving
-- over it would lose its tasks. Returns ok.
function storage.quickAdd(filePath, text)
    if noctalia.fileExists(filePath) then
        local raw = noctalia.readFile(filePath)
        if raw == nil or (raw:match("%S") and type(noctalia.json.decode(raw)) ~= "table") then
            return false
        end
    end
    local state = storage.load(filePath)
    table.insert(state.items, 1, storage.newTask(state.nextId, text))
    return (storage.save(filePath, state.items, state.sortMode, state.hideCompleted, state.showCount))
end

function storage.dir()
    local dir = noctalia.getConfig("todo_folder")
    if dir == nil or dir == "" then
        dir = "~/Documents/Todo"
    end
    return (noctalia.expandPath(dir):gsub("/+$", ""))
end

function storage.file()
    return storage.dir() .. "/" .. FILE_NAME
end

-- Adds a task from outside the panel (bar widget, launcher) and reports the
-- result to the user. An open panel holds the list in memory and would
-- overwrite a write made behind its back, so the text goes to it instead
-- (shared "todo_add" = { nonce, text }). Returns ok.
function storage.addFromOutside(text)
    if noctalia.state.get("todo_open") == true then
        noctalia.state.set("todo_add", { nonce = noctalia.nowMs(), text = text })
    else
        noctalia.mkdirAll(storage.dir())
        if not storage.quickAdd(storage.file(), text) then
            noctalia.notifyError(noctalia.tr("title"), noctalia.tr("quick_add_failed"))
            return false
        end
    end
    noctalia.notify(noctalia.tr("title"), text)
    return true
end

return storage
