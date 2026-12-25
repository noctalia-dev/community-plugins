--!nonstrict
-- Two-column panel UI for Noctalia v5 daybar.
-- Left: 100% native stacked bar chart + live breakdown list (zero SVG, zero flicker).
-- Right: "+ add activities" inline input, start/pause/stop controls, and activity list.

local tracker = require("./lib/tracker.luau")

local BAR_WIDTH = 264
local isOpen = false
local inputMode = nil -- nil | "activity" | "time"
local inputText = ""
local inputSeed = 0
local errorMessage = ""
local confirmDelete = nil
local lastRenderedSec = -1

local render

local function syncTick(state)
    local running = isOpen and state == "running"
    if type(panel) == "table" and type(panel.setNeedsFrameTick) == "function" then
        panel.setNeedsFrameTick(running)
    end
    noctalia.setUpdateInterval(running and 1000 or 5000)
end

local function computeSegmentWidths(slices, totalWidth, gap)
    local count = #slices
    if count == 0 then
        return {}
    end
    local usable = math.max(count * 4, totalWidth - gap * (count - 1))
    local widths = {}
    local used = 0

    for i, sl in ipairs(slices) do
        local w = math.max(4, math.floor(sl.ratio * usable + 0.5))
        widths[i] = w
        used = used + w
    end

    local diff = usable - used
    if diff ~= 0 then
        local largestIdx = 1
        for i = 2, count do
            if widths[i] > widths[largestIdx] then
                largestIdx = i
            end
        end
        widths[largestIdx] = math.max(4, widths[largestIdx] + diff)
    end

    return widths
end

local function closeInlineInput()
    inputMode = nil
    inputText = ""
    errorMessage = ""
end

local function submitNewActivity(rawText)
    local ok, err = tracker.apply(function(fresh)
        return tracker.addActivity(fresh, rawText)
    end)
    if ok then
        closeInlineInput()
        inputSeed = inputSeed + 1
    else
        errorMessage = err or "Unable to add activity"
    end
    render()
end

local function submitAddTime(rawDuration)
    local ok, err = tracker.apply(function(fresh, now)
        return tracker.addTime(fresh, fresh.selected_activity, rawDuration, now)
    end)
    if ok then
        closeInlineInput()
        inputSeed = inputSeed + 1
    else
        errorMessage = err or "Unable to add time"
    end
    render()
end

local function buildDayBar(slices, grandTotal, surfaceVar, onSurface)
    local barInnerWidth = BAR_WIDTH - 6
    local barGap = 2
    local barChildren = {}

    if grandTotal <= 0 or #slices == 0 then
        table.insert(barChildren, ui.label({
            key = "bar_empty_lbl",
            text = "No time logged yet",
            fontSize = 11,
            color = onSurface,
            opacity = 0.65,
        }))
    else
        local segWidths = computeSegmentWidths(slices, barInnerWidth, barGap)
        for i, sl in ipairs(slices) do
            local pct = math.floor(sl.ratio * 100 + 0.5)
            table.insert(barChildren, ui.box({
                key = "seg_" .. sl.name,
                width = segWidths[i],
                height = 22,
                radius = 5,
                fill = sl.color,
                tooltip = string.format("%s · %s (%d%%)", sl.name, tracker.formatHuman(sl.seconds), pct),
            }))
        end
    end

    local breakdownRows = {}
    for _, sl in ipairs(slices) do
        local pct = math.floor(sl.ratio * 100 + 0.5)
        local fillWidth = math.min(BAR_WIDTH, math.max(4, math.floor(sl.ratio * BAR_WIDTH + 0.5)))

        table.insert(breakdownRows, ui.column({
            key = "bd_" .. sl.name,
            width = BAR_WIDTH,
            gap = 4,
        }, {
            ui.row({ width = BAR_WIDTH, align = "center", justify = "space_between" }, {
                ui.row({ gap = 6, align = "center", flexGrow = 1 }, {
                    ui.box({ width = 8, height = 8, radius = 4, fill = sl.color }),
                    ui.label({ key = "bd_name_" .. sl.name, text = sl.name, fontSize = 12, color = onSurface }),
                }),
                ui.row({ gap = 8, align = "center" }, {
                    ui.label({
                        key = "bd_dur_" .. sl.name,
                        text = tracker.formatHuman(sl.seconds),
                        fontSize = 12,
                        fontWeight = "bold",
                        color = onSurface,
                    }),
                    ui.label({
                        key = "bd_pct_" .. sl.name,
                        text = string.format("%d%%", pct),
                        fontSize = 11,
                        color = onSurface,
                        opacity = 0.65,
                    }),
                }),
            }),
            ui.row({ width = BAR_WIDTH, height = 5, radius = 3, fill = surfaceVar, align = "center" }, {
                ui.box({ key = "bd_fill_" .. sl.name, width = fillWidth, height = 5, radius = 3, fill = sl.color }),
            }),
        }))
    end

    if #breakdownRows == 0 then
        table.insert(breakdownRows, ui.label({
            key = "bd_empty",
            text = "Pick an activity on the right and press start to track your day.",
            fontSize = 11,
            color = onSurface,
            opacity = 0.65,
        }))
    end

    return ui.column({ width = 282, gap = 12, align = "start" }, {
        ui.row({ width = BAR_WIDTH, align = "center", justify = "space_between" }, {
            ui.label({ text = "Today", fontSize = 14, fontWeight = "bold", color = "primary" }),
            ui.label({
                key = "today_total",
                text = tracker.formatHuman(grandTotal),
                fontSize = 13,
                fontWeight = "bold",
                color = onSurface,
                opacity = 0.9,
            }),
        }),
        ui.row({
            width = BAR_WIDTH,
            height = 28,
            radius = 8,
            fill = surfaceVar,
            padding = 3,
            gap = barGap,
            align = "center",
            justify = (grandTotal <= 0) and "center" or "start",
        }, barChildren),
        ui.separator({ width = BAR_WIDTH }),
        ui.column({ width = BAR_WIDTH, gap = 10, align = "start" }, breakdownRows),
    })
end

local function buildAddSection(data)
    if inputMode == "activity" or inputMode == "time" then
        local isTime = (inputMode == "time")
        local target = data.selected_activity or ""
        local placeholder = isTime
            and string.format("Add to %s (45m, 1h 30m, 1:30)", target ~= "" and target or "activity")
            or "New activity name..."
        local submit = isTime and submitAddTime or submitNewActivity

        return ui.column({ key = "add_inline_col", gap = 6 }, {
            ui.row({ key = "add_inline_row", gap = 6, align = "center" }, {
                ui.input({
                    key = "inline_input_" .. inputMode .. "_" .. tostring(inputSeed),
                    value = inputText,
                    placeholder = placeholder,
                    flexGrow = 1,
                    controlSize = "sm",
                    focus = true,
                    onChange = function(val)
                        inputText = val or ""
                        errorMessage = ""
                    end,
                    onSubmit = function(val)
                        submit(val or inputText)
                    end,
                }),
                ui.button({
                    key = "inline_submit_btn",
                    text = "Add",
                    variant = "primary",
                    controlSize = "sm",
                    onClick = function()
                        submit(inputText)
                    end,
                }),
                ui.button({
                    key = "inline_cancel_btn",
                    glyph = "x",
                    variant = "ghost",
                    controlSize = "sm",
                    tooltip = "Cancel",
                    onClick = function()
                        closeInlineInput()
                        render()
                    end,
                }),
            }),
        })
    end

    local atLimit = #data.activities >= tracker.MAX_ACTIVITIES
    local hasSelected = (data.selected_activity ~= nil and data.selected_activity ~= "")
    local addLabel = atLimit
        and string.format("Max %d/%d activities", #data.activities, tracker.MAX_ACTIVITIES)
        or string.format("+ add activities (%d/%d)", #data.activities, tracker.MAX_ACTIVITIES)

    return ui.row({ key = "add_buttons_row", gap = 6, align = "center" }, {
        ui.button({
            key = "open_add_activity_btn",
            text = addLabel,
            variant = "outline",
            controlSize = "sm",
            contentAlign = "start",
            flexGrow = 1,
            enabled = not atLimit,
            tooltip = atLimit and "Remove an activity before adding a new one" or "Add a new activity",
            onClick = function()
                inputMode = "activity"
                confirmDelete = nil
                inputText = ""
                errorMessage = ""
                inputSeed = inputSeed + 1
                render()
            end,
        }),
        ui.button({
            key = "open_add_time_btn",
            text = "+ time",
            variant = "outline",
            controlSize = "sm",
            enabled = hasSelected,
            tooltip = hasSelected
                and ("Add manual time to " .. data.selected_activity)
                or "Select an activity first",
            onClick = function()
                inputMode = "time"
                confirmDelete = nil
                inputText = ""
                errorMessage = ""
                inputSeed = inputSeed + 1
                render()
            end,
        }),
    })
end

local function buildControls(data, state, active)
    local targetActivity = data.selected_activity
    local isRunningSelected = (state == "running" and active and active.activity == targetActivity)
    local canStart = (targetActivity ~= nil and targetActivity ~= "") and not isRunningSelected
    local startLabel = (state == "paused" and active and active.activity == targetActivity) and "resume" or "start"

    return ui.row({ key = "controls_row", gap = 6, align = "center" }, {
        ui.button({
            key = "ctrl_start_btn",
            text = startLabel,
            glyph = "player-play",
            variant = canStart and "primary" or "secondary",
            controlSize = "sm",
            flexGrow = 1,
            enabled = canStart,
            onClick = function()
                local ok, err = tracker.apply(function(fresh, now)
                    return tracker.start(fresh, fresh.selected_activity, now)
                end)
                errorMessage = ok and "" or (err or errorMessage)
                render()
            end,
        }),
        ui.button({
            key = "ctrl_pause_btn",
            text = "pause",
            glyph = "player-pause",
            variant = "outline",
            controlSize = "sm",
            flexGrow = 1,
            enabled = (state == "running"),
            onClick = function()
                if tracker.apply(tracker.pause) then
                    errorMessage = ""
                end
                render()
            end,
        }),
        ui.button({
            key = "ctrl_stop_btn",
            text = "stop",
            glyph = "player-stop",
            variant = "outline",
            controlSize = "sm",
            flexGrow = 1,
            enabled = (state == "running" or state == "paused"),
            onClick = function()
                if tracker.apply(tracker.stop) then
                    errorMessage = ""
                end
                render()
            end,
        }),
    })
end

local function buildStatusRow(data, state, active, now, onSurface)
    local statusText
    if active then
        local clock = tracker.formatClock(tracker.sessionElapsed(data, now))
        local tag = (state == "running") and "RUNNING" or "PAUSED"
        statusText = string.format("%s · %s · %s", tag, active.activity, clock)
    else
        statusText = "IDLE · Select an activity and press start"
    end

    local dotColor = (state == "running") and "primary" or ((state == "paused") and "tertiary" or "outline")
    return ui.row({ key = "status_row", gap = 6, align = "center" }, {
        ui.box({ key = "status_dot", width = 7, height = 7, radius = 4, fill = dotColor }),
        ui.label({ key = "status_label", text = statusText, fontSize = 11, color = onSurface, opacity = 0.85 }),
    })
end

local function buildActivityList(data, state, active, totals)
    local rows = {}
    for _, name in ipairs(data.activities) do
        local actName = name
        local isSelected = (data.selected_activity == actName)
        local isRunningThis = (active and active.state == "running" and active.activity == actName)
        local isPausedThis = (active and active.state == "paused" and active.activity == actName)
        local sec = totals[actName] or 0
        local display = (sec > 0) and string.format("%s  (%s)", actName, tracker.formatHuman(sec)) or actName
        local dotColor = tracker.colorForActivity(data, actName)

        if confirmDelete == actName then
            table.insert(rows, ui.row({ key = "act_confirm_" .. actName, gap = 6, align = "center" }, {
                ui.label({ text = string.format('Remove "%s"?', actName), fontSize = 12, flexGrow = 1 }),
                ui.button({
                    text = "Remove",
                    variant = "destructive",
                    controlSize = "sm",
                    onClick = function()
                        tracker.apply(function(fresh, now)
                            return tracker.removeActivity(fresh, actName, now)
                        end)
                        confirmDelete = nil
                        render()
                    end,
                }),
                ui.button({
                    text = "Cancel",
                    variant = "ghost",
                    controlSize = "sm",
                    onClick = function()
                        confirmDelete = nil
                        render()
                    end,
                }),
            }))
        else
            local isHighlighted = isRunningThis or isPausedThis or isSelected
            table.insert(rows, ui.row({ key = "act_row_" .. actName, gap = 6, align = "center" }, {
                ui.box({ width = 8, height = 8, radius = 4, fill = dotColor }),
                ui.button({
                    key = "act_btn_" .. actName .. (isHighlighted and "_on" or "_off"),
                    text = display,
                    variant = isHighlighted and "primary" or "outline",
                    selected = isHighlighted,
                    controlSize = "sm",
                    contentAlign = "start",
                    flexGrow = 1,
                    tooltip = (state == "running" and not isRunningThis)
                        and ("Stop current session & select " .. actName)
                        or ("Select " .. actName),
                    onClick = function()
                        tracker.apply(function(fresh, now)
                            return tracker.selectOrSwitch(fresh, actName, now)
                        end)
                        confirmDelete = nil
                        errorMessage = ""
                        render()
                    end,
                }),
                ui.button({
                    key = "act_del_" .. actName,
                    glyph = "x",
                    variant = "ghost",
                    controlSize = "sm",
                    tooltip = "Remove " .. actName,
                    onClick = function()
                        confirmDelete = actName
                        render()
                    end,
                }),
            }))
        end
    end

    if #rows == 0 then
        table.insert(rows, ui.label({
            text = "No activities yet. Click '+ add activities' above.",
            fontSize = 12,
            opacity = 0.7,
        }))
    end

    return ui.scroll({ key = "activity_scroll", flexGrow = 1 }, {
        ui.column({ key = "activity_list_col", gap = 6 }, rows),
    })
end

render = function()
    if not isOpen then
        return
    end

    local now = os.time()
    lastRenderedSec = now
    local data = tracker.load()
    local state = tracker.sessionState(data)
    local active = data.active_session
    local totals = tracker.todayTotals(data, now)
    local slices, grandTotal = tracker.buildSlices(data, now)
    local _, _, surfaceVar, onSurface = tracker.palette()

    syncTick(state)

    local rightChildren = {
        buildAddSection(data),
        buildControls(data, state, active),
        buildStatusRow(data, state, active, now, onSurface),
        ui.separator({ key = "right_sep" }),
        buildActivityList(data, state, active, totals),
    }

    if errorMessage ~= "" then
        table.insert(rightChildren, 4, ui.label({
            key = "error_label",
            text = errorMessage,
            fontSize = 11,
            color = "error",
        }))
    end

    panel.render(
        ui.row({ gap = 18, padding = 14, align = "start" }, {
            buildDayBar(slices, grandTotal, surfaceVar, onSurface),
            ui.column({ flexGrow = 1, gap = 8 }, rightChildren),
        })
    )
end

noctalia.state.watch(tracker.STATE_KEY, function()
    if isOpen then
        render()
    end
end)

function onOpen(_context)
    isOpen = true
    lastRenderedSec = -1
    errorMessage = ""
    confirmDelete = nil
    render()
end

function onClose()
    isOpen = false
    closeInlineInput()
    confirmDelete = nil
    lastRenderedSec = -1
    if type(panel) == "table" and type(panel.setNeedsFrameTick) == "function" then
        panel.setNeedsFrameTick(false)
    end
end

function onFrameTick(_deltaMs)
    if isOpen and os.time() ~= lastRenderedSec then
        render()
    end
end

function update()
    if isOpen and os.time() ~= lastRenderedSec then
        render()
    end
end
