--!nonstrict
local tr = noctalia.tr
local mint, text, dim = "#9edbc8", "#e4edf1", "#abc0c8"
local hardware, quota = {due = 0}, {due = 0}
local visible = false
local script = noctalia.pluginDir() .. "/metrics.py"
noctalia.setUpdateInterval(1000)

local function label(value, size, color, width, bold)
    return ui.label({text = value, fontSize = size, color = color, maxWidth = width,
        fontWeight = bold and "bold" or "normal", maxLines = 1})
end

local function pair(left, right, heading)
    return ui.row({align = "center", justify = "space_between", gap = 6}, {
        label(left, heading and 17 or 13, heading and mint or text, 292, heading),
        label(right, 12, dim, 198),
    })
end

local function gauge(name, window, now)
    local left = window and window["until"] > now and window.left or nil
    local color = mint
    if left and left <= 10 then color = "#ff968a"
    elseif left and left <= 25 then color = "#ffcc80" end
    local amount = left and string.format("%g%%", left) or "—"
    local reset = left and tr("reset", {time = window.reset}) or tr("unavailable")
    return ui.column({gap = 5, flexGrow = 1, width = 235}, {
        ui.row({justify = "space_between"}, {
            label(tr(name), 13, text, 140), label(amount, 14, color, 80, true),
        }),
        ui.progress({progress = (left or 0) / 100, height = 6, radius = 3, fill = color, track = "#324549"}),
        label(reset, 11, dim, 224),
    })
end

local function render()
    if not visible then return end
    local now = os.time()
    local rows = {}
    local s = hardware.data
    if s and s.os then
        rows = {
            pair(s.os .. "  ·  " .. s.arch, tr("uptime", {time = s.uptime}), true),
            pair("Linux  " .. s.kernel, s.igpu),
            pair(s.cpu .. "  ·  " .. s.cores, "RAM  " .. s.ram .. "  " .. s.ddr),
            pair(s.gpu, "VRAM  " .. s.vram),
            pair(tr("storage") .. "   " .. s.root, s.home ~= "" and tr("home") .. "   " .. s.home or ""),
        }
    else
        table.insert(rows, label(tr(hardware.busy and "loading" or "system_error"), 14, mint, 480))
    end
    local show = noctalia.getConfig("codex")
    if show then
        local q = quota.data or {}
        if not q.expires or q.expires <= now then q = {} end
        local status = q.expires and "remaining" or (quota.busy and "loading" or "unavailable")
        local plan = q.plan and q.plan ~= "" and "  ·  " .. q.plan or ""
        table.insert(rows, ui.box({height = 1, fill = "#abc0c83a"}))
        table.insert(rows, pair("Codex" .. plan, tr(status), true))
        table.insert(rows, ui.row({gap = 24}, {
            gauge("session", q.session, now), gauge("weekly", q.weekly, now),
        }))
    end
    local bg = string.sub(noctalia.getConfig("background"), 1, 7)
    local alpha = noctalia.getConfig("opacity") / 100
    local layers = {}
    local photo = noctalia.getConfig("photo")
    if photo ~= "" and alpha > 0 then
        -- Paint beneath the text without reserving another row of layout space.
        local height = show and 334 or 212
        table.insert(layers, ui.column({height = 1, clip = false}, {
            ui.image({path = photo, fit = "cover", width = 560, height = height,
                radius = 15, opacity = alpha * noctalia.getConfig("strength") / 100}),
        }))
    end
    table.insert(layers, ui.column({gap = 9, padding = 18}, rows))
    panel.render(ui.column({radius = 15, clip = true, fill = bg .. string.format("%02x", math.floor(255 * alpha))}, layers))
end

local function request(sample, mode, period, timeout)
    local now = os.time()
    if sample.busy or now < sample.due then return end
    sample.busy = true
    sample.due = now + period
    local function done(result)
        sample.busy = false
        sample.data = nil
        if result.exitCode == 0 and not result.timedOut and not result.stdoutTruncated then
            local value = noctalia.json.decode(result.stdout)
            if type(value) == "table" then sample.data = value end
        end
        render()
    end
    if not noctalia.runAsync({"python3", "-I", script, mode}, done, timeout) then done({}) end
end

function update()
    if not visible then return end
    request(hardware, "system", 10, 4500)
    if noctalia.getConfig("codex") then request(quota, "quota", 120, 17000) end
    render()
end

function onOpen()
    visible = true
    update()
end

function onClose()
    visible = false
end
