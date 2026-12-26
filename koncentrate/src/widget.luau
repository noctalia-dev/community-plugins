--!nonstrict
-- Status bar widget for Koncentrate.
-- Shows a dynamic circular ring progress indicator (matching Plasma's compact pie timer)
-- plus optional remaining time, with click-to-toggle panel and right-click play/pause.

local common = require("./src/common.luau")

local timerData: any = nil
local tasksData: any = nil

local function render()
    local timer = timerData or {
        timerState = 0,
        stateVal = 1,
        counterSeconds = 1500,
        initialSeconds = 1500,
        progress = 1,
        numberOfSessions = 5,
        display = "25:00",
    }
    local tasks = tasksData or { done = 0, total = 0 }

    local phaseColor, _ = common.phaseColors(timer.stateVal or 1, timer.numberOfSessions or 5)
    local isRunning = timer.timerState == 1
    local ringColor = isRunning and phaseColor or (phaseColor .. "/0.75")
    local showTime = noctalia.getConfig("show_time") ~= false
    local isVertical = barWidget.isVertical()

    local ringNode = ui.ring({
        key = "bar-ring",
        progress = timer.progress or 1,
        fill = ringColor,
        track = "on_surface/0.18",
        thickness = 3,
        width = 18,
        height = 18,
    })

    local children = { ringNode }
    if showTime then
        local timeText = timer.display or "25:00"
        if isVertical then
            timeText = (string.gsub(timeText, ":", "\n"))
        end
        table.insert(children, ui.label({
            key = "bar-time",
            text = timeText,
            fontSize = isVertical and 10 or 12,
            fontWeight = isRunning and "bold" or "normal",
            color = isRunning and phaseColor or "on_surface",
            textAlign = "center",
        }))
    end

    if isVertical then
        barWidget.render(ui.column({ gap = 2, align = "center", justify = "center" }, children))
    else
        barWidget.render(ui.row({ gap = 6, align = "center", justify = "center" }, children))
    end

    local statusText = noctalia.tr(common.phaseStatusKey(timer.stateVal or 1, timer.numberOfSessions or 5))
    local runText = isRunning and noctalia.tr("bar.running") or noctalia.tr("bar.paused")
    barWidget.setTooltip({
        { key = statusText, value = string.format("%s (%s)", timer.display or "25:00", runText) },
        { key = noctalia.tr("todo.title"), value = string.format("%d/%d", tasks.done or 0, tasks.total or 0) },
    })
end

function onClick()
    noctalia.togglePanel(common.PANEL_ID)
end

function onRightClick()
    common.sendCmd("toggle")
end

function onConfigChanged()
    render()
end

noctalia.state.watch(common.STATE_TIMER, function(v)
    timerData = v
    render()
end)

noctalia.state.watch(common.STATE_TASKS, function(v)
    tasksData = v
    render()
end)

timerData = noctalia.state.get(common.STATE_TIMER)
tasksData = noctalia.state.get(common.STATE_TASKS)
render()
