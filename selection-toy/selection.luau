local dataDir = noctalia.pluginDataDir()
local outputName = layer.outputName() or "DP-2"
local outputSlug = string.gsub(outputName, "[^%w_.-]", "_")
local statePath = dataDir .. "/selection-" .. outputSlug .. ".json"
local socketPath = dataDir .. "/selection-" .. outputSlug .. ".sock"
local outputWidth = 1920
local outputHeight = 1080
for _, output in ipairs(noctalia.outputs()) do
    if output.name == outputName then
        outputWidth = math.max(1, math.floor(output.width))
        outputHeight = math.max(1, math.floor(output.height))
        break
    end
end
local pointer = {
    active = false,
    x0 = 0,
    y0 = 0,
    x1 = 0,
    y1 = 0,
    changed = 0,
}

local function resolveColor(key, fallback)
    local value = noctalia.getConfig(key)
    if type(value) ~= "string" then
        return fallback
    end
    if string.match(value, "^#%x%x%x%x%x%x$") then
        return value
    end
    -- Noctalia's color setting can store a live palette role such as
    -- "primary", not just a literal hex value.
    return noctalia.getColor(value) or fallback
end

local appearance = {
    corner_radius = noctalia.getConfig("corner_radius") or 14,
    fade_ms = noctalia.getConfig("fade_ms") or 900,
    border_color = resolveColor("border_color", "#88CDFF"),
    fill_color = resolveColor("fill_color", "#489DFF"),
    border_width = noctalia.getConfig("border_width") or 3,
    fill_opacity = noctalia.getConfig("fill_opacity") or 0.18,
    glow_enabled = noctalia.getConfig("glow_enabled"),
    glow_radius = noctalia.getConfig("glow_radius") or 12,
    glow_opacity = noctalia.getConfig("glow_opacity") or 0.24,
}
if appearance.glow_enabled == nil then
    appearance.glow_enabled = true
end

local function saveState()
    pointer.changed = noctalia.nowMs()
    local snapshot = {
        active = pointer.active,
        clear = pointer.clear,
        x0 = pointer.x0,
        y0 = pointer.y0,
        x1 = pointer.x1,
        y1 = pointer.y1,
        changed = pointer.changed,
        corner_radius = appearance.corner_radius,
        fade_ms = appearance.fade_ms,
        border_color = appearance.border_color,
        fill_color = appearance.fill_color,
        border_width = appearance.border_width,
        fill_opacity = appearance.fill_opacity,
        glow_enabled = appearance.glow_enabled,
        glow_radius = appearance.glow_radius,
        glow_opacity = appearance.glow_opacity,
    }
    local encoded = noctalia.json.encode(snapshot)
    if encoded ~= nil then
        noctalia.writeFile(statePath, encoded)
    end
end

local function render()
    layer.render(ui.pixelStream({
        key = "selection-canvas",
        path = socketPath,
        width = outputWidth,
        height = outputHeight,
        fit = "stretch",
        onPointerDown = "onPointerDown",
        onPointerMove = "onPointerMove",
        onPointerUp = "onPointerUp",
        onPointerCancel = "onPointerCancel",
    }))
end

function update()
    render()
end

function onPointerDown(x, y)
    pointer.active = true
    pointer.clear = false
    pointer.x0 = tonumber(x) or 0
    pointer.y0 = tonumber(y) or 0
    pointer.x1 = pointer.x0
    pointer.y1 = pointer.y0
    saveState()
end

function onPointerMove(x, y)
    if not pointer.active then
        return
    end
    pointer.x1 = math.max(0, math.min(1, tonumber(x) or pointer.x1))
    pointer.y1 = math.max(0, math.min(1, tonumber(y) or pointer.y1))
    saveState()
end

function onPointerUp(x, y)
    pointer.x1 = math.max(0, math.min(1, tonumber(x) or pointer.x1))
    pointer.y1 = math.max(0, math.min(1, tonumber(y) or pointer.y1))
    pointer.active = false
    saveState()
end

function onPointerCancel()
    pointer.active = false
    pointer.clear = true
    saveState()
end
