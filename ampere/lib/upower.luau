--!nonstrict
-- UPower through `upower --dump`.

local exec = require("./exec.luau")
local model = require("./model.luau")

local M = {}

local function trim(text)
    return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local DUMP_KIND = {
    ["mouse"] = "mouse",
    ["keyboard"] = "keyboard",
    ["gaming-input"] = "gaming",
    ["gaming input"] = "gaming",
    ["touchpad"] = "touchpad",
    ["tablet"] = "tablet",
    ["pen"] = "pen",
    ["phone"] = "phone",
    ["headset"] = "headset",
    ["headphones"] = "headphones",
    ["speakers"] = "speakers",
}

local function parseDump(text)
    local devices = {}
    local blocks = (text or "") .. "\n\n"
    for block in blocks:gmatch("(.-)\n%s*\n") do
        if block:find("^%s*Device:") then
            local kind
            local props = {}
            for line in block:gmatch("[^\n]+") do
                local key, value = line:match("^%s*([%w%-%s]-):%s*(.-)%s*$")
                if key ~= nil and key ~= "" then
                    props[key:lower()] = value
                else
                    local word = trim(line)
                    if DUMP_KIND[word] ~= nil then
                        kind = DUMP_KIND[word]
                    end
                end
            end
            local present = (props["present"] or "yes") ~= "no"
            local powerSupply = (props["power supply"] or "no") == "yes"
            local pct = tonumber((props["percentage"] or ""):match("[%d%.]+"))
            if kind ~= nil and present and not powerSupply and pct ~= nil then
                devices[#devices + 1] = {
                    key = model.deviceKey(
                        props["serial"] or "",
                        props["model"] or "",
                        props["vendor"] or "",
                        props["native-path"] or ""
                    ),
                    name = model.deviceName(props["vendor"] or "", props["model"] or ""),
                    kind = kind,
                    glyph = model.glyphFor(kind),
                    pct = math.floor(pct + 0.5),
                    state = model.stateFromText(props["state"] or ""),
                }
            end
        end
    end
    return devices
end

function M.fetch(cb)
    if not noctalia.commandExists("upower") then
        cb(nil, noctalia.tr("errors.upower"))
        return
    end
    exec.run({ "upower", "--dump" }, 10000, function(result)
        if result == nil or result.exitCode ~= 0 then
            cb(nil, noctalia.tr("errors.upower"))
            return
        end
        cb(parseDump(result.stdout or ""))
    end)
end

return M
