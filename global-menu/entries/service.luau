--!nonstrict
-- service.luau - companion daemon lifecycle + bridge for amancode22/global-menu
--
-- Spawns the Python daemon (which owns all D-Bus and Wayland work) with
-- noctalia.runStream and consumes its JSON lines. Menu trees are published
-- on the plugin state channel for the bar widget and the popup panel.
-- Commands reach the daemon over a loopback HTTP server whose ephemeral
-- port and a private per-session token arrive in the hello line; every
-- request carries the token in an X-GlobalMenu-Token header.

local dataDir = noctalia.pluginDataDir()
local pluginDir = noctalia.pluginDir()
local PANEL_ID = "amancode22/global-menu:menu"

local streamId = 0
local requestedDebug = nil
local lastPingMs = 0
local lastSpawnMs = 0
local pendingChunks = nil      -- { id, part, chunks, body }
local features = {}
local port = nil
local token = nil
local daemonPid, daemonStarted
local killed = false
local activeDiscovery = nil
local dismissedThrough = -1

local function log(msg)
    noctalia.log("[global-menu] " .. msg)
end

local function markDismissed(gen)
    dismissedThrough = math.max(dismissedThrough, gen)
end

local shieldOutput = nil
local hidePending = false

local function setShieldVisible(visible, output)
    if not visible then
        if shieldOutput == nil and not hidePending then return true end
        local ok, result = pcall(noctalia.layer.hide, "shield")
        hidePending = not ok or result == false
        if hidePending then
            log("shield hide failed, retrying")
            noctalia.setUpdateInterval(1000)
            return false
        end
        shieldOutput = nil
        noctalia.setUpdateInterval(6000)
        return true
    end
    if hidePending then return false end
    if shieldOutput == output then return true end
    if shieldOutput and not setShieldVisible(false) then return false end
    if output == "" or not noctalia.layer then return false end
    local ok, outputs = pcall(noctalia.outputs)
    if not ok or type(outputs) ~= "table" then return false end
    for _, out in ipairs(outputs) do
        if out.name == output and out.width >= 160 and out.height >= 180 then
            local configured, result = pcall(noctalia.layer.configure, "shield", {
                output = output, layer = "overlay", keyboard = "none",
            })
            if not configured or result == false then return false end
            shieldOutput = output
            local shown, value = pcall(noctalia.layer.show, "shield")
            return shown and value ~= false
        end
    end
    return false
end

local function clearDiscovery(reason)
    if activeDiscovery == nil then
        setShieldVisible(false)
        noctalia.state.set("discovery", nil)
        return
    end
    local gen = activeDiscovery.generation
    markDismissed(gen)
    activeDiscovery = nil
    setShieldVisible(false)
    noctalia.state.set("discovery", nil)
    if reason ~= nil and reason ~= "" then
        log("discovery shield cleared (" .. tostring(reason) .. ", gen " .. tostring(gen) .. ")")
    end
end

-- a daemon that exits before its hello (a missing python module, a
-- missing python3) only leaves text on stderr, which the stream now
-- carries (2>&1). Count such starts and give up after a few, saying why.
local MAX_FAILED_STARTS = 3
local failedStarts = 0
local lastErrorLine = nil
local gaveUp = false

-- ---------------------------------------------------------------- helpers

local function shq(path)
    return "'" .. tostring(path):gsub("'", "'\\''") .. "'"
end

-- publish a plain-data snapshot for the other entries
local function publish(menu)
    menu.epoch = streamId
    local compat = noctalia.state.get("compatibility")
    if type(compat) == "table" and
            (compat.epoch ~= streamId or compat.menuId ~= menu.id or compat.appId ~= menu.app) then
        noctalia.state.set("compatibility", nil)
    end
    noctalia.state.set("menu", menu)
    noctalia.state.set("hudContext", {
        epoch = streamId, id = menu.id, windowId = menu.windowId,
        app = menu.app, appName = menu.appName, source = menu.source,
    })
end

local function focusIdentity(menu)
    if type(menu) ~= "table" then return nil end
    if menu.windowId ~= nil then
        return "window:" .. tostring(menu.windowId)
    end
    local app = tostring(menu.app or "")
    local title = tostring(menu.title or "")
    if app == "" and title == "" then return nil end
    return app .. "\0" .. title
end

local function hasVisibleBarContent(menu)
    if tostring(menu.appName or "") ~= "" or
            tostring(menu.app or "") ~= "" or
            tostring(menu.title or "") ~= "" then
        return true
    end
    for _, node in ipairs(menu.tree or {}) do
        if type(node) == "table" and node.separator ~= true and
                node.label ~= nil and node.label ~= "" then
            return true
        end
    end
    return false
end

local previousMenu = noctalia.state.get("menu")
local lastFocusIdentity = focusIdentity(previousMenu)
local hasPreviousMenu = type(previousMenu) == "table"

-- There is one service runtime, unlike the bar widget which has an instance on
-- every monitor. Close here so a focus change cannot toggle the same panel
-- once per output and accidentally reopen it on a different monitor.
local postCommand
local function closePanelForMenu(menu)
    local nextIdentity = focusIdentity(menu)
    local focusChanged = hasPreviousMenu and
            nextIdentity ~= lastFocusIdentity
    hasPreviousMenu = true
    lastFocusIdentity = nextIdentity
    if activeDiscovery ~= nil then
        local windowMismatch = activeDiscovery.windowId ~= nil and
                menu.windowId ~= nil and menu.windowId ~= activeDiscovery.windowId
        local appMismatch = activeDiscovery.app ~= nil and
                activeDiscovery.app ~= "" and menu.app ~= activeDiscovery.app
        if focusChanged or windowMismatch or appMismatch or not hasVisibleBarContent(menu) then
            postCommand(noctalia.json.encode({cmd="cancelDiscovery", generation=activeDiscovery.generation}), {label="cancelDiscovery", retries=1})
            clearDiscovery("focus_changed")
        end
    end
    if (focusChanged or not hasVisibleBarContent(menu)) and
            noctalia.state.get("panelOpen") == true then
        noctalia.log("[global-menu] closing popup after focused window/menu changed")
        noctalia.togglePanel(PANEL_ID)
    end
end

-- Retire all data from the old stream before accepting another hello.
local function retireMenu()
    port, token = nil, nil
    features = {}
    pendingChunks = nil
    noctalia.state.set("port", nil)
    noctalia.state.set("token", nil)
    noctalia.state.set("features", {})
    noctalia.state.set("nativeExporters", nil)
    noctalia.state.set("compatibility", nil)
    noctalia.state.set("window", nil)
    noctalia.state.set("desktop", false)
    noctalia.state.set("desktopState", "unknown")
    local empty = {app="", title="", source="none", tree={}}
    closePanelForMenu(empty)
    publish(empty)
    noctalia.state.set("hudContext", nil)
end

-- send a command to the daemon (authenticated with the hello token)
postCommand = function(body, opts)
    if port == nil then return end
    local reqStream = streamId
    local reqPort = port
    local retries = type(opts) == "table" and tonumber(opts.retries) or 0
    local label = type(opts) == "table" and opts.label or nil
    local function attempt(remaining)
        if port == nil or port ~= reqPort or streamId ~= reqStream then return end
        local function handleFailure(reason)
            if port == nil or port ~= reqPort or streamId ~= reqStream then return end
            if remaining > 0 then
                attempt(remaining - 1)
            elseif label then
                log(("command %s failed (%s)"):format(tostring(label), tostring(reason)))
            end
        end
        local accepted = noctalia.http({
            url = "http://127.0.0.1:" .. tostring(reqPort) .. "/cmd",
            method = "POST",
            headers = {
                "Content-Type: application/json",
                "X-GlobalMenu-Token: " .. tostring(token or ""),
            },
            body = body,
        }, function(response)
            if type(response) == "table" and response.ok == true then return end
            local status = type(response) == "table" and (response.status or response.error) or "no_response"
            handleFailure("status=" .. tostring(status))
        end)
        if accepted == false then
            handleFailure("rejected")
        end
    end
    attempt(retries)
end

local function onLine(line)
    if line == nil or line == "" then return end
    local ok, msg = pcall(function() return noctalia.json.decode(line) end)
    if not ok or type(msg) ~= "table" then
        -- A malformed line may contain menu content or a traceback.
        lastErrorLine = "Invalid daemon output"
        return
    end

    local kind = msg.type
    if kind == "hello" then
        lastErrorLine = nil
        daemonPid, daemonStarted = msg.pid, msg.started
        port = tonumber(msg.port)
        token = tostring(msg.token or "")
        features = msg.features or {}
        lastPingMs = noctalia.nowMs()
        noctalia.state.set("port", port)
        noctalia.state.set("token", token)
        noctalia.state.set("features", features)
        log(("daemon up (port %s, toplevels=%s, fullscreen=%s, wtype=%s, registrar=%s, shortcuts=%d)")
            :format(tostring(port),
                    tostring(features.toplevels == true),
                    tostring(features.fullscreen == true),
                    tostring(features.wtype == true),
                    tostring(features.registrar == true),
                    tonumber(features.shortcuts or 0)))
        -- Replay a request made before hello or during a restart.
        if requestedDebug == nil then requestedDebug = msg.debug == true end
        noctalia.state.set("menuDebug", requestedDebug)
        if requestedDebug ~= (msg.debug == true) then
            postCommand(noctalia.json.encode({cmd="debug", enabled=requestedDebug}))
        end
        -- push the plugin settings so the daemon gates match the UI
        postCommand(noctalia.json.encode({
            cmd = "config",
            shortcutMenus = noctalia.getConfig("shortcut_menus") == true,
            fallbackMenus = noctalia.getConfig("fallback_menus") == true,
            accessibleMenus = noctalia.getConfig("accessible_menus") == true,
        }))
    elseif kind == "capabilities" then
        features = msg.features or {}
        noctalia.state.set("features", features)
    elseif kind == "exporters" then
        local current = noctalia.state.get("nativeExporters")
        local scan = tonumber(msg.scan)
        if scan and (type(current) ~= "table" or scan >= (tonumber(current.scan) or -1)) then
            noctalia.state.set("nativeExporters", {
                epoch = streamId, scan = scan, done = msg.done == true,
                candidates = msg.candidates or {},
            })
        end
    elseif kind == "exporter-selection" then
        if msg.ok ~= true then
            noctalia.notifyError("Global Menu", "The selected native exporter is no longer available.")
        end
    elseif kind == "compatibility" then
        local menu = noctalia.state.get("menu")
        if type(msg.data) == "table" and type(menu) == "table" and
                menu.epoch == streamId and msg.data.menuId == menu.id and
                msg.data.appId == menu.app then
            msg.data.epoch = streamId
            noctalia.state.set("compatibility", msg.data)
        end
    elseif kind == "compatibility-result" then
        if msg.ok ~= true then
            local err = tostring(msg.error or "failed")
            if err == "user_modified" then
                noctalia.notifyError("Global Menu", "Compatibility override was modified by you; original preserved.")
            elseif err == "stale_request" then
                noctalia.notifyError("Global Menu", "The application or menu changed. Retry compatibility check.")
            elseif err == "setup_busy" then
                noctalia.notifyError("Global Menu", "Another compatibility setup is in progress. Retry after it completes.")
            elseif err == "recovery_required" or err == "legacy_backup_unrecoverable" then
                noctalia.notifyError("Global Menu", "Compatibility recovery is required. Existing configuration and recovery records were preserved.")
            elseif err == "flatpak_atspi_unavailable" then
                noctalia.notifyError("Global Menu", "Flatpak AT-SPI access is unavailable; no permission was changed.")
            else
                noctalia.notifyError("Global Menu", "Compatibility setup failed.")
            end
        elseif msg.restartRequired == true then
            noctalia.notify("Global Menu", "Compatibility configuration saved. Restart the application and verify its menu.")
        elseif msg.scope == "all_applications" then
            -- at-spi2-core >= 2.54 also saves this in GNOME desktop settings
            noctalia.notify("Global Menu", "Accessibility was enabled for every application. " ..
                "It may stay enabled in your desktop settings until you turn it off.")
        elseif msg.status == "restored" then
            noctalia.notify("Global Menu", "Original application configuration restored.")
        end
    elseif kind == "menu" then
        lastPingMs = noctalia.nowMs()
        if msg.body ~= nil then
            -- chunked tree: reassemble before publishing
            if msg.chunk == 0 or pendingChunks == nil or
                    pendingChunks.id ~= msg.id then
                pendingChunks = { id = msg.id, chunks = msg.chunks or 1,
                                  body = {}, part = 0 }
            end
            table.insert(pendingChunks.body, msg.body)
            pendingChunks.part = pendingChunks.part + 1
            if pendingChunks.part >= pendingChunks.chunks then
                local menu = {
                    app = msg.app, title = msg.title,
                    appName = msg.appName,
                    status = msg.status, windowId = msg.windowId,
                    source = msg.source, id = msg.id,
                }
                pendingChunks.menu = menu
                local raw = table.concat(pendingChunks.body, "")
                pendingChunks = nil
                local okTree, tree = pcall(function()
                    return noctalia.json.decode(raw)
                end)
                if okTree and tree ~= nil then
                    menu.tree = tree
                    closePanelForMenu(menu)
                    publish(menu)
                end
            end
        else
            pendingChunks = nil
            local menu = {
                app = msg.app, title = msg.title,
                appName = msg.appName,
                status = msg.status, windowId = msg.windowId,
                source = msg.source, tree = msg.tree or {}, id = msg.id,
            }
            closePanelForMenu(menu)
            publish(menu)
        end
    elseif kind == "discovery" then
        lastPingMs = noctalia.nowMs()
        local gen = tonumber(msg.generation)
        if gen == nil then return end
        local dstate = tostring(msg.state or "")
        if dstate == "active" then
            if gen <= dismissedThrough then return end
            if activeDiscovery ~= nil and gen < activeDiscovery.generation then return end
            if noctalia.getConfig("accessible_menus") ~= true then return end
            local snap = {
                state = "active", epoch = streamId,
                generation = gen,
                app = tostring(msg.app or ""),
                appName = tostring(msg.appName or ""),
                windowId = msg.windowId,
                workspaceId = msg.workspaceId,
                output = tostring(msg.output or ""),
                stage = tostring(msg.stage or "scanning"),
                detail = tostring(msg.detail or ""),
                current = tonumber(msg.current),
                total = tonumber(msg.total),
            }
            activeDiscovery = snap
            if type(snap.workspaceId) ~= "number" or not setShieldVisible(true, snap.output) then
                clearDiscovery("shield_unavailable")
                postCommand(noctalia.json.encode({cmd="cancelDiscovery", generation=gen}), {label="cancelDiscovery", retries=1})
                return
            end
            noctalia.state.set("discovery", snap)
        elseif dstate == "done" or dstate == "cancelled" or dstate == "failed" then
            local wasActive = activeDiscovery ~= nil and activeDiscovery.generation == gen
            markDismissed(gen)
            if wasActive then
                activeDiscovery = nil
                setShieldVisible(false)
                noctalia.state.set("discovery", nil)
            end
            local label = tostring(msg.appName or msg.app or "Application")
            if dstate == "done" and wasActive then
                noctalia.notify("Global Menu", "Menu ready for " .. label .. ".")
            elseif dstate == "failed" and wasActive then
                local reason = msg.reason == "Timeout" and "Timeout" or "Discovery failed"
                noctalia.notifyError("Global Menu",
                    "Could not discover menu for " .. label .. ". " .. reason .. ".")
            end
        end
    elseif kind == "ping" then
        lastPingMs = noctalia.nowMs()
    elseif kind == "command-result" then
        if msg.ok ~= true then
            log("action failed")
            noctalia.notifyError("Global Menu", "Menu action could not be activated.")
        end
    elseif kind == "window" then
        -- live state of the focused window (maximized/minimized/fullscreen);
        -- nil when no window is focused
        noctalia.state.set("window", msg.state)
        local reliability = tostring(msg.desktopState or "unknown")
        if reliability ~= "known" and reliability ~= "unknown" and
                reliability ~= "stale" and reliability ~= "unsupported" then
            reliability = "unknown"
        end
        noctalia.state.set("desktopState", reliability)
        noctalia.state.set("desktop", features.toplevels == true and msg.desktop == true)
    elseif kind == "diagnostic" then
        log("diagnostic failure")
    elseif kind == "fatal" then
        noctalia.notifyError("Global Menu", "The menu service stopped.")
        log("daemon stopped")
    end
end

local function publishAppearanceConfig()
    local nextWindow = noctalia.getConfig("show_fallback_window") == true
    local nextSession = noctalia.getConfig("show_fallback_session") == true
    local cur = noctalia.state.get("appearanceConfig")
    if type(cur) ~= "table" or cur.showFallbackWindow ~= nextWindow or
            cur.showFallbackSession ~= nextSession then
        noctalia.state.set("appearanceConfig", {
            showFallbackWindow = nextWindow,
            showFallbackSession = nextSession,
        })
    end
end

-- ----------------------------------------------------------------- daemon

local function spawnDaemon()
    if killed or gaveUp then return end
    local nowMs = noctalia.nowMs()
    if lastSpawnMs > 0 and nowMs - lastSpawnMs < 10000 then return end
    lastSpawnMs = nowMs

    local script = pluginDir .. "/daemon/globalmenu_daemon.py"
    local cmd = string.format(
        "python3 %s --data %s --shortcuts %s --plugin %s 2>&1; echo GLOBAL_MENU_STREAM_EXIT",
        shq(script), shq(dataDir),
        shq(pluginDir .. "/daemon/shortcuts/apps"),
        shq("amancode22/global-menu"))
    streamId = streamId + 1
    clearDiscovery("daemon_restart")
    retireMenu()
    dismissedThrough = -1
    daemonPid, daemonStarted = nil, nil
    local current = streamId
    local ok = noctalia.runStream(cmd, function(line)
        if killed or current ~= streamId then return end
        if line == "GLOBAL_MENU_STREAM_EXIT" then
            streamId = streamId + 1
            clearDiscovery("stream_exit")
            -- A daemon that had delivered its hello and then exited lost
            -- the heartbeat: let update() respawn at its next tick instead
            -- of waiting out the 15 s silence window, and do not count a
            -- daemon that ran for a while as a failed start. A daemon that
            -- never started keeps update()'s start-up grace and accounting.
            local started = port ~= nil
            retireMenu()
            if started then
                if lastSpawnMs > 0 and noctalia.nowMs() - lastSpawnMs >= 60000 then
                    failedStarts = 0
                end
                lastPingMs = 0
                lastSpawnMs = 0
            end
            return
        end
        onLine(line)
    end)
    if not ok then
        log("could not start the daemon; is python3-dbus installed?")
        noctalia.notifyError("Global Menu",
            "Could not start the menu daemon (needs python3-dbus, python3-gi)")
    else
        log("daemon stream started")
    end
end

local function killDaemon()
    killed = true
    streamId = streamId + 1
    retireMenu()
    if daemonPid and daemonStarted then
        noctalia.runAsync({ "python3", pluginDir .. "/daemon/stop_daemon.py",
                            dataDir, tostring(daemonPid), tostring(daemonStarted) })
    end
    daemonPid, daemonStarted = nil, nil
end

-- ---------------------------------------------------------------- lifecycle

-- Clear any stale full-output Discovery Shield left by a prior service instance.
if noctalia.layer and noctalia.layer.hide then
    local ok, result = pcall(noctalia.layer.hide, "shield")
    if not ok or result == false then
        hidePending = true
        log("initial shield hide failed, retrying")
    end
end

publishAppearanceConfig()
spawnDaemon()

noctalia.setUpdateInterval(hidePending and 1000 or 6000)

function update()
    if hidePending then setShieldVisible(false) end
    if killed then return end
    local nowMs = noctalia.nowMs()
    if lastPingMs == 0 then
        -- hello not arrived yet; give the first spawn a generous window
        if gaveUp or nowMs - lastSpawnMs <= 20000 then return end
        failedStarts = failedStarts + 1
        if failedStarts >= MAX_FAILED_STARTS then
            gaveUp = true
            local reason = lastErrorLine or "no output"
            log(("daemon failed to start %d times; giving up: %s")
                :format(failedStarts, reason))
            noctalia.notifyError("Global Menu",
                "The menu daemon does not start (needs python3, " ..
                "python3-dbus, python3-gi): " .. reason ..
                ". Reload the plugin after fixing it.")
            return
        end
        spawnDaemon()
        return
    end
    if nowMs - lastPingMs > 15000 then
        failedStarts = failedStarts + 1
        log("daemon heartbeat lost")
        clearDiscovery("daemon_lost")
        killDaemon()
        killed = false
        lastPingMs = 0
        port = nil
        token = nil
        noctalia.state.set("port", nil)
        noctalia.state.set("token", nil)
        if failedStarts >= MAX_FAILED_STARTS then
            gaveUp = true
            noctalia.notifyError("Global Menu",
                "Repeated daemon heartbeat loss. Check diagnostics and reload the plugin.")
            return
        end
        lastSpawnMs = 0
        spawnDaemon()
    elseif nowMs - lastSpawnMs >= 60000 then
        failedStarts = 0
    end
end

function onConfigChanged()
    publishAppearanceConfig()
    noctalia.state.set("configRev", noctalia.nowMs())
    if noctalia.getConfig("accessible_menus") ~= true and activeDiscovery ~= nil then
        local gen = activeDiscovery.generation
        clearDiscovery("setting_disabled")
        postCommand(noctalia.json.encode({cmd="cancelDiscovery", generation=gen}), {label="cancelDiscovery", retries=1})
    end
    if port == nil then return end
    postCommand(noctalia.json.encode({
        cmd = "config",
        shortcutMenus = noctalia.getConfig("shortcut_menus") == true,
        fallbackMenus = noctalia.getConfig("fallback_menus") == true,
        accessibleMenus = noctalia.getConfig("accessible_menus") == true,
    }))
end

local function matchesDiscovery(value)
    return type(value) == "table" and activeDiscovery ~= nil and
        value.epoch == streamId and value.generation == activeDiscovery.generation
end

noctalia.state.watch("shieldReady", function(value)
    if matchesDiscovery(value) and value.output == shieldOutput then
        postCommand(noctalia.json.encode({cmd="shieldReady", generation=value.generation,
                                        output=value.output}))
    end
end)

noctalia.state.watch("discoveryCancel", function(value)
    if not matchesDiscovery(value) then return end
    clearDiscovery("user_cancelled")
    postCommand(noctalia.json.encode({cmd="cancelDiscovery", generation=value.generation}), {label="cancelDiscovery", retries=1})
end)

noctalia.state.watch("layoutDebug", function(value)
    if value and noctalia.state.get("menuDebug") then
        postCommand(noctalia.json.encode({cmd="layout", budget=value.budget, used=value.used,
            visible=value.visible, overflow=value.overflow, vertical=value.vertical}))
    end
end)

function onIpc(event, payload)
    if event == "debug-on" or event == "debug-off" then
        local enabled = event == "debug-on"
        requestedDebug = enabled
        postCommand(noctalia.json.encode({cmd="debug", enabled=enabled}))
        noctalia.state.set("menuDebug", enabled)
    elseif event == "refresh" then
        postCommand('{"cmd":"refresh"}')
    elseif event == "reload-shortcuts" then
        postCommand('{"cmd":"reloadShortcuts"}')
    end
end

function onExit(_signal, reason)
    clearDiscovery("service_exit")
    if reason == "disable" or reason == "uninstall" or reason == "shutdown" then
        killDaemon()
    elseif reason == "reload" then
        -- the runtime restarts us; stop the daemon so only one owns the bus
        killDaemon()
        killed = false
    end
end
