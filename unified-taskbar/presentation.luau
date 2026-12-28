-- Pure presentation primitives. Host, model, settings, layout, and action modules are injected by view.luau.
local Presentation = {}

Presentation.UPDATE_INTERVAL_MS = 33
Presentation.CACHE_LIMIT = 256
Presentation.STATUS_TIMEOUT_MS = 3000
Presentation.TITLE_MAX_WIDTH = 120
Presentation.ICON_SIZE = 20
Presentation.VERTICAL_NOTICE = "Taskbar: horizontal only"
Presentation.OUTPUT_NOTICE = "Taskbar: output unavailable"
Presentation.LOADING_NOTICE = "Taskbar: loading"
Presentation.EMPTY_NOTICE = "Taskbar: no workspaces"
Presentation.UNAVAILABLE_NOTICE = "Taskbar: compositor unavailable"
Presentation.UNSUPPORTED_NOTICE = "Taskbar: unsupported native ID"
Presentation.EMPTY_TITLE = "(Unnamed)"
Presentation.FALLBACK_GLYPH = "◇"
Presentation.VERTICAL_GLYPH = "↔"
Presentation.VERTICAL_NOTICE_TITLE = "Unified Taskbar"
Presentation.VERTICAL_NOTICE_BODY = "This taskbar supports horizontal bars only."

local NIL = {}
local HUGE = math.huge
local MAX_SAFE_INTEGER = 9007199254740991
local VALID_STATUS = { loading = true, ready = true, unavailable = true, ["unsupported-id"] = true }

local function finiteInteger(value)
    return type(value) == "number" and value == value and value ~= HUGE and value ~= -HUGE
        and math.floor(value) == value and value >= 0 and value <= MAX_SAFE_INTEGER
end

local function validRevisionedRecord(record)
    return type(record) == "table" and finiteInteger(record.revision)
end

function Presentation.validSnapshot(snapshot)
    if type(snapshot) ~= "table" or not finiteInteger(snapshot.epoch)
        or not finiteInteger(snapshot.sequence) or not finiteInteger(snapshot.structureRevision)
        or not VALID_STATUS[snapshot.status] or type(snapshot.workspaces) ~= "table"
        or type(snapshot.windows) ~= "table" then return false end
    for _, workspace in pairs(snapshot.workspaces) do
        if not validRevisionedRecord(workspace) then return false end
    end
    for _, window in pairs(snapshot.windows) do
        if not validRevisionedRecord(window) then return false end
    end
    return true
end

function Presentation.snapshotOrder(snapshot)
    if type(snapshot) ~= "table" or not finiteInteger(snapshot.epoch)
        or not finiteInteger(snapshot.sequence) then return nil end
    return snapshot.epoch, snapshot.sequence
end

local function modelId(model, id)
    assert(type(model) == "table" and type(model.idString) == "function", "Model.idString is required")
    return tostring(model.idString(id))
end

function Presentation.windowKey(model, id)
    return "window:" .. modelId(model, id)
end

function Presentation.workspaceKey(model, id)
    return "workspace:" .. modelId(model, id)
end

function Presentation.iconKey(appId)
    return type(appId) == "string" and appId or "<none>"
end

-- UTF-8 scalar count. Invalid strings are rejected rather than rendering malformed bytes.
function Presentation.utf8Length(text)
    if type(text) ~= "string" then return 0 end
    local ok, count = pcall(utf8.len, text)
    return ok and count or 0
end

-- Return the first complete UTF-8 scalar without using byte-truncated labels.
function Presentation.utf8Initial(text)
    if type(text) ~= "string" or text == "" then return "" end
    local ok, length = pcall(utf8.len, text)
    if not ok or length == nil or length < 1 then return "" end
    local offsetOk, nextOffset = pcall(utf8.offset, text, 2)
    if not offsetOk or nextOffset == nil then nextOffset = #text + 1 end
    return string.sub(text, 1, nextOffset - 1)
end

local function trimmedName(name)
    if type(name) ~= "string" then return nil end
    local trimmed = string.gsub(name, "^%s+", "")
    trimmed = string.gsub(trimmed, "%s+$", "")
    if trimmed == "" then return nil end
    local ok, length = pcall(utf8.len, trimmed)
    if not ok or length == nil or length < 1 then return nil end
    return trimmed
end

function Presentation.workspaceLabel(workspace, settings)
    if type(workspace) ~= "table" then return "" end
    local mode = type(settings) == "table" and settings.workspace_label_mode or "numerical"
    local name = trimmedName(workspace.name)
    if mode == "fullname" and name ~= nil then return name end
    if mode == "initial" and name ~= nil then
        local initial = Presentation.utf8Initial(name)
        if initial ~= "" then return initial end
    end
    if workspace.idx ~= nil then return tostring(workspace.idx) end
    return ""
end

function Presentation.windowTitle(window)
    if type(window) == "table" and type(window.title) == "string" and window.title ~= "" then
        return window.title
    end
    return Presentation.EMPTY_TITLE
end

local function append(parts, value)
    if value == nil then parts[#parts + 1] = "<nil>"
    elseif type(value) == "string" or type(value) == "number" or type(value) == "boolean" then
        parts[#parts + 1] = tostring(value)
    else parts[#parts + 1] = "<" .. type(value) .. ">" end
end

local function revision(record)
    if type(record) ~= "table" then return "<missing>" end
    return tostring(record.revision or 0)
end

local function sortedMapKeys(map, model)
    local result = {}
    for key in pairs(map or {}) do result[#result + 1] = key end
    table.sort(result, function(left, right)
        return modelId(model, left) < modelId(model, right)
    end)
    return result
end

local function workspaceIndex(workspaces, model)
    local result = {}
    for key, workspace in pairs(workspaces or {}) do
        if type(workspace) == "table" then result[modelId(model, workspace.id or key)] = workspace end
    end
    return result
end

-- Structural ordering and workspace membership are stable across title/app/focus revisions.
-- Cache by the reducer's service epoch + structure revision, and partition by output so a
-- title-only publication does not repeatedly sort or rebuild the connector index.
local structuralCaches = setmetatable({}, {__mode = "k"})
local belongsToOutput
local function structuralView(snapshot, output, model)
    if type(snapshot) ~= "table" or type(snapshot.workspaces) ~= "table"
        or type(snapshot.windows) ~= "table" or type(model) ~= "table"
        or type(output) ~= "string" or output == "" then
        return nil
    end
    local token = tostring(snapshot.epoch) .. "\31" .. tostring(snapshot.structureRevision)
    local cache = structuralCaches[model]
    if cache == nil or cache.token ~= token then
        cache = { token = token, outputs = {} }
        structuralCaches[model] = cache
    end
    local result = cache.outputs[output]
    if result ~= nil then return result end

    local byId = workspaceIndex(snapshot.workspaces, model)
    local sortedWorkspaces = sortedMapKeys(snapshot.workspaces, model)
    local sortedWindows = sortedMapKeys(snapshot.windows, model)
    local workspaces, windows = {}, {}
    for _, key in ipairs(sortedWorkspaces) do
        local workspace = snapshot.workspaces[key]
        if type(workspace) == "table" and workspace.output == output then
            workspaces[#workspaces + 1] = { key = key, id = modelId(model, workspace.id or key) }
        end
    end
    for _, key in ipairs(sortedWindows) do
        local window = snapshot.windows[key]
        if belongsToOutput(window, byId, output, model) then
            windows[#windows + 1] = { key = key, id = modelId(model, window.id or key) }
        end
    end
    result = {
        workspaces = workspaces,
        windows = windows,
        byId = byId,
        prefix = tostring(snapshot.status) .. "\31" .. output,
    }
    cache.outputs[output] = result
    return result
end

belongsToOutput = function(window, byId, output, model)
    if type(window) ~= "table" or window.workspace_id == nil then return false end
    local workspace = byId[modelId(model, window.workspace_id)]
    return type(workspace) == "table" and workspace.output == output
end

-- Render invalidation scans only revisions and membership. It never calls Model.groups or Layout.
-- Consequently a title update on another output has no render, model, geometry, or icon work.
function Presentation.visibleSignature(snapshot, output, model)
    if type(snapshot) ~= "table" then return "missing|" .. tostring(output) end
    local parts = { tostring(snapshot.status), tostring(output) }
    if type(output) ~= "string" or output == "" then return table.concat(parts, "\31") end
    local structural = structuralView(snapshot, output, model)
    for _, item in ipairs(structural.workspaces) do
        local workspace = snapshot.workspaces[item.key]
        append(parts, item.id); append(parts, revision(workspace))
    end
    for _, item in ipairs(structural.windows) do
        local window = snapshot.windows[item.key]
        append(parts, item.id); append(parts, revision(window))
    end
    return table.concat(parts, "\31")
end

function Presentation.groupSignature(snapshot, output, model)
    if type(snapshot) ~= "table" then return "missing|" .. tostring(output) end
    local parts = { tostring(snapshot.status), tostring(output), tostring(snapshot.structureRevision) }
    if type(output) ~= "string" or output == "" then return table.concat(parts, "\31") end
    local structural = structuralView(snapshot, output, model)
    for _, item in ipairs(structural.workspaces) do
        append(parts, item.id)
    end
    for _, item in ipairs(structural.windows) do
        local window = snapshot.windows[item.key]
        -- Group order depends on membership, floating status and layout position only. A title,
        -- app, urgency or focus revision must not rerun Model.groups.
        append(parts, item.id); append(parts, window.workspace_id)
        append(parts, window.is_floating)
        local position = type(window.layout) == "table" and window.layout.pos_in_scrolling_layout or nil
        if type(position) == "table" then append(parts, position[1]); append(parts, position[2]) end
    end
    return table.concat(parts, "\31")
end

function Presentation.windowSignature(window, workspace)
    return revision(window) .. "\31" .. revision(workspace)
end

function Presentation.workspaceSignature(workspace)
    return revision(workspace)
end

-- Icons use a bounded LRU, including nil misses. Descriptor buckets retain live IDs and are pruned on removal.
function Presentation.newCache(limit)
    limit = math.max(1, math.floor(limit or Presentation.CACHE_LIMIT))
    local cache = { limit = limit, buckets = {}, clock = 0, hits = 0, misses = 0, evictions = 0 }
    local function bucket(kind)
        local result = cache.buckets[kind]
        if result == nil then result = { entries = {}, count = 0 }; cache.buckets[kind] = result end
        return result
    end
    function cache:get(kind, key, signature, factory)
        local items, entry = bucket(kind), bucket(kind).entries[key]
        if entry ~= nil and entry.signature == signature then
            cache.clock += 1; entry.used = cache.clock; cache.hits += 1
            if entry.value == NIL then return nil, true end
            return entry.value, true
        end
        cache.misses += 1
        local value = factory()
        cache.clock += 1
        if entry == nil then items.count += 1 end
        items.entries[key] = { signature = signature, value = value == nil and NIL or value, used = cache.clock }
        if kind == "icons" then
            while items.count > cache.limit do
                local oldestKey, oldest = nil, HUGE
                for candidate, candidateEntry in pairs(items.entries) do
                    if candidateEntry.used < oldest then oldest, oldestKey = candidateEntry.used, candidate end
                end
                items.entries[oldestKey] = nil; items.count -= 1; cache.evictions += 1
            end
        end
        return value, false
    end
    function cache:prune(kind, validKeySet)
        local items = self.buckets[kind]
        if items == nil or type(validKeySet) ~= "table" then return 0 end
        local removed = 0
        for key in pairs(items.entries) do
            if not validKeySet[key] then items.entries[key] = nil; items.count -= 1; removed += 1 end
        end
        return removed
    end
    function cache:put(kind, key, signature, value)
        return self:get(kind, key, signature, function() return value end)
    end
    function cache:clear()
        self.buckets = {}; self.clock = 0; self.hits = 0; self.misses = 0; self.evictions = 0
    end
    function cache:size(kind)
        local items = self.buckets[kind]; return items and items.count or 0
    end
    function cache:stats()
        local result = { limit = self.limit, hits = self.hits, misses = self.misses, evictions = self.evictions }
        for kind, items in pairs(self.buckets) do result[kind] = items.count end
        return result
    end
    return cache
end

function Presentation.statusText(status, compositor)
    if status == "loading" then return Presentation.LOADING_NOTICE end
    if status == "unavailable" then
        if compositor == "niri" then return "Taskbar: Niri unavailable" end
        if compositor == "umbriel" then return "Taskbar: Umbriel unavailable" end
        return Presentation.UNAVAILABLE_NOTICE
    end
    if status == "unsupported-id" then return Presentation.UNSUPPORTED_NOTICE end
    return nil
end

return Presentation
