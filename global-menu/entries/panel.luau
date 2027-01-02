--!nonstrict
-- panel.luau - the popup menu surface for amancode22/global-menu
--
-- Renders one menu of the focused application as a ui.* tree: rows with
-- checkmarks, icons and submenu chevrons, keyboard navigation via
-- capture_keys, and click-to-enter submenu navigation with a back row.
-- Activation is sent to the companion daemon over its loopback HTTP
-- command endpoint; the daemon talks to the application.
--
-- Besides real application menus the panel hosts three synthetic
-- surfaces picked by reserved openMenu labels:
--   __app__       the macOS-style application menu: About, Minimize,
--                 Maximize, Fullscreen, Resize options and Quit
--   __about__     an information view for the focused application
--   __overflow__  the menu labels that did not fit in the bar (the »
--                 button on the right of the strip)
--   __finder__    the desktop's menu when no window is activated (an
--                 empty workspace): Settings... opens Noctalia settings
--   __logo__      the system menu; About This PC opens __pcinfo__

-- entry chunks resolve require from the plugin root, not this folder
local AppMenu = require("./entries/appmenu.luau")
local Finder = require("./entries/finder.luau")
local Desktop = require("./entries/desktop.luau")
local Icons = require("./entries/icons.luau")
local MenuTree = require("./entries/menutree.luau")
local SessionMenu = require("./entries/sessionmenu.luau")

local PANEL = "amancode22/global-menu:menu"

local MODE_MENU = "menu"
local MODE_APP = "app"
local MODE_ABOUT = "about"
local MODE_OVERFLOW = "overflow"
local MODE_FINDER = "finder"
local MODE_LOGO = "logo"
local MODE_PCINFO = "pcinfo"

local data = nil          -- menu snapshot from the state channel
local mode = MODE_MENU    -- which surface is showing
local nav = nil           -- array of child indices from the surface root
local depthLabels = {}    -- breadcrumb labels for the nav stack
local selIndex = 0        -- keyboard selection; 0 = none, so menus open unhighlighted like macOS
local hoverIndex = nil    -- pointer-hovered item within the visible items
local specialRoot = nil   -- synthetic item list for app/overflow/Finder/logo
local recentRoot = nil
local lastWheelSequence = tonumber(noctalia.state.get("menuScrollSequence")) or 0

-- defined near the bottom; activate() and view callbacks below call it
local syncFromState
local lastSelection, lastFinder

-- pill styling: every row is its own rounded button, floating free of its
-- neighbours so the list never reads as one merged block
-- Corner radii follow the shell's roundness setting (shell.corner_radius_scale,
-- plugin API 26+); the raw pixel value is used if the setting cannot be read.
-- The scale is read once at the start of each render, not once per element, and
-- render() runs again whenever the config reloads, so changes still show up.
local radiusScale = nil

local function refreshRadiusScale()
    local ok, scale = pcall(noctalia.getSetting, "shell.corner_radius_scale")
    radiusScale = (ok and type(scale) == "number") and scale or false
end

local function getRadius(baseRadius)
    if radiusScale == nil then refreshRadiusScale() end
    if radiusScale then return math.floor(baseRadius * radiusScale) end
    return baseRadius
end

-- Highlight appearance comes from two plugin settings; the defaults ("primary",
-- "tint") reproduce the original faint primary tint.
local ACCENT_ROLES = { primary = true, secondary = true, tertiary = true }

local function accentRole()
    local role = noctalia.getConfig("highlight_color")
    if ACCENT_ROLES[role] then return role end
    return "primary"
end

local function isSolid()
    return noctalia.getConfig("highlight_style") == "solid"
end

-- Fill of a lit element: a faint tint (alpha is the tint strength) or the solid role.
local function litFill(alpha)
    local role = accentRole()
    if isSolid() then return role end
    return role .. "/" .. alpha
end

-- Text or glyph colour on a lit element.
local function litForeground()
    local role = accentRole()
    if isSolid() then return "on_" .. role end
    return role
end

-- macOS-style pop-in: on open the content grows from POP_FROM to full size
-- while it fades in, eased out. scale/opacity only paint (no relayout), so
-- the content-fitted height is the same on every frame. Follows the shell's
-- shell.animation.enabled / speed like the shell's own transitions.
local POP_MS = 160
local POP_FROM = 0.92
local popElapsed = nil   -- ms into the pop; nil once settled
local popDuration = POP_MS

local function shellSetting(key)
    local ok, value = pcall(noctalia.getSetting, key)
    return ok and value or nil
end

local function startPop()
    if shellSetting("shell.animation.enabled") == false then
        popElapsed = nil
        return
    end
    local speed = tonumber(shellSetting("shell.animation.speed")) or 1
    popDuration = POP_MS / math.max(speed, 0.1)
    popElapsed = 0
end

-- the root column of every surface, carrying the pop's current frame
local function popColumn(props, children)
    if popElapsed ~= nil then
        local t = math.max(0, math.min(popElapsed / popDuration, 1))
        local eased = 1 - (1 - t) ^ 3
        props.scale = POP_FROM + (1 - POP_FROM) * eased
        props.opacity = eased
    end
    return ui.column(props, children)
end

local ROW_HEIGHT = 34
local ROW_RADIUS = 8
local ROW_PAD_H = 12
local ROW_GAP = 10
local LIST_GAP = 3
-- fits a 300 px panel: 248 px row inside, less icon slot and submenu chevron
local LABEL_MAX_W = 188

-- ---------------------------------------------------------------- helpers

local function getPort()
    return tonumber(noctalia.state.get("port"))
end

local function getToken()
    return tostring(noctalia.state.get("token") or "")
end

local function appName()
    if data == nil then return nil end
    if data.appName ~= nil and data.appName ~= "" then return data.appName end
    if data.app ~= nil and data.app ~= "" then return data.app end
    return nil
end

local commandSeq = 0

local function postCommand(body, label)
    local port = getPort()
    if port == nil then
        noctalia.notifyError("Global Menu", "The menu service is not ready.")
        return false
    end
    local copied = {}
    for key, value in pairs(body) do copied[key] = value end
    body = copied
    commandSeq = commandSeq + 1
    body.requestId = tostring(noctalia.nowMs()) .. "-" .. tostring(commandSeq)
    body.label = "Menu action"
    body.id = data and data.id
    if body.cmd == "activate" then
        local liveFeatures = noctalia.state.get("features")
        local manualNative = type(liveFeatures) == "table" and
            liveFeatures.manualSelection == true and data ~= nil and
            (data.source == "dbusmenu" or data.source == "gtk")
        if data == nil or (data.windowId == nil and not manualNative) or
                (noctalia.state.get("finder") == true and not manualNative) then
            return false
        end
        local live = noctalia.state.get("menu")
        if live == nil or live.windowId ~= data.windowId or live.id ~= data.id or
                live.epoch ~= data.epoch then return false end
        if data.windowId ~= nil then body.windowId = data.windowId end
        body.menuId = data.id
    elseif body.cmd == "window" and body.action ~= "unminimize_all" then
        if data == nil or data.windowId == nil or noctalia.state.get("finder") == true then
            return false
        end
        local live = noctalia.state.get("menu")
        if live == nil or live.windowId ~= data.windowId or live.id ~= data.id or
                live.epoch ~= data.epoch then return false end
        body.windowId = data.windowId
    elseif body.cmd == "readMenu" or body.cmd == "retryMenu" or body.cmd == "clearMenu" or
            body.cmd == "discoverExporters" or body.cmd == "selectExporter" or
            body.cmd == "clearExporter" or body.cmd == "assessCompatibility" or
            body.cmd == "activateRuntimeA11y" or body.cmd == "applyCompatibility" or
            body.cmd == "restoreCompatibility" then
        local live = noctalia.state.get("menu")
        if not data or not live or live.id ~= data.id or live.epoch ~= data.epoch or
                live.windowId ~= data.windowId then return false end
    end
    local accepted = noctalia.http({
        url = "http://127.0.0.1:" .. tostring(port) .. "/cmd",
        method = "POST",
        headers = {
            "Content-Type: application/json",
            "X-GlobalMenu-Token: " .. getToken(),
        },
        body = noctalia.json.encode(body),
    }, function(response)
        if response == nil or response.ok ~= true then
            noctalia.log("command request failed")
            noctalia.notifyError("Global Menu",
                "The command could not be sent to the menu service.")
        end
    end)
    if not accepted then
        noctalia.log("command request was not queued")
        noctalia.notifyError("Global Menu",
            "The command could not be sent to the menu service.")
    end
    return accepted
end

local function availableOnly()
    return noctalia.getConfig("available_menus_only") == true
end

local function features()
    local f = noctalia.state.get("features")
    return type(f) == "table" and f or {}
end

local function windowState()
    local w = noctalia.state.get("window")
    return type(w) == "table" and w or {}
end

-- resolve the focused app's desktop icon once per app and size
local iconCache = {}
local function appIcon(sizePx)
    if data == nil or data.app == nil or data.app == "" then return nil end
    local key = tostring(data.app) .. ":" .. tostring(sizePx)
    if iconCache[key] == nil then
        local ok, path = pcall(function()
            return noctalia.appIconPath(tostring(data.app), sizePx)
        end)
        iconCache[key] = (ok and path ~= nil) and path or false
    end
    local cached = iconCache[key]
    return cached ~= false and cached or nil
end

local function childItems(node)
    local items = {}
    if node == nil or node.children == nil then return items end
    for _, child in ipairs(node.children) do
        if type(child) == "table" then
            table.insert(items, child)
        end
    end
    return items
end

local function hasRealChildren(node)
    for _, child in ipairs(childItems(node)) do
        if child.separator ~= true then
            return true
        end
    end
    return false
end

local function selectable(item)
    return item ~= nil and item.separator ~= true and (item.enabled ~= false or item.deferred == true)
end

local function findSelectable(items, startIndex, step)
    local index = startIndex
    while index >= 1 and index <= #items do
        if selectable(items[index]) then return index end
        index = index + step
    end
    return nil
end

local function rowKey(index)
    return "it-" .. tostring(#(nav or {})) .. "-" .. tostring(index)
end

-- look for the application's own Quit/Exit item (top-level menus only);
-- activating it quits the app even when it hides to a tray on close
local function findQuitKey()
    -- A shortcut labelled Quit is not proof of a native application action.
    if data == nil or data.tree == nil or
            (data.source ~= "gtk" and data.source ~= "dbusmenu") then return nil end
    for _, top in ipairs(data.tree) do
        if type(top) == "table" and top.children ~= nil then
            for _, child in ipairs(top.children) do
                if type(child) == "table" and child.separator ~= true and
                        child.enabled ~= false and not hasRealChildren(child) then
                    local lab = tostring(child.label or ""):lower()
                    local name = tostring(appName() or ""):lower()
                    if lab == "quit" or lab == "exit" or
                            (name ~= "" and (lab == "quit " .. name or lab == "exit " .. name)) then
                        return child.key or child.label
                    end
                end
            end
        end
    end
    return nil
end

-- --------------------------------------------- synthetic app menu surface

local function appendCompatibilitySetup(items, feats)
    if feats.compatibilitySetupSupported ~= true or data == nil or (data.app or "") == "" then
        return
    end
    local compat = noctalia.state.get("compatibility")
    if type(compat) == "table" and compat.epoch == data.epoch and
            compat.menuId == data.id and compat.appId == data.app then
        local st = tostring(compat.status or "unknown")
        local reason = tostring(compat.reason or "")
        if reason ~= "" then
            items[#items + 1] = { label = reason, enabled = false }
        end
        if compat.runtimeActivatable == true then
            items[#items + 1] = {
                label = "Applies to every application; may persist in desktop settings",
                enabled = false,
            }
            items[#items + 1] = {
                label = "Enable accessibility for all applications",
                action = { cmd = "activateRuntimeA11y", confirmed = true },
            }
        end
        if compat.setupSupported == true and compat.setupApplied ~= true and
                compat.functionalityVerified ~= true then
            items[#items + 1] = {
                label = compat.setupMethod == "desktop_entry" and
                    "Configure app launcher (restart required)" or
                    "Grant app-specific accessibility bus permission",
                action = { cmd = "applyCompatibility", confirmed = true },
            }
        elseif compat.setupApplied == true then
            if compat.restartRequired == true then
                items[#items + 1] = { label = "Restart application to apply", enabled = false }
            end
            if compat.userModified == true then
                items[#items + 1] = { label = "Modified by user — restore skipped", enabled = false }
            else
                items[#items + 1] = {
                    label = "Restore original configuration",
                    action = { cmd = "restoreCompatibility", confirmed = true },
                }
            end
        end
        if st ~= "ready" then
            items[#items + 1] = {
                label = "Retry compatibility check",
                action = { cmd = "assessCompatibility" },
            }
        end
        items[#items + 1] = { separator = true }
    elseif data.source ~= "dbusmenu" and data.source ~= "gtk" then
        items[#items + 1] = {
            label = "Compatibility setup…",
            action = { cmd = "assessCompatibility" },
        }
        items[#items + 1] = { separator = true }
    end
end

local function appendExporterSelection(items, feats)
    if feats.nativeExporterSelectionBlocked == true then
        items[#items + 1] = {
            label = "Explicit menu mapping takes priority",
            enabled = false,
        }
        items[#items + 1] = { separator = true }
    elseif feats.nativeExporterSelectionAvailable == true then
        local manual = feats.manualSelection == true
        items[#items + 1] = {
            label = manual and "Clear manual native exporter" or "Find native menu exporters",
            action = manual and { cmd = "clearExporter" } or { cmd = "discoverExporters" },
        }
        local found = noctalia.state.get("nativeExporters")
        if type(found) == "table" and found.epoch == (data and data.epoch) and
                type(found.candidates) == "table" then
            if #found.candidates == 0 then
                items[#items + 1] = {
                    label = found.done and "No native exporters found" or "Scanning native exporters…",
                    enabled = false,
                }
            else
                items[#items + 1] = { label = "Select an exporter explicitly", enabled = false }
                for _, candidate in ipairs(found.candidates) do
                    if type(candidate) == "table" and type(candidate.id) == "string" and
                            type(candidate.sender) == "string" and type(candidate.menu_path) == "string" then
                        local protocol = candidate.kind == "gtk" and "GTK" or "D-BusMenu"
                        items[#items + 1] = {
                            label = protocol .. " · " .. candidate.sender .. " · " .. candidate.menu_path,
                            action = { cmd = "selectExporter", scan = found.scan, exporter = candidate.id },
                        }
                    end
                end
            end
        end
        items[#items + 1] = { separator = true }
    end
end

local function buildAppMenu()
    local name = appName() or "Application"
    local feats = features()
    local tl = feats.toplevels == true

    local items = {}
    items[#items + 1] = { label = "About " .. name, view = "__about__",
                          fontWeight = "bold" }
    items[#items + 1] = { separator = true }

    if data and noctalia.getConfig("accessible_menus") == true then
        local status = data.status or ""
        if status ~= "" then
            items[#items + 1] = { label = status, enabled = false }
        end
        if data.source == "atspi" then
            items[#items + 1] = { label = "Load live menu state", action = { cmd = "readMenu" } }
        end
        if status == "Setting up" then
            local active = noctalia.state.get("discovery")
            local cancelAction = (type(active) == "table" and active.generation ~= nil)
                    and { cmd = "cancelDiscovery", generation = active.generation, epoch = active.epoch }
                    or { cmd = "clearMenu" }
            items[#items + 1] = { label = "Cancel discovery", action = cancelAction }
        else
            items[#items + 1] = { label = "Retry / refresh accessible menu", action = { cmd = "retryMenu" } }
            items[#items + 1] = { label = "Clear accessible menu", action = { cmd = "clearMenu" } }
        end
        items[#items + 1] = { separator = true }
    elseif data and (data.status or "") ~= "" then
        items[#items + 1] = { label = data.status, enabled = false }
        items[#items + 1] = { separator = true }
    end

    appendCompatibilitySetup(items, feats)
    appendExporterSelection(items, feats)
    -- merge the app's own menu (hidden from the bar) right under About;
    -- its real tree nodes activate through the daemon like any menu item.
    -- Its Quit is left out: the Quit row below already activates it
    local quitKey = findQuitKey()
    local merged = false
    for _, top in ipairs(MenuTree.visible(data ~= nil and data.tree or nil, availableOnly()) or {}) do
        if AppMenu.isAppMenu(top, data) then
            -- its window controls belong to the Window menu
            for _, child in ipairs(MenuTree.stripControls(childItems(top), data and data.source)) do
                local isQuit = child.separator ~= true and quitKey ~= nil and
                        (child.key or child.label) == quitKey
                local dupSeparator = child.separator == true and
                        (not merged or items[#items].separator == true)
                if not isQuit and not dupSeparator then
                    items[#items + 1] = child
                    merged = true
                end
            end
        end
    end
    -- window controls live in the Window menu (MenuTree.withWindow); one
    -- separator before Quit whether or not the app's own items merged in
    if items[#items].separator ~= true then
        items[#items + 1] = { separator = true }
    end
    if quitKey ~= nil then
        -- let the application quit itself (tray apps, unsaved prompts)
        items[#items + 1] = { label = "Quit " .. name,
                              action = { cmd = "activate", key = quitKey } }
    else
        items[#items + 1] = { label = "Close Window",
                              action = { cmd = "window", action = "close" },
                              enabled = tl }
    end
    return items
end

local function buildOverflowMenu()
    local snapshot = noctalia.state.get("overflow")
    local list = type(snapshot) == "table" and snapshot.labels or nil
    local items = {}
    if type(list) == "table" and snapshot.id == (data and data.id) and
            snapshot.epoch == (data and data.epoch) then
        for _, label in ipairs(list) do
            if type(label) == "string" and label ~= "" then
                if label == "__app__" then
                    items[#items + 1] = { label = appName() or "Application", openMenuLabel = "__app__" }
                else
                    items[#items + 1] = { label = label, openMenuLabel = label }
                end
            end
        end
    end
    return items
end

-- Destructive or interrupting session actions require a second explicit
-- confirmation inside the menu. Never run them from the first click.
local function session(action)
    return { "noctalia", "msg", "session", action }
end


local function buildLogoMenu()
    local user = noctalia.getenv("USER")
    local logOut = (user ~= nil and user ~= "") and ("Log Out " .. user .. "...") or "Log Out..."
    local items = {
        { label = "About This PC", glyph = "device-desktop", view = "__pcinfo__" },
        { separator = true },
        { label = "System Settings...", glyph = "settings",
          run = { "noctalia", "msg", "settings-open" } },
        { label = "Application Menu / Recovery", glyph = "apps", view = "__app__", enabled = appName() ~= nil and noctalia.state.get("finder") ~= true },
        { separator = true },
        SessionMenu.confirm({ label = "Sleep", glyph = "moon", run = session("suspend") }),
        SessionMenu.confirm({ label = "Restart...", glyph = "reload", run = session("reboot") }),
        SessionMenu.confirm({ label = "Shut Down...", glyph = "power", run = session("shutdown") }),
        { separator = true },
        { label = "Lock Screen", glyph = "lock", run = session("lock") },
        SessionMenu.confirm({ label = logOut, glyph = "user", run = session("logout") }),
    }
    recentRoot = nil
    if noctalia.getConfig("show_recent_items") == true then
        recentRoot = { label = "Recent Items", glyph = "history", children = {{ label = "Open to load recent documents", enabled = false }} }
        table.insert(items, 4, recentRoot)
    end
    local desktopConfig = Desktop.config()
    local extra = desktopConfig.system
    for i = #desktopConfig.tools, 1, -1 do table.insert(items, 4, desktopConfig.tools[i]) end
    if noctalia.getConfig("system_file_manager") == true then
        table.insert(items, 4, Desktop.row("File Manager", "folder", "file-manager"))
    end
    if #extra > 0 then
        table.insert(items, 4, { label = "Custom Actions", children = extra })
    end
    return items
end

local function buildFinderMenu()
    local items = Finder.appMenu()
    -- Manual native exporter selection must remain reachable even without a
    -- verified focused application (Level C / Level D environments).
    local feats = features()
    if feats.nativeExporterSelectionAvailable == true or feats.nativeExporterSelectionBlocked == true then
        items[#items + 1] = { separator = true }
        appendExporterSelection(items, feats)
        if items[#items] ~= nil and items[#items].separator == true then
            table.remove(items)
        end
    end
    return items
end

-- the top-level menus the bar shows: the decorative Finder menus on an
-- empty desktop (the widget publishes "finder"), else the app's tree
local function appearanceOpts()
    local ownWindow = noctalia.getConfig("show_fallback_window") == true
    local ownSession = noctalia.getConfig("show_fallback_session") == true
    local shared = noctalia.state.get("appearanceConfig")
    if type(shared) == "table" then
        return {
            showWindow = shared.showFallbackWindow == true,
            showSession = shared.showFallbackSession == true,
        }
    end
    return { showWindow = ownWindow, showSession = ownSession }
end

local function menuTree()
    -- read through MenuTree so "Available menus only" hides disabled items
    -- the decorative Finder menus stay even with "Available menus only" on
    if noctalia.state.get("finder") == true then
        return Desktop.compose(Finder.getMenus(), nil, true)
    end
    local tree = MenuTree.forApp(data, features(), windowState(), availableOnly(), appearanceOpts())
    return Desktop.compose(SessionMenu.protectFallback(tree, data and data.source), data, false)
end

-- raw position of a top-level menu in the tree, separators included -
-- the same index space the nav stack and the keyboard selection use
local function topIndexForLabel(label)
    local tree = menuTree()
    if tree == nil or label == nil or label == "" then return nil end
    local seen = 0
    for _, node in ipairs(tree) do
        if type(node) == "table" then
            seen = seen + 1
            if node.separator ~= true and AppMenu.displayLabel(node, data) == label then
                return seen
            end
        end
    end
    return nil
end

-- resolve the current nav stack to the list of visible items
local function surfaceRoot()
    if mode == MODE_APP or mode == MODE_OVERFLOW or mode == MODE_FINDER or
            mode == MODE_LOGO then
        return specialRoot
    end
    return menuTree()
end

-- A re-published tree for the same window (a state update, a refresh) may
-- have changed shape. Keep the open submenu only while the labels along the
-- recorded path still match; anything else falls back to the top level.
local function navPathValid()
    local root = surfaceRoot()
    if nav == nil or #nav == 0 or root == nil then return true end
    -- depthLabels records the levels below the bar-selected menu; the first
    -- level follows the openMenu selection itself.
    if #depthLabels ~= #nav - 1 then return false end
    local selection = noctalia.state.get("openMenu")
    local node = { children = root, label = "" }
    for level, index in ipairs(nav) do
        local chosen = childItems(node)[index]
        if chosen == nil then return false end
        if level == 1 then
            if selection ~= nil and selection:sub(1, 2) ~= "__" and
                    AppMenu.displayLabel(chosen, data) ~= selection then return false end
        elseif (chosen.label or "") ~= depthLabels[level - 1] then
            return false
        end
        node = chosen
    end
    return true
end

local function currentItems()
    local root = surfaceRoot()
    if root == nil then return nil end
    if mode == MODE_MENU and (nav == nil or #nav == 0) then return nil end
    local node = { children = root, label = "" }
    local items = root
    -- nav holds the same raw indices the renderer and the keyboard
    -- selection use: positions in each level's child list, separators
    -- included
    for level, index in ipairs(nav or {}) do
        local chosen = childItems(node)[index]
        if chosen == nil or chosen.separator == true or chosen.enabled == false then
            -- the tree changed under us; clamp back to the top level
            nav = nil
            depthLabels = {}
            if mode == MODE_APP then specialRoot = buildAppMenu() end
            if mode == MODE_OVERFLOW then specialRoot = buildOverflowMenu() end
            if mode == MODE_FINDER then specialRoot = buildFinderMenu() end
            if mode == MODE_LOGO then specialRoot = buildLogoMenu() end
            root = surfaceRoot()
            if root == nil then return nil end
            nav = {}
            if mode == MODE_MENU then return nil end
            return root
        end
        node = chosen
        items = childItems(node)
    end
    return items
end

-- ------------------------------------------------------------- activation

local function loadRecent(item)
    local path = table.concat(nav or {}, ".")
    local configRev = noctalia.state.get("configRev")
    local limit = math.max(1, math.min(30, math.floor(tonumber(noctalia.getConfig("recent_items_limit")) or 10)))
    item.children = {{ label = "Loading recent documents...", enabled = false }}
    local function current()
        return recentRoot == item and mode == MODE_LOGO and noctalia.state.get("panelOpen") == true
            and noctalia.getConfig("show_recent_items") == true
            and noctalia.state.get("configRev") == configRev
            and table.concat(nav or {}, ".") == path
    end
    local started = noctalia.runAsync({ "python3", noctalia.pluginDir() .. "/daemon/recent_documents.py", tostring(limit) }, function(result)
        if not current() then return end
        local rows = {}
        if result and result.exitCode == 0 and type(result.stdout) == "string" and #result.stdout <= 200000 then
            local ok, decoded = pcall(noctalia.json.decode, result.stdout)
            if ok and type(decoded) == "table" then
                for i = 1, math.min(limit, #decoded) do
                    local record = decoded[i]
                    if type(record) == "table" and type(record.label) == "string" and #record.label <= 400
                            and not record.label:find("[%c]") and type(record.uri) == "string"
                            and #record.uri <= 4096 and record.uri:match("^file:///") then
                        rows[#rows + 1] = Desktop.row(record.label, "file", "recent-document", record.uri)
                    end
                end
            end
        end
        if #rows == 0 then rows[1] = { label = "No available recent documents", enabled = false } end
        item.children = rows
        selIndex = 0
        hoverIndex = nil
        render()
    end, 5000)
    if not started and current() then
        item.children = {{ label = "Recent documents unavailable", enabled = false }}
    end
end

local function activate(item, index)
    if not selectable(item) then return end
    selIndex = index
    if hasRealChildren(item) then
        -- Enter the submenu. Reset hover state because row indices are local
        -- to each level and the old index may otherwise highlight a new row.
        table.insert(nav, selIndex)
        table.insert(depthLabels, item.label or "")
        selIndex = 0
        hoverIndex = nil
        if item == recentRoot then loadRecent(item) end
        render()
        return
    end
    if item.back == true then
        if nav ~= nil and #nav > 0 then
            table.remove(nav)
            table.remove(depthLabels)
            selIndex = 0
            hoverIndex = nil
            render()
        end
        return
    end
    if item.view ~= nil then
        -- move to a synthetic surface (the About view)
        noctalia.state.set("openMenu", item.view)
        syncFromState()
        render()
        return
    end
    if item.openMenuLabel ~= nil then
        -- swap the popup to that top-level menu, like a bar click
        noctalia.state.set("openMenu", item.openMenuLabel)
        syncFromState()
        render()
        return
    end
    if Desktop.isLocal(item) then
        local ok, command = pcall(Desktop.command, item)
        local started = ok and command and noctalia.runAsync(command, function(result)
            if result and result.exitCode ~= 0 then
                noctalia.notifyError("Global Menu", "Desktop action could not be completed.")
            end
        end)
        if started then panel.close()
        else noctalia.notifyError("Global Menu", "Desktop action could not be started.") end
        return
    end
    if item.run ~= nil and (mode == MODE_LOGO or mode == MODE_FINDER) then
        -- a shell-side command (Settings, session actions)
        if noctalia.runAsync(item.run) then
            panel.close()
        else
            noctalia.notifyError("Global Menu", "The command could not be started.")
        end
        return
    end
    if item.action ~= nil then
        -- synthetic command: window control or app-menu action
        if item.action.cmd == "cancelDiscovery" then
            noctalia.state.set("discoveryCancel", item.action)
            panel.close()
        elseif postCommand(item.action, item.label) then
            panel.close()
        end
        return
    end
    if mode == MODE_FINDER or mode == MODE_LOGO or mode == MODE_OVERFLOW or noctalia.state.get("finder") == true then return end
    if postCommand({ cmd = "activate", key = item.key or item.label or "" },
                   item.label) then panel.close() end
end

-- ----------------------------------------------------------------- render

local function renderRow(item, index, items)
    if item.separator == true then
        return ui.separator({ thickness = 1, spacing = 4,
                              color = "on_surface/0.12",
                              orientation = "horizontal" })
    end

    local enabled = item.enabled ~= false or item.deferred == true
    local selected = index == selIndex
    local hovered = index == hoverIndex
    local navigable = hasRealChildren(item)

    -- quiet pill by default, tinted under the pointer or the keyboard
    -- selection; disabled rows stay faint so they never invite a click
    local fill
    if not enabled then
        fill = "on_surface/0.02"
    elseif selected and hovered then
        fill = litFill("0.26")
    elseif selected or hovered then
        fill = litFill("0.16")
    else
        fill = "on_surface/0.04"
    end
    -- on a solid highlight the row's text, glyphs and hints switch to the
    -- matching "on_" colour so they stay readable
    local onSolid = enabled and (selected or hovered) and isSolid()
    local textColor = enabled and (onSolid and litForeground() or "on_surface") or "on_surface/0.4"
    local hintColor = onSolid and (litForeground() .. "/0.7") or "on_surface/0.45"

    local row = {}

    -- leading slot: a checkmark when toggled on, else an icon matching the
    -- label; fixed width so every label lines up
    local lead = nil
    if item.toggleType ~= nil and item.toggleType ~= "" and
            item.toggleState == true then
        lead = ui.glyph({ name = item.toggleType == "radio" and "circle-dot" or "check", size = 14,
                          color = enabled and (onSolid and litForeground() or accentRole())
                                  or "on_surface/0.4" })
    elseif noctalia.getConfig("show_menu_icons") ~= false then
        local icon = item.glyph or Icons.forLabel(item.label)
        if icon ~= nil then
            lead = ui.glyph({ name = icon, size = 14,
                              color = enabled and (onSolid and (litForeground() .. "/0.8")
                                      or "on_surface/0.7") or "on_surface/0.3" })
        end
    end
    table.insert(row, ui.row({ width = 16, align = "center", justify = "center" },
                             lead and { lead } or {}))

    table.insert(row, ui.label({
        text = item.label or "",
        color = textColor,
        fontWeight = item.fontWeight or
                (navigable and "semibold" or "normal"),
        maxWidth = LABEL_MAX_W,
        maxLines = 1,
    }))

    -- Keep accelerator hints alongside the new menu icons.
    local accel = item.deferred and "Verify on use" or item.accelLabel
    if navigable or (accel ~= nil and accel ~= "") then
        table.insert(row, ui.box({ flexGrow = 1 }))
    end
    if accel ~= nil and accel ~= "" then
        table.insert(row, ui.label({ text = accel, color = hintColor,
                                    fontSize = 11, maxLines = 1 }))
    end

    if navigable then
        table.insert(row, ui.glyph({
            name = "chevron-right", size = 13,
            color = hintColor,
        }))
    end

    local renderedId = data and data.id
    local renderedWindow = data and data.windowId
    local renderedEpoch = data and data.epoch
    local renderedPath = table.concat(nav or {}, ".")
    local renderedFinder = noctalia.state.get("finder") == true
    local renderedSelection = noctalia.state.get("openMenu")
    local renderedConfig = noctalia.state.get("configRev")
    return ui.row({
        key = rowKey(index),
        height = ROW_HEIGHT,
        gap = ROW_GAP,
        align = "center",
        radius = getRadius(ROW_RADIUS),
        fill = fill,
        paddingH = ROW_PAD_H,
        onClick = function()
            local live = noctalia.state.get("menu")
            if renderedId ~= (live and live.id) or renderedWindow ~= (live and live.windowId) or
                    renderedEpoch ~= (live and live.epoch) or
                    renderedFinder ~= (noctalia.state.get("finder") == true) or
                    renderedSelection ~= noctalia.state.get("openMenu") or
                    renderedConfig ~= noctalia.state.get("configRev") or
                    renderedPath ~= table.concat(nav or {}, ".") then return end
            local current = currentItems()
            local row = current and current[index]
            if row == nil or row.label ~= item.label or row.key ~= item.key or
                    not selectable(row) or Desktop.isLocal(row) ~= Desktop.isLocal(item) or
                    (Desktop.isLocal(item) and row ~= item) then return end
            activate(row, index)
        end,
        onHover = function(state)
            if state == "true" then
                if enabled then
                    hoverIndex = index
                    if noctalia.getConfig("hover_navigation") ~= false then
                        selIndex = index
                    end
                    render()
                elseif hoverIndex ~= index then
                    hoverIndex = index
                    render()
                end
            elseif hoverIndex == index then
                hoverIndex = nil
                render()
            end
        end,
    }, row)
end

-- the little app-identity strip shown above the synthetic surfaces
local function identityHeader()
    local name = appName() or "Application"
    local row = {}
    local iconPath = appIcon(20)
    if iconPath ~= nil then
        row[#row + 1] = ui.image({ path = iconPath, width = 20, height = 20,
                                   radius = getRadius(5), fit = "contain" })
    else
        row[#row + 1] = ui.glyph({ name = "app-window", size = 16,
                                   color = accentRole() })
    end
    row[#row + 1] = ui.label({ text = name, fontWeight = "bold",
                               color = "on_surface", maxLines = 1 })
    local title = data ~= nil and data.title or nil
    if title ~= nil and title ~= "" and title ~= name then
        row[#row + 1] = ui.box({ flexGrow = 1 })
        row[#row + 1] = ui.label({ text = title, color = "on_surface/0.45",
                                   fontSize = 11, maxLines = 1,
                                   maxWidth = 150 })
    end
    return ui.row({
        key = "identity",
        height = 36,
        gap = 8,
        align = "center",
        radius = getRadius(ROW_RADIUS),
        fill = "on_surface/0.04",
        paddingH = 10,
    }, row)
end

local function infoRow(keyText, valueText)
    return ui.row({
        key = "info-" .. keyText,
        height = 30,
        gap = 10,
        align = "center",
        radius = getRadius(ROW_RADIUS),
        fill = "on_surface/0.04",
        paddingH = ROW_PAD_H,
    }, {
        ui.label({ text = keyText, color = "on_surface/0.5", fontSize = 12 }),
        ui.box({ flexGrow = 1 }),
        ui.label({ text = valueText, color = "on_surface", fontSize = 12,
                   maxLines = 1, maxWidth = 170 }),
    })
end

local function windowStateText()
    local win = windowState()
    if win.fullscreen == true then return "Fullscreen" end
    if win.maximized == true then return "Maximized" end
    if win.minimized == true then return "Minimized" end
    return "Normal"
end

local function sourceText()
    local source = data ~= nil and data.source or nil
    if source == "dbusmenu" then return "Application menu (D-Bus)" end
    if source == "atspi" then return "Accessibility cache" end
    if source == "gtk" then return "GTK menu bar" end
    if source == "shortcut" then return "Shortcut mapping" end
    if source == "fallback" then return "Built-in fallback" end
    return "None"
end

local function returnToAppMenu()
    noctalia.state.set("openMenu", "__app__")
    syncFromState()
    nav = {}
    depthLabels = {}
    selIndex = 1
    hoverIndex = nil
    render()
end

-- the App Info view reached from the application menu's About row
local function renderAbout()
    local name = appName() or "Application"

    local column = {}
    table.insert(column, ui.row({
        key = "about-back",
        height = ROW_HEIGHT,
        gap = 8,
        align = "center",
        radius = getRadius(ROW_RADIUS),
        fill = accentRole() .. "/0.10",
        paddingH = ROW_PAD_H,
        onClick = returnToAppMenu,
    }, {
        ui.glyph({ name = "chevron-left", size = 14, color = accentRole() }),
        ui.label({ text = "About", fontWeight = "semibold",
                   color = accentRole(), maxLines = 1 }),
        ui.box({ flexGrow = 1 }),
        ui.label({ text = "Back", color = "on_surface/0.45", fontSize = 11 }),
    }))
    table.insert(column, ui.separator({ thickness = 1, spacing = 5,
                                        color = "on_surface/0.12" }))

    local body = {}
    local iconPath = appIcon(56)
    if iconPath ~= nil then
        body[#body + 1] = ui.image({ path = iconPath, width = 56, height = 56,
                                     radius = getRadius(12), fit = "contain" })
    else
        body[#body + 1] = ui.glyph({ name = "app-window", size = 40,
                                     color = accentRole() })
    end
    body[#body + 1] = ui.label({ text = name, fontWeight = "bold",
                                 color = "on_surface", fontSize = 15,
                                 maxLines = 1 })
    local title = data ~= nil and data.title or nil
    if title ~= nil and title ~= "" and title ~= name then
        body[#body + 1] = ui.label({ text = title, color = "on_surface/0.5",
                                     fontSize = 12, maxLines = 1,
                                     maxWidth = 240 })
    end
    table.insert(column, ui.column({ key = "about-id", gap = 6,
                                     align = "center", padding = 8 }, body))

    table.insert(column, ui.separator({ thickness = 1, spacing = 5,
                                        color = "on_surface/0.12" }))

    local rows = {}
    local appId = data ~= nil and tostring(data.app or "") or ""
    rows[#rows + 1] = infoRow("App ID", appId ~= "" and appId or "-")
    rows[#rows + 1] = infoRow("Menus from", sourceText())
    rows[#rows + 1] = infoRow("Window state", windowStateText())
    rows[#rows + 1] = infoRow("Window control",
            features().toplevels == true and "Available" or "Unavailable")
    table.insert(column, ui.scroll({ flexGrow = 1, width = "fill",
                                     gap = LIST_GAP }, rows))

    -- flexGrow bounds the column to the panel height; without it the
    -- ui.scroll below grows to its content and never scrolls
    panel.render(popColumn({ flexGrow = 1, gap = 4 }, column))
end

-- ---------------------------------------------------- About This PC view

local function readTrimmed(path)
    local text = noctalia.readFile(path)
    if text == nil then return nil end
    local value = tostring(text):match("^%s*(.-)%s*$")
    return value ~= "" and value or nil
end

-- "AMD Ryzen 7 8840HS w/ Radeon 780M Graphics" -> "AMD Ryzen 7 8840HS"
-- plus the integrated GPU it names ("Radeon 780M Graphics", or nil);
-- also drops (R)/(TM), "CPU @ 2.80GHz" and "8-Core Processor" noise
local function cleanCpu(model)
    local igpu = model:match(" w/ (.+)$") or model:match(" with (Radeon.+)$")
    local name = model:gsub(" w/ .+$", ""):gsub(" with Radeon.+$", "")
    name = name:gsub("%((%a+)%)", function(mark)
        local lower = mark:lower()
        if lower == "r" or lower == "tm" then return "" end
        return nil
    end)
    name = name:gsub(" CPU @ .+$", ""):gsub(" @ .+$", "")
            :gsub(" %d+%-Core Processor$", ""):gsub("%s+", " ")
    return name:match("^%s*(.-)%s*$"), igpu
end

-- static facts from /proc and /etc/os-release; nil when unreadable
local function pcInfo()
    local info = {}
    info.host = readTrimmed("/proc/sys/kernel/hostname")
    local user = noctalia.getenv("USER")
    if info.host ~= nil and user ~= nil and user ~= "" then
        info.host = user .. "@" .. info.host
    end
    info.kernel = readTrimmed("/proc/sys/kernel/osrelease")
    local osRelease = tostring(noctalia.readFile("/etc/os-release") or "")
    info.os = osRelease:match('PRETTY_NAME="?([^"\n]+)')
    -- Luau runs the VM interrupt (Noctalia's CPU-budget check, a syscall) at
    -- every pattern step, so a pattern scan over the ~30 KB cpuinfo blows the
    -- 25 ms callback budget; plain finds plus line-anchored matches do not
    local cpuinfo = tostring(noctalia.readFile("/proc/cpuinfo") or "")
    local modelAt = cpuinfo:find("model name", 1, true)
    local model = modelAt and cpuinfo:match("^model name%s*:%s*([^\n]+)", modelAt)
    if model ~= nil then
        info.cpu, info.igpu = cleanCpu(model)
    end
    local memKb = tonumber(tostring(noctalia.readFile("/proc/meminfo") or "")
            :match("MemTotal:%s*(%d+)"))
    if memKb ~= nil then
        info.memory = ("%.1f GB"):format(memKb / 1048576)
    end
    local up = tonumber(tostring(noctalia.readFile("/proc/uptime") or "")
            :match("^(%d+)"))
    if up ~= nil then
        local days, hours = up // 86400, (up % 86400) // 3600
        local mins = (up % 3600) // 60
        info.uptime = days > 0 and ("%dd %dh %dm"):format(days, hours, mins)
                or ("%dh %dm"):format(hours, mins)
    end
    return info
end

-- GPU names from `lspci -mm`, asked once in the background: nil while it
-- runs, false when it cannot answer. Lines are cut with plain finds and
-- matched anchored, for the same CPU-budget reason as cpuinfo above.
local GPU_CLASSES = { '"VGA compatible controller"', '"3D controller"',
                      '"Display controller"' }
local gpuName = nil
local gpuRequested = false

local function parseGpus(out)
    local names = {}
    local pos = 1
    while pos <= #out do
        local nl = out:find("\n", pos, true) or (#out + 1)
        local line = out:sub(pos, nl - 1)
        pos = nl + 1
        for _, class in ipairs(GPU_CLASSES) do
            if line:find(class, 1, true) then
                local vendor, device = line:match('^%S+ "[^"]*" "([^"]*)" "([^"]*)"')
                if device ~= nil then
                    -- "HawkPoint1 [Radeon 760M / 780M Graphics]" -> the marketing name
                    local short = device:match("%[(.-)%]") or device
                    local brand = (vendor:find("NVIDIA", 1, true) and "NVIDIA")
                            or (vendor:find("Intel", 1, true) and "Intel")
                            or ((vendor:find("AMD", 1, true) or vendor:find("ATI", 1, true))
                                and "AMD")
                    names[#names + 1] = brand and (brand .. " " .. short) or short
                end
                break
            end
        end
    end
    return #names > 0 and names or nil
end

-- lspci names every model sharing the PCI id ("Radeon 760M / 780M
-- Graphics"); when the CPU names its integrated GPU and that model is one
-- of the listed ones, show the CPU's name. "/" is not always a list
-- ("RTX 4060 Max-Q / Mobile"), so anything else stays as lspci says.
local function resolveGpu(name, igpu)
    if igpu == nil or not name:find(" / ", 1, true) then return name end
    local token = igpu:match("%w*%d%w*")
    if token == nil or not name:find(token, 1, true) then return name end
    return (name:sub(1, 4) == "AMD " and "AMD " or "") .. igpu
end

local function requestGpu()
    if gpuRequested then return end
    gpuRequested = true
    local started = noctalia.runAsync({ "lspci", "-mm" }, function(result)
        gpuName = (result.exitCode == 0 and parseGpus(result.stdout or "")) or false
        if mode == MODE_PCINFO and noctalia.state.get("panelOpen") == true then
            render()
        end
    end, 5000)
    if not started then gpuName = false end
end

local function renderPcInfo()
    requestGpu()
    local info = pcInfo()
    local column = {}

    local body = {
        ui.glyph({ name = "device-desktop", size = 40, color = accentRole() }),
        ui.label({ text = info.host or "This PC", fontWeight = "bold",
                   color = "on_surface", fontSize = 15, maxLines = 1 }),
    }
    if info.os ~= nil then
        body[#body + 1] = ui.label({ text = info.os, color = "on_surface/0.5",
                                     fontSize = 12, maxLines = 1,
                                     maxWidth = 240 })
    end
    table.insert(column, ui.column({ key = "pc-id", gap = 6,
                                     align = "center", padding = 8 }, body))
    table.insert(column, ui.separator({ thickness = 1, spacing = 5,
                                        color = "on_surface/0.12" }))

    local rows = {}
    local gpu = nil
    if gpuName == nil then
        gpu = "…"
    elseif gpuName then
        local shown = {}
        for _, name in ipairs(gpuName) do
            shown[#shown + 1] = resolveGpu(name, info.igpu)
        end
        gpu = table.concat(shown, ", ")
    end
    for _, row in ipairs({ { "Kernel", info.kernel }, { "CPU", info.cpu },
                           { "GPU", gpu }, { "Memory", info.memory },
                           { "Uptime", info.uptime } }) do
        rows[#rows + 1] = infoRow(row[1], row[2] or "-")
    end
    table.insert(column, ui.scroll({ flexGrow = 1, width = "fill",
                                     gap = LIST_GAP }, rows))
    table.insert(column, ui.row({
        key = "pc-back", height = ROW_HEIGHT, align = "center",
        paddingH = ROW_PAD_H, radius = getRadius(ROW_RADIUS),
        fill = accentRole() .. "/0.10",
        onClick = function()
            noctalia.state.set("openMenu", "__logo__")
            syncFromState()
            render()
        end,
    }, { ui.glyph({ name = "chevron-left", color = accentRole(), size = 14 }),
         ui.label({ text = "Back", color = accentRole() }) }))

    panel.render(popColumn({ flexGrow = 1, gap = 4 }, column))
end

-- global so early helpers (activate) and event closures all see one render
function render()
    refreshRadiusScale()
    if (mode == MODE_APP or mode == MODE_ABOUT) and appName() == nil then
        -- Never leave the synthetic app menu open after its window vanished.
        panel.close()
        return
    end
    if mode == MODE_ABOUT then
        renderAbout()
        return
    end
    if mode == MODE_PCINFO then
        renderPcInfo()
        return
    end

    local items = currentItems()
    if items == nil or #items == 0 or
            (mode == MODE_MENU and noctalia.state.get("finder") ~= true and
                    data == nil) then
        local body = {
            ui.glyph({ name = "menu-2", size = 20, color = "on_surface/0.5" }),
        }
        local name = appName()
        if name ~= nil then
            table.insert(body, ui.label({
                text = name,
                fontWeight = "bold",
                color = "on_surface",
                fontSize = 14,
                maxLines = 1,
            }))
        end
        table.insert(body, ui.label({
            text = "No menu for this window",
            color = "on_surface/0.6",
            fontSize = 13,
        }))
        panel.render(popColumn({ padding = 20, gap = 10, align = "center" },
                               body))
        return
    end

    local column = {}

    -- identity strip above the synthetic surfaces (not Finder: the menu
    -- snapshot still names the last focused app)
    if mode ~= MODE_MENU and mode ~= MODE_FINDER and mode ~= MODE_LOGO and
            (nav == nil or #nav == 0) then
        table.insert(column, identityHeader())
        table.insert(column, ui.separator({ thickness = 1, spacing = 5,
                                            color = "on_surface/0.12" }))
    end

    if nav ~= nil and #nav > 0 then
        local label = depthLabels[#depthLabels] or ""
        local parentLabel = #depthLabels > 1 and depthLabels[#depthLabels - 1]
                or ""
        table.insert(column, ui.row({
            key = "back-row",
            height = ROW_HEIGHT,
            gap = 8,
            align = "center",
            radius = getRadius(ROW_RADIUS),
            fill = accentRole() .. "/0.10",
            paddingH = ROW_PAD_H,
            onClick = function()
                table.remove(nav)
                table.remove(depthLabels)
                selIndex = 1
                render()
            end,
        }, {
            ui.glyph({ name = "chevron-left", size = 14, color = accentRole() }),
            ui.label({ text = label, fontWeight = "semibold",
                       color = accentRole(), maxLines = 1 }),
            ui.box({ flexGrow = 1 }),
            ui.label({ text = parentLabel ~= "" and parentLabel or "Back",
                       color = "on_surface/0.45", fontSize = 11 }),
        }))
        table.insert(column, ui.separator({ thickness = 1, spacing = 5,
                                            color = "on_surface/0.12" }))
    end

    local rows = {}
    for index, item in ipairs(items) do
        rows[#rows + 1] = renderRow(item, index, items)
    end

    local scrollProps = {
        flexGrow = 1,
        width = "fill",
        gap = LIST_GAP,
    }
    local selected = items[selIndex]
    if selectable(selected) then
        -- Keep keyboard navigation in view as the selection crosses the
        -- viewport. Mouse-wheel scrolling remains available on the same list.
        scrollProps.revealKey = rowKey(selIndex)
    end
    table.insert(column, ui.scroll(scrollProps, rows))

    -- flexGrow bounds the column to the panel height; without it the
    -- ui.scroll below grows to its content and never scrolls
    panel.render(popColumn({ flexGrow = 1, gap = 4 }, column))
end

-- --------------------------------------------------------- keyboard input

local function itemsOrEmpty()
    local items = currentItems()
    return items or {}
end

local function moveSelection(steps)
    local items = itemsOrEmpty()
    local direction = steps > 0 and 1 or -1
    local count = math.min(math.abs(math.floor(steps)), #items)
    for _ = 1, count do
        local nextIndex = findSelectable(items, selIndex + direction, direction)
        if nextIndex == nil then break end
        selIndex = nextIndex
    end
    render()
end

local function navigateBack()
    if mode == MODE_ABOUT then
        returnToAppMenu()
        return
    end
    if nav ~= nil and #nav > 0 then
        table.remove(nav)
        table.remove(depthLabels)
        selIndex = 1
        hoverIndex = nil
        render()
    end
end

function onKey(chord, pressed)
    if not pressed then return end
    if mode == MODE_ABOUT then
        if chord == "Left" or chord == "BackSpace" then
            navigateBack()
        end
        return
    elseif mode == MODE_PCINFO then
        if chord == "Left" or chord == "BackSpace" then
            noctalia.state.set("openMenu", "__logo__")
            syncFromState()
            render()
        end
        return
    end
    local items = itemsOrEmpty()
    if chord == "Down" then
        moveSelection(1)
    elseif chord == "Up" then
        -- with nothing selected yet, Up starts from the bottom
        local prev = findSelectable(items, (selIndex == 0 and #items + 1 or selIndex) - 1, -1)
        if prev ~= nil then selIndex = prev end
        render()
    elseif chord == "Return" then
        if selectable(items[selIndex]) then
            activate(items[selIndex], selIndex)
        end
    elseif chord == "Right" then
        local item = items[selIndex]
        if item ~= nil and hasRealChildren(item) and item.enabled ~= false then
            activate(item, selIndex)
        end
    elseif chord == "Left" or chord == "BackSpace" then
        navigateBack()
    end
end

-- -------------------------------------------------------------- lifecycle

local function modeForLabel(label)
    if label == "__app__" then return MODE_APP end
    if label == "__about__" then return MODE_ABOUT end
    if label == "__overflow__" then return MODE_OVERFLOW end
    if label == "__finder__" then return MODE_FINDER end
    if label == "__logo__" then return MODE_LOGO end
    if label == "__pcinfo__" then return MODE_PCINFO end
    return MODE_MENU
end

-- assigns the forward-declared local above so early helpers see it
function syncFromState()
    local previous = data
    data = noctalia.state.get("menu")
    local selection = noctalia.state.get("openMenu")
    local finder = noctalia.state.get("finder") == true
    local nextMode = modeForLabel(selection)
    -- A new revision for the same window and stream only refreshes the rows;
    -- the open submenu and the selection survive it.
    local sameWindow = (previous ~= nil and data ~= nil and
        previous.epoch == data.epoch and previous.windowId ~= nil and
        previous.windowId == data.windowId)
    local inRecent = mode == MODE_LOGO and nextMode == MODE_LOGO and
        selection == lastSelection and finder == lastFinder and
        recentRoot ~= nil and nav ~= nil and #nav >= 1 and
        specialRoot ~= nil and childItems({ children = specialRoot })[nav[1]] == recentRoot
    local changed = (not sameWindow and (previous and previous.id) ~= (data and data.id)) or
        (previous and previous.windowId) ~= (data and data.windowId) or
        (previous and previous.epoch) ~= (data and data.epoch) or
        selection ~= lastSelection or finder ~= lastFinder
    lastSelection, lastFinder = selection, finder
    if inRecent then
        -- Keep an open Recent Items submenu intact across background app-menu changes.
        changed = false
    end
    if not inRecent and (nextMode ~= mode or changed or not navPathValid()) then
        mode = nextMode
        nav = {}
        depthLabels = {}
        selIndex = 0
        hoverIndex = nil
        inRecent = false
    end
    if mode == MODE_APP then
        specialRoot = buildAppMenu()
        if nav == nil then nav = {}; depthLabels = {}; selIndex = 0 end
    elseif mode == MODE_OVERFLOW then
        specialRoot = buildOverflowMenu()
        if nav == nil then nav = {}; depthLabels = {}; selIndex = 0 end
    elseif mode == MODE_FINDER then
        specialRoot = buildFinderMenu()
        if nav == nil then nav = {}; depthLabels = {}; selIndex = 0 end
    elseif mode == MODE_LOGO then
        if inRecent and specialRoot ~= nil then
            for _, row in ipairs(specialRoot) do
                if type(row) == "table" and row.view == "__app__" then
                    row.enabled = appName() ~= nil and noctalia.state.get("finder") ~= true
                end
            end
        else
            specialRoot = buildLogoMenu()
        end
        if nav == nil then nav = {}; depthLabels = {}; selIndex = 0 end
    else
        specialRoot = nil
        if nav == nil then
            nav = {}
            depthLabels = {}
            selIndex = 0
        end
        if #nav <= 1 then
            -- at the top level the widget's selected menu is authoritative,
            -- so clicking another label in the bar swaps the popup there
            local index = topIndexForLabel(selection)
            if nav[1] ~= index then
                nav = index and { index } or {}
                depthLabels = {}
                selIndex = 0
                hoverIndex = nil
            end
        end
    end
    -- Keep selection on a real, enabled action (not a separator or disabled
    -- heading) when menus change or a panel is opened.
    local items = currentItems()
    if items ~= nil and selIndex ~= 0 then
        selIndex = math.max(1, math.min(selIndex, math.max(1, #items)))
        if not selectable(items[selIndex]) then
            selIndex = findSelectable(items, selIndex, 1)
                    or findSelectable(items, selIndex - 1, -1)
                    or 0
        end
    end
end

function onOpen(_context)
    noctalia.state.set("panelOpen", true)
    iconCache = {}
    nav = nil
    depthLabels = {}
    selIndex = 0
    hoverIndex = nil
    startPop()
    panel.setNeedsFrameTick(popElapsed ~= nil)
    syncFromState()
    render()
end

function onFrameTick(deltaMs)
    if popElapsed == nil then
        panel.setNeedsFrameTick(false)
        return
    end
    popElapsed = popElapsed + (tonumber(deltaMs) or 16)
    if popElapsed >= popDuration then
        popElapsed = nil
        panel.setNeedsFrameTick(false)
    end
    render()
end

function onClose()
    noctalia.state.set("panelOpen", false)
    nav = nil
    depthLabels = {}
    hoverIndex = nil
    data = nil
    recentRoot = nil
    specialRoot = nil
    popElapsed = nil
    panel.setNeedsFrameTick(false)
end

noctalia.state.watch("menuScroll", function(value)
    if type(value) ~= "table" or
            noctalia.state.get("panelOpen") ~= true then
        return
    end
    local sequence = tonumber(value.sequence) or 0
    if sequence <= lastWheelSequence then return end
    lastWheelSequence = sequence
    local steps = tonumber(value.steps) or 0
    if steps ~= 0 then moveSelection(steps) end
end)

noctalia.state.watch("menu", function(_value)
    if data == nil then return end
    syncFromState()
    render()
end)

noctalia.state.watch("compatibility", function(_value)
    if data == nil then return end
    if mode == MODE_APP then
        specialRoot = buildAppMenu()
        render()
    end
end)

noctalia.state.watch("nativeExporters", function(_value)
    if data == nil then return end
    if mode == MODE_APP then
        specialRoot = buildAppMenu()
        render()
    elseif mode == MODE_FINDER then
        specialRoot = buildFinderMenu()
        render()
    end
end)

noctalia.state.watch("openMenu", function(_value)
    if data == nil then return end
    local inSubmenu = nav ~= nil and #nav >= 2
    syncFromState()
    if mode == MODE_MENU and inSubmenu then
        -- an explicit menu switch from the bar resets navigation
        local index = topIndexForLabel(noctalia.state.get("openMenu"))
        nav = index and { index } or {}
        depthLabels = {}
        selIndex = 0
        hoverIndex = nil
    end
    render()
end)

noctalia.state.watch("window", function(_value)
    -- Filtering may shift row indices when a window becomes unavailable.
    if data ~= nil and (mode == MODE_MENU or mode == MODE_ABOUT) then
        if mode == MODE_MENU and availableOnly() then
            nav = nil; selIndex = 0; hoverIndex = nil; depthLabels = {}
        end
        syncFromState()
        render()
    end
end)

noctalia.state.watch("overflow", function(value)
    if data and mode == MODE_OVERFLOW and value and value.id == data.id and
            value.epoch == data.epoch then
        nav = {}; depthLabels = {}; selIndex = 0; hoverIndex = nil
        syncFromState()
        render()
    end
end)

noctalia.state.watch("finder", function(_value)
    if noctalia.state.get("panelOpen") == true then
        -- A desktop transition must not reinterpret a real app's popup.
        panel.close()
    end
end)

local function refreshForConfigChange()
    iconCache = {}
    if noctalia.state.get("panelOpen") == true then
        local selection = noctalia.state.get("openMenu")
        if type(selection) == "string" and selection:sub(1, 2) ~= "__" and
                topIndexForLabel(selection) == nil then
            panel.close()
            return
        end
        nav = nil; selIndex = 0; hoverIndex = nil; depthLabels = {}
        syncFromState()
        render()
    end
end

noctalia.state.watch("configRev", function(_value)
    refreshForConfigChange()
end)

noctalia.state.watch("appearanceConfig", function(_value)
    refreshForConfigChange()
end)

-- the bar widget is about to open the popup on openMenu: render it now, so
-- the shell sizes the content-fitted popup from this tree on its first frame
-- instead of the previous menu's, then tell the widget it may open
noctalia.state.watch("prepareMenu", function(token)
    iconCache = {}
    nav = nil
    depthLabels = {}
    selIndex = 0
    hoverIndex = nil
    -- the pre-rendered tree is the pop's first frame, not the settled menu
    startPop()
    syncFromState()
    render()
    noctalia.state.set("panelPrepared", token)
end)

-- lets the widget know a panel script is running to answer prepareMenu
noctalia.state.set("panelReady", true)
