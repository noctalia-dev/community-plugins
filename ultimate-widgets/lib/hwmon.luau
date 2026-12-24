--!nonstrict
-- Reads every temperature and fan sensor the kernel exposes, in one command.
local K = require("./kit.luau")
local NAMES = {
    coretemp = "CPU",
    k10temp = "CPU",
    zenpower = "CPU",
    nvme = "SSD",
    amdgpu = "GPU",
    nouveau = "GPU",
    i915 = "GPU",
    xe = "GPU",
    acpitz = "Board",
    iwlwifi_1 = "Wi-Fi",
    drivetemp = "Disk",
}
local SCRIPT = [[for f in /sys/class/hwmon/hwmon*/temp*_input /sys/class/hwmon/hwmon*/fan*_input; do
[ -r "$f" ] || continue; v=$(cat "$f" 2>/dev/null) || continue; d=${f%/*}; b=${f%_input}
printf '%s|%s|%s|%s\n' "$(cat "$d/name" 2>/dev/null)" "${f##*/}" "$(cat "${b}_label" 2>/dev/null)" "$v"; done]]

return function(kind, cb)
    K.run(SCRIPT, function(out)
        local list, count = {}, {}
        for _, l in ipairs(K.lines(out)) do
            local chip, file, label, value = l:match("^(.-)|(.-)|(.-)|(-?%d+)$")
            if chip and file:sub(1, #kind) == kind then
                local base = NAMES[chip] or (chip:gsub("_", " "))
                local name = label ~= "" and base .. " " .. label or base
                count[name] = (count[name] or 0) + 1
                if count[name] > 1 then
                    name ..= " " .. count[name]
                end
                table.insert(list, { name = name, chip = chip, label = label, value = tonumber(value) })
            end
        end
        cb(list)
    end)
end
