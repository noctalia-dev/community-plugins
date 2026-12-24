--!nonstrict
local K = require("./lib/kit.luau")
local url, token, ids = (K.cfg("url", ""):gsub("/+$", "")), K.cfg("token", ""), K.cfg("entities", {})
local data, err, job, render = {}, nil, nil, nil
local HEAD = { "Authorization: Bearer " .. token, "Content-Type: application/json" }
local GLYPH = {
    light = "bulb",
    switch = "plug",
    sensor = "gauge",
    binary_sensor = "eye",
    climate = "temperature",
    lock = "lock",
    cover = "window",
    fan = "propeller",
    media_player = "device-speaker",
    scene = "wand",
    script = "player-play",
    automation = "robot",
    input_boolean = "toggle-right",
}
local CAN = {
    light = true,
    switch = true,
    fan = true,
    cover = true,
    automation = true,
    input_boolean = true,
    media_player = true,
    scene = true,
    script = true,
}

function render()
    if url == "" or token == "" or #ids == 0 then
        return K.show(
            "home",
            "Home Assistant",
            {
                K.empty(
                    "home",
                    "Add your server address, a long-lived access token and some entities in this widget's settings."
                ),
            }
        )
    end
    local cells = {}
    for i, id in ipairs(ids) do
        local e, kind = data[id], id:match("^([^.]+)")
        local on = e and (e.state == "on" or e.state == "open" or e.state == "playing" or e.state == "unlocked")
        local value = not e and (err or "...")
            or e.state .. (e.attributes.unit_of_measurement and " " .. e.attributes.unit_of_measurement or "")
        cells[i] = ui.row(
            {
                key = id,
                width = 146,
                height = 52,
                radius = K.r(14),
                padding = 8,
                gap = 8,
                align = "center",
                fill = on and K.alpha(K.accent, 0.25) or K.soft,
                onClick = CAN[kind] and function()
                    local service = (kind == "scene" or kind == "script") and "turn_on" or "toggle"
                    K.get(url .. "/api/services/homeassistant/" .. service, function(_, e2)
                        if e2 and not e2:find("Unexpected") then
                            noctalia.notifyError("Home Assistant", e2)
                        end
                        job.soon(0.7)
                    end, {
                        method = "POST",
                        headers = HEAD,
                        body = noctalia.json.encode({ entity_id = id }),
                    })
                end or nil,
            },
            {
                K.glyph(GLYPH[kind] or "home", 20, on and K.accent or K.muted),
                K.col(
                    {
                        K.line(e and e.attributes.friendly_name or id, 96, 12, "on_surface", "bold"),
                        K.line(value, 96, 10, on and K.accent or K.muted),
                    },
                    { gap = 0 }
                ),
            }
        )
    end
    K.show(
        "home",
        "Home Assistant",
        { K.grid(cells, 2, 8) },
        { right = { K.icon("external-link", function()
            K.open(url)
        end) } }
    )
end
render()
job = K.every(10, function()
    if url == "" or token == "" then
        return
    end
    for _, id in ipairs(ids) do
        K.get(url .. "/api/states/" .. K.enc(id), function(d, e)
            if d then
                data[id], err = d, nil
            else
                err = e
            end
            render()
        end, { headers = HEAD })
    end
end)
function update()
    K.tick()
end
