--!nonstrict
-- widget.luau - the bar menu bar for amancode22/global-menu
--
-- Renders the focused application's name plus one label per top-level
-- menu, the way a native macOS menu bar behaves. Clicking the app name
-- opens the application menu (About / window controls / Quit); clicking
-- a label opens (or switches, or closes) the shared popup panel, which
-- reads the selection from the plugin state channel.

-- entry chunks resolve require from the plugin root, not this folder
local AppMenu = require("./entries/appmenu.luau")
local Finder = require("./entries/finder.luau")
local MenuTree = require("./entries/menutree.luau")

local PANEL_ID = "amancode22/global-menu:menu"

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

-- The app name takes the highlight_color setting's role; the bar's pills
-- tint on hover only, so the highlight_style setting applies to the popup.
local ACCENT_ROLES = { primary = true, secondary = true, tertiary = true }

local function accentRole()
    local role = noctalia.getConfig("highlight_color")
    if ACCENT_ROLES[role] then return role end
    return "primary"
end

-- reserved openMenu labels the popup panel understands
local APP_MENU = "__app__"
local OVERFLOW_MENU = "__overflow__"
local FINDER_MENU = "__finder__"
local LOGO_MENU = "__logo__"

-- bar pill under the pointer (its ui key) and its tint
local hoverKey = nil
local HOVER_FILL = "on_surface/0.12"

local data = nil        -- last published menu snapshot
local openMenu = nil    -- what the panel shows: a menu label or a reserved one

-- "Finder" mode: no window is activated (an empty workspace). Our own popup
-- also deactivates the app, but only while panelOpen is already set, so a
-- desktop edge with the popup closed is trusted at once. After the popup
-- closes the display is kept until the app's reactivation (or a fresh edge)
-- decides; PANEL_CLOSE_GRACE_MS is only a backstop for when none arrives,
-- e.g. Minimize from the popup with no other window to focus
local PANEL_CLOSE_GRACE_MS = 1000
local desktop = false
local panelClosedAt = 0
local finderShown = false

-- a close+reopen round in flight (re-anchoring the popup under a newly
-- clicked label); if the reopen gets lost, update() tries once more
local pendingReopenSince = nil
local REOPEN_GRACE_MS = 800
local TICK_MS = 250

-- bar fitting: a bar widget has no width to read, so the strip is
-- budgeted from the output's logical width and the pills are measured
-- with conservative per-character estimates. Labels that would overflow
-- move under a » button instead of being cut off by the bar edge.
local PILL_PAD_H = 7        -- matches the pill padding below
-- space between pills; the menu_spacing widget setting, default 8
local function pillGap()
    local gap = tonumber(noctalia.getConfig("menu_spacing")) or 8
    return math.clamp(gap, 0, 40)
end
local CHAR_NARROW = 7.4     -- average px per Latin character
local CHAR_WIDE = 13.0      -- CJK / fullwidth codepoints
local lastOverflowKey = nil

-- ---------------------------------------------------------------- helpers

local function visibleMenus()
    -- the decorative Finder menus stay even with "Available menus only" on
    local tree = finderShown and Finder.menus
            or MenuTree.visible(data ~= nil and data.tree or nil,
                                noctalia.getConfig("available_menus_only") == true)
    if tree == nil then return {} end
    if finderShown then
        local labels = {}
        for _, node in ipairs(tree) do labels[#labels + 1] = node.label end
        return labels
    end
    if data ~= nil and (data.app or "") ~= "" then
        -- every focused app gets a Window menu, like on macOS
        tree = MenuTree.withWindow(tree, {})
    end
    local labels = {}
    -- the app's own menu lives under the app-name pill; it stays a bar
    -- label only when that pill is hidden
    local mergeAppMenu = noctalia.getConfig("show_app_name") ~= false
    for _, node in ipairs(tree) do
        if type(node) == "table" and node.separator ~= true and
                node.label ~= nil and node.label ~= "" and
                not (mergeAppMenu and AppMenu.isAppMenu(node, data)) then
            table.insert(labels, node.label)
        end
    end
    -- 0 (the default) shows every top-level menu; the width budget below
    -- decides what fits, so labels are only dropped when a cap is set on
    -- purpose
    local maxMenus = tonumber(noctalia.getConfig("max_menus")) or 0
    if maxMenus > 0 then
        while #labels > maxMenus do
            table.remove(labels)
        end
    end
    return labels
end

local function appName()
    if finderShown then return "Finder" end
    if data == nil then return nil end
    if data.appName ~= nil and data.appName ~= "" then return data.appName end
    if data.app ~= nil and data.app ~= "" then return data.app end
    if data.title ~= nil and data.title ~= "" then return data.title end
    return nil
end

-- icon_scale widget setting: the logo glyph or image relative to the default
-- glyph size, like the taskbar's Icon Scale. The bar's content scale is
-- applied by the shell on top of the logical px returned here
local LOGO_BASE_SIZE = 16   -- Noctalia's Style::baseGlyphSize
local function logoSize()
    local scale = math.clamp(tonumber(noctalia.getConfig("icon_scale")) or 1, 0.1, 2)
    return math.max(1, math.round(LOGO_BASE_SIZE * scale))
end

-- the logo_icon widget setting; an empty value hides the logo
local function logoIcon()
    local name = noctalia.getConfig("logo_icon")
    if name == nil then return "brand-apple-filled" end
    name = tostring(name)
    return name ~= "" and name or nil
end

-- the logo_image widget setting: a picture that replaces the glyph
local function logoImage()
    local path = noctalia.getConfig("logo_image")
    if path == nil or tostring(path) == "" then return nil end
    return tostring(path)
end

-- the logo_image_colorize widget setting: tint the custom image with the
-- host's foreground icon colour (plugin API 62+)
local function logoImageColorize()
    return noctalia.getConfig("logo_image_colorize") == true
end

local function showAppName()
    if noctalia.getConfig("show_app_name") == false then return false end
    return appName() ~= nil
end

-- text width in logical px; utf8 codepoint aware (CJK reads wider), with
-- a plain byte-count fallback when utf8 is unavailable
local function textWidth(text, bold)
    local w = 0
    local counted = false
    if utf8 ~= nil and utf8.codes ~= nil then
        pcall(function()
            for _, code in utf8.codes(text or "") do
                if code >= 0x2E80 then
                    w = w + CHAR_WIDE
                else
                    w = w + CHAR_NARROW
                end
            end
            counted = true
        end)
    end
    if not counted then w = #(text or "") * CHAR_NARROW end
    if bold then w = w * 1.08 end
    return w
end

local function pillWidth(text, bold)
    return PILL_PAD_H * 2 + textWidth(text, bold)
end

-- the width the menu strip may occupy: an explicit bar_max_width wins;
-- otherwise half of this bar's output width in logical px, clamped
local function barBudget()
    if barWidget.isVertical() then return nil end
    local cfg = tonumber(noctalia.getConfig("bar_max_width")) or 0
    if cfg > 0 then return cfg end

    local logical = nil
    local outName = nil
    pcall(function() outName = barWidget.outputName() end)
    local outputs = nil
    pcall(function() outputs = noctalia.outputs() end)
    if type(outputs) == "table" then
        for _, output in ipairs(outputs) do
            if type(output) == "table" and output.width ~= nil and
                    (outName == nil or output.name == outName) then
                local scale = tonumber(output.scale) or 1
                if scale < 1 then scale = 1 end
                logical = (tonumber(output.width) or 0) / scale
                break
            end
        end
    end
    if logical == nil or logical <= 0 then return 640 end
    return math.clamp(logical * 0.5, 300, 1000)
end

-- split the menus into labels that fit and labels that overflow
local function layoutLabels()
    local menus = visibleMenus()
    local budget = barBudget()
    if budget == nil then return menus, {} end

    local used = 0
    if logoIcon() ~= nil or logoImage() ~= nil then
        used = PILL_PAD_H * 2 + logoSize() + pillGap()
    end
    if showAppName() and appName() ~= nil then
        used = used + pillWidth(appName(), true) + pillGap()
    end

    local visible = {}
    local overflow = {}
    for index, label in ipairs(menus) do
        local w = pillWidth(label, false) + pillGap()
        if #visible > 0 and used + w > budget then
            for tail = index, #menus do
                table.insert(overflow, menus[tail])
            end
            break
        end
        used = used + w
        table.insert(visible, label)
    end
    return visible, overflow
end

-- The popup's height fits its rows, and the shell sizes it from the tree the
-- panel script rendered last. Opened straight away it would show the previous
-- menu's height and then animate to the new one, so the panel renders the
-- requested menu first (prepareMenu) and acknowledges (panelPrepared); only
-- then is the popup opened. Before the panel script has ever run there is no
-- one to answer, so the very first open goes ahead at once.
local PREPARE_TIMEOUT_MS = 200
local prepareSeq = 0
local pendingOpen = nil   -- { seq, since } while waiting for panelPrepared

-- ui key of the pill each menu opens from, filled by render(): the popup is
-- centered under that pill (togglePanel anchor, plugin API 61) instead of at
-- the pointer. Older shells ignore the option and fall back to the pointer
local menuPillKeys = {}

local function pillKeyFor(menu)
    if menu == LOGO_MENU then return "logo" end
    if menu == APP_MENU or menu == FINDER_MENU then return "app-name" end
    if menu == OVERFLOW_MENU then return "menu-more" end
    return menu ~= nil and menuPillKeys[menu] or nil
end

-- open (or reopen) the popup under the pill of the menu it shows
local function togglePanelAtPill()
    local key = pillKeyFor(openMenu)
    noctalia.togglePanel(PANEL_ID, key ~= nil and { anchor = key } or nil)
end

local function openPrepared()
    if pendingOpen == nil then return end
    pendingOpen = nil
    if noctalia.state.get("panelOpen") ~= true then
        togglePanelAtPill()
        return
    end
    pendingReopenSince = noctalia.nowMs()
    noctalia.togglePanel(PANEL_ID)     -- close it where it stands...
    togglePanelAtPill()                -- ...and reopen under the clicked pill
end

-- point the popup at a menu and make sure it is open. When it is already
-- open we close it and reopen right away, so the shell re-anchors it under
-- the freshly clicked label instead of leaving it where it was standing
local function showMenu(label)
    openMenu = label
    noctalia.state.set("openMenu", label)
    if pendingReopenSince ~= nil then
        -- a reopen is still in flight; it will land showing this menu
        return
    end
    pendingOpen = { since = noctalia.nowMs() }
    if noctalia.state.get("panelReady") ~= true then
        openPrepared()
        return
    end
    -- unique across widget instances (one per bar) and widget rebuilds
    prepareSeq = prepareSeq + 1
    pendingOpen.token = tostring(noctalia.nowMs()) .. "-" .. tostring(prepareSeq)
    noctalia.state.set("prepareMenu", pendingOpen.token)
end

-- clicking a label: open the panel, switch its menu, or close it again
local function onMenuClick(label)
    local panelOpen = noctalia.state.get("panelOpen") == true
    if panelOpen and openMenu == label then
        noctalia.togglePanel(PANEL_ID)          -- closes the popup
        return
    end
    showMenu(label)
end

-- clicking the app name behaves like macOS: it opens the application's
-- own menu (About, Minimize, Maximize, Resize, Quit), or closes the popup
-- when that menu is already showing
local function openOrToggle()
    local target = finderShown and FINDER_MENU or APP_MENU
    local panelOpen = noctalia.state.get("panelOpen") == true
    if panelOpen and openMenu == target then
        noctalia.togglePanel(PANEL_ID)          -- closes the popup
        return
    end
    showMenu(target)
end

-- returns true when the Finder state flipped; fresh = desktop just turned on
local function updateFinder(fresh)
    local was = finderShown
    if not desktop then
        finderShown = false
    elseif data ~= nil and (data.app == nil or data.app == "") then
        -- no focused window at all (its last window closed): no ambiguity
        finderShown = true
    elseif noctalia.state.get("panelOpen") ~= true and (fresh or
            noctalia.nowMs() - panelClosedAt >= PANEL_CLOSE_GRACE_MS) then
        finderShown = true
    end
    if was ~= finderShown then
        -- the popup reads this to show the Finder menus, not the stale app's
        noctalia.state.set("finder", finderShown)
    end
    return was ~= finderShown
end

function onClick()
    openOrToggle()
end

-- ----------------------------------------------------------------- render

local function render()
    refreshRadiusScale()
    local name = appName()
    local logo = logoIcon()
    local logoImg = logoImage()
    if logo == nil and logoImg == nil and name == nil and #visibleMenus() == 0 then
        barWidget.setVisible(false)
        return
    end

    local container = barWidget.isVertical() and ui.column or ui.row
    local visible, overflow = layoutLabels()
    local children = {}
    menuPillKeys = {}

    -- a bar pill: hover tints its background like macOS; opening a menu
    -- changes nothing, so text keeps its normal color
    local function pill(key, onClick, tooltip, child)
        return ui.row({
            key = key,
            gap = 0,
            align = "center",
            paddingH = PILL_PAD_H,
            radius = getRadius(6),
            fill = hoverKey == key and HOVER_FILL or nil,
            onClick = onClick,
            onHover = function(state)
                if state == "true" then
                    hoverKey = key
                elseif hoverKey == key then
                    hoverKey = nil
                else
                    return
                end
                render()
            end,
            tooltip = tooltip,
        }, { child })
    end

    if logo ~= nil or logoImg ~= nil then
        -- the system menu (About This PC), like the Apple menu on macOS;
        -- a custom image wins over the glyph
        local mark = logoImg ~= nil
                and ui.image({ path = logoImg, width = logoSize(), height = logoSize(),
                               fit = "contain", colorize = logoImageColorize() })
                or ui.glyph({ name = logo, size = logoSize(), color = "on_surface" })
        table.insert(children, pill("logo", function() onMenuClick(LOGO_MENU) end,
                "About This PC", mark))
    end

    if showAppName() then
        local tooltip = not finderShown and data ~= nil and data.title or nil
        if tooltip == nil or tooltip == "" then tooltip = name end
        table.insert(children, pill("app-name", function() openOrToggle() end, tooltip,
                ui.label({ text = name, fontWeight = "bold", color = accentRole() })))
    end

    for index, label in ipairs(visible) do
        local key = "menu-" .. tostring(index) .. "-" .. label
        menuPillKeys[label] = key
        table.insert(children, pill(key, function() onMenuClick(label) end, label,
                ui.label({ text = label, color = "on_surface" })))
    end

    if #overflow > 0 then
        -- everything that did not fit stays reachable under »
        table.insert(children, pill("menu-more", function() onMenuClick(OVERFLOW_MENU) end,
                "More menus",
                ui.glyph({ name = "chevrons-right", size = 14, color = "on_surface/0.6" })))
    end

    -- publish the overflowed labels for the panel's » surface
    local overflowKey = table.concat(overflow, "\n")
    if overflowKey ~= lastOverflowKey then
        lastOverflowKey = overflowKey
        noctalia.state.set("overflow", #overflow > 0 and overflow or nil)
    end

    barWidget.setVisible(true)
    barWidget.render(container({ gap = pillGap(), align = "center" }, children))
end

-- ------------------------------------------------------------- wiring

noctalia.state.watch("menu", function(value)
    data = value
    updateFinder()   -- an emptied focus (last window closed) means Finder
    if data ~= nil then
        -- a fresh application may not contain the remembered selection;
        -- follow macOS and land on the application menu instead
        -- reserved "__..." surfaces (app, about, logo, overflow, ...) are
        -- not app menus and must survive a menu refresh
        if openMenu == nil or openMenu:sub(1, 2) ~= "__" then
            local known = false
            for _, label in ipairs(visibleMenus()) do
                if label == openMenu then
                    known = true
                    break
                end
            end
            if not known then
                openMenu = APP_MENU
                noctalia.state.set("openMenu", APP_MENU)
            end
        end
    end
    render()
end)

noctalia.state.watch("openMenu", function(value)
    if value ~= nil then openMenu = value end
    -- re-render so the lit pill follows what the popup now shows
    render()
end)

-- opening/closing the popup lights or dims the active label's pill; the
-- open event also settles a close+reopen round
noctalia.state.watch("panelOpen", function(value)
    if value == true then
        pendingReopenSince = nil
    else
        panelClosedAt = noctalia.nowMs()
    end
    render()
end)

-- a plugin setting changed (the service bumps this): re-render with it
noctalia.state.watch("configRev", function(_value)
    render()
end)

noctalia.state.watch("desktop", function(value)
    local now = value == true
    local fresh = now and not desktop
    desktop = now
    if updateFinder(fresh) then render() end
end)

-- the panel rendered the requested menu: open it now at its final height
noctalia.state.watch("panelPrepared", function(value)
    if pendingOpen ~= nil and pendingOpen.token ~= nil and value == pendingOpen.token then
        openPrepared()
    end
end)

-- self-healing for the close+reopen round: if the reopen request was lost
-- the popup would stay closed, so try exactly once more after a grace period
function update()
    if desktop ~= finderShown and updateFinder() then render() end
    -- backstop for a lost panelPrepared: open anyway rather than never
    if pendingOpen ~= nil and noctalia.nowMs() - pendingOpen.since > PREPARE_TIMEOUT_MS then
        openPrepared()
    end
    if pendingReopenSince == nil then return end
    if noctalia.state.get("panelOpen") == true then
        pendingReopenSince = nil
        return
    end
    if noctalia.nowMs() - pendingReopenSince > REOPEN_GRACE_MS then
        pendingReopenSince = nil
        togglePanelAtPill()
    end
end

noctalia.setUpdateInterval(TICK_MS)

-- state.watch only reports later changes, and the shell rebuilds this
-- widget on every settings change; start from what the service already
-- published so the bar does not go blank until the next focus change
data = noctalia.state.get("menu")
openMenu = noctalia.state.get("openMenu")
desktop = noctalia.state.get("desktop") == true
updateFinder(desktop)
noctalia.state.set("finder", finderShown)
render()
