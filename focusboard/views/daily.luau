--!nonstrict
-- Tab 2: Recurring Daily Habits, 30-week GitHub Consistency Heatmap,
-- and clickable Day Inspector.

local Model = require("../lib/model.luau")
local Heatmap = require("../lib/heatmap.luau")

local Daily = {}

Daily.HABIT_DRAG_TYPE = "focusboard-habit"

local LEFT_COL_WIDTH = 365
local HEATMAP_WEEKS = 30
local CELL_SIZE = 12
local CELL_GAP = 2
local AXIS_WIDTH = 24
local STREAK_AMBER = "#F6AD55"
local STREAK_AMBER_FILL = "#F6AD5518"
local STREAK_AMBER_BADGE = "#F6AD5526"
local STREAK_AMBER_BORDER = "#F6AD5555"
local DONE_GREEN = "#57D18C"
local DONE_GREEN_FILL = "#57D18C1C"
local DONE_GREEN_BORDER = "#57D18C4A"

local function tr(key, fallback)
    local val = noctalia.tr(key)
    if (val == nil or val == "" or val == key) and fallback ~= nil then
        return fallback
    end
    return val
end

local function daysContain(days, d)
    for _, v in ipairs(days or {}) do
        if v == d then
            return true
        end
    end
    return false
end

local function habitForm(uiState, actions)
    if not uiState.habitFormOpen then
        return nil
    end

    local dayLabels = { "M", "T", "W", "T", "F", "S", "S" }
    local dayBtns = {}
    for d = 1, 7 do
        local on = daysContain(uiState.habitFormDays, d)
        dayBtns[#dayBtns + 1] = ui.button({
            key = "hday-" .. tostring(d) .. (on and "-on" or ""),
            text = dayLabels[d],
            variant = on and "primary" or "ghost",
            controlSize = "sm",
            onClick = function()
                actions.toggleHabitFormDay(d)
            end,
        })
    end

    return ui.column({
        key = "habit-form-box",
        gap = 6,
        padding = 8,
        radius = 10,
        fill = "surface_container/0.55",
        border = "primary/0.4",
        borderWidth = 1,
    }, {
        ui.input({
            key = "habit-title-in-" .. tostring(uiState.habitFormRev),
            value = uiState.habitFormTitle,
            placeholder = tr("daily.habit_input_placeholder", "Habit name..."),
            focus = true,
            onChange = actions.setHabitFormTitle,
            onSubmit = actions.submitHabitForm,
        }),
        ui.row({ gap = 4, align = "center" }, {
            ui.button({
                text = tr("daily.preset_everyday"),
                variant = "ghost",
                controlSize = "sm",
                onClick = function()
                    actions.setHabitFormDays({ 1, 2, 3, 4, 5, 6, 7 })
                end,
            }),
            ui.button({
                text = tr("daily.preset_weekdays"),
                variant = "ghost",
                controlSize = "sm",
                onClick = function()
                    actions.setHabitFormDays({ 1, 2, 3, 4, 5 })
                end,
            }),
            ui.button({
                text = tr("daily.preset_weekends"),
                variant = "ghost",
                controlSize = "sm",
                onClick = function()
                    actions.setHabitFormDays({ 6, 7 })
                end,
            }),
        }),
        ui.row({ gap = 2, align = "center" }, dayBtns),
        ui.row({ gap = 6, align = "center" }, {
            ui.spacer({ flexGrow = 1 }),
            ui.button({
                text = tr("common.cancel"),
                variant = "ghost",
                controlSize = "sm",
                onClick = actions.closeHabitForm,
            }),
            ui.button({
                text = uiState.editingHabitId and tr("common.save") or tr("daily.add_habit"),
                variant = "primary",
                controlSize = "sm",
                onClick = function()
                    actions.submitHabitForm()
                end,
            }),
        }),
    })
end

local function habitDropSlot(keySuffix, value)
    return ui.dropZone({
        key = "hslot-" .. keySuffix,
        accepts = { Daily.HABIT_DRAG_TYPE },
        value = value,
        onDrop = "onHabitDropped",
        height = 3,
        radius = 6,
        expandOnDrag = true,
        hitSlop = 20,
    })
end

local function isHabitExpanded(data, habit, isOffDay, uiState)
    local overrides = uiState.habitExpandOverrides
    if type(overrides) == "table" and overrides[habit.id] ~= nil then
        return overrides[habit.id] == true
    end
    local steps = habit.steps
    return (data.showHabitItems ~= false)
        and (not isOffDay)
        and (not habit.completedToday)
        and type(steps) == "table"
        and #steps > 0
end

local function habitRow(data, habit, isOffDay, uiState, actions)
    local armedDelete = uiState.pendingDeleteKey == ("habit:" .. habit.id)
    local sched = Model.daysScheduleLabel(habit.days)
    local showSched = sched ~= "Every day"
    local stepDone, stepTotal = Model.habitStepProgress(habit)
    local expanded = isHabitExpanded(data, habit, isOffDay, uiState)
    local done = habit.completedToday == true

    local titleMeta = {}
    if showSched then
        titleMeta[#titleMeta + 1] = sched
    end

    local titleRowNodes = {
        ui.label({
            text = habit.title,
            fontSize = 13,
            color = (done or isOffDay) and "on_surface_variant" or "on_surface",
            maxWidth = stepTotal > 0 and 132 or 168,
            maxLines = 1,
        }),
    }
    if stepTotal > 0 then
        local allStepsDone = stepDone == stepTotal
        titleRowNodes[#titleRowNodes + 1] = ui.row({
            gap = 2,
            align = "center",
            fill = allStepsDone and DONE_GREEN_FILL or "surface_container_high/0.7",
            radius = 5,
            paddingH = 5,
            paddingV = 1,
        }, {
            ui.label({
                text = string.format("%d/%d", stepDone, stepTotal),
                fontSize = 10,
                fontWeight = "bold",
                color = allStepsDone and DONE_GREEN or "on_surface_variant",
            }),
        })
    end

    local labelNodes = {
        ui.row({ gap = 5, align = "center" }, titleRowNodes),
    }
    if #titleMeta > 0 then
        labelNodes[#labelNodes + 1] = ui.label({
            text = table.concat(titleMeta, " · "),
            fontSize = 10,
            color = "on_surface_variant",
            opacity = 0.7,
        })
    end

    local items = {
        ui.column({
            key = "hab-chk-" .. habit.id .. (done and "-on" or ""),
            width = 24,
            height = 24,
            radius = 6,
            align = "center",
            justify = "center",
            opacity = isOffDay and 0.45 or 1,
            onClick = function()
                actions.toggleHabit(habit.id)
            end,
        }, {
            ui.glyph({
                name = done and "square-check" or "square",
                size = 16,
                color = done and DONE_GREEN or "on_surface_variant",
            }),
        }),
        ui.dragSource({
            key = "hdrag-" .. habit.id,
            dragType = Daily.HABIT_DRAG_TYPE,
            payload = habit.id,
            previewAncestor = 2,
            liftFromLayout = true,
            grabCursor = false,
            flexGrow = 1,
            onClick = function()
                actions.toggleHabitExpand(habit.id)
            end,
        }, {
            ui.column({
                gap = 1,
                paddingV = 2,
                tooltip = tr("daily.expand_steps_hint", "Click to view or add items"),
            }, labelNodes),
        }),
    }

    if (habit.streak or 0) > 0 then
        items[#items + 1] = ui.row({
            gap = 2,
            align = "center",
            fill = STREAK_AMBER_BADGE,
            radius = 6,
            paddingH = 6,
            paddingV = 1,
            tooltip = string.format("Streak: %d (Best: %d)", habit.streak, habit.bestStreak or habit.streak),
        }, {
            ui.glyph({ name = "flame", size = 11, color = STREAK_AMBER }),
            ui.label({ text = tostring(habit.streak), fontSize = 11, fontWeight = "bold", color = STREAK_AMBER }),
        })
    end

    items[#items + 1] = ui.button({
        glyph = "pencil",
        variant = "ghost",
        controlSize = "sm",
        opacity = 0.65,
        tooltip = tr("daily.edit_habit"),
        onClick = function()
            actions.openEditHabit(habit.id)
        end,
    })
    items[#items + 1] = ui.button({
        key = "hab-del-" .. habit.id .. (armedDelete and "-arm" or ""),
        glyph = armedDelete and "alert-triangle" or "trash",
        variant = armedDelete and "destructive" or "ghost",
        controlSize = "sm",
        opacity = armedDelete and 1 or 0.65,
        tooltip = armedDelete and tr("common.confirm_delete_tap") or tr("common.delete"),
        onClick = function()
            actions.deleteHabit(habit.id)
        end,
    })

    local cardChildren = {
        ui.row({ gap = 4, align = "center" }, items),
    }

    if expanded then
        local stepRows = {}
        for _, stp in ipairs(habit.steps or {}) do
            local sDone = stp.done == true
            stepRows[#stepRows + 1] = ui.row({
                key = "hstep-" .. stp.id .. (sDone and "-on" or ""),
                gap = 6,
                align = "center",
                paddingH = 4,
                paddingV = 2,
                radius = 6,
                fill = sDone and DONE_GREEN_FILL or "on_surface/0",
            }, {
                ui.column({
                    key = "hstep-chk-" .. stp.id .. (sDone and "-on" or ""),
                    width = 20,
                    height = 20,
                    radius = 5,
                    align = "center",
                    justify = "center",
                    onClick = function()
                        actions.toggleHabitStep(habit.id, stp.id)
                    end,
                }, {
                    ui.glyph({
                        name = sDone and "square-check" or "square",
                        size = 14,
                        color = sDone and DONE_GREEN or "on_surface_variant",
                    }),
                }),
                ui.label({
                    text = stp.title,
                    fontSize = 12,
                    color = sDone and "on_surface_variant" or "on_surface",
                    opacity = sDone and 0.72 or 0.95,
                    maxWidth = 235,
                    maxLines = 1,
                    flexGrow = 1,
                }),
                ui.button({
                    glyph = "close",
                    variant = "ghost",
                    controlSize = "sm",
                    opacity = 0.45,
                    tooltip = tr("common.delete"),
                    onClick = function()
                        actions.deleteHabitStep(habit.id, stp.id)
                    end,
                }),
            })
        end

        stepRows[#stepRows + 1] = ui.input({
            key = "add-hstep-" .. habit.id .. "-" .. tostring(uiState.inputRev),
            placeholder = tr("daily.add_step_placeholder", "+ Add item..."),
            controlSize = "sm",
            focus = uiState.habitStepFocusId == habit.id,
            onSubmit = function(text)
                actions.addHabitStep(habit.id, text)
            end,
        })

        cardChildren[#cardChildren + 1] = ui.separator()
        cardChildren[#cardChildren + 1] = ui.column({
            gap = 3,
            paddingH = 6,
            paddingV = 4,
            align = "stretch",
        }, stepRows)
    end

    return ui.column({
        key = "hab-row-" .. habit.id .. (done and "-done" or "") .. (expanded and "-exp" or ""),
        gap = 4,
        paddingH = 6,
        paddingV = 4,
        radius = 8,
        fill = done and DONE_GREEN_FILL or "surface_container/0.45",
        border = done and DONE_GREEN_BORDER or nil,
        borderWidth = done and 1 or nil,
        opacity = isOffDay and 0.65 or 1,
        align = "stretch",
    }, cardChildren)
end

local function habitsSection(data, uiState, actions)
    local todayIso = Model.isoWeekday()
    local doneCount, totalCount = Model.dailyProgress(data)
    local activeHabits = {}
    local offDayHabits = {}

    for _, h in ipairs(data.habits) do
        if Model.isHabitActiveOnDay(h, todayIso) then
            activeHabits[#activeHabits + 1] = h
        else
            offDayHabits[#offDayHabits + 1] = h
        end
    end

    local listRows = {}
    for _, h in ipairs(activeHabits) do
        listRows[#listRows + 1] = habitDropSlot(h.id, h.id)
        listRows[#listRows + 1] = habitRow(data, h, false, uiState, actions)
    end
    if #activeHabits > 0 then
        local tailTarget = (#offDayHabits > 0) and offDayHabits[1].id or "__end__"
        listRows[#listRows + 1] = habitDropSlot("active-end", tailTarget)
    end
    if #activeHabits == 0 and #offDayHabits == 0 then
        listRows[#listRows + 1] = ui.label({
            text = tr("daily.habits_empty"),
            fontSize = 12,
            color = "on_surface_variant",
            opacity = 0.75,
            maxWidth = LEFT_COL_WIDTH - 24,
        })
    elseif #activeHabits == 0 and #offDayHabits > 0 then
        listRows[#listRows + 1] = ui.label({
            text = tr("daily.rest_day"),
            fontSize = 12,
            color = "primary",
        })
    end

    if #offDayHabits > 0 then
        listRows[#listRows + 1] = ui.button({
            key = "toggle-offdays-" .. (uiState.showOffDayHabits and "on" or "off"),
            glyph = uiState.showOffDayHabits and "chevron-down" or "chevron-right",
            text = string.format(tr("daily.offday_count"), #offDayHabits),
            variant = "ghost",
            controlSize = "sm",
            contentAlign = "start",
            onClick = actions.toggleShowOffDays,
        })
        if uiState.showOffDayHabits then
            for _, h in ipairs(offDayHabits) do
                listRows[#listRows + 1] = habitDropSlot("off-" .. h.id, h.id)
                listRows[#listRows + 1] = habitRow(data, h, true, uiState, actions)
            end
            listRows[#listRows + 1] = habitDropSlot("off-end", "__end__")
        end
    end

    local bodyChildren = {
        ui.row({ align = "center", gap = 6 }, {
            ui.glyph({ name = "repeat", size = 14, color = "primary" }),
            ui.label({ text = tr("daily.habits_title"), fontSize = 13, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
            ui.label({
                text = string.format("%d/%d", doneCount, totalCount),
                fontSize = 11,
                fontWeight = "bold",
                color = (totalCount > 0 and doneCount == totalCount) and DONE_GREEN or "on_surface_variant",
            }),
            ui.button({
                glyph = uiState.habitFormOpen and "close" or "plus",
                text = uiState.habitFormOpen and nil or tr("common.add"),
                variant = "ghost",
                controlSize = "sm",
                onClick = function()
                    if uiState.habitFormOpen then
                        actions.closeHabitForm()
                    else
                        actions.openNewHabit()
                    end
                end,
            }),
        }),
    }

    local form = habitForm(uiState, actions)
    if form then
        bodyChildren[#bodyChildren + 1] = form
    end

    bodyChildren[#bodyChildren + 1] = ui.scroll({ flexGrow = 1, gap = 4 }, listRows)

    return ui.column({
        flexGrow = 1,
        gap = 8,
        padding = 10,
        radius = 12,
        fill = "surface_container/0.22",
        border = "outline_variant/0.25",
        borderWidth = 1,
    }, bodyChildren)
end

local function streakCardsRow(data, hm)
    local cur = hm.currentStreak or 0
    local best = hm.bestStreak or 0
    local todayBucket = data.activity and data.activity[hm.todayKey]
    local activeToday = type(todayBucket) == "table" and type(todayBucket.entries) == "table" and #todayBucket.entries > 0
    local isRecord = cur > 0 and cur >= best

    local curVal = string.format("%d %s", cur, cur == 1 and tr("daily.day_singular", "day") or tr("daily.day_plural", "days"))
    local bestVal = string.format("%d %s", best, best == 1 and tr("daily.day_singular", "day") or tr("daily.day_plural", "days"))

    local streakSub
    local streakSubColor = "on_surface_variant"
    if cur == 0 then
        streakSub = tr("daily.streak_start", "Complete 1 item to start")
    elseif activeToday then
        streakSub = (isRecord and cur >= 2)
            and tr("daily.streak_new_best", "Personal best!")
            or tr("daily.streak_active", "Safe for today")
        streakSubColor = DONE_GREEN
    else
        streakSub = tr("daily.streak_keep_alive", "Log 1 action to keep alive")
        streakSubColor = STREAK_AMBER
    end

    local bestSub
    local bestSubColor = "on_surface_variant"
    if best == 0 then
        bestSub = tr("daily.best_none", "No record yet")
    elseif isRecord then
        bestSub = activeToday
            and tr("daily.best_leading", "All-time high")
            or tr("daily.best_tied", "Matched — keep going")
        bestSubColor = activeToday and DONE_GREEN or "primary"
    else
        local toBeat = (best - cur) + 1
        bestSub = string.format(tr("daily.best_to_beat", "%dd to beat"), toBeat)
    end

    local lit = cur > 0
    local streakCard = ui.row({
        flexGrow = 1,
        align = "center",
        gap = 10,
        paddingH = 11,
        paddingV = 8,
        radius = 10,
        fill = lit and STREAK_AMBER_FILL or "surface_container/0.45",
        border = lit and STREAK_AMBER_BORDER or "outline_variant/0.25",
        borderWidth = 1,
    }, {
        ui.column({
            width = 34,
            height = 34,
            radius = 9,
            align = "center",
            justify = "center",
            fill = lit and STREAK_AMBER_BADGE or "on_surface/0.07",
        }, {
            ui.glyph({
                name = "flame",
                size = 18,
                color = lit and STREAK_AMBER or "on_surface_variant",
            }),
        }),
        ui.column({ flexGrow = 1, gap = 1 }, {
            ui.row({ align = "center", gap = 6 }, {
                ui.label({
                    text = curVal,
                    fontSize = 16,
                    fontWeight = "bold",
                    color = lit and STREAK_AMBER or "on_surface",
                }),
                ui.label({
                    text = tr("daily.kpi_streak"),
                    fontSize = 10,
                    fontWeight = "bold",
                    color = "on_surface_variant",
                    opacity = 0.78,
                }),
            }),
            ui.label({
                text = streakSub,
                fontSize = 10,
                color = streakSubColor,
                maxLines = 1,
            }),
        }),
    })

    local hasBest = best > 0
    local bestCard = ui.row({
        flexGrow = 1,
        align = "center",
        gap = 10,
        paddingH = 11,
        paddingV = 8,
        radius = 10,
        fill = hasBest and "primary/0.09" or "surface_container/0.45",
        border = hasBest and "primary/0.30" or "outline_variant/0.25",
        borderWidth = 1,
    }, {
        ui.column({
            width = 34,
            height = 34,
            radius = 9,
            align = "center",
            justify = "center",
            fill = hasBest and "primary/0.18" or "on_surface/0.07",
        }, {
            ui.glyph({
                name = "trophy",
                size = 17,
                color = hasBest and "primary" or "on_surface_variant",
            }),
        }),
        ui.column({ flexGrow = 1, gap = 1 }, {
            ui.row({ align = "center", gap = 6 }, {
                ui.label({
                    text = bestVal,
                    fontSize = 16,
                    fontWeight = "bold",
                    color = hasBest and "primary" or "on_surface",
                }),
                ui.label({
                    text = tr("daily.kpi_best"),
                    fontSize = 10,
                    fontWeight = "bold",
                    color = "on_surface_variant",
                    opacity = 0.78,
                }),
            }),
            ui.label({
                text = bestSub,
                fontSize = 10,
                color = bestSubColor,
                maxLines = 1,
            }),
        }),
    })

    return ui.row({ gap = 8 }, { streakCard, bestCard })
end

local function heatmapCard(data, uiState, actions)
    local hm = Heatmap.build(data, HEATMAP_WEEKS)
    local selectedDay = uiState.selectedDay or hm.todayKey

    -- Month labels spanning across each month's week columns so labels never clip
    local monthNodes = { ui.box({ width = AXIS_WIDTH - CELL_GAP, height = 1, fill = "on_surface/0" }) }
    local wIdx = 1
    while wIdx <= #hm.weeks do
        local span = 1
        while wIdx + span <= #hm.weeks and hm.weeks[wIdx + span].monthLabel == "" do
            span += 1
        end
        local text = hm.weeks[wIdx].monthLabel
        if span < 2 then
            text = ""
        end
        monthNodes[#monthNodes + 1] = ui.column({
            width = span * CELL_SIZE + (span - 1) * CELL_GAP,
            align = "start",
        }, {
            ui.label({
                text = text,
                fontSize = 9,
                color = "on_surface_variant",
                maxLines = 1,
            }),
        })
        wIdx += span
    end

    -- Compact row-major grid (Mon/Wed/Fri labels + 30 weeks of crisp 12px clickable tiles)
    local dayNames = { "Mon", "", "Wed", "", "Fri", "", "" }
    local gridRows = { ui.row({ gap = CELL_GAP }, monthNodes) }
    for wd = 1, 7 do
        local rowCells = {
            ui.column({ width = AXIS_WIDTH - CELL_GAP, height = CELL_SIZE, justify = "center" }, {
                ui.label({ text = dayNames[wd], fontSize = 9, color = "on_surface_variant" }),
            }),
        }
        for _, wk in ipairs(hm.weeks) do
            local cell = wk.days[wd]
            if cell.isFuture then
                rowCells[#rowCells + 1] = ui.box({
                    width = CELL_SIZE,
                    height = CELL_SIZE,
                    fill = "on_surface/0",
                })
            else
                local isSelected = selectedDay == cell.dateKey
                local dateKey = cell.dateKey
                local borderColor = nil
                local borderW = nil
                if isSelected then
                    borderColor = "on_surface"
                    borderW = 1.5
                elseif cell.isToday then
                    borderColor = "primary"
                    borderW = 1
                end
                rowCells[#rowCells + 1] = ui.column({
                    key = "hm-" .. dateKey,
                    width = CELL_SIZE,
                    height = CELL_SIZE,
                    radius = 3,
                    fill = Heatmap.LEVEL_FILLS[(cell.level or 0) + 1] or Heatmap.LEVEL_FILLS[1],
                    border = borderColor,
                    borderWidth = borderW,
                    tooltip = cell.tooltip,
                    onClick = function()
                        actions.selectHeatmapDay(dateKey)
                    end,
                }, {})
            end
        end
        gridRows[#gridRows + 1] = ui.row({ gap = CELL_GAP }, rowCells)
    end

    local legendNodes = {
        ui.label({ text = tr("daily.less"), fontSize = 10, color = "on_surface_variant" }),
    }
    for i = 1, 5 do
        legendNodes[#legendNodes + 1] = ui.box({
            width = 10,
            height = 10,
            radius = 2,
            fill = Heatmap.LEVEL_FILLS[i],
        })
    end
    legendNodes[#legendNodes + 1] = ui.label({ text = tr("daily.more"), fontSize = 10, color = "on_surface_variant" })

    return ui.column({
        gap = 8,
        padding = 10,
        radius = 12,
        fill = "surface_container/0.22",
        border = "outline_variant/0.25",
        borderWidth = 1,
    }, {
        ui.row({ align = "center", gap = 6 }, {
            ui.glyph({ name = "calendar-stats", size = 15, color = "primary" }),
            ui.label({ text = tr("daily.heatmap_title"), fontSize = 13, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
        }),
        streakCardsRow(data, hm),
        ui.column({ gap = CELL_GAP, align = "center" }, gridRows),
        ui.row({ align = "center", gap = 4 }, {
            ui.label({ text = tr("daily.click_day_hint"), fontSize = 10, color = "on_surface_variant", flexGrow = 1 }),
            ui.row({ gap = 3, align = "center" }, legendNodes),
        }),
    }), selectedDay, hm.todayKey
end

local function inspectorCard(data, selectedDay, todayKey, actions)
    local entries = Heatmap.dayEntries(data, selectedDay)
    local isToday = selectedDay == todayKey

    local headerNodes = {
        ui.label({
            text = Model.formatDayLabel(selectedDay) .. (isToday and (" (" .. tr("daily.today") .. ")") or ""),
            fontSize = 13,
            fontWeight = "bold",
            color = "on_surface",
            flexGrow = 1,
        }),
        ui.label({
            text = string.format("%d %s", #entries, #entries == 1 and tr("daily.action_singular") or tr("daily.action_plural")),
            fontSize = 11,
            color = "on_surface_variant",
        }),
    }
    if not isToday then
        headerNodes[#headerNodes + 1] = ui.button({
            text = tr("daily.today"),
            variant = "ghost",
            controlSize = "sm",
            onClick = function()
                actions.selectHeatmapDay(todayKey)
            end,
        })
    end

    local entryRows = {}
    if #entries == 0 then
        entryRows[#entryRows + 1] = ui.column({ paddingV = 12, align = "center" }, {
            ui.label({
                text = tr("daily.day_empty"),
                fontSize = 12,
                color = "on_surface_variant",
                opacity = 0.7,
            }),
        })
    else
        for idx, e in ipairs(entries) do
            local glyphName = "circle-check"
            local glyphColor = "#57D18C"
            local kindTag = tr("daily.kind_card")
            if e.kind == "subtask" then
                glyphName = "list-check"
                glyphColor = "secondary"
                kindTag = tr("daily.kind_subtask")
            elseif e.kind == "habit" then
                glyphName = "repeat"
                glyphColor = "tertiary"
                kindTag = tr("daily.kind_habit")
            end

            local linkedCard = e.cardId and Model.getCard(data, e.cardId) or nil
            local isArchivedCard = e.kind == "card" and linkedCard ~= nil and linkedCard.archived == true
            local timeStr = Model.formatTime(e.at)
            local metaParts = { kindTag }
            if #(data.boards or {}) > 1 then
                local bId = (linkedCard and linkedCard.boardId) or e.boardId
                local board = bId and Model.getBoard(data, bId) or nil
                if board and board.name ~= "" then
                    metaParts[#metaParts + 1] = board.name
                end
            end
            if timeStr ~= "" then
                metaParts[#metaParts + 1] = timeStr
            end

            local rowItems = {
                ui.glyph({ name = glyphName, size = 14, color = glyphColor }),
                ui.column({ flexGrow = 1, gap = 1 }, {
                    ui.label({
                        text = e.title,
                        fontSize = 12,
                        color = "on_surface",
                        maxWidth = isArchivedCard and 330 or 410,
                        maxLines = 1,
                    }),
                    ui.label({
                        text = table.concat(metaParts, " · "),
                        fontSize = 10,
                        color = "on_surface_variant",
                    }),
                }),
            }

            if isArchivedCard then
                rowItems[#rowItems + 1] = ui.button({
                    key = "restore-" .. linkedCard.id,
                    glyph = "arrow-back-up",
                    text = tr("daily.restore"),
                    variant = "outline",
                    controlSize = "sm",
                    tooltip = tr("daily.restore_hint"),
                    onClick = function()
                        actions.restoreArchivedCard(linkedCard.id)
                    end,
                })
            end

            entryRows[#entryRows + 1] = ui.row({
                key = "ins-" .. tostring(idx) .. "-" .. e.key,
                gap = 8,
                align = "center",
                paddingH = 8,
                paddingV = 5,
                radius = 8,
                fill = "surface_container/0.45",
            }, rowItems)
        end
    end

    return ui.column({
        flexGrow = 1,
        gap = 8,
        padding = 10,
        radius = 12,
        fill = "surface_container/0.22",
        border = "outline_variant/0.25",
        borderWidth = 1,
    }, {
        ui.row({ align = "center", gap = 6 }, headerNodes),
        ui.scroll({ flexGrow = 1, gap = 4 }, entryRows),
    })
end

function Daily.render(data, uiState, actions)
    local hmNode, selectedDay, todayKey = heatmapCard(data, uiState, actions)

    return ui.row({ key = "daily-tab-root", flexGrow = 1, gap = 12, align = "stretch" }, {
        ui.column({ width = LEFT_COL_WIDTH, gap = 10 }, {
            habitsSection(data, uiState, actions),
        }),
        ui.column({ flexGrow = 1, gap = 10 }, {
            hmNode,
            inspectorCard(data, selectedDay, todayKey, actions),
        }),
    })
end

return Daily
