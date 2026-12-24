--!nonstrict
local K = require("./lib/kit.luau").sized()
local folder = K.cfg("folder", "~/Pictures")
local files, at, job = {}, 0, nil

local function show()
    if #files == 0 then
        return K.frame({ K.empty("photo", "Choose a folder with pictures in this widget's settings.") })
    end
    local function go(by)
        return function()
            at = (at + by - 1) % #files + 1
            job.soon(K.cfg("seconds", 30))
            show()
        end
    end
    desktopWidget.render(
        ui.image({
            path = files[at],
            width = K.fixed[1] - 20,
            height = K.fixed[2] - 20,
            fit = "cover",
            radius = K.r(12),
            onClick = go(1),
        })
    )
end

local function scan()
    files = {}
    for _, f in ipairs(noctalia.listDir(folder) or {}) do
        local ext = f:lower():match("%.(%w+)$")
        if ext == "jpg" or ext == "jpeg" or ext == "png" or ext == "webp" or ext == "avif" then
            table.insert(files, folder .. "/" .. f)
        end
        if #files >= 2000 then
            break
        end
    end
    if K.cfg("shuffle", true) then
        K.shuffle(files)
    else
        table.sort(files)
    end
    at = 1
end

scan()
job = K.every(K.cfg("seconds", 30), function()
    show()
    at += 1
    if at > #files then
        scan()
    end
end)
function update()
    K.tick()
end
