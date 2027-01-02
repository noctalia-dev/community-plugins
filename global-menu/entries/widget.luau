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
local Desktop = require("./entries/desktop.luau")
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

local function litFill(alpha)
    if noctalia.getConfig("highlight_style") == "solid" then return accentRole() end
    return accentRole() .. "/" .. alpha
end

local function litForeground()
    if noctalia.getConfig("highlight_style") == "solid" then return "on_" .. accentRole() end
    return accentRole()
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

-- a close+reopen round in flight (switching the popup to a newly clicked
-- menu); if the reopen gets lost, update() tries once more
local pendingReopenSince = nil
local REOPEN_GRACE_MS = 800
local TICK_MS = 250
local wheelSequence = tonumber(noctalia.state.get("menuScrollSequence")) or 0

-- bar fitting: a bar widget has no width to read, so the strip is
-- budgeted from the output's logical width and the pills are measured
-- with conservative per-character estimates. Labels that would overflow
-- move under a » button instead of being cut off by the bar edge.
local PILL_PAD_H = 7        -- matches the pill padding below
-- space between pills; the menu_spacing widget setting, default 8
local function pillGap()
    local gap = tonumber(noctalia.getConfig("menu_spacing")) or 8
    return math.max(0, math.min(gap, 40))
end
local CHAR_NARROW = 8.0     -- average px per Latin character
local CHAR_WIDE = 13.0      -- CJK / fullwidth codepoints
local lastOverflowKey = nil

-- ---------------------------------------------------------------- helpers

local function indicatorMode()
    if noctalia.getConfig("show_app_name") == false then return "hidden" end
    local mode = noctalia.getConfig("app_indicator")
    if mode == "name" or mode == "both" or mode == "hidden" then return mode end
    return "icon"
end

local function appearanceOpts()
    local showWindow = noctalia.getConfig("show_fallback_window") == true
    local showSession = noctalia.getConfig("show_fallback_session") == true
    return { showWindow = showWindow, showSession = showSession }
end

local function publishAppearanceConfig()
    local opts = appearanceOpts()
    local cur = noctalia.state.get("appearanceConfig")
    if type(cur) ~= "table" or cur.showFallbackWindow ~= opts.showWindow or
            cur.showFallbackSession ~= opts.showSession then
        noctalia.state.set("appearanceConfig", {
            showFallbackWindow = opts.showWindow,
            showFallbackSession = opts.showSession,
        })
    end
end

local customGlyphs = {}
local function visibleMenus()
    customGlyphs = {}
    -- the decorative Finder menus stay even with "Available menus only" on
    local tree = finderShown and Finder.getMenus()
            or MenuTree.forApp(data, noctalia.state.get("features"),
                               noctalia.state.get("window"),
                               noctalia.getConfig("available_menus_only") == true,
                               appearanceOpts())
    tree = Desktop.compose(tree, finderShown and {} or data, finderShown)
    if tree == nil then return {} end
    if finderShown then
        local labels = {}
        for _, node in ipairs(tree) do
            labels[#labels + 1] = node.label
            customGlyphs[node.label] = Desktop.menuGlyph(node)
        end
        return labels
    end
    local labels = {}
    -- the app's own menu lives under the app-name pill; it stays a bar
    -- label only when that pill is hidden
    local mergeAppMenu = indicatorMode() ~= "hidden"
    for _, node in ipairs(tree) do
        if type(node) == "table" and node.separator ~= true and
                not (mergeAppMenu and AppMenu.isAppMenu(node, data)) then
            local label = AppMenu.displayLabel(node, data)
            if label ~= "" then
                table.insert(labels, label)
                customGlyphs[label] = Desktop.menuGlyph(node)
            end
        end
    end
    return labels
end

local function appName()
    local feats = noctalia.state.get("features")
    if type(feats) == "table" and feats.manualSelection == true and
            data ~= nil and data.appName ~= nil and data.appName ~= "" then
        return data.appName
    end
    if finderShown then return Desktop.name() end
    if data == nil then return nil end
    if data.appName ~= nil and data.appName ~= "" then return data.appName end
    if data.app ~= nil and data.app ~= "" then return data.app end
    if data.title ~= nil and data.title ~= "" then return data.title end
    return nil
end

local function pillName()
    local name = appName() or ""
    if not finderShown and data and data.status == "Setting up" then
        return "Setting up global menu for " .. name .. "…"
    end
    return name
end

local function focusedWindowKey(menu)
    if type(menu) ~= "table" then return nil end
    if menu.windowId ~= nil then
        return "window:" .. tostring(menu.windowId)
    end
    local app = tostring(menu.app or "")
    local title = tostring(menu.title or "")
    if app == "" and title == "" then return nil end
    return app .. "\0" .. title
end

-- icon_scale widget setting: the logo glyph or image relative to the default
-- glyph size, like the taskbar's Icon Scale. The bar's content scale is
-- applied by the shell on top of the logical px returned here
local LOGO_BASE_SIZE = 16   -- Noctalia's Style::baseGlyphSize
local function logoSize()
    local scale = math.max(0.1, math.min(2, tonumber(noctalia.getConfig("icon_scale")) or 1))
    return math.max(1, math.floor(LOGO_BASE_SIZE * scale + 0.5))
end

-- the logo_icon widget setting; an empty value falls back to a neutral menu glyph
local function logoIcon()
    local name = noctalia.getConfig("logo_icon")
    if name == nil then return "brand-apple-filled" end
    name = tostring(name)
    return name ~= "" and name or "menu-2"
end

-- the logo_image widget setting: a picture that replaces the glyph
local function logoImage()
    local path = noctalia.getConfig("logo_image")
    if path == nil or tostring(path) == "" then return nil end
    return tostring(path)
end

local function showAppName()
    return indicatorMode() ~= "hidden" and appName() ~= nil
end

-- Preserve visible discovery progress even in icon-only mode.
local function displayMode()
    local mode = indicatorMode()
    if mode == "icon" and not finderShown and data and data.status == "Setting up" then
        return "both"
    end
    return mode
end

local function indicatorSize()
    return math.max(12, math.min(32, math.floor(tonumber(noctalia.getConfig("app_icon_size")) or 16)))
end

-- Shell icon resolution respects desktop IDs and the active icon theme.
-- One-entry cache bounds memory and avoids a lookup on every hover render;
-- update() periodically re-checks so system icon theme changes propagate.
local ICON_REFRESH_MS = 2000
local cachedIconKey, cachedIconPath, cachedIconAt = nil, nil, 0
local function indicatorIcon(forceRefresh)
    if finderShown or not data or not data.app or data.app == "" then return nil end
    local key = tostring(data.app) .. ":" .. tostring(indicatorSize())
    local now = noctalia.nowMs()
    if forceRefresh or key ~= cachedIconKey or now - cachedIconAt >= ICON_REFRESH_MS then
        local ok, path = pcall(noctalia.appIconPath, tostring(data.app), indicatorSize())
        cachedIconKey = key
        cachedIconAt = now
        cachedIconPath = ok and type(path) == "string" and path ~= "" and path or nil
    end
    return cachedIconPath
end

local function windowButtons()
    if noctalia.getConfig("show_window_buttons") ~= true or finderShown or
            noctalia.state.get("desktop") == true or not data or data.windowId == nil or
            (data.app or "") == "" then return {} end
    local feats = noctalia.state.get("features") or {}
    local win = noctalia.state.get("window")
    if feats.toplevels ~= true or feats.windowControlsSupported ~= true or type(win) ~= "table" or win.minimized == true then return {} end
    local buttons = {}
    if noctalia.getConfig("window_button_maximize") ~= false then
        buttons[#buttons + 1] = { action = "maximize", glyph = win.maximized and "copy" or "square",
            label = win.maximized and "Restore" or "Maximize" }
    end
    if noctalia.getConfig("window_button_close") ~= false then
        buttons[#buttons + 1] = { action = "close", glyph = "x", label = "Close Window" }
    end
    return buttons
end

local controlSequence = 0
local function dispatchWindowButton(button, rendered, renderedToken)
    local live = noctalia.state.get("menu")
    if not live or not rendered or live.windowId ~= rendered.windowId or
            live.id ~= rendered.id or live.epoch ~= rendered.epoch or data ~= rendered or
            noctalia.state.get("finder") == true then return end
    local allowed = false
    for _, current in ipairs(windowButtons()) do
        if current.action == button.action and current.label == button.label then allowed = true end
    end
    if not allowed then return end
    local port = tonumber(noctalia.state.get("port"))
    local token = noctalia.state.get("token")
    if not port or type(token) ~= "string" or token == "" or token ~= renderedToken then return end
    controlSequence = controlSequence + 1
    local body = { cmd = "window", action = button.action, windowId = rendered.windowId,
        menuId = rendered.id, id = rendered.id, label = button.label,
        requestId = "bar-" .. tostring(noctalia.nowMs()) .. "-" .. tostring(controlSequence) }
    local function failed()
        noctalia.notifyError("Global Menu", button.label .. " could not be sent to the menu service.")
    end
    local accepted = noctalia.http({
        url = "http://127.0.0.1:" .. tostring(port) .. "/cmd", method = "POST",
        headers = { "Content-Type: application/json", "X-GlobalMenu-Token: " .. token },
        body = noctalia.json.encode(body),
    }, function(response) if not response or response.ok ~= true then failed() end end)
    if not accepted then failed() end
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

local function pillWidth(text, bold, font)
    return PILL_PAD_H * 2 + math.ceil(textWidth(text, bold) * font)
end

-- Noctalia clips the start/end sections at the center section. The widget
-- API exposes logical output size but not the post-layout slot rectangle.
-- Read the effective layout once per config change, never on every tick.
local placements = nil
local function readPlacements()
    local result = {}
    local ok, bars = pcall(noctalia.getSetting, "bar")
    if not ok or type(bars) ~= "table" then return result end
    local gotWidgets, widgets = pcall(noctalia.getSetting, "widget")
    if not gotWidgets or type(widgets) ~= "table" then widgets = {} end
    for _, bar in pairs(bars) do
        if type(bar) == "table" then
            for _, lane in ipairs({"start", "center", "end"}) do
                local members = bar[lane]
                if type(members) == "table" then
                    for _, id in ipairs(members) do
                        local widget = widgets[id] or {}
                        if (widget.type or id) == "amancode22/global-menu:menubar" then
                            table.insert(result, {bar=bar, widget=widget, lane=lane,
                                vertical=bar.position=="left" or bar.position=="right"})
                        end
                    end
                end
            end
        end
    end
    return result
end

local function sectionBudget(span, placement)
    local bar, widget, lane = placement.bar, placement.widget, placement.lane
    local margin = tonumber(bar.margin_ends) or 0
    local percent = tostring(bar.margin_ends):match("^(%d+)%%$")
    if percent then margin = span * tonumber(percent) / 100 end
    local inner = span - 2 * (margin + (tonumber(bar.padding) or 0))
    local scale = tonumber(bar.scale) or 1
    local spacing = tonumber(bar.widget_spacing) or 6
    -- A neighboring widget typically occupies at least an icon capsule.
    -- Reserve extra space for a centered clock or another text widget.
    local cell = (tonumber(bar.thickness) or 34) * scale + spacing
    local center = #(bar.center or {})
    local peers = #bar[lane] - 1
    local space = inner / 2
    if lane == "center" then
        space = math.min(space, inner - 2 * cell * math.max(#(bar.start or {}), #(bar["end"] or {})))
    elseif center > 0 then
        space = space - (center + 1) * cell / 2
    else
        local opposite = lane == "start" and "end" or "start"
        space = math.min(space, inner - cell * #(bar[opposite] or {}))
    end
    local padding = tonumber(widget.capsule_padding) or tonumber(bar.capsule_padding) or 6
    return space - peers * cell - 2 * padding * scale - spacing
end

local function barBudget()
    local vertical = barWidget.isVertical()
    local cfg = tonumber(noctalia.getConfig("bar_max_width")) or 0
    if placements == nil then placements = readPlacements() end
    local span = nil
    local outName = barWidget.outputName()
    local ok, outputs = pcall(noctalia.outputs)
    if ok and type(outputs) == "table" then
        for _, output in ipairs(outputs) do
            if type(output) == "table" and (outName == nil or output.name == outName) then
                span = tonumber(vertical and output.height or output.width)
                break
            end
        end
    end
    local available, scale, font = nil, 0, 0
    for _, placement in ipairs(placements) do
        if placement.vertical == vertical then
            local b, w = placement.bar, placement.widget
            scale = math.max(scale, (tonumber(b.scale) or 1) * (tonumber(w.scale) or 1))
            font = math.max(font, (tonumber(b.font_scale) or 1) * (tonumber(w.font_scale) or 1))
            if span and span > 0 then
                available = math.min(available or span, sectionBudget(span, placement))
            end
        end
    end
    -- On hosts without placement data leave room for both adjacent groups.
    local fallback = span and span > 0 and span / (vertical and 2 or 3) or 480
    local explicitCap = available or (span and span > 0 and math.floor(span * 0.65)) or cfg
    return math.max(1, cfg > 0 and math.min(cfg, explicitCap) or available or fallback),
        scale > 0 and scale or 1, font > 0 and font or 1
end

-- split the menus into labels that fit and labels that overflow
local lastGeometry = nil
local function geometry()
    local budget, scale, font = barBudget()
    return table.concat({ tostring(budget), tostring(scale), tostring(font),
        tostring(barWidget.outputName()), tostring(barWidget.isVertical()),
        tostring(noctalia.getConfig("max_menus")), tostring(showAppName()),
        tostring(logoIcon()), tostring(logoImage()), tostring(logoSize()), tostring(pillGap()),
        displayMode(), tostring(indicatorSize()), tostring(#windowButtons()) }, "|")
end

local function layoutLabels()
    local menus = visibleMenus()
    local budget, scale, font = barBudget()
    local extentBudget = budget / scale
    local vertical = barWidget.isVertical()
    local cap = math.max(0, math.floor(tonumber(noctalia.getConfig("max_menus")) or 0))
    local gap = pillGap()
    local arrow = vertical and 14 or 14 + 2 * PILL_PAD_H
    local line = math.ceil(20 * font)
    local logoExtent = vertical and logoSize() or 2 * PILL_PAD_H + logoSize()
    local showLogo = (logoIcon() ~= nil or logoImage() ~= nil) and
        (#menus == 0 or logoExtent + gap + arrow <= extentBudget)
    local used = showLogo and logoExtent or 0
    -- The application menu (About, compatibility and exporter controls,
    -- accessibility refresh, Quit) lives under the app-name pill. When the
    -- indicator setting hides that pill the menu stays reachable under »;
    -- menu labels keep their places on the bar as before.
    local hiddenAppMenu = not finderShown and indicatorMode() == "hidden" and
        appName() ~= nil
    -- Keep controls within the same section budget, reserving overflow access.
    local buttons = {}
    local buttonExtent = vertical and 14 or (14 + 2 * PILL_PAD_H)
    local reserve = (#menus > 0 or showAppName() or hiddenAppMenu) and (arrow + gap) or 0
    for _, button in ipairs(windowButtons()) do
        local nextSize = used + (used > 0 and gap or 0) + buttonExtent
        if nextSize + reserve <= extentBudget then
            buttons[#buttons + 1] = button
            used = nextSize
        end
    end
    local mode = displayMode()
    local iconExtent = (mode == "icon" or mode == "both") and indicatorSize() or 0
    local labelExtent = (mode == "name" or mode == "both") and line or 0
    local extra = mode == "both" and (vertical and 2 or 5) or 0
    local indicatorExtent = vertical and (iconExtent + labelExtent + extra)
        or (2 * PILL_PAD_H + iconExtent + extra)
    local room = extentBudget - used - (used > 0 and gap or 0) - arrow - gap - indicatorExtent
    local fitsName = vertical and extentBudget - used >= indicatorExtent + gap + arrow or
        (not vertical and room >= (labelExtent > 0 and 1 or 0))
    local showName = showAppName() and (#menus == 0 or fitsName)
    local limit = math.max(1, #menus > 0 and room or extentBudget - used - indicatorExtent)
    if showName then
        local extent = indicatorExtent
        if not vertical and labelExtent > 0 then
            extent = extent + math.min(math.ceil(textWidth(pillName(), true) * font), limit)
        end
        used = used + (used > 0 and gap or 0) + extent
    end
    local visible, overflow = {}, {}
    -- The app-name menu must remain reachable when its pill is clipped.
    if showAppName() and not showName and not finderShown then
        overflow[#overflow + 1] = "__app__"
    end
    for index, label in ipairs(menus) do
        local iconExtent = customGlyphs[label] and noctalia.getConfig("show_menu_icons") ~= false and 18 or 0
        local extent = vertical and (line + iconExtent) or (pillWidth(label, false, font) + iconExtent)
        local nextSize = used + (used > 0 and gap or 0) + extent
        local reserve = (index < #menus or hiddenAppMenu) and (arrow + gap) or 0
        if #overflow > 0 or (cap > 0 and #visible >= cap) or nextSize + reserve > extentBudget then
            table.insert(overflow, label)
        else
            used = nextSize
            table.insert(visible, label)
        end
    end
    if hiddenAppMenu then
        table.insert(overflow, 1, "__app__")
    end
    return visible, overflow, limit, budget, used * scale, showName, showLogo, buttons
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

local function toggleMenuPanel()
    noctalia.togglePanel(PANEL_ID)
end

local function openPrepared()
    if pendingOpen == nil then return end
    pendingOpen = nil
    if noctalia.state.get("panelOpen") ~= true then
        toggleMenuPanel()
        return
    end
    pendingReopenSince = noctalia.nowMs()
    noctalia.togglePanel(PANEL_ID)     -- close it where it stands...
    toggleMenuPanel()                   -- ...and reopen for the newly selected menu
end

-- point the popup at a menu and make sure it is open. When it is already
-- open, close and reopen it so the panel refreshes its content.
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
    local ok, output = pcall(function() return barWidget.outputName() end)
    pendingOpen.token = tostring(ok and output or "") .. "-" ..
        tostring(noctalia.nowMs()) .. "-" .. tostring(prepareSeq)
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

-- Like KDE's appmenu widget, moving across the top-level labels changes the
-- open menu without closing the popup. This also makes hover navigation work
-- while the panel is already open.
local function onMenuHover(label)
    if noctalia.getConfig("hover_navigation") == false or
            noctalia.state.get("panelOpen") ~= true or openMenu == label then
        return
    end
    openMenu = label
    pendingReopenSince = nil
    noctalia.state.set("openMenu", label)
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
    elseif noctalia.state.get("desktopState") == "known" or
            (data ~= nil and (data.app == nil or data.app == "")) then
        -- no focused window at all (its last window closed): no ambiguity
        finderShown = true
    elseif noctalia.state.get("panelOpen") ~= true and (fresh or
            noctalia.nowMs() - panelClosedAt >= PANEL_CLOSE_GRACE_MS) then
        finderShown = true
    end
    if was ~= finderShown then
        -- Invalidate pending popup preparation from the previous surface.
        pendingOpen = nil
        pendingReopenSince = nil
        noctalia.state.set("finder", finderShown)
    end
    return was ~= finderShown
end

function onClick()
    openOrToggle()
end

-- Let the bar widget's wheel move through the open menu just like its Up/Down
-- keys. The panel owns selection and reveals each newly selected row.
function onScroll(axis, steps, _startsGesture)
    if (axis ~= "vertical" and axis ~= "horizontal") or
            noctalia.state.get("panelOpen") ~= true then
        return
    end
    local count = math.floor(tonumber(steps) or 0)
    if count == 0 then return end
    local publishedSequence =
            tonumber(noctalia.state.get("menuScrollSequence")) or 0
    wheelSequence = math.max(wheelSequence, publishedSequence) + 1
    noctalia.state.set("menuScrollSequence", wheelSequence)
    noctalia.state.set("menuScroll", {
        sequence = wheelSequence,
        steps = count,
    })
end

-- ----------------------------------------------------------------- render

local function render()
    refreshRadiusScale()
    local name = appName()
    local logo = logoIcon()
    local logoImg = logoImage()
    if logo == nil and logoImg == nil and not showAppName() and #visibleMenus() == 0 and #windowButtons() == 0 then
        barWidget.setVisible(false)
        pendingReopenSince = nil
        pendingOpen = nil
        if openMenu ~= APP_MENU then
            openMenu = APP_MENU
            noctalia.state.set("openMenu", APP_MENU)
        end
        return
    end

    local container = barWidget.isVertical() and ui.column or ui.row
    lastGeometry = geometry()
    local visible, overflow, limit, budget, used, showName, showLogo, buttons = layoutLabels()
    local output = barWidget.outputName() or ""
    local snapshot = { id = data and data.id, epoch = data and data.epoch, count = #visible,
        total = #overflow, output = output, labels = overflow }
    local function publishOverflow() noctalia.state.set("overflow", snapshot) end
    local children = {}

    -- a bar pill: hover tints its background like macOS; opening a menu
    -- changes nothing, so text keeps its normal color
    local function pill(key, onClick, tooltip, child, active, hoverMenu)
        return ui.row({
            key = key,
            gap = 0,
            align = "center",
            paddingH = PILL_PAD_H,
            radius = getRadius(6),
            fill = active and litFill("0.16")
                    or (hoverKey == key and HOVER_FILL or nil),
            onClick = onClick,
            onHover = function(state)
                if state == "true" then
                    hoverKey = key
                    if hoverMenu ~= nil then onMenuHover(hoverMenu) end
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

    local panelOpen = noctalia.state.get("panelOpen") == true

    if showLogo then
        -- the system menu (About This PC), like the Apple menu on macOS;
        -- a custom image wins over the glyph
        local mark = logoImg ~= nil
                and ui.image({ path = logoImg, width = logoSize(), height = logoSize(),
                               fit = "contain" })
                or ui.glyph({ name = logo, size = logoSize(), color = "on_surface" })
        table.insert(children, pill("logo", function() onMenuClick(LOGO_MENU) end,
                "About This PC", mark))
    end

    if showName then
        local tooltip = not finderShown and data ~= nil and
            ((data.title or name or "") .. " · " .. (data.source or "none")) or nil
        if tooltip == nil or tooltip == "" then tooltip = name end
        local appActive = panelOpen and
                (openMenu == APP_MENU or openMenu == FINDER_MENU or
                 openMenu == "__about__")
        if noctalia.getConfig("app_indicator_tooltip") == false then tooltip = nil end
        local mode = displayMode()
        local marks = {}
        if mode == "icon" or mode == "both" then
            local path = indicatorIcon()
            marks[#marks + 1] = path and ui.image({ path = path, width = indicatorSize(),
                height = indicatorSize(), fit = "contain" }) or ui.glyph({
                name = finderShown and "folder" or "apps", size = indicatorSize(),
                color = appActive and litForeground() or accentRole() })
        end
        if mode == "name" or mode == "both" then
            marks[#marks + 1] = ui.label({ text = pillName(), maxLines = 1, maxWidth = limit, fontWeight = "bold",
                color = appActive and litForeground() or accentRole() })
        end
        local indicatorContainer = barWidget.isVertical()
                and ui.column({ gap = 2, align = "center" }, marks)
                or ui.row({ gap = 5, align = "center" }, marks)
        table.insert(children, pill("app-name", function() openOrToggle() end, tooltip,
                indicatorContainer,
                appActive, finderShown and FINDER_MENU or APP_MENU))
    end

    local function appendWindowButtons()
        local rendered = data
        local renderedToken = noctalia.state.get("token")
        for _, button in ipairs(buttons) do
            local target = button
            table.insert(children, pill("window-" .. target.action,
                function() dispatchWindowButton(target, rendered, renderedToken) end, target.label,
                ui.glyph({ name = target.glyph, size = 14, color = "on_surface" })))
        end
    end
    local controlsBefore = noctalia.getConfig("window_buttons_position") == "before"
    if controlsBefore then appendWindowButtons() end

    for index, label in ipairs(visible) do
        local active = panelOpen and openMenu == label
        local key = "menu-" .. tostring(index) .. "-" .. label
        local color = active and litForeground() or "on_surface"
        local mark = ui.label({ text = label, color = color })
        if customGlyphs[label] and noctalia.getConfig("show_menu_icons") ~= false then
            local layout = barWidget.isVertical() and ui.column or ui.row
            mark = layout({ gap = 4, align = "center" }, {
                ui.glyph({ name = customGlyphs[label], size = 14, color = color }), mark })
        end
        table.insert(children, pill(key, function() onMenuClick(label) end, label, mark, active, label))
    end

    if #overflow > 0 then
        -- everything that did not fit stays reachable under »
        table.insert(children, pill("menu-more", function()
                    local live = noctalia.state.get("menu")
                    if snapshot.id == (live and live.id) and snapshot.epoch == (live and live.epoch) then
                        publishOverflow()
                        onMenuClick(OVERFLOW_MENU)
                    end
                end,
                "More menus",
                ui.glyph({ name = "chevrons-right", size = 14, color = "on_surface/0.6" })))
    end

    if not controlsBefore then appendWindowButtons() end

    -- publish the overflowed labels for the panel's » surface
    local overflowKey = tostring(snapshot.id) .. "|" .. tostring(snapshot.epoch) .. "|" ..
        lastGeometry .. "|" .. table.concat(overflow, "\n")
    if overflowKey ~= lastOverflowKey then
        lastOverflowKey = overflowKey
        local active = noctalia.state.get("overflow")
        if not panelOpen or openMenu ~= OVERFLOW_MENU or not active or active.output == output then
            publishOverflow()
        end
        if noctalia.state.get("menuDebug") then
            noctalia.state.set("layoutDebug", {cmd="layout", budget=budget, used=used,
                visible=#visible, overflow=#overflow, vertical=barWidget.isVertical()})
        end
    end
    if panelOpen and openMenu == OVERFLOW_MENU and #overflow == 0 then
        local active = noctalia.state.get("overflow")
        if active and active.output == output then
            openMenu = finderShown and FINDER_MENU or APP_MENU
            noctalia.state.set("openMenu", openMenu)
        end
    end

    barWidget.setVisible(true)
    barWidget.render(container({ gap = pillGap(), align = "center" }, children))
end

-- ------------------------------------------------------------- wiring

noctalia.state.watch("menu", function(value)
    local previousWindow = focusedWindowKey(data)
    local nextWindow = focusedWindowKey(value)
    data = value
    if previousWindow ~= nextWindow then
        -- A selection belongs to the window that created it. Do not carry it
        -- into another window, even if both applications have a menu named File.
        pendingReopenSince = nil
        if openMenu ~= APP_MENU then
            openMenu = APP_MENU
            noctalia.state.set("openMenu", APP_MENU)
        end
    end
    updateFinder()   -- an emptied focus (last window closed) means Finder
    if data ~= nil then
        -- A refreshed tree for the same window may remove its selected menu.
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
function onConfigChanged()
    cachedIconKey, cachedIconPath, cachedIconAt = nil, nil, 0
    publishAppearanceConfig()
    placements = nil
    lastOverflowKey = nil
    render()
end

noctalia.state.watch("configRev", function(_value) onConfigChanged() end)
noctalia.state.watch("menuDebug", function() lastOverflowKey = nil; render() end)

noctalia.state.watch("window", function(_value) render() end)
noctalia.state.watch("features", function(_value) render() end)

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
    if lastGeometry ~= geometry() then render() end
    if desktop ~= finderShown and updateFinder() then render() end
    -- Re-check resolved app icon periodically so icon theme changes propagate.
    if showAppName() and not finderShown and data ~= nil and (data.app or "") ~= "" then
        local mode = indicatorMode()
        if (mode == "icon" or mode == "both") and
                noctalia.nowMs() - cachedIconAt >= ICON_REFRESH_MS then
            local previous = cachedIconPath
            if indicatorIcon(true) ~= previous then render() end
        end
    end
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
        toggleMenuPanel()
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
publishAppearanceConfig()
noctalia.state.set("finder", finderShown)
render()
