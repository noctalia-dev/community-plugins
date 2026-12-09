local PLUGIN_ID = "superjaba2000/gigactl"

local DEFAULT_UPDATE_INTERVAL = 800

local glyphs = {
    ["quiet"] = "car-fan",
    ["balanced"] = "car-fan-1",
    ["performance"] = "car-fan-2",
    ["max"] = "car-fan-3",
    ["manual"] = "car-fan",
}

function update()
    local updateInterval = tonumber(noctalia.getConfig("update_interval"))
        or DEFAULT_UPDATE_INTERVAL
    noctalia.setUpdateInterval(updateInterval)

    local activeProfile = noctalia.state.get("active-profile") or "unknown"
    local showProfileGlyph = noctalia.getConfig("show_profile_glyph") == true
    local glyph = showProfileGlyph and (glyphs[activeProfile] or "gauge") or "gauge"

    barWidget.setGlyph(glyph)
end

noctalia.state.watch("active-profile", function(profile)
    update()
end)

function onClick()
    noctalia.togglePanel(PLUGIN_ID .. ":panel")
end
