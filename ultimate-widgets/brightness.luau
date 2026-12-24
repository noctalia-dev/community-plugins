--!nonstrict
local K = require("./lib/kit.luau")
-- Monitors over DDC are slow to read, so the last value set here is shown for those.
local store = K.store("brightness", { value = 70 })
local real
local render, pending

local function set(v)
    store.data.value = math.clamp(v, 1, 100)
    pending = store.data.value
    render()
end

function render()
    local v = real or store.data.value
    K.show("sun", "Brightness", {
        K.row(
            {
                K.glyph("sun-low", 18, K.muted),
                K.slider(230, {
                    min = 1,
                    max = 100,
                    step = 1,
                    value = v,
                    onChange = function(x)
                        real = nil
                        set(tonumber(x))
                    end,
                }),
                K.glyph("sun-high", 20),
            },
            { justify = "space_between" }
        ),
        K.chips({ { 10, "10%" }, { 25, "25%" }, { 50, "50%" }, { 75, "75%" }, { 100, "100%" } }, v, function(x)
            real = nil
            set(x)
        end, { grow = true }),
    }, { right = { K.text(v .. "%", 14, K.accent, "bold") } })
end

store.changed = function()
    render()
end
K.every(0.3, function()
    if pending then
        K.msg("brightness-set", pending .. "%")
        pending = nil
        store.save()
    end
end)
K.every(5, function()
    if pending then
        return
    end
    for _, d in ipairs(noctalia.listDir("/sys/class/backlight") or {}) do
        local base = "/sys/class/backlight/" .. d
        local now, top =
            tonumber(noctalia.readFile(base .. "/brightness") or ""),
            tonumber(noctalia.readFile(base .. "/max_brightness") or "")
        if now and top and top > 0 then
            real = K.round(now / top * 100)
            break
        end
    end
    render()
end)
function update()
    K.tick()
end
