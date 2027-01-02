--!nonstrict
-- shield.luau - mandatory Discovery Shield overlay for amancode22/global-menu
--
-- Rendered as a dedicated Noctalia [[layer]] surface with keyboard = "none" so
-- it never steals focus from the target application and never intercepts
-- daemon-generated keyboard navigation or compositor workspace shortcuts.
-- click_through = false absorbs accidental pointer clicks on the target app
-- while keeping the Cancel button clickable.

local active = nil         -- latest discovery table from state channel
local acknowledged = nil
local animPhase = 0
local radiusScale = nil

local function getRadius(base)
    if radiusScale == nil then
        local ok, scale = pcall(noctalia.getSetting, "shell.corner_radius_scale")
        radiusScale = (ok and type(scale) == "number") and scale or false
    end
    if radiusScale then return math.floor(base * radiusScale) end
    return base
end

local function isDeterminate(d)
    return type(d) == "table" and type(d.current) == "number"
            and type(d.total) == "number" and d.total > 0
end

local function updateAnimTimer()
    if noctalia.setUpdateInterval == nil then return end
    if active ~= nil and not isDeterminate(active) then
        -- Smooth indeterminate sweep without stalling low-end CPUs.
        noctalia.setUpdateInterval(120)
    else
        -- Determinate updates repaint immediately on real progress events.
        noctalia.setUpdateInterval(1000)
    end
end

local function resolveAccent()
    local role = noctalia.getConfig("highlight_color")
    if role == "secondary" or role == "tertiary" then
        return role
    end
    return "primary"
end

local function resolveOutputSize()
    local target = layer.outputName()
    if target ~= active.output then return nil end
    for _, out in ipairs(noctalia.outputs()) do
        if out.name == target then return out.width, out.height end
    end
end

local function stageTitle(stage)
    if stage == "connecting" then return "Connecting to accessibility bus" end
    if stage == "scanning" then return "Scanning application window" end
    if stage == "revealing" then return "Revealing menu bar" end
    if stage == "inspecting" then return "Reading menus" end
    if stage == "surfaces" then return "Discovering controls" end
    if stage == "validating" then return "Validating menu" end
    return "Preparing discovery"
end

local function requestCancel(snapshot)
    if not active or snapshot.epoch ~= active.epoch or
            snapshot.generation ~= active.generation then return end
    noctalia.state.set("discoveryCancel", {
        epoch = snapshot.epoch, generation = snapshot.generation, t = noctalia.nowMs(),
    })
end

local function buildTree()
    if active == nil then return ui.box({ width = 1, height = 1 }) end
    local snapshot = active
    local outW, outH = resolveOutputSize()
    if not outW or outW < 160 or outH < 180 then
        return nil
    end
    local compact = outW < 390 or outH < 300
    local width = math.min(380, outW - 16)
    local pad = compact and 10 or 24
    local accent = resolveAccent()
    local hasDeterminate = type(active.current) == "number"
            and type(active.total) == "number" and active.total > 0
    local fraction = 0
    local percentText = ""
    if hasDeterminate then
        fraction = math.max(0, math.min(1, active.current / active.total))
        percentText = tostring(math.floor(fraction * 100 + 0.5)) .. "%"
    else
        local cycle = animPhase % 20
        fraction = cycle <= 10 and (cycle / 10) or ((20 - cycle) / 10)
        percentText = "Working"
    end

    local appId = tostring(active.app or "")
    local appLabel = tostring(active.appName or "")
    if appLabel == "" then
        appLabel = appId ~= "" and appId or "Application"
    end
    local detailText = tostring(active.detail or "")
    if detailText == "" then
        detailText = stageTitle(active.stage)
    end

    local iconWidget
    local iconPath = nil
    if appId ~= "" and noctalia.appIconPath ~= nil then
        local ok, p = pcall(noctalia.appIconPath, appId)
        if ok and type(p) == "string" and p ~= "" then
            iconPath = p
        end
    end
    if iconPath ~= nil then
        iconWidget = ui.image({
            path = iconPath,
            width = 44,
            height = 44,
            radius = getRadius(10),
            fit = "contain",
        })
    else
        iconWidget = ui.row({
            width = 44,
            height = 44,
            radius = getRadius(10),
            fill = accent .. "/0.18",
            align = "center",
        }, {
            ui.box({ flexGrow = 1 }),
            ui.glyph({ name = "menu-2", size = 22, color = accent }),
            ui.box({ flexGrow = 1 }),
        })
    end

    local barWidth = width - pad * 2
    local barWidget
    if hasDeterminate then
        barWidget = ui.progress({
            progress = fraction,
            fill = accent,
            track = "on_surface/0.14",
            radius = getRadius(4),
            width = barWidth,
            height = 7,
        })
    else
        local seg = math.floor(barWidth / 3)
        local lead = math.floor(fraction * (barWidth - seg))
        local trail = math.max(0, barWidth - seg - lead)
        barWidget = ui.row({
            width = barWidth,
            height = 7,
            radius = getRadius(4),
            fill = "on_surface/0.14",
            align = "center",
        }, {
            ui.box({ width = lead, height = 7 }),
            ui.row({ width = seg, height = 7, radius = getRadius(4), fill = accent }, {}),
            ui.box({ width = trail, height = 7 }),
        })
    end

    local cancelButton = ui.row({
        key = "shield-cancel",
        height = 34,
        paddingH = 16,
        radius = getRadius(9),
        fill = "on_surface/0.12",
        border = "on_surface/0.22",
        borderWidth = 1,
        align = "center",
        onClick = function() requestCancel(snapshot) end,
    }, {
        ui.label({
            text = "Cancel",
            fontSize = 13,
            fontWeight = "semibold",
            color = "on_surface",
            maxLines = 1,
        }),
    })

    local card = ui.column({
        key = "shield-card",
        width = width,
        radius = getRadius(18),
        padding = pad,
        gap = compact and 8 or 18,
        fill = "surface",
        border = "on_surface/0.25",
        borderWidth = 1,
    }, {
        ui.row({ gap = 14, align = "center" }, {
            compact and ui.box({ width = 0 }) or iconWidget,
            ui.column({ gap = 3, flexGrow = 1 }, {
                ui.label({
                    text = appLabel,
                    fontSize = 16,
                    fontWeight = "bold",
                    color = "on_surface",
                    maxLines = 1,
                }),
                ui.label({
                    text = "Discovering global menu",
                    fontSize = 12,
                    color = "on_surface_variant",
                    maxLines = 1,
                }),
            }),
            ui.ring({
                progress = hasDeterminate and fraction or (0.28 + 0.5 * fraction),
                thickness = 3,
                track = "on_surface/0.14",
                fill = accent,
                width = 30,
                height = 30,
            }),
        }),
        ui.column({ gap = 8 }, {
            ui.row({ align = "center" }, {
                ui.label({
                    text = detailText,
                    fontSize = 13,
                    color = "on_surface",
                    flexGrow = 1,
                    maxLines = 1,
                }),
                ui.label({
                    text = percentText,
                    fontSize = 12,
                    fontWeight = "bold",
                    color = accent,
                    maxLines = 1,
                }),
            }),
            barWidget,
        }),
        ui.row({ gap = 10, align = "center" }, {
            ui.label({
                text = compact and "" or "Keyboard stays with the app",
                fontSize = 11,
                color = "on_surface_variant",
                flexGrow = 1,
                maxLines = 1,
            }),
            cancelButton,
        }),
    })

    local rootProps = {
        width = outW or "fill",
        height = outH or "fill",
        fill = accent .. "/0.24",
        align = "center",
    }
    return ui.column(rootProps, {
        ui.box({ flexGrow = 1 }),
        card,
        ui.box({ flexGrow = 1 }),
    })
end

local function paint()
    local built, tree = pcall(buildTree)
    if not built or tree == nil then
        if active then requestCancel(active) end
        return ui.box({ width = 1, height = 1 })
    end
    local ok, result = pcall(layer.render, tree)
    if active and (not ok or result == false) then
        requestCancel(active)
    elseif active and (not acknowledged or acknowledged.epoch ~= active.epoch or
            acknowledged.generation ~= active.generation) then
        acknowledged = active
        noctalia.state.set("shieldReady", {
            epoch = active.epoch, generation = active.generation, output = active.output,
        })
    end
    return tree
end

local function applyState(value)
    if type(value) ~= "table" or value.state ~= "active" or
            noctalia.getConfig("accessible_menus") ~= true then
        active, acknowledged = nil, nil
    else
        active = value
    end
    updateAnimTimer()
    paint()
end

function render()
    radiusScale = nil
    return paint()
end

function update()
    if active == nil or isDeterminate(active) then return end
    animPhase = (animPhase + 1) % 20
    paint()
end

noctalia.state.watch("discovery", function(value)
    applyState(value)
end)

function onExit()
    if active then requestCancel(active) end
    active = nil
    updateAnimTimer()
end

applyState(noctalia.state.get("discovery"))
