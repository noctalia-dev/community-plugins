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

local daemonHandle = nil
local lastPingMs = 0
local lastSpawnMs = 0
local pendingChunks = nil      -- { id, part, chunks, body }
local features = {}
local port = nil
local token = nil
local killed = false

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

local function log(msg)
    noctalia.log("[global-menu] " .. msg)
end

-- publish a plain-data snapshot for the other entries
local function publish(menu)
    noctalia.state.set("menu", menu)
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
local function closePanelForMenu(menu)
    local nextIdentity = focusIdentity(menu)
    local focusChanged = hasPreviousMenu and
            nextIdentity ~= lastFocusIdentity
    hasPreviousMenu = true
    lastFocusIdentity = nextIdentity
    if (focusChanged or not hasVisibleBarContent(menu)) and
            noctalia.state.get("panelOpen") == true then
        noctalia.log("[global-menu] closing popup after focused window/menu changed")
        noctalia.togglePanel(PANEL_ID)
    end
end

-- send a command to the daemon (authenticated with the hello token)
local function postCommand(body)
    if port == nil then return end
    noctalia.http({
        url = "http://127.0.0.1:" .. tostring(port) .. "/cmd",
        method = "POST",
        headers = {
            "Content-Type: application/json",
            "X-GlobalMenu-Token: " .. tostring(token or ""),
        },
        body = body,
    }, function() end)
end

local function onLine(line)
    if line == nil or line == "" then return end
    local ok, msg = pcall(function() return noctalia.json.decode(line) end)
    if not ok or type(msg) ~= "table" then
        -- stderr arrives here too: keep the last line, the one a Python
        -- traceback ends with ("ModuleNotFoundError: No module named ...")
        log("unparseable daemon line: " .. tostring(line):sub(1, 120))
        lastErrorLine = tostring(line):sub(1, 200)
        return
    end

    local kind = msg.type
    if kind == "hello" then
        failedStarts = 0
        lastErrorLine = nil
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
        -- push the plugin settings so the daemon gates match the UI
        postCommand(noctalia.json.encode({
            cmd = "config",
            shortcutMenus = noctalia.getConfig("shortcut_menus") == true,
            fallbackMenus = noctalia.getConfig("fallback_menus") == true,
        }))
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
                    appName = msg.appName, windowId = msg.windowId,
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
                appName = msg.appName, windowId = msg.windowId,
                source = msg.source, tree = msg.tree or {}, id = msg.id,
            }
            closePanelForMenu(menu)
            publish(menu)
        end
    elseif kind == "ping" then
        lastPingMs = noctalia.nowMs()
    elseif kind == "command-result" then
        if msg.ok ~= true then
            local label = tostring(msg.label or "Menu action")
            local detail = tostring(msg.error or "")
            log("action failed: " .. label .. " (request " ..
                tostring(msg.id or "?") .. "): " .. detail)
            if detail ~= "" then
                detail = " " .. detail:sub(1, 180)
            end
            noctalia.notifyError("Global Menu",
                label .. " could not be activated." .. detail)
        end
    elseif kind == "window" then
        -- live state of the focused window (maximized/minimized/fullscreen);
        -- nil when no window is focused
        noctalia.state.set("window", msg.state)
    elseif kind == "fatal" then
        noctalia.notifyError("Global Menu", tostring(msg.error or "daemon failed"))
        log("fatal: " .. tostring(msg.error))
    end
end

-- ----------------------------------------------------------------- daemon

local function spawnDaemon()
    if killed or gaveUp then return end
    local nowMs = noctalia.nowMs()
    if nowMs - lastSpawnMs < 10000 then return end
    lastSpawnMs = nowMs

    local script = pluginDir .. "/daemon/globalmenu_daemon.py"
    local cmd = string.format(
        "python3 %s --data %s --shortcuts %s --plugin %s 2>&1",
        shq(script), shq(dataDir),
        shq(pluginDir .. "/daemon/shortcuts/apps"),
        shq("amancode22/global-menu"))
    local ok = noctalia.runStream(cmd, onLine)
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
    local raw = noctalia.readFile(dataDir .. "/daemon.pid")
    if raw == nil then return end
    local pid = tonumber(tostring(raw):match("^%s*(%d+)"))
    if pid == nil or pid <= 1 then return end
    -- never signal a pid that has been reused by an unrelated process
    local cmdline = noctalia.readFile("/proc/" .. tostring(pid) .. "/cmdline")
    if cmdline == nil or
            string.find(tostring(cmdline), "globalmenu_daemon.py", 1, true) == nil then
        log("ignoring stale daemon.pid " .. tostring(pid))
        return
    end
    -- TERM first; a daemon with a wedged main loop cannot handle it, so
    -- escalate to KILL after three seconds
    local script = string.format(
        "kill -TERM %d 2>/dev/null; " ..
        "for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do " ..
        "kill -0 %d 2>/dev/null || exit 0; sleep 0.2; done; " ..
        "kill -KILL %d 2>/dev/null",
        pid, pid, pid)
    noctalia.runAsync({ "sh", "-c", script })
    log("stopped daemon pid " .. tostring(pid))
end

-- ---------------------------------------------------------------- lifecycle

spawnDaemon()

noctalia.setUpdateInterval(6000)

function update()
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
        log("daemon heartbeat lost; restarting it")
        killDaemon()
        killed = false
        lastPingMs = 0
        port = nil
        token = nil
        noctalia.state.set("port", nil)
        noctalia.state.set("token", nil)
        -- a moment for the old process to die before starting a new one
        lastSpawnMs = 0
        spawnDaemon()
    end
end

function onConfigChanged()
    if port == nil then return end
    postCommand(noctalia.json.encode({
        cmd = "config",
        shortcutMenus = noctalia.getConfig("shortcut_menus") == true,
        fallbackMenus = noctalia.getConfig("fallback_menus") == true,
    }))
end

function onIpc(event, payload)
    if event == "refresh" then
        postCommand('{"cmd":"refresh"}')
    elseif event == "reload-shortcuts" then
        postCommand('{"cmd":"reloadShortcuts"}')
    end
end

function onExit(_signal, reason)
    if reason == "disable" or reason == "uninstall" or reason == "shutdown" then
        killDaemon()
    elseif reason == "reload" then
        -- the runtime restarts us; stop the daemon so only one owns the bus
        killDaemon()
        killed = false
    end
end
