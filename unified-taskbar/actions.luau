-- Lifecycle-safe compositor actions. This module never renders or reads a wall clock.
local Actions = {}

-- Commands retain the host's 5000ms action baseline. Handled errors expire after 3000ms of
-- logical update time supplied by the caller.
Actions.TIMEOUT_MS = 5000
Actions.ACTION_TIMEOUT_MS = Actions.TIMEOUT_MS
Actions.ERROR_TIMEOUT_MS = 3000
Actions.TICK_MS = 33
Actions.NIRI = "niri"

local HUGE = math.huge
local MAX_SAFE_INTEGER = 9007199254740991

local function finite(value)
    return type(value) == "number" and value == value and value ~= HUGE and value ~= -HUGE
end

local function safeInteger(value)
    return finite(value) and math.floor(value) == value
        and value >= 0 and value <= MAX_SAFE_INTEGER
end

local function safeNativeId(Model, value)
    if Model and type(Model.safeId) == "function" then
        local ok, result = pcall(Model.safeId, value)
        if ok and safeInteger(result) then return result end
        return nil
    end
    return safeInteger(value) and value or nil
end

local function idString(Model, value)
    if Model and type(Model.idString) == "function" then
        local ok, result = pcall(Model.idString, value)
        if ok and result ~= nil then return tostring(result) end
    end
    if safeInteger(value) then return string.format("%.0f", value) end
    return tostring(value)
end

local function canonicalId(Model, value)
    if type(value) == "number" then
        local safe = safeNativeId(Model, value)
        if safe == nil then return nil end
        return idString(Model, safe)
    end
    if type(value) == "string" and value ~= "" then return value end
    return nil
end

local function mapValue(map, Model, id)
    if type(map) ~= "table" then return nil end
    local key = canonicalId(Model, id)
    if key == nil then return nil end
    local found = map[key]
    if found ~= nil then return found end
    found = map[tostring(id)]
    if found ~= nil then return found end
    -- Accept array-shaped snapshots from a test/host boundary, but still verify each native ID.
    for _, item in pairs(map) do
        if type(item) == "table" and canonicalId(Model, item.id) == key then return item end
    end
    return nil
end

local function sameId(Model, left, right)
    local a = canonicalId(Model, left)
    local b = canonicalId(Model, right)
    return a ~= nil and b ~= nil and a == b
end

local function nonemptyString(value)
    return type(value) == "string" and value ~= ""
end

-- Niri interprets signed decimal references as indices, so numeric-looking names must not use
-- the workspace-name branch.
local function numericReference(value)
    return type(value) == "string" and value ~= ""
        and string.match(value, "^[%+%-]?%d+$") ~= nil
end

function Actions.isNumericWorkspaceName(value)
    return numericReference(value)
end

Actions.isNumericReference = Actions.isNumericWorkspaceName

local function positional(action, value)
    if type(value) == "number" then value = tostring(value) end
    if type(value) ~= "string" or value == "" then return nil end
    local command = {Actions.NIRI, "msg", "action", action}
    if string.sub(value, 1, 1) == "-" then command[#command + 1] = "--" end
    command[#command + 1] = value
    return command
end

function Actions.argv(action, value)
    return positional(action, value)
end

function Actions.focusWindowArgv(Model, id)
    local safe = safeNativeId(Model, id)
    if safe == nil then return nil end
    return {Actions.NIRI, "msg", "action", "focus-window", "--id", idString(Model, safe)}
end

function Actions.focusWorkspaceArgv(reference)
    return positional("focus-workspace", reference)
end

function Actions.focusMonitorArgv(output)
    return positional("focus-monitor", output)
end

local function resultSucceeded(result)
    if type(result) ~= "table" then return false end
    local code = result.exitCode
    if code == nil then code = result.exit_code end
    return code == 0 and result.timedOut ~= true and result.timed_out ~= true
end

local function readState(host)
    if type(host) ~= "table" or type(host.state) ~= "table"
        or type(host.state.get) ~= "function" then return nil end
    local ok, state = pcall(host.state.get, "taskbar")
    if not ok or type(state) ~= "table" then return nil end
    return state
end

local function stateEpoch(state)
    -- Only the canonical service snapshot field is accepted. No legacy aliases or fallback epoch.
    if type(state) ~= "table" or not safeInteger(state.epoch) then return nil end
    return state.epoch
end

local function stateIsSafe(state)
    return type(state) == "table" and state.status == "ready" and stateEpoch(state) ~= nil
        and (state.compositor == "niri" or state.compositor == "umbriel")
end

local function nativeWindow(value)
    return type(value) == "string" and #value == 32
        and string.match(value, "^[0-9a-fA-F]+$") ~= nil
end

local function umbrielWorkspaceRequest(state, workspace)
    local selector
    if workspace.named == true and nonemptyString(workspace.name) then
        selector = workspace.name
    elseif workspace.named == false and safeInteger(workspace.idx) and workspace.idx > 0
        and workspace.idx <= 255 then
        selector = workspace.idx
    else return nil end
    -- Evacuated workspaces can collide with a workspace already on this output.
    -- A scoped but ambiguous selector must not switch to a different target.
    for _, other in pairs(state.workspaces) do
        if type(other) == "table" and other.id ~= workspace.id and other.output == workspace.output
            and (if type(selector) == "string" then other.named == true and other.name == selector
                else other.idx == selector) then
            return nil
        end
    end
    return {action = "workspace-switch", workspace = selector, output = workspace.output}
end

local function workspaceOutputMatches(workspace, expectedOutput)
    return type(workspace) == "table" and nonemptyString(workspace.output)
        and nonemptyString(expectedOutput) and workspace.output == expectedOutput
end

function Actions.new(host, Model, options)
    options = options or {}
    -- Tree generation changes only at lifecycle reset/cancel. Action generation changes for every
    -- new action, cancelling an outstanding fallback without invalidating sibling tree callbacks.
    local treeGeneration = 0
    local actionGeneration = 0
    local logicalNow = 0
    local actionError = nil
    local errorUntil = nil
    local dirty = false
    local dirtyCallback = options.onDirty
    local self = {}

    local function markDirty()
        dirty = true
        if type(dirtyCallback) == "function" then pcall(dirtyCallback) end
    end

    local function logFailure(backend)
        if type(host) == "table" and type(host.log) == "function" then
            local name = if backend == "umbriel" then "Umbriel" else "Niri"
            pcall(host.log, "Unified Taskbar: " .. name .. " action failed")
        end
    end

    local function expire(now)
        if errorUntil ~= nil and finite(now) and now >= errorUntil then
            actionError = nil
            errorUntil = nil
            markDirty()
            return true
        end
        return false
    end

    local function clearError()
        if actionError ~= nil or errorUntil ~= nil then
            actionError = nil
            errorUntil = nil
            markDirty()
        end
    end

    local function callbackState(expectedEpoch, expectedOutput, expectedBackend)
        local state = readState(host)
        if not stateIsSafe(state) or not safeInteger(expectedEpoch)
            or (expectedBackend ~= nil and state.compositor ~= expectedBackend)
            or stateEpoch(state) ~= expectedEpoch or not nonemptyString(expectedOutput) then
            return nil
        end
        return state
    end

    local function beginAction(boundTreeGeneration, backend)
        if boundTreeGeneration ~= nil and boundTreeGeneration ~= treeGeneration then return nil end
        actionGeneration += 1
        clearError()
        return { action = actionGeneration, tree = treeGeneration, backend = backend }
    end

    local function tokenCurrent(token)
        return type(token) == "table" and token.action == actionGeneration
            and token.tree == treeGeneration
    end

    local function latchFailure(token, expectedEpoch, expectedOutput, validator)
        if not tokenCurrent(token) or actionError ~= nil then return false end
        -- Completion/launch failure may only become visible while its lifecycle and target remain
        -- current. This second read prevents a restart or membership change from latching stale UI.
        local state = callbackState(expectedEpoch, expectedOutput, token.backend)
        if state == nil or (validator ~= nil and not validator(state)) then return false end
        actionError = "Focus failed"
        errorUntil = logicalNow + Actions.ERROR_TIMEOUT_MS
        logFailure(token.backend)
        markDirty()
        return false
    end

    local function validateWorkspace(state, id, expectedOutput)
        local workspace = mapValue(state.workspaces, Model, id)
        if type(workspace) ~= "table" then return nil end
        local safeId = safeNativeId(Model, workspace.id)
        if safeId == nil or not sameId(Model, safeId, id)
            or not workspaceOutputMatches(workspace, expectedOutput)
            or not safeInteger(workspace.idx) or workspace.idx <= 0 then return nil end
        return workspace, safeId, workspace.output
    end

    local function validateWindow(state, id, expectedOutput)
        local window = mapValue(state.windows, Model, id)
        if type(window) ~= "table" then return nil end
        local safeId = safeNativeId(Model, window.id)
        if safeId == nil or not sameId(Model, safeId, id) then return nil end
        local workspace = window.workspace_id ~= nil
            and mapValue(state.workspaces, Model, window.workspace_id) or nil
        if type(workspace) ~= "table" or not workspaceOutputMatches(workspace, expectedOutput) then return nil end
        local safeWorkspaceId = safeNativeId(Model, workspace.id)
        if safeWorkspaceId == nil then return nil end
        return window, workspace, safeId, safeWorkspaceId
    end

    local function workspaceValidator(id, expectedOutput)
        return function(state)
            return validateWorkspace(state, id, expectedOutput) ~= nil
        end
    end

    local function windowValidator(id, expectedOutput)
        return function(state)
            return validateWindow(state, id, expectedOutput) ~= nil
        end
    end

    local function rememberedValidator(workspaceId, windowId, expectedOutput)
        return function(state)
            local _, workspaceIdNow = validateWorkspace(state, workspaceId, expectedOutput)
            local window, _, _, windowWorkspaceId = validateWindow(state, windowId, expectedOutput)
            return window ~= nil and workspaceIdNow ~= nil
                and windowWorkspaceId ~= nil and sameId(Model, windowWorkspaceId, workspaceIdNow)
        end
    end

    -- Both transports re-read canonical state and validate the target before launch and completion.
    local function dispatch(request, token, expectedEpoch, expectedOutput, validator, onCompletion, expectedBackend)
        local before = callbackState(expectedEpoch, expectedOutput, expectedBackend)
        if before == nil or (validator ~= nil and not validator(before)) then return false end
        local typed = expectedBackend == "umbriel"
        local launch
        if type(host) == "table" then
            if typed then
                if type(host.umbriel) == "table" then launch = host.umbriel.action end
            else
                launch = host.runAsync
            end
        end
        if type(request) ~= "table" or not tokenCurrent(token) or type(launch) ~= "function" then
            latchFailure(token, expectedEpoch, expectedOutput, validator)
            return false
        end
        local settled = false
        local function completion(result)
            if settled then return end
            settled = true
            if not tokenCurrent(token) then return end
            local state = callbackState(expectedEpoch, expectedOutput, expectedBackend)
            if state == nil or (validator ~= nil and not validator(state)) then return end
            onCompletion(state, result)
        end
        local ok, accepted
        if typed then
            -- Ignore the host's error detail; only a literal true indicates success.
            ok, accepted = pcall(launch, request, function(success)
                completion({exitCode = if success == true then 0 else 1})
            end)
        else
            ok, accepted = pcall(launch, request, completion, Actions.TIMEOUT_MS)
        end
        if not ok or accepted ~= true then
            if not settled then completion({exitCode = 1}) end
            return false
        end
        return true
    end

    local function focusWindowInternal(id, expectedOutput, expectedEpoch, boundTreeGeneration, expectedBackend)
        local state = callbackState(expectedEpoch, expectedOutput, expectedBackend)
        if state == nil then return false end
        local window, _, safeId = validateWindow(state, id, expectedOutput)
        if safeId == nil then return false end
        local backend = state.compositor
        local token = beginAction(boundTreeGeneration, backend)
        if token == nil then return false end
        local native = window.native_id
        local validator = function(latest)
            local current = validateWindow(latest, id, expectedOutput)
            return latest.compositor == backend and current ~= nil
                and (backend ~= "umbriel" or current.native_id == native)
        end
        local request
        if backend == "umbriel" then
            if nativeWindow(native) then request = {action = "window-focus", window = native} end
        else
            request = Actions.focusWindowArgv(Model, safeId)
        end
        if request == nil then return latchFailure(token, expectedEpoch, expectedOutput, validator) end
        return dispatch(request, token, expectedEpoch, expectedOutput, validator, function(_, result)
            if not resultSucceeded(result) then latchFailure(token, expectedEpoch, expectedOutput, validator) end
        end, backend)
    end

    function self.reset(epoch)
        treeGeneration += 1
        actionGeneration += 1
        logicalNow = 0
        clearError()
        dirty = true
        -- The next callback must carry the new canonical service epoch.
        return safeInteger(epoch) and epoch or nil
    end

    self.resetEpoch = self.reset
    self.beginEpoch = self.reset

    function self.cancel()
        treeGeneration += 1
        actionGeneration += 1
        return treeGeneration
    end

    self.cancelPending = self.cancel

    function self.generation()
        return treeGeneration
    end

    function self.epoch()
        return stateEpoch(readState(host))
    end

    function self.markDirty()
        markDirty()
    end

    function self.setDirtyCallback(callback)
        dirtyCallback = callback
    end

    function self.isDirty()
        return dirty
    end

    function self.consumeDirty()
        local value = dirty
        dirty = false
        return value
    end

    function self.error(now)
        if finite(now) then logicalNow = now end
        expire(logicalNow)
        return actionError
    end

    self.actionError = self.error
    self.getError = self.error

    function self.clearError()
        clearError()
    end

    function self.update(now)
        if finite(now) then
            logicalNow = now
        else
            logicalNow += Actions.TICK_MS
        end
        expire(logicalNow)
        return actionError
    end

    self.tick = self.update

    function self.focusWindow(id, expectedOutput, expectedEpoch)
        if type(id) == "table" then
            local descriptor = id
            id = descriptor.id or descriptor.windowId or descriptor.window_id
            expectedOutput = descriptor.output or descriptor.expectedOutput or descriptor.expected_output
            expectedEpoch = descriptor.epoch
        end
        return focusWindowInternal(id, expectedOutput, expectedEpoch, nil)
    end

    function self.bindWindow(id, expectedOutput, expectedEpoch)
        local boundBackend = (readState(host) or {}).compositor
        local boundTreeGeneration = treeGeneration
        return function()
            if boundTreeGeneration ~= treeGeneration then return false end
            return focusWindowInternal(id, expectedOutput, expectedEpoch, boundTreeGeneration, boundBackend)
        end
    end

    self.windowCallback = self.bindWindow
    self.makeWindowCallback = self.bindWindow
    self.windowAction = self.bindWindow
    self.focusWindowCallback = self.bindWindow

    local function activateWorkspaceInternal(id, expectedOutput, expectedEpoch, boundTreeGeneration, expectedBackend)
        local state = callbackState(expectedEpoch, expectedOutput, expectedBackend)
        if state == nil then return false end
        local workspace, safeWorkspaceId, output = validateWorkspace(state, id, expectedOutput)
        if workspace == nil then return false end
        local token = beginAction(boundTreeGeneration, state.compositor)
        if token == nil then return false end
        local backend = state.compositor
        local validator = function(latest)
            return latest.compositor == backend
                and workspaceValidator(id, expectedOutput)(latest)
        end
        if state.compositor == "umbriel" then
            if not nonemptyString(workspace.native_id) then return false end
            local native, idx, name, named = workspace.native_id, workspace.idx,
                workspace.name, workspace.named
            local guarded = function(latest)
                local current = validateWorkspace(latest, id, expectedOutput)
                return latest.compositor == "umbriel" and current ~= nil
                    and current.native_id == native and current.idx == idx
                    and current.name == name and current.named == named
            end
            local request = umbrielWorkspaceRequest(state, workspace)
            if request == nil then return latchFailure(token, expectedEpoch, expectedOutput, guarded) end
            return dispatch(request, token, expectedEpoch, expectedOutput, guarded, function(_, result)
                if not resultSucceeded(result) then
                    latchFailure(token, expectedEpoch, expectedOutput, guarded)
                end
            end, "umbriel")
        end

        -- A remembered window is valid only if it is still present and still belongs to this
        -- workspace. Otherwise resolve by name or enter the output/index fallback.
        local remembered = workspace.active_window_id
        if remembered ~= nil then
            local window, _, safeWindow, windowWorkspaceId = validateWindow(state, remembered, expectedOutput)
            if window ~= nil and windowWorkspaceId ~= nil and sameId(Model, windowWorkspaceId, safeWorkspaceId) then
                local argv = Actions.focusWindowArgv(Model, safeWindow)
                return dispatch(argv, token, expectedEpoch, expectedOutput,
                    rememberedValidator(id, remembered, expectedOutput), function(_, result)
                        if not resultSucceeded(result) then
                            latchFailure(token, expectedEpoch, expectedOutput,
                                rememberedValidator(id, remembered, expectedOutput))
                        end
                    end, backend)
            end
        end

        local name = workspace.name
        if nonemptyString(name) and not numericReference(name) then
            local argv = Actions.focusWorkspaceArgv(name)
            return dispatch(argv, token, expectedEpoch, expectedOutput, validator, function(_, result)
                if not resultSucceeded(result) then latchFailure(token, expectedEpoch, expectedOutput, validator) end
            end, backend)
        end

        if not nonemptyString(output) then return false end
        local monitorArgv = Actions.focusMonitorArgv(output)
        if monitorArgv == nil then return false end
        return dispatch(monitorArgv, token, expectedEpoch, expectedOutput, validator, function(latest, result)
            if not resultSucceeded(result) then
                latchFailure(token, expectedEpoch, expectedOutput, validator)
                return
            end
            -- `latest` is a fresh post-monitor snapshot; use its current index, not a captured one.
            local currentWorkspace, _, currentOutput = validateWorkspace(latest, id, expectedOutput)
            if currentWorkspace == nil or currentOutput ~= output then return end
            local workspaceArgv = Actions.focusWorkspaceArgv(currentWorkspace.idx)
            if workspaceArgv == nil then return end
            dispatch(workspaceArgv, token, expectedEpoch, expectedOutput, validator, function(_, secondResult)
                if not resultSucceeded(secondResult) then
                    latchFailure(token, expectedEpoch, expectedOutput, validator)
                end
            end, backend)
        end, backend)
    end

    function self.focusWorkspace(id, expectedOutput, expectedEpoch)
        if type(id) == "table" then
            local descriptor = id
            id = descriptor.id or descriptor.workspaceId or descriptor.workspace_id
            expectedOutput = descriptor.output or descriptor.expectedOutput or descriptor.expected_output
            expectedEpoch = descriptor.epoch
        end
        return activateWorkspaceInternal(id, expectedOutput, expectedEpoch, nil)
    end

    self.activateWorkspace = self.focusWorkspace
    self.workspaceAction = self.focusWorkspace

    function self.bindWorkspace(id, expectedOutput, expectedEpoch)
        local boundBackend = (readState(host) or {}).compositor
        local boundTreeGeneration = treeGeneration
        return function()
            if boundTreeGeneration ~= treeGeneration then return false end
            return activateWorkspaceInternal(id, expectedOutput, expectedEpoch, boundTreeGeneration, boundBackend)
        end
    end

    self.workspaceCallback = self.bindWorkspace
    self.makeWorkspaceCallback = self.bindWorkspace
    self.focusWorkspaceCallback = self.bindWorkspace

    -- Page callbacks use the same explicit epoch/output and tree-generation guard as action rows.
    function self.bindPage(expectedEpoch, expectedOutput, callback)
        local boundTreeGeneration = treeGeneration
        local boundBackend = nil
        return function(...)
            if boundTreeGeneration ~= treeGeneration or type(callback) ~= "function" then return false end
            local state = callbackState(expectedEpoch, expectedOutput, boundBackend)
            if state == nil then return false end
            if boundBackend == nil then boundBackend = state.compositor end
            return callback(...)
        end
    end

    self.pageCallback = self.bindPage
    self.makePageCallback = self.bindPage
    self.guardCallback = self.bindPage

    function self.canAct(expectedEpoch, expectedOutput)
        return callbackState(expectedEpoch, expectedOutput) ~= nil
    end

    return self
end

return Actions
