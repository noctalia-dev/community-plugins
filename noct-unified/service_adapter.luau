local Adapter = {}
local UPDATE_INTERVAL = 33
local BOOTSTRAP_TICKS = math.ceil(5000 / UPDATE_INTERVAL)

local NIRI_FAMILY = {
    WorkspacesChanged = "workspaces", WorkspaceActivated = "workspaces",
    WorkspaceActiveWindowChanged = "workspaces",
    WindowsChanged = "windows", WindowOpenedOrChanged = "windows", WindowClosed = "windows",
    WindowFocusChanged = "windows", WindowLayoutsChanged = "windows",
}
local NIRI_REPLACEMENT = {WorkspacesChanged = true, WindowsChanged = true}

function Adapter.selectBackend(host)
    local compositor = host.compositor
    if type(compositor) ~= "table" or type(compositor.name) ~= "function" then return nil end
    local ok, name = pcall(compositor.name)
    if not ok or (name ~= "niri" and name ~= "umbriel") then return nil end
    if type(host.getenv) == "function" then
        local read, expected = pcall(host.getenv, "NOCT_UNIFIED_COMPOSITOR")
        if not read or (expected ~= nil and expected ~= "" and expected ~= name) then return nil end
    end
    return name
end

-- The subscription survives data epochs. Only runtime teardown retires its callback.
function Adapter.new(host, Model, Guard, Phase, Umbriel)
    local phases = Phase and Phase.new(host) or nil
    local state, backend, umbriel, families
    local lifetime, handle, unsubscribe
    local ticks, dirty, ready, unavailable, warned, invalidWarned
    local self = {}

    local function status()
        if state.status == "unsupported-id" then return "unsupported-id" end
        if ready then return "ready" end
        return if unavailable then "unavailable" else "loading"
    end

    local function publish()
        state.sequence += 1
        dirty = false
        local visibleStatus = status()
        if phases then phases.count("publications"); phases.mark("service_snapshot") end
        local snapshot
        if visibleStatus == "ready" then
            snapshot = Model.publicationSnapshot(state)
        else
            snapshot = {workspaces = {}, windows = {}, compositor = backend,
                epoch = state.epoch, sequence = state.sequence, structureRevision = state.structureRevision}
        end
        snapshot.status = visibleStatus
        if phases then phases.stop(); phases.mark("service_publish") end
        host.state.set("taskbar", snapshot)
        if phases then phases.stop() end
    end

    local function recoverySeed()
        local ok, value = pcall(host.state.get, "taskbar")
        if ok and type(value) == "table" then return value end
        return state
    end

    local function newEpoch(seed)
        state = Model.new(seed)
        state.compositor = backend
        umbriel = if backend == "umbriel" then Umbriel.new(Model) else nil
        families = {}
        ready, dirty = false, false
    end

    local function warn()
        if warned then return end
        warned = true
        host.log("Unified Taskbar: compositor subscription unavailable")
    end

    local function invalid()
        if invalidWarned then return end
        invalidWarned = true
        host.log("Unified Taskbar: invalid decoded compositor event")
    end

    local function becameReady()
        ready, unavailable, warned, invalidWarned, ticks = true, false, false, false, 0
        dirty = true
    end

    local function applyUmbriel(event, data)
        if phases then phases.count("decoded_events"); phases.mark("stream_validate") end
        local valid = Guard.check(data) and umbriel.accept(event, data)
        if phases then phases.stop() end
        if not valid then invalid(); return end
        if not umbriel.hasBoth() then return end
        if phases then phases.mark("stream_reducer") end
        local workspaces, windows = umbriel.records()
        local wsChanged = Model.apply(state, {WorkspacesChanged = {workspaces = workspaces}})
        local winChanged = Model.apply(state, {WindowsChanged = {windows = windows}})
        if phases then phases.count("reducer_applications", 2); phases.stop() end
        if state.status == "unsupported-id" then
            publish()
        elseif not ready then
            becameReady()
        elseif wsChanged or winChanged then
            dirty = true
        end
    end

    local function applyNiri(event, data, family)
        local replacement = NIRI_REPLACEMENT[event]
        if not replacement and not families[family] then return end
        if phases then phases.count("decoded_events"); phases.mark("stream_validate") end
        local valid = Guard.check(data) and type(data) == "table"
        if phases then phases.stop() end
        if not valid then invalid(); return end
        if phases then phases.mark("stream_reducer") end
        local changed, outcome = Model.apply(state, {[event] = data})
        if phases then phases.count("reducer_applications"); phases.stop() end
        if state.status == "unsupported-id" then
            publish()
            return
        end
        if replacement then
            if outcome ~= "valid" then invalid(); return end
            families[family] = true
        end
        if not ready and families.workspaces and families.windows then
            becameReady()
        elseif ready and changed then
            dirty = true
        end
    end

    local function message(event, data)
        if event == "reset" or event == "error" then
            if ready then invalidWarned = false end
            if event == "error" then unavailable = true end
            newEpoch(state)
            publish()
            if event == "error" then warn() end
            return
        end
        if state.status == "unsupported-id" or type(event) ~= "string" then return end
        if backend == "umbriel" then
            if event == "workspaces" or event == "windows" then applyUmbriel(event, data) end
        else
            local family = NIRI_FAMILY[event]
            if family ~= nil then applyNiri(event, data, family) end
        end
    end

    function self.onExit()
        if lifetime == nil then return end
        local oldHandle, close = handle, unsubscribe
        lifetime, handle, unsubscribe = nil, nil, nil
        dirty = false
        if oldHandle ~= nil then pcall(close, oldHandle) end
        -- A still-mounted widget must stop using this runtime's published targets.
        unavailable = true
        newEpoch(state)
        publish()
    end

    function self.init()
        self.onExit()
        backend = Adapter.selectBackend(host)
        local compositor = host.compositor
        newEpoch(recoverySeed())
        lifetime = {}
        local token = lifetime
        ticks, unavailable, warned, invalidWarned = 0, false, false, false
        host.setUpdateInterval(UPDATE_INTERVAL)
        if backend == nil or type(compositor.subscribe) ~= "function"
            or type(compositor.unsubscribe) ~= "function" then
            unavailable = true
            warn()
            publish()
            return
        end
        publish()
        local close = compositor.unsubscribe
        local ok, id = pcall(compositor.subscribe, {events = {"workspaces", "windows"}}, function(event, data)
            if lifetime == token and handle ~= nil then message(event, data) end
        end)
        if not ok or type(id) ~= "number" then
            unavailable = true
            warn()
            publish()
            return
        end
        handle, unsubscribe = id, close
    end

    function self.update()
        if handle == nil then return end
        if not ready and not unavailable and state.status ~= "unsupported-id" then
            -- The host schedules 33 ms updates; this is a nominal budget, not wall time.
            ticks += 1
            if ticks >= BOOTSTRAP_TICKS then
                unavailable = true
                warn()
                publish()
            end
        end
        if dirty then publish() end
    end

    function self.onConfigChanged(_) end
    function self.state() return state end
    function self.snapshot()
        if status() ~= "ready" then
            return {workspaces = {}, windows = {}, compositor = backend, status = status(),
                epoch = state.epoch, sequence = state.sequence, structureRevision = state.structureRevision}
        end
        local snapshot = Model.snapshot(state)
        snapshot.status = status()
        return snapshot
    end
    return self
end

return Adapter
