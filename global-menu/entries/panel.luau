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

-- entry chunks resolve require from the plugin root, not this folder
local AppMenu = require("./entries/appmenu.luau")
local Finder = require("./entries/finder.luau")
local Icons = require("./entries/icons.luau")
local MenuTree = require("./entries/menutree.luau")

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
local selIndex = 0        -- keyboard selection; 0 = none, so menus open unhighlighted like macOS
local hoverIndex = nil    -- pointer-hovered item within the visible items
local specialRoot = nil   -- synthetic item list for app/overflow surfaces

-- defined near the bottom; activate() and view callbacks below call it
local syncFromState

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
        local t = math.clamp(popElapsed / popDuration, 0, 1)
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

local function postCommand(body)
    local port = getPort()
    if port == nil then return end
    noctalia.http({
        url = "http://127.0.0.1:" .. tostring(port) .. "/cmd",
        method = "POST",
        headers = {
            "Content-Type: application/json",
            "X-GlobalMenu-Token: " .. getToken(),
        },
        body = noctalia.json.encode(body),
    }, function() end)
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

-- look for the application's own Quit/Exit item (top-level menus only);
-- activating it quits the app even when it hides to a tray on close
local function findQuitKey()
    if data == nil or data.tree == nil then return nil end
    for _, top in ipairs(data.tree) do
        if type(top) == "table" and top.children ~= nil then
            for _, child in ipairs(top.children) do
                if type(child) == "table" and child.separator ~= true then
                    local lab = tostring(child.label or ""):lower()
                    if lab == "quit" or lab == "exit" or
                            lab:sub(1, 5) == "quit " or lab:sub(1, 5) == "exit " then
                        return child.key or child.label
                    end
                end
            end
        end
    end
    return nil
end

-- --------------------------------------------- synthetic app menu surface

local function buildAppMenu()
    local name = appName() or "Application"
    local feats = features()
    local tl = feats.toplevels == true

    local items = {}
    items[#items + 1] = { label = "About " .. name, view = "__about__",
                          fontWeight = "bold" }
    items[#items + 1] = { separator = true }

    -- merge the app's own menu (hidden from the bar) right under About;
    -- its real tree nodes activate through the daemon like any menu item.
    -- Its Quit is left out: the Quit row below already activates it
    local quitKey = findQuitKey()
    local merged = false
    for _, top in ipairs(MenuTree.visible(data ~= nil and data.tree or nil, availableOnly()) or {}) do
        if AppMenu.isAppMenu(top, data) then
            -- its window controls belong to the Window menu
            for _, child in ipairs(MenuTree.stripControls(childItems(top))) do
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
        items[#items + 1] = { label = "Quit " .. name,
                              action = { cmd = "window", action = "quit" },
                              enabled = tl }
    end
    return items
end

local function buildOverflowMenu()
    local list = noctalia.state.get("overflow")
    local items = {}
    if type(list) == "table" then
        for _, label in ipairs(list) do
            if type(label) == "string" and label ~= "" then
                items[#items + 1] = { label = label, openMenuLabel = label }
            end
        end
    end
    return items
end

-- the Apple-menu equivalent, on Noctalia's own commands. Restart, Shut
-- Down and Log Out run on the first click (the IPC asks no confirmation);
-- the "..." in their labels is only the macOS look
local function session(action)
    return { "noctalia", "msg", "session", action }
end


local function buildLogoMenu()
    local user = noctalia.getenv("USER")
    local logOut = (user ~= nil and user ~= "") and ("Log Out " .. user .. "...") or "Log Out..."
    return {
        { label = "About This PC", glyph = "device-desktop", view = "__pcinfo__" },
        { separator = true },
        { label = "System Settings...", glyph = "settings",
          run = { "noctalia", "msg", "settings-open" } },
        { separator = true },
        { label = "Sleep", glyph = "moon", run = session("suspend") },
        { label = "Restart...", glyph = "reload", run = session("reboot") },
        { label = "Shut Down...", glyph = "power", run = session("shutdown") },
        { separator = true },
        { label = "Lock Screen", glyph = "lock", run = session("lock") },
        { label = logOut, glyph = "user", run = session("logout") },
    }
end

-- the freedesktop Trash of the user's home
local function trashDir()
    local data = noctalia.getenv("XDG_DATA_HOME")
    if data == nil or data == "" then
        data = (noctalia.getenv("HOME") or "") .. "/.local/share"
    end
    return data .. "/Trash/files"
end

local function buildFinderMenu()
    return {
        -- the home folder in the user's default file manager (inode/directory)
        { label = "New Finder Window", glyph = "folder",
          run = { "xdg-open", noctalia.getenv("HOME") or "." } },
        { label = "Preferences...", glyph = "settings",
          run = { "noctalia", "msg", "settings-open" } },
        { separator = true },
        -- opens the Trash in the file manager to review and empty it there,
        -- never deletes from the menu. The folder path, not trash:///, works
        -- with every file manager (few register the trash: scheme)
        { label = "Empty Trash...", glyph = "trash", run = { "xdg-open", trashDir() } },
    }
end

-- the top-level menus the bar shows: the decorative Finder menus on an
-- empty desktop (the widget publishes "finder"), else the app's tree
local function menuTree()
    -- read through MenuTree so "Available menus only" hides disabled items
    -- the decorative Finder menus stay even with "Available menus only" on
    if noctalia.state.get("finder") == true then
        return Finder.menus
    end
    local tree = MenuTree.visible(data ~= nil and data.tree or nil, availableOnly())
    if tree ~= nil and data ~= nil and (data.app or "") ~= "" then
        -- the window controls, with live checkmarks, in a Window menu
        local feats, win = features(), windowState()
        tree = MenuTree.withWindow(tree, {
            toplevels = feats.toplevels == true,
            fullscreenSupported = feats.fullscreen == true,
            maximized = win.maximized == true,
            minimized = win.minimized == true,
            fullscreen = win.fullscreen == true,
        })
    end
    return tree
end

-- raw position of a top-level menu in the tree, separators included -
-- the same index space the nav stack and the keyboard selection use
local function topIndexForLabel(label)
    local tree = menuTree()
    if tree == nil then return 1 end
    if label ~= nil and label ~= "" then
        local seen = 0
        for _, node in ipairs(tree) do
            if type(node) == "table" then
                seen = seen + 1
                if node.label == label then
                    return seen
                end
            end
        end
    end
    return 1
end

-- resolve the current nav stack to the list of visible items
local function surfaceRoot()
    if mode == MODE_APP or mode == MODE_OVERFLOW or mode == MODE_FINDER or
            mode == MODE_LOGO then
        return specialRoot
    end
    return menuTree()
end

local function currentItems()
    local root = surfaceRoot()
    if root == nil then return nil end
    local node = { children = root, label = "" }
    local items = root
    -- nav holds the same raw indices the renderer and the keyboard
    -- selection use: positions in each level's child list, separators
    -- included
    for level, index in ipairs(nav or {}) do
        local chosen = childItems(node)[index]
        if chosen == nil or chosen.separator == true then
            -- the tree changed under us; clamp back to the top level
            nav = nil
            if mode == MODE_APP then specialRoot = buildAppMenu() end
            if mode == MODE_OVERFLOW then specialRoot = buildOverflowMenu() end
            if mode == MODE_FINDER then specialRoot = buildFinderMenu() end
            if mode == MODE_LOGO then specialRoot = buildLogoMenu() end
            root = surfaceRoot()
            if root == nil then return nil end
            nav = {}
            return root
        end
        node = chosen
        items = childItems(node)
    end
    return items
end

-- ------------------------------------------------------------- activation

local function activate(item, index)
    if item == nil or item.separator == true then return end
    selIndex = index
    if hasRealChildren(item) then
        -- enter the submenu
        table.insert(nav, selIndex)
        selIndex = 0
        render()
        return
    end
    if item.enabled == false then return end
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
    if item.run ~= nil then
        -- a shell-side command (Settings, session actions)
        noctalia.runAsync(item.run)
        panel.close()
        return
    end
    if item.action ~= nil then
        -- synthetic command: window control or app-menu action
        postCommand(item.action)
        panel.close()
        return
    end
    postCommand({ cmd = "activate", key = item.key or item.label or "" })
    panel.close()
end

-- ----------------------------------------------------------------- render

local function renderRow(item, index, items)
    if item.separator == true then
        return ui.separator({ thickness = 1, spacing = 4,
                              color = "on_surface/0.12",
                              orientation = "horizontal" })
    end

    local enabled = item.enabled ~= false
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
        lead = ui.glyph({ name = "check", size = 14,
                          color = enabled and (onSolid and litForeground() or accentRole())
                                  or "on_surface/0.4" })
    else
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

    -- push the submenu chevron to the row's right edge
    if navigable then
        table.insert(row, ui.box({ flexGrow = 1 }))
    end

    if navigable then
        table.insert(row, ui.glyph({
            name = "chevron-right", size = 13,
            color = hintColor,
        }))
    end

    return ui.row({
        key = "it-" .. tostring(#(nav or {})) .. "-" .. tostring(index),
        height = ROW_HEIGHT,
        gap = ROW_GAP,
        align = "center",
        radius = getRadius(ROW_RADIUS),
        fill = fill,
        paddingH = ROW_PAD_H,
        onClick = function() activate(item, index) end,
        onHover = function(state)
            if state == "true" then
                if hoverIndex ~= index then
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
    if source == "gtk" then return "GTK menu bar" end
    if source == "shortcut" then return "Shortcut mapping" end
    if source == "fallback" then return "Built-in fallback" end
    return "None"
end

-- the App Info view reached from the application menu's About row
local function renderAbout()
    local name = appName() or "Application"

    local column = {}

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

    panel.render(popColumn({ flexGrow = 1, gap = 4 }, column))
end

-- global so early helpers (activate) and event closures all see one render
function render()
    refreshRadiusScale()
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

    local rows = {}
    local maxItems = 400
    for index, item in ipairs(items) do
        if index > maxItems then break end
        rows[#rows + 1] = renderRow(item, index, items)
    end

    table.insert(column, ui.scroll({ flexGrow = 1, width = "fill",
                                     gap = LIST_GAP }, rows))

    -- flexGrow bounds the column to the panel height; without it the
    -- ui.scroll below grows to its content and never scrolls
    panel.render(popColumn({ flexGrow = 1, gap = 4 }, column))
end

-- --------------------------------------------------------- keyboard input

local function itemsOrEmpty()
    local items = currentItems()
    return items or {}
end

function onKey(chord, pressed)
    if not pressed then return end
    if mode == MODE_ABOUT or mode == MODE_PCINFO then
        -- the info view has no selectable rows; Left/Return would land on
        -- the real menu tree underneath, so swallow everything
        return
    end
    local items = itemsOrEmpty()
    if chord == "Down" then
        local next = selIndex + 1
        while next <= #items and items[next].separator == true do
            next = next + 1
        end
        if next <= #items then selIndex = next end
        render()
    elseif chord == "Up" then
        -- with nothing selected yet, Up starts from the bottom
        local prev = (selIndex == 0 and #items + 1 or selIndex) - 1
        while prev >= 1 and items[prev].separator == true do
            prev = prev - 1
        end
        if prev >= 1 then selIndex = prev end
        render()
    elseif chord == "Return" then
        activate(items[selIndex], selIndex)
    elseif chord == "Right" then
        local item = items[selIndex]
        if item ~= nil and hasRealChildren(item) and item.enabled ~= false then
            activate(item, selIndex)
        end
    elseif chord == "Left" then
        if nav ~= nil and #nav > 0 then
            table.remove(nav)
            selIndex = 0
            render()
        end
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
    data = noctalia.state.get("menu")
    local selection = noctalia.state.get("openMenu")
    local nextMode = modeForLabel(selection)
    if nextMode ~= mode then
        mode = nextMode
        nav = {}
        selIndex = 0
        hoverIndex = nil
    end
    if mode == MODE_APP then
        specialRoot = buildAppMenu()
        if nav == nil then nav = {}; selIndex = 0 end
    elseif mode == MODE_OVERFLOW then
        specialRoot = buildOverflowMenu()
        if nav == nil then nav = {}; selIndex = 0 end
    elseif mode == MODE_FINDER then
        specialRoot = buildFinderMenu()
        if nav == nil then nav = {}; selIndex = 0 end
    elseif mode == MODE_LOGO then
        specialRoot = buildLogoMenu()
        if nav == nil then nav = {}; selIndex = 0 end
    else
        specialRoot = nil
        if nav == nil then
            nav = {}
            selIndex = 0
        end
        if #nav <= 1 then
            -- at the top level the widget's selected menu is authoritative,
            -- so clicking another label in the bar swaps the popup there
            local index = topIndexForLabel(selection)
            if nav[1] ~= index then
                nav = { index }
                selIndex = 0
                hoverIndex = nil
            end
        end
    end
    -- clamp selection
    local items = currentItems()
    if items ~= nil and selIndex > #items then
        selIndex = 0
    end
end

function onOpen(_context)
    noctalia.state.set("panelOpen", true)
    nav = nil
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
    hoverIndex = nil
    data = nil
    popElapsed = nil
    panel.setNeedsFrameTick(false)
end

noctalia.state.watch("menu", function(_value)
    if data == nil then return end
    syncFromState()
    render()
end)

noctalia.state.watch("openMenu", function(_value)
    if data == nil then return end
    local inSubmenu = nav ~= nil and #nav >= 2
    syncFromState()
    if mode == MODE_MENU and inSubmenu then
        -- an explicit menu switch from the bar resets navigation
        nav = { topIndexForLabel(noctalia.state.get("openMenu")) }
        selIndex = 0
        hoverIndex = nil
    end
    render()
end)

noctalia.state.watch("window", function(_value)
    -- window state drives the Window menu's checkmarks and enabled rows
    if data ~= nil and (mode == MODE_MENU or mode == MODE_ABOUT) then
        syncFromState()
        render()
    end
end)

-- the bar widget is about to open the popup on openMenu: render it now, so
-- the shell sizes the content-fitted popup from this tree on its first frame
-- instead of the previous menu's, then tell the widget it may open
noctalia.state.watch("prepareMenu", function(token)
    nav = nil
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
