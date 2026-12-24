--!nonstrict
local K = require("./lib/kit.luau")
local encode = require("./lib/qr.luau")
local text, file, err, serial, render = K.cfg("text", ""), nil, nil, 0, nil
local SIZE = 220
local dir = (noctalia.pluginDataDir() or "data")
-- Unique per copy of the widget; the two names alternate so the image reloads.
local id = string.format("%x", math.random(1, 2 ^ 30))

local work

local function draw(t)
    local m, n = encode(t, coroutine.yield)
    if not m then
        err, file = n, nil
        return
    end
    local d = {}
    for y = 0, n - 1 do
        local x, row = 0, m[y]
        if y % 8 == 0 then
            coroutine.yield()
        end
        while x < n do
            if row[x] then
                local from = x
                while x < n and row[x] do
                    x += 1
                end
                table.insert(d, "M" .. from + 3 .. " " .. y + 3 .. "h" .. x - from .. "v1h-" .. x - from .. "z")
            else
                x += 1
            end
        end
    end
    local s = n + 6
    if file then
        noctalia.removeFile(file)
    end
    serial += 1
    file = dir .. "/qr-" .. id .. "-" .. serial .. ".svg"
    noctalia.writeFile(
        file,
        '<svg xmlns="http://www.w3.org/2000/svg" width="'
            .. s * 12
            .. '" height="'
            .. s * 12
            .. '" viewBox="0 0 '
            .. s
            .. " "
            .. s
            .. '" shape-rendering="crispEdges"><rect width="100%" height="100%" fill="#fff"/><path fill="#000" d="'
            .. table.concat(d)
            .. '"/></svg>'
    )
end
local function make(t, label)
    text, err, work = label or t, nil, nil
    if t == "" then
        file = nil
        return render()
    end
    work = coroutine.create(function()
        draw(t)
    end)
    render()
end
local function esc(s)
    return (s:gsub('([\\;,:"])', "\\%1"))
end

function render()
    K.show("qrcode", "QR Code", {
        file
                and K.row(
                    {
                        ui.image({
                            key = file,
                            path = file,
                            width = SIZE,
                            height = SIZE,
                            radius = K.r(12),
                            fit = "contain",
                        }),
                    },
                    { justify = "center" }
                )
            or K.empty("qrcode", err or "Turn text, a link or your Wi-Fi into a code your phone can scan."),
        file and K.line(text, SIZE + 20, 11, K.muted) or nil,
        K.row({
            K.btn("Text", function()
                K.ask1("Text or link", "qrcode", "https://example.com", nil, make, "Create")
            end, { variant = "primary", flexGrow = 1 }),
            K.btn("Clipboard", function()
                make(K.trim(noctalia.clipboardText() or ""))
            end, { flexGrow = 1 }),
            K.btn("Wi-Fi", function()
                K.ask(
                    "Wi-Fi code",
                    "wifi",
                    { { key = "n", label = "Network name" }, { key = "p", label = "Password", password = true } },
                    function(v)
                        make(
                            "WIFI:T:"
                                .. (v.p ~= "" and "WPA" or "nopass")
                                .. ";S:"
                                .. esc(v.n)
                                .. ";"
                                .. (v.p ~= "" and "P:" .. esc(v.p) .. ";" or "")
                                .. ";",
                            "Wi-Fi: " .. v.n
                        )
                    end,
                    "Create"
                )
            end, { flexGrow = 1 }),
        }, { gap = 6 }),
    }, { width = 260 })
end

make(text)
K.every(0.03, function()
    if not work then
        return
    end
    local ok, e = coroutine.resume(work)
    if not ok then
        err, file = tostring(e), nil
    end
    if coroutine.status(work) == "dead" then
        work = nil
        render()
    end
end)
function update()
    K.tick()
end
function onExit()
    if file then
        noctalia.removeFile(file)
    end
end
