--!nocheck
-- SuperBar network speed bar widget: shows download/upload rates from the shared
-- service snapshot. Add it to the bar separately from the main icon widget.

local lb = require("./lib/superbar.luau")

local snap = noctalia.state.get(lb.SNAP_KEY) or {}

local function render()
    local net = type(snap.net) == "table" and snap.net or {}
    local rx = tonumber(net.rxBytesPerSec) or 0
    local tx = tonumber(net.txBytesPerSec) or 0
    local showRx = lb.flag("show_speed_rx", true)
    local showTx = lb.flag("show_speed_tx", true)

    local children = {}
    if showRx then
        children[#children + 1] = ui.label({
            text = "↓ " .. lb.rate(rx),
            color = "primary",
            fontWeight = "medium",
        })
    end
    if showTx then
        children[#children + 1] = ui.label({
            text = "↑ " .. lb.rate(tx),
            color = "secondary",
            fontWeight = "medium",
        })
    end
    if #children == 0 then
        children[#children + 1] = ui.label({ text = "" })
    end

    local container = barWidget.isVertical() and ui.column or ui.row
    barWidget.render(container({ gap = 4, align = "center" }, children))

    local rows = {}
    if showRx then
        rows[#rows + 1] = { key = lb.tr("tt_download", "Download"), value = lb.rate(rx) .. "/s" }
    end
    if showTx then
        rows[#rows + 1] = { key = lb.tr("tt_upload", "Upload"), value = lb.rate(tx) .. "/s" }
    end
    if type(net.interfaces) == "table" then
        local names = {}
        for name, info in pairs(net.interfaces) do
            if type(info) == "table" then
                local total = (tonumber(info.rxBytesPerSec) or 0) + (tonumber(info.txBytesPerSec) or 0)
                if total > 0 then
                    names[#names + 1] = { name = name, total = total, info = info }
                end
            end
        end
        table.sort(names, function(a, b)
            return a.total > b.total
        end)
        for i = 1, math.min(3, #names) do
            local entry = names[i]
            rows[#rows + 1] = {
                key = entry.name,
                value = string.format("↓%s/s ↑%s/s", lb.rate(entry.info.rxBytesPerSec or 0), lb.rate(entry.info.txBytesPerSec or 0)),
            }
        end
    end
    barWidget.setTooltip(rows)
end

noctalia.state.watch(lb.SNAP_KEY, function(value)
    if type(value) == "table" then
        snap = value
        render()
    end
end)

function update()
    noctalia.setUpdateInterval(1000)
    render()
end

function onClick()
    noctalia.togglePanel("ylxc/superbar:panel")
end

function onRightClick()
    pcall(noctalia.state.set, lb.POKE_KEY, os.time())
end

function onIpc(event, _payload)
    if event == "refresh" or event == "poke" then
        pcall(noctalia.state.set, lb.POKE_KEY, os.time())
    elseif event == "panel" then
        noctalia.togglePanel("ylxc/superbar:panel")
    end
end
