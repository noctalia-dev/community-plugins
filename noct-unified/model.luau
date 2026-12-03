-- Pure Niri event reducer and shared taskbar publication model.
-- Niri IDs are u64 on the wire, but Lua numbers are only safely exact through 2^53 - 1.

local Model = {}

local MAX_SAFE_INTEGER = 9007199254740991
local type = type
local floor = math.floor
local huge = math.huge

local function isFiniteNumber(value)
    return type(value) == "number" and value == value and value ~= huge and value ~= -huge
end

local function isSafeInteger(value)
    return isFiniteNumber(value) and floor(value) == value and value >= 0 and value <= MAX_SAFE_INTEGER
end

-- Returns the original number when it is a safe Niri ID, or nil otherwise.
function Model.safeId(id)
    if isSafeInteger(id) then
        return id
    end
    return nil
end

function Model.idString(id)
    if isSafeInteger(id) then
        return string.format("%.0f", id)
    end
    return tostring(id)
end

local function copy(value, seen)
    if type(value) ~= "table" then
        return value
    end
    seen = seen or {}
    if seen[value] then
        return seen[value]
    end
    local result = {}
    seen[value] = result
    for key, item in pairs(value) do
        result[copy(key, seen)] = copy(item, seen)
    end
    return result
end

-- Equality is deliberately record-scoped. The reducer never compares complete state trees;
-- validation patches compare only the record an event addresses, and ignore our metadata.
local function equal(a, b, seen)
    if a == b then
        return true
    end
    if type(a) ~= "table" or type(b) ~= "table" then
        return false
    end
    seen = seen or {}
    if seen[a] == b then
        return true
    end
    seen[a] = b
    for key, value in pairs(a) do
        if key ~= "revision" and not equal(value, b[key], seen) then
            return false
        end
    end
    for key, value in pairs(b) do
        if key ~= "revision" and a[key] == nil then
            return false
        end
    end
    return true
end

local function ensureInstrumentation(state)
    local counters = state.instrumentation
    if type(counters) ~= "table" then
        counters = {}
        state.instrumentation = counters
    end
    counters.touched = counters.touched or 0
    counters.copies = counters.copies or 0
    counters.mapCopies = counters.mapCopies or 0
    counters.touchedRecords = counters.touchedRecords or counters.touched
    counters.copiedRecords = counters.copiedRecords or counters.copies
    counters.projections = counters.projections or 0
    counters.workspaceProjections = counters.workspaceProjections or 0
    counters.windowProjections = counters.windowProjections or 0
    return counters
end

local function touch(state, amount)
    local counters = ensureInstrumentation(state)
    counters.touched += amount or 1
    counters.touchedRecords = counters.touched
end

local function recordCopy(state, value)
    local counters = ensureInstrumentation(state)
    counters.copies += 1
    counters.copiedRecords = counters.copies
    return copy(value)
end

local function recordEqual(a, b)
    return equal(a, b)
end

-- Decoded objects have string keys. Empty arrays and objects both decode to an empty table.
local function isObjectTable(value)
    if type(value) ~= "table" then
        return false
    end
    for key in pairs(value) do
        if type(key) ~= "string" then
            return false
        end
    end
    return true
end

local function optionalString(record, field)
    local value = record[field]
    return value == nil or type(value) == "string"
end

local function optionalBoolean(record, field)
    local value = record[field]
    return value == nil or type(value) == "boolean"
end

local function optionalSafeId(record, field)
    local value = record[field]
    return value == nil or isSafeInteger(value)
end

local function isPositiveIndex(value)
    return isFiniteNumber(value) and floor(value) == value and value > 0 and value <= MAX_SAFE_INTEGER
end

local function isExactlyPair(value)
    if type(value) ~= "table" or value[1] == nil or value[2] == nil or value[3] ~= nil then
        return false
    end
    for key in pairs(value) do
        if key ~= 1 and key ~= 2 then
            return false
        end
    end
    return true
end

local function validPair(value)
    return isExactlyPair(value)
        and isPositiveIndex(value[1])
        and isPositiveIndex(value[2])
end

local function validOptionalPair(value)
    return value == nil or validPair(value)
end

local function validTimestamp(value)
    if value == nil then
        return true
    end
    if type(value) ~= "table"
        or not isFiniteNumber(value.secs)
        or floor(value.secs) ~= value.secs
        or value.secs < 0
        or not isFiniteNumber(value.nanos)
        or floor(value.nanos) ~= value.nanos
        or value.nanos < 0
        or value.nanos > 4294967295 then
        return false
    end
    for key in pairs(value) do
        if key ~= "secs" and key ~= "nanos" then
            return false
        end
    end
    return true
end

local function optionalInteger(record, field, minimum, maximum)
    local value = record[field]
    if value == nil then
        return true
    end
    return isFiniteNumber(value)
        and floor(value) == value
        and (minimum == nil or value >= minimum)
        and (maximum == nil or value <= maximum)
end

-- Validate the known WindowLayout fields. Unknown fields are deliberately retained.
local function validPixelPair(value, integral)
    if not isExactlyPair(value)
        or not isFiniteNumber(value[1]) or not isFiniteNumber(value[2]) then
        return false
    end
    if integral and (floor(value[1]) ~= value[1] or floor(value[2]) ~= value[2]) then
        return false
    end
    return true
end

local function validLayout(layout)
    if not isObjectTable(layout) or not validOptionalPair(layout.pos_in_scrolling_layout) then
        return false
    end
    -- Geometry fields are known but not required by this spike. When a producer sends them,
    -- validate their types; importantly, these values are pixels, not IDs.
    if layout.tile_size ~= nil and not validPixelPair(layout.tile_size, false) then
        return false
    end
    if layout.window_size ~= nil and not validPixelPair(layout.window_size, true) then
        return false
    end
    if layout.tile_pos_in_workspace_view ~= nil
        and not validPixelPair(layout.tile_pos_in_workspace_view, false) then
        return false
    end
    if layout.window_offset_in_tile ~= nil
        and not validPixelPair(layout.window_offset_in_tile, false) then
        return false
    end
    return true
end

-- Return whether a value is a valid consumed Window record.
local function validWindow(window)
    if not isObjectTable(window) then
        return false
    end
    if not isSafeInteger(window.id)
        or type(window.is_focused) ~= "boolean"
        or type(window.is_floating) ~= "boolean"
        or not optionalSafeId(window, "workspace_id")
        or not optionalString(window, "title")
        or not optionalString(window, "app_id")
        or not optionalString(window, "native_id")
        or (window.order_x ~= nil and (not isFiniteNumber(window.order_x)
            or math.abs(window.order_x) > 1000000000))
        or (window.order_y ~= nil and (not isFiniteNumber(window.order_y)
            or math.abs(window.order_y) > 1000000000))
        or ((window.order_x == nil) ~= (window.order_y == nil))
        or not optionalBoolean(window, "is_urgent")
        or not optionalInteger(window, "pid", -2147483648, 2147483647)
        or not validTimestamp(window.focus_timestamp)
        or not validLayout(window.layout) then
        return false
    end
    return true
end

local function validWorkspace(workspace)
    if not isObjectTable(workspace) then
        return false
    end
    return isSafeInteger(workspace.id)
        and isSafeInteger(workspace.idx)
        and workspace.idx <= 255
        and optionalString(workspace, "name")
        and optionalString(workspace, "output")
        and type(workspace.is_active) == "boolean"
        and type(workspace.is_focused) == "boolean"
        and optionalBoolean(workspace, "is_urgent")
        and optionalSafeId(workspace, "active_window_id")
        and optionalString(workspace, "native_id")
        and optionalBoolean(workspace, "named")
end

local EVENT_NAMES = {
    WorkspacesChanged = true,
    WindowsChanged = true,
    WindowOpenedOrChanged = true,
    WindowClosed = true,
    WindowFocusChanged = true,
    WindowLayoutsChanged = true,
    WorkspaceActivated = true,
    WorkspaceActiveWindowChanged = true,
}

-- Event envelopes are externally tagged and must contain exactly one key. Unknown single-key
-- events are ignored; this also prevents unknown event payload numbers from affecting support.
local function eventKind(event)
    local count = 0
    local kind
    for key in pairs(event) do
        count = count + 1
        if type(key) == "string" and EVENT_NAMES[key] then
            kind = key
        end
    end
    if count == 1 and kind ~= nil then
        return kind
    end
    return nil
end

local function unsafeIdField(record, field)
    if type(record) ~= "table" then
        return false
    end
    local value = record[field]
    return type(value) == "number" and not isSafeInteger(value)
end

local function unsafeWindowIdFields(window)
    return unsafeIdField(window, "id") or unsafeIdField(window, "workspace_id")
end

local function unsafeWorkspaceIdFields(workspace)
    return unsafeIdField(workspace, "id") or unsafeIdField(workspace, "active_window_id")
end

-- Only recognized ID/reference fields participate here. Pixel geometry, positions, pids, and
-- timestamps are intentionally not scanned, because large numeric values there are not IDs.
local function knownEventHasUnsafeId(kind, payload)
    if kind == "WorkspacesChanged" then
        if type(payload) ~= "table" or type(payload.workspaces) ~= "table" then
            return false
        end
        for _, workspace in pairs(payload.workspaces) do
            if unsafeWorkspaceIdFields(workspace) then
                return true
            end
        end
    elseif kind == "WindowsChanged" then
        if type(payload) ~= "table" or type(payload.windows) ~= "table" then
            return false
        end
        for _, window in pairs(payload.windows) do
            if unsafeWindowIdFields(window) then
                return true
            end
        end
    elseif kind == "WindowOpenedOrChanged" then
        return type(payload) == "table" and unsafeWindowIdFields(payload.window)
    elseif kind == "WindowClosed" then
        return unsafeIdField(payload, "id")
    elseif kind == "WindowFocusChanged" then
        return unsafeIdField(payload, "id")
    elseif kind == "WindowLayoutsChanged" then
        if type(payload) ~= "table" or type(payload.changes) ~= "table" then
            return false
        end
        for _, change in pairs(payload.changes) do
            if type(change) == "table"
                and type(change[1]) == "number"
                and not isSafeInteger(change[1]) then
                return true
            end
        end
    elseif kind == "WorkspaceActivated" then
        return unsafeIdField(payload, "id")
    elseif kind == "WorkspaceActiveWindowChanged" then
        return unsafeIdField(payload, "workspace_id")
            or unsafeIdField(payload, "active_window_id")
    end
    return false
end

local function makeWindow(window)
    return copy(window)
end

local function makeWorkspace(workspace)
    return copy(workspace)
end

local function validDenseArray(value)
    if type(value) ~= "table" then
        return false
    end
    local count = 0
    local maximum = 0
    for key in pairs(value) do
        if type(key) ~= "number"
            or not isFiniteNumber(key)
            or floor(key) ~= key
            or key < 1
            or key > MAX_SAFE_INTEGER then
            return false
        end
        count = count + 1
        if key > maximum then
            maximum = key
        end
    end
    -- For positive integral keys, count == maximum is equivalent to a dense 1..N array.
    return count == maximum
end

local function validateWorkspaceReplacement(payload)
    if not validDenseArray(payload) then
        return false
    end
    local seen = {}
    for index, workspace in ipairs(payload) do
        if not validWorkspace(workspace) then
            return false
        end
        local key = Model.idString(workspace.id)
        if seen[key] then
            return false
        end
        seen[key] = true
        if payload[index] ~= workspace then
            return false
        end
    end
    return true
end

local function validateWindowReplacement(payload)
    if not validDenseArray(payload) then
        return false
    end
    local seen = {}
    local focused = 0
    for index, window in ipairs(payload) do
        if not validWindow(window) then
            return false
        end
        local key = Model.idString(window.id)
        if seen[key] then
            return false
        end
        seen[key] = true
        if window.is_focused then
            focused = focused + 1
            if focused > 1 then
                return false
            end
        end
        if payload[index] ~= window then
            return false
        end
    end
    for key in pairs(payload) do
        if type(key) ~= "number" or not isSafeInteger(key) or key < 1 or key > #payload then
            return false
        end
    end
    return true
end

local function validateChanges(payload)
    if not validDenseArray(payload) then
        return false
    end
    local seen = {}
    for index, change in ipairs(payload) do
        if type(change) ~= "table" or change[3] ~= nil then
            return false
        end
        -- Raw Niri serde represents every change as exactly [window_id, layout].
        if not isExactlyPair(change) then
            return false
        end
        local id = change[1]
        local layout = change[2]
        if not isSafeInteger(id) or not validLayout(layout) then
            return false
        end
        local key = Model.idString(id)
        if seen[key] then
            return false
        end
        seen[key] = true
        if payload[index] ~= change then
            return false
        end
    end
    for key in pairs(payload) do
        if type(key) ~= "number" or not isSafeInteger(key) or key < 1 or key > #payload then
            return false
        end
    end
    return true
end

local function rebuildIndexes(state)
    state.focusedWindowId = nil
    state.focusedWorkspaceId = nil
    state.activeByOutput = {}
    for key, window in pairs(state.windows) do
        if window.is_focused then
            state.focusedWindowId = key
        end
    end
    for key, workspace in pairs(state.workspaces) do
        if workspace.is_focused then
            state.focusedWorkspaceId = key
        end
        if workspace.is_active and type(workspace.output) == "string" then
            local active = state.activeByOutput[workspace.output]
            if active == nil then
                active = {}
                state.activeByOutput[workspace.output] = active
            end
            active[#active + 1] = key
        end
    end
end

local function newMap(state)
    local counters = ensureInstrumentation(state)
    counters.mapCopies += 1
    return {}
end

-- Published snapshots receive fresh map tables at the publication boundary. Reducer maps can
-- therefore be mutated in place after validation; records remain copy-on-write before fields change.
local function recordWithRevision(state, value, previous)
    local result = recordCopy(state, value)
    result.revision = (previous and previous.revision or 0) + 1
    return result
end

local function sameMap(left, right)
    for key, value in pairs(left) do
        if right[key] ~= value then
            return false
        end
    end
    for key in pairs(right) do
        if left[key] == nil then
            return false
        end
    end
    return true
end

local function positionOf(window)
    local layout = type(window) == "table" and window.layout or nil
    return type(layout) == "table" and layout.pos_in_scrolling_layout or nil
end

local function samePosition(left, right)
    local a, b = positionOf(left), positionOf(right)
    if a == nil or b == nil then return a == b end
    return a[1] == b[1] and a[2] == b[2]
end

local function structuralWorkspaceEqual(left, right)
    return left ~= nil and right ~= nil
        and left.id == right.id
        and left.idx == right.idx
        and left.output == right.output
        and left.is_active == right.is_active
end

local function structuralWindowEqual(left, right)
    return left ~= nil and right ~= nil
        and left.id == right.id
        and left.workspace_id == right.workspace_id
        and left.is_floating == right.is_floating
        and left.order_x == right.order_x and left.order_y == right.order_y
        and samePosition(left, right)
end

local function commit(state, patch)
    if not patch.changed then
        return false
    end
    if patch.workspaces ~= nil then
        state.workspaces = patch.workspaces
    end
    if patch.windows ~= nil then
        state.windows = patch.windows
    end
    if patch.status ~= nil then
        state.status = patch.status
    end
    -- Epoch identifies the service generation, never an individual reducer event.
    if patch.structureChanged then
        state.structureRevision = (state.structureRevision or 0) + 1
    end
    if patch.rebuildIndexes then
        rebuildIndexes(state)
    elseif patch.focusedWindowSet then
        state.focusedWindowId = patch.focusedWindowId
    elseif patch.focusedWindowChanged then
        state.focusedWindowId = patch.focusedWindowId
    end
    if patch.focusedWorkspaceSet then
        state.focusedWorkspaceId = patch.focusedWorkspaceId
    end
    return true
end

local function replacementMap(state, records, oldMap, structuralEqual)
    -- Keep IDs as decimal string keys. The host serializes state through JSON, where numeric
    -- sparse-map keys can be dropped or reshaped; string keys survive that boundary exactly.
    -- First validate/diff without allocating a candidate map. Only a changed replacement pays
    -- for one new map and copies records whose values actually changed.
    local seen = {}
    local changed = false
    local structureChanged = false
    for _, record in ipairs(records) do
        local key = Model.idString(record.id)
        seen[key] = true
        local previous = oldMap[key]
        if previous == nil then
            changed = true
            structureChanged = true
        elseif not recordEqual(previous, record) then
            changed = true
            if not structuralEqual(previous, record) then structureChanged = true end
        end
    end
    for key in pairs(oldMap) do
        if not seen[key] then
            changed = true
            structureChanged = true
            break
        end
    end
    if not changed then
        return oldMap, false, false
    end
    local result = newMap(state)
    for _, record in ipairs(records) do
        local key = Model.idString(record.id)
        local previous = oldMap[key]
        if previous ~= nil and recordEqual(previous, record) then
            result[key] = previous
        else
            result[key] = recordWithRevision(state, record, previous)
        end
    end
    return result, true, structureChanged
end

function Model.new(recovered)
    local state = {
        workspaces = {},
        windows = {},
        status = "loading",
        epoch = 1,
        structureRevision = 0,
        sequence = 0,
        instrumentation = { touched = 0, copies = 0, mapCopies = 0,
            touchedRecords = 0, copiedRecords = 0 },
    }
    if type(recovered) == "table" then
        if isFiniteNumber(recovered.epoch) and floor(recovered.epoch) == recovered.epoch
            and recovered.epoch >= 0 and recovered.epoch < MAX_SAFE_INTEGER then
            state.epoch = recovered.epoch + 1
        end
        -- A recovered snapshot is only an epoch seed. Records are deliberately not reused across
        -- generations: the new stream must repopulate fresh loading maps.
    end
    rebuildIndexes(state)
    return state
end

function Model.snapshot(state)
    return {
        workspaces = copy(state.workspaces),
        windows = copy(state.windows),
        status = state.status,
        compositor = state.compositor,
        epoch = state.epoch or 0,
        sequence = state.sequence or 0,
        structureRevision = state.structureRevision or 0,
    }
end

-- The service publication boundary serializes synchronously in the host. Publication is a
-- deliberate projection: reducer-only/diagnostic fields stay private, while every projected
-- record and nested position is fresh so the host boundary cannot retain an internal alias.
-- This allocates more record tables than the prior COW fresh-map path; it is a schema/ownership
-- boundary, not an assumed CPU optimization. Model.snapshot below remains the full deep-copy API.
-- A source-identity projection cache was measured live and reverted: at typical window counts its
-- lookup/freeze bookkeeping cost more than reprojection saved.
local function projectedWorkspace(record)
    return {
        id = record.id,
        native_id = record.native_id,
        named = record.named,
        idx = record.idx,
        name = record.name,
        output = record.output,
        is_active = record.is_active,
        is_focused = record.is_focused,
        active_window_id = record.active_window_id,
        revision = record.revision,
    }
end

local function projectedWindow(record)
    local layout = {}
    local sourceLayout = record.layout
    if type(sourceLayout) == "table" and sourceLayout.pos_in_scrolling_layout ~= nil then
        local position = sourceLayout.pos_in_scrolling_layout
        layout.pos_in_scrolling_layout = {position[1], position[2]}
    end
    return {
        id = record.id,
        native_id = record.native_id,
        workspace_id = record.workspace_id,
        is_focused = record.is_focused,
        is_floating = record.is_floating,
        order_x = record.order_x,
        order_y = record.order_y,
        title = record.title,
        app_id = record.app_id,
        revision = record.revision,
        layout = layout,
    }
end

function Model.publicationSnapshot(state)
    local workspaces = newMap(state)
    local windows = newMap(state)
    for key, record in pairs(state.workspaces) do workspaces[key] = projectedWorkspace(record) end
    for key, record in pairs(state.windows) do windows[key] = projectedWindow(record) end
    return {
        status = state.status,
        compositor = state.compositor,
        epoch = state.epoch or 0,
        sequence = state.sequence or 0,
        structureRevision = state.structureRevision or 0,
        workspaces = workspaces,
        windows = windows,
    }
end

function Model.instrumentation(state)
    local counters = ensureInstrumentation(state)
    return {
        touched = counters.touched,
        touches = counters.touched,
        copies = counters.copies,
        copyCount = counters.copies,
        mapCopies = counters.mapCopies,
        touchedRecords = counters.touchedRecords,
        recordsTouched = counters.touchedRecords,
        copiedRecords = counters.copiedRecords,
        recordsCopied = counters.copiedRecords,
    }
end

Model.operationCounts = Model.instrumentation

-- Status changes never advance the service-generation epoch. The adapter increments
-- publication sequence before publishing these transitions.
function Model.setStatus(state, status)
    if type(state) ~= "table"
        or (status ~= "loading" and status ~= "ready" and status ~= "unavailable" and status ~= "unsupported-id")
        or state.status == status then
        return false
    end
    state.status = status
    state.structureRevision = (state.structureRevision or 0) + 1
    return true
end

local function applyReplacement(state, event)
    if event.WorkspacesChanged ~= nil then
        local payload = event.WorkspacesChanged
        if not isObjectTable(payload) or not validateWorkspaceReplacement(payload.workspaces) then
            return false, "invalid"
        end
        local replacement, changed, structureChanged = replacementMap(state, payload.workspaces,
            state.workspaces, structuralWorkspaceEqual)
        if not changed and state.status == "ready" then
            return false, "valid"
        end
        touch(state, #payload.workspaces)
        return commit(state, {workspaces = replacement, status = "ready", changed = true,
            structureChanged = structureChanged or state.status ~= "ready", rebuildIndexes = changed}), "valid"
    end
    if event.WindowsChanged ~= nil then
        local payload = event.WindowsChanged
        if not isObjectTable(payload) or not validateWindowReplacement(payload.windows) then
            return false, "invalid"
        end
        local replacement, changed, structureChanged = replacementMap(state, payload.windows,
            state.windows, structuralWindowEqual)
        if not changed and state.status == "ready" then
            return false, "valid"
        end
        touch(state, #payload.windows)
        return commit(state, {windows = replacement, status = "ready", changed = true,
            structureChanged = structureChanged or state.status ~= "ready", rebuildIndexes = changed}), "valid"
    end
    return nil
end

local function applyIncremental(state, event)
    if event.WindowOpenedOrChanged ~= nil then
        local payload = event.WindowOpenedOrChanged
        local window = isObjectTable(payload) and payload.window or nil
        if not validWindow(window) then
            return false
        end
        local key = Model.idString(window.id)
        local previous = state.windows[key]
        local oldFocusedKey = state.focusedWindowId
        local oldFocused = oldFocusedKey and state.windows[oldFocusedKey] or nil
        local targetChanged = previous == nil or not recordEqual(previous, window)
        local focusChanged = window.is_focused and oldFocusedKey ~= key
        if not targetChanged and not focusChanged then
            return false
        end
        local structureChanged = previous == nil or not structuralWindowEqual(previous, window)
        local windows = state.windows
        if focusChanged and oldFocused ~= nil then
            touch(state)
            windows[oldFocusedKey] = recordWithRevision(state, oldFocused, oldFocused)
            windows[oldFocusedKey].is_focused = false
        end
        if targetChanged then
            touch(state)
            windows[key] = recordWithRevision(state, window, previous)
        end
        local nextFocusedKey = oldFocusedKey
        if window.is_focused then nextFocusedKey = key
        elseif oldFocusedKey == key then nextFocusedKey = nil end
        return commit(state, {windows = windows, changed = true, structureChanged = structureChanged,
            focusedWindowChanged = true, focusedWindowId = nextFocusedKey})
    end

    if event.WindowClosed ~= nil then
        local payload = event.WindowClosed
        if not isObjectTable(payload) or not isSafeInteger(payload.id) then
            return false
        end
        local key = Model.idString(payload.id)
        local previous = state.windows[key]
        if previous == nil then
            return false
        end
        touch(state)
        local windows = state.windows
        windows[key] = nil
        local nextFocusedKey = state.focusedWindowId
        if nextFocusedKey == key then nextFocusedKey = nil end
        return commit(state, {windows = windows, changed = true, structureChanged = true,
            focusedWindowChanged = true, focusedWindowId = nextFocusedKey})
    end

    if event.WindowFocusChanged ~= nil then
        local payload = event.WindowFocusChanged
        if not isObjectTable(payload) or (payload.id ~= nil and not isSafeInteger(payload.id)) then
            return false
        end
        local key = payload.id == nil and nil or Model.idString(payload.id)
        local oldKey = state.focusedWindowId
        local target = key and state.windows[key] or nil
        if oldKey == key or (oldKey == nil and target == nil) then
            return false
        end
        local windows = state.windows
        if oldKey ~= nil and state.windows[oldKey] ~= nil then
            touch(state)
            windows[oldKey] = recordWithRevision(state, state.windows[oldKey], state.windows[oldKey])
            windows[oldKey].is_focused = false
        end
        if target ~= nil and key ~= oldKey then
            touch(state)
            windows[key] = recordWithRevision(state, target, target)
            windows[key].is_focused = true
        end
        return commit(state, {windows = windows, changed = true, structureChanged = false,
            focusedWindowChanged = true, focusedWindowId = target and key or nil})
    end

    if event.WindowLayoutsChanged ~= nil then
        local payload = event.WindowLayoutsChanged
        if not isObjectTable(payload) or not validateChanges(payload.changes) then
            return false
        end
        local changed = {}
        for _, change in ipairs(payload.changes) do
            local key = Model.idString(change[1])
            local previous = state.windows[key]
            if previous ~= nil and not recordEqual(previous.layout, change[2]) then
                changed[#changed + 1] = {key = key, previous = previous, layout = change[2]}
            end
        end
        if #changed == 0 then
            return false
        end
        touch(state, #changed)
        local windows = state.windows
        for _, item in ipairs(changed) do
            local nextWindow = recordWithRevision(state, item.previous, item.previous)
            nextWindow.layout = copy(item.layout)
            windows[item.key] = nextWindow
        end
        return commit(state, {windows = windows, changed = true, structureChanged = true})
    end

    if event.WorkspaceActivated ~= nil then
        local payload = event.WorkspaceActivated
        if not isObjectTable(payload)
            or not isSafeInteger(payload.id)
            or type(payload.focused) ~= "boolean" then
            return false
        end
        local key = Model.idString(payload.id)
        local target = state.workspaces[key]
        if target == nil then
            return false
        end
        local output = target.output
        local changed = {}
        local changedKeys = {}
        local function mark(id, record)
            if not changedKeys[id] then
                changedKeys[id] = true
                changed[#changed + 1] = {key = id, record = record}
            end
        end
        local activeKeys = type(output) == "string" and state.activeByOutput[output] or nil
        if activeKeys ~= nil then
            for _, activeKey in ipairs(activeKeys) do
                if activeKey ~= key then mark(activeKey, state.workspaces[activeKey]) end
            end
        end
        if not target.is_active then
            mark(key, target)
        end
        if payload.focused then
            local oldFocusedKey = state.focusedWorkspaceId
            if oldFocusedKey ~= nil and oldFocusedKey ~= key then
                mark(oldFocusedKey, state.workspaces[oldFocusedKey])
            end
            if not target.is_focused then
                mark(key, target)
            end
        end
        if #changed == 0 then
            return false
        end
        touch(state, #changed)
        local workspaces = state.workspaces
        for _, item in ipairs(changed) do
            local nextWorkspace = recordWithRevision(state, item.record, item.record)
            if item.key == key then
                nextWorkspace.is_active = true
                if payload.focused then nextWorkspace.is_focused = true end
            else
                if nextWorkspace.output == output and nextWorkspace.is_active then
                    nextWorkspace.is_active = false
                end
                if payload.focused and nextWorkspace.is_focused then
                    nextWorkspace.is_focused = false
                end
            end
            workspaces[item.key] = nextWorkspace
        end
        return commit(state, {workspaces = workspaces, changed = true, structureChanged = true,
            rebuildIndexes = true})
    end

    if event.WorkspaceActiveWindowChanged ~= nil then
        local payload = event.WorkspaceActiveWindowChanged
        if not isObjectTable(payload)
            or not isSafeInteger(payload.workspace_id)
            or (payload.active_window_id ~= nil and not isSafeInteger(payload.active_window_id)) then
            return false
        end
        local key = Model.idString(payload.workspace_id)
        local previous = state.workspaces[key]
        if previous == nil or previous.active_window_id == payload.active_window_id then
            return false
        end
        touch(state)
        local workspaces = state.workspaces
        workspaces[key] = recordWithRevision(state, previous, previous)
        workspaces[key].active_window_id = payload.active_window_id
        return commit(state, {workspaces = workspaces, changed = true, structureChanged = false})
    end

    return nil
end

-- Returns whether state changed, plus the validation outcome for an evaluated replacement:
-- "valid" (including empty or unchanged), "invalid", or "unsafe". Other events and events
-- ignored after the model enters unsupported-id have no replacement outcome.
function Model.apply(state, event)
    if type(state) ~= "table" or type(event) ~= "table" then
        return false
    end
    if state.status == "unsupported-id" then
        return false
    end
    local kind = eventKind(event)
    if kind == nil then
        return false
    end
    -- An unsafe recognized ID/reference permanently disables the model. This check occurs before
    -- ordinary validation and before any state mutation, making the whole event atomic.
    if knownEventHasUnsafeId(kind, event[kind]) then
        state.status = "unsupported-id"
        state.structureRevision = (state.structureRevision or 0) + 1
        if kind == "WorkspacesChanged" or kind == "WindowsChanged" then
            return true, "unsafe"
        end
        return true
    end

    local replacement, outcome = applyReplacement(state, event)
    if replacement ~= nil then
        return replacement, outcome
    end
    local incremental = applyIncremental(state, event)
    if incremental ~= nil then
        return incremental
    end
    return false
end

local function workspaceSort(a, b)
    if a.idx ~= b.idx then
        return a.idx < b.idx
    end
    return a.id < b.id
end

local function windowSort(a, b)
    -- Floating windows are always in the trailing ID-sorted partition, even if a compositor
    -- happens to report a positional field for one. No geometry/pixel fallback is used.
    local ap = not a.is_floating and a.layout and a.layout.pos_in_scrolling_layout or nil
    local bp = not b.is_floating and b.layout and b.layout.pos_in_scrolling_layout or nil
    if ap ~= nil and bp ~= nil then
        if ap[1] ~= bp[1] then
            return ap[1] < bp[1]
        end
        if ap[2] ~= bp[2] then
            return ap[2] < bp[2]
        end
        return a.id < b.id
    elseif ap ~= nil then
        return true
    elseif bp ~= nil then
        return false
    end
    -- Umbriel's registry enumeration is focus-recency order, not layout order. Its tiled
    -- target coordinates reflect current slots even on hidden workspaces; scrolling offsets
    -- shift every slot equally, preserving their relative order.
    if a.native_id ~= nil and b.native_id ~= nil then
        if a.is_floating ~= b.is_floating then return not a.is_floating end
        if not a.is_floating then
            if a.order_x ~= nil and b.order_x ~= nil then
                if a.order_x ~= b.order_x then return a.order_x < b.order_x end
                if a.order_y ~= b.order_y then return a.order_y < b.order_y end
            elseif a.order_x ~= nil then return true
            elseif b.order_x ~= nil then return false end
        end
        return a.native_id < b.native_id
    end
    return a.id < b.id
end

function Model.groups(snapshot, output)
    -- An output is a concrete non-empty name; nil/empty output must not accidentally group
    -- workspaces whose output is absent.
    if type(snapshot) ~= "table" or type(snapshot.workspaces) ~= "table"
        or type(snapshot.windows) ~= "table" or type(output) ~= "string" or output == "" then
        return {}
    end
    local workspaces = {}
    for _, workspace in pairs(snapshot.workspaces) do
        if workspace.output == output and type(workspace.output) == "string" and workspace.output ~= "" then
            local result = copy(workspace)
            result.windows = {}
            workspaces[#workspaces + 1] = { source = workspace, result = result }
        end
    end
    table.sort(workspaces, function(a, b)
        return workspaceSort(a.source, b.source)
    end)

    local byWorkspace = {}
    for _, item in ipairs(workspaces) do
        byWorkspace[Model.idString(item.source.id)] = item
    end
    for _, window in pairs(snapshot.windows) do
        if window.workspace_id ~= nil then
            local item = byWorkspace[Model.idString(window.workspace_id)]
            if item ~= nil then
                item.result.windows[#item.result.windows + 1] = copy(window)
            end
        end
    end

    local result = {}
    for _, item in ipairs(workspaces) do
        table.sort(item.result.windows, windowSort)
        -- Empty inactive workspaces are omitted; active workspaces are retained even when empty.
        if #item.result.windows > 0 or item.source.is_active then
            result[#result + 1] = item.result
        end
    end
    return result
end

return Model
