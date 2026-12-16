--!nonstrict
-- Polls the target bar's hide state every 2s and publishes it to shared
-- plugin state. pinned = the bar stays visible (no hide mode active).

local function configPath()
    local p = noctalia.getConfig("config_path")
    if p == nil or p == "" then
        return "bar.dock.smart_auto_hide"
    end
    return p
end

-- config_path names one bar hide mode (e.g. bar.dock.smart_auto_hide); the
-- sibling hide mode lives in the same bar section (e.g. bar.dock.auto_hide).
local function siblingPath(path)
    local parent, leaf = path:match("^(.*)(%.[^.]+)$")
    if leaf == ".smart_auto_hide" then
        return parent .. ".auto_hide"
    elseif leaf == ".auto_hide" then
        return parent .. ".smart_auto_hide"
    end
    return nil
end

local function poll()
    local path = configPath()
    local primary = noctalia.getSetting(path)
    if primary == nil then
        -- No host snapshot, no bar with that name, or a config_path that
        -- matched no config key.
        noctalia.state.set("pinned", nil)
        noctalia.state.set("error", noctalia.tr("error.no_setting", { path = path }))
        return
    end
    local sibling = siblingPath(path)
    if sibling ~= nil and primary == true and noctalia.getSetting(sibling) == true then
        -- bar.cpp: while smart_auto_hide is on, hiding ignores auto_hide, but
        -- once smart_auto_hide is cleared, auto_hide keeps hiding the bar. A
        -- bar running both modes can never be pinned, so report it instead of
        -- confirming a pin.
        noctalia.state.set("pinned", false)
        noctalia.state.set("error", noctalia.tr("error.both_modes"))
        return
    end
    -- Hide mode on -> the bar gets out of the way -> not pinned.
    noctalia.state.set("pinned", not primary)
    noctalia.state.set("error", nil)
end

noctalia.setUpdateInterval(2000)
poll()

function update()
    poll()
end
