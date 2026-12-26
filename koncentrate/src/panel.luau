--!nonstrict
-- Popup panel for Koncentrate.
-- Full 1:1 recreation of the KDE Plasma Koncentrate widget, upgraded with a
-- floating month/day calendar date picker when adding or editing tasks.

local common = require("./src/common.luau")
local timerUi = require("./src/timer_ui.luau")

local DRAG_TASK = "koncentrate-task"
local DRAG_GROUP = "koncentrate-group"

local timerData: any = nil
local tasksData: any = nil

-- Local inline editing state (supports editing an existing item OR creating a new task/group)
local editMode: string? = nil -- "edit" | "new_task" | "new_group"
local editTargetId: string? = nil
local editIsGroup = false
local draftName = ""
local draftDeadline = "" -- "YYYY-MM-DD" or ""
local initY, initM, _ = common.todayYMD()
local calYear = initY
local calMonth = initM

local lastIntentNonce = ""
local render: () -> ()

local function syncCalendarToDeadline(deadline: string)
    local parsed = common.parseDeadlineDate(deadline)
    if parsed and parsed.year > 0 and parsed.month >= 1 and parsed.month <= 12 then
        calYear = parsed.year
        calMonth = parsed.month
    else
        local ty, tm, _ = common.todayYMD()
        calYear = ty
        calMonth = tm
    end
end

local function clearEdit()
    editMode = nil
    editTargetId = nil
    editIsGroup = false
    draftName = ""
    draftDeadline = ""
end

local function findItemInTree(id: string): (any?, any?)
    local tree = (tasksData and tasksData.tree) or {}
    for _, item in ipairs(tree) do
        if item.id == id then
            return item, nil
        end
        if item.type == "group" and type(item.children) == "table" then
            for _, child in ipairs(item.children) do
                if child.id == id then
                    return child, item
                end
            end
        end
    end
    return nil, nil
end

local function beginEditExisting(item: any)
    editMode = "edit"
    editTargetId = item.id
    editIsGroup = (item.type == "group")
    draftName = item.taskName or ""
    if not editIsGroup then
        local parsed = common.parseDeadlineDate(item.deadline)
        draftDeadline = parsed and common.formatYMD(parsed.year, parsed.month, parsed.day) or ""
        syncCalendarToDeadline(draftDeadline)
    else
        draftDeadline = ""
    end
    render()
end

local function beginNewTask()
    editMode = "new_task"
    editTargetId = "__new_task__"
    editIsGroup = false
    draftName = ""
    draftDeadline = ""
    syncCalendarToDeadline("")
    render()
end

local function beginNewGroup()
    editMode = "new_group"
    editTargetId = "__new_group__"
    editIsGroup = true
    draftName = ""
    draftDeadline = ""
    render()
end

local function selectDeadline(ymd: string)
    if draftDeadline == ymd then
        draftDeadline = ""
    else
        draftDeadline = ymd
        syncCalendarToDeadline(ymd)
    end
    render()
end

local function shiftCalendarMonth(delta: number)
    local total = (calYear * 12 + (calMonth - 1)) + delta
    calYear = math.floor(total / 12)
    calMonth = (total % 12) + 1
    render()
end

local function commitEdit()
    if editMode == nil then
        return
    end
    local trimmed = noctalia.string.trim(draftName)

    if editMode == "new_task" then
        if trimmed ~= "" then
            common.sendCmd("task_add", { taskName = trimmed, deadline = draftDeadline })
        end
    elseif editMode == "new_group" then
        if trimmed ~= "" then
            common.sendCmd("group_add", { taskName = trimmed })
        end
    elseif editMode == "edit" and editTargetId ~= nil then
        -- Empty name removes the item, 1:1 with Plasma commitEdit()
        common.sendCmd("item_update", {
            id = editTargetId,
            taskName = trimmed,
            deadline = editIsGroup and nil or draftDeadline,
        })
    end

    clearEdit()
    render()
end

-- ── Right-Click Context Menu (all 12 Koncentrate color tags + quick actions) ─

local function openItemMenu(item: any)
    local isGroup = item.type == "group"
    local currentColorId = common.colorIdFromHex(item.backgroundColor)
    local entries = {}

    if type(item.taskName) == "string" and item.taskName ~= "" then
        local title = item.taskName
        local charLen = utf8.len(title)
        if charLen and charLen > 28 then
            local cutByte = utf8.offset(title, 26)
            if cutByte and cutByte > 1 then
                title = string.sub(title, 1, cutByte - 1) .. "..."
            end
        elseif not charLen and #title > 28 then
            title = string.sub(title, 1, 25) .. "..."
        end
        table.insert(entries, { kind = "header", label = title })
    end

    table.insert(entries, { id = "edit", label = noctalia.tr("menu.edit") })
    if isGroup then
        table.insert(entries, {
            id = "toggle_group",
            label = item.isCollapsed and noctalia.tr("menu.expand") or noctalia.tr("menu.collapse"),
        })
    else
        table.insert(entries, {
            id = "toggle_done",
            label = item.done and noctalia.tr("menu.mark_undone") or noctalia.tr("menu.mark_done"),
        })
    end

    table.insert(entries, { kind = "separator" })
    table.insert(entries, { kind = "header", label = noctalia.tr("menu.color") })
    for _, c in ipairs(common.COLORS) do
        local prefix = (currentColorId == c.id) and "● " or ""
        table.insert(entries, {
            id = "color:" .. c.id,
            label = prefix .. noctalia.tr(c.labelKey),
        })
    end

    table.insert(entries, { kind = "separator" })
    table.insert(entries, { id = "delete", label = noctalia.tr("menu.delete") })

    panel.openContextMenu({
        onActivate = "onItemMenuActivate",
        context = item.id,
        maxVisible = 20,
        items = entries,
    })
end

function onItemMenuActivate(actionId: string, itemId: string)
    if type(itemId) ~= "string" or itemId == "" then
        return
    end
    local item = findItemInTree(itemId)
    if not item then
        return
    end

    if actionId == "edit" then
        beginEditExisting(item)
    elseif actionId == "toggle_done" then
        common.sendCmd("task_toggle", { id = itemId })
    elseif actionId == "toggle_group" then
        common.sendCmd("group_toggle", { id = itemId })
    elseif actionId == "delete" then
        if editTargetId == itemId then
            clearEdit()
        end
        common.sendCmd("item_remove", { id = itemId })
    elseif string.sub(actionId, 1, 6) == "color:" then
        local colorId = string.sub(actionId, 7)
        common.sendCmd("item_set_color", { id = itemId, backgroundColor = colorId })
    end
end

-- ── Drag and Drop Handler ────────────────────────────────────────────────────

function onItemDropped(payload: string, value: string)
    if type(payload) ~= "string" or type(value) ~= "string" then
        return
    end
    local rootIdx = string.match(value, "^root:(%d+)$")
    if rootIdx then
        common.sendCmd("item_move", {
            dragId = payload,
            targetKind = "root",
            index = tonumber(rootIdx),
        })
        return
    end
    local nestGroupId = string.match(value, "^nest:(.+)$")
    if nestGroupId then
        common.sendCmd("item_move", {
            dragId = payload,
            targetKind = "nest",
            groupId = nestGroupId,
        })
        return
    end
    local childGroupId, childIdx = string.match(value, "^child:(.+):(%d+)$")
    if childGroupId and childIdx then
        common.sendCmd("item_move", {
            dragId = payload,
            targetKind = "child",
            groupId = childGroupId,
            index = tonumber(childIdx),
        })
    end
end

-- ── Floating Task Composer + Calendar Picker Card ────────────────────────────

local function quickDatePill(key: string, label: string, targetYmd: string, phaseColor: string)
    local isSelected = (draftDeadline ~= "" and draftDeadline == targetYmd)
    return ui.row({
        key = key,
        height = 30,
        paddingH = 12,
        radius = 8,
        align = "center",
        justify = "center",
        fill = isSelected and (phaseColor .. "/0.22") or "surface_container_high/0.65",
        border = isSelected and phaseColor or "outline_variant/0.55",
        borderWidth = 1,
        onClick = function()
            selectDeadline(targetYmd)
        end,
    }, {
        ui.label({
            text = label,
            fontSize = 12,
            fontWeight = "bold",
            color = isSelected and phaseColor or "on_surface",
            maxLines = 1,
        }),
    })
end

local function floatingCalendarCard(phaseColor: string, onPhaseColor: string)
    local tomorrowYmd = common.addDaysFromToday(1)
    local in3DaysYmd = common.addDaysFromToday(3)
    local nextWeekYmd = common.addDaysFromToday(7)
    local in2WeeksYmd = common.addDaysFromToday(14)
    local inMonthYmd = common.addMonthsFromToday(1)

    local row3Pills = {
        quickDatePill("q-month", noctalia.tr("deadline.in_a_month"), inMonthYmd, phaseColor),
    }
    if draftDeadline ~= "" then
        table.insert(row3Pills, ui.row({
            key = "q-clear",
            height = 30,
            paddingH = 10,
            radius = 8,
            align = "center",
            justify = "center",
            fill = "surface_container/0.4",
            border = "outline_variant/0.45",
            borderWidth = 1,
            onClick = function()
                draftDeadline = ""
                render()
            end,
        }, {
            ui.label({
                text = noctalia.tr("deadline.clear"),
                fontSize = 12,
                color = "on_surface/0.65",
                maxLines = 1,
            }),
        }))
    end

    -- Quick-pick pills section (exact layout of the calendar popover)
    local quickPills = ui.column({
        key = "cal-quick-pills",
        gap = 6,
        align = "start",
    }, {
        ui.row({ key = "cal-qp-1", gap = 6, align = "center" }, {
            quickDatePill("q-tomorrow", noctalia.tr("deadline.tomorrow"), tomorrowYmd, phaseColor),
            quickDatePill("q-3days", noctalia.tr("deadline.in_3_days"), in3DaysYmd, phaseColor),
        }),
        ui.row({ key = "cal-qp-2", gap = 6, align = "center" }, {
            quickDatePill("q-nextweek", noctalia.tr("deadline.next_week"), nextWeekYmd, phaseColor),
            quickDatePill("q-2weeks", noctalia.tr("deadline.in_2_weeks"), in2WeeksYmd, phaseColor),
        }),
        ui.row({ key = "cal-qp-3", gap = 6, align = "center" }, row3Pills),
    })

    -- Month + Year header with < > navigation
    local monthTitle = string.format("%s  %d", common.MONTH_FULL[calMonth] or "", calYear)
    local monthHeader = ui.row({
        key = "cal-header",
        align = "center",
        gap = 6,
    }, {
        ui.label({
            text = monthTitle,
            fontSize = 14,
            fontWeight = "bold",
            color = "on_surface",
            flexGrow = 1,
            maxLines = 1,
        }),
        ui.row({
            key = "cal-prev",
            width = 26,
            height = 26,
            radius = 8,
            align = "center",
            justify = "center",
            tooltip = noctalia.tr("deadline.prev_month"),
            onClick = function()
                shiftCalendarMonth(-1)
            end,
        }, {
            ui.glyph({ name = "chevron-left", size = 15, color = "on_surface/0.8" }),
        }),
        ui.row({
            key = "cal-next",
            width = 26,
            height = 26,
            radius = 8,
            align = "center",
            justify = "center",
            tooltip = noctalia.tr("deadline.next_month"),
            onClick = function()
                shiftCalendarMonth(1)
            end,
        }, {
            ui.glyph({ name = "chevron-right", size = 15, color = "on_surface/0.8" }),
        }),
    })

    -- Weekday headers: Su Mo Tu We Th Fr Sa
    local weekdayCells = {}
    for idx, wd in ipairs(common.WEEKDAY_SHORT) do
        table.insert(weekdayCells, ui.row({
            key = "cal-wd-" .. tostring(idx),
            flexGrow = 1,
            height = 22,
            align = "center",
            justify = "center",
        }, {
            ui.label({
                text = wd,
                fontSize = 11,
                color = "on_surface/0.45",
                textAlign = "center",
                maxLines = 1,
            }),
        }))
    end
    local weekdayRow = ui.row({ key = "cal-weekdays", gap = 2, align = "center" }, weekdayCells)

    -- Calendar day grid
    local ty, tm, td = common.todayYMD()
    local firstWday = common.firstWeekdayOfMonth(calYear, calMonth) -- 1=Sun .. 7=Sat
    local totalDays = common.daysInMonth(calYear, calMonth)
    local leadingBlanks = firstWday - 1
    local totalSlots = leadingBlanks + totalDays
    local numWeeks = math.ceil(totalSlots / 7)

    local weekRows = {}
    local dayNum = 1
    for w = 1, numWeeks do
        local cells = {}
        for col = 1, 7 do
            local slotIdx = (w - 1) * 7 + col
            if slotIdx <= leadingBlanks or dayNum > totalDays then
                table.insert(cells, ui.box({
                    key = string.format("cal-empty-%d-%d", w, col),
                    flexGrow = 1,
                    height = 30,
                }))
            else
                local d = dayNum
                local ymd = common.formatYMD(calYear, calMonth, d)
                local cmp = common.compareYMD(calYear, calMonth, d, ty, tm, td)
                local isToday = (cmp == 0)
                local isPast = (cmp < 0)
                local isSelected = (draftDeadline == ymd)

                local textColor
                local fontWeight = "bold"
                if isSelected then
                    textColor = onPhaseColor
                elseif isToday then
                    textColor = "primary"
                elseif isPast then
                    textColor = "on_surface/0.3"
                    fontWeight = "normal"
                else
                    textColor = "on_surface"
                end

                table.insert(cells, ui.row({
                    key = "cal-day-" .. ymd .. (isSelected and "-s" or ""),
                    flexGrow = 1,
                    height = 30,
                    radius = 8,
                    align = "center",
                    justify = "center",
                    fill = isSelected and phaseColor or "surface_container/0.0",
                    onClick = function()
                        selectDeadline(ymd)
                    end,
                }, {
                    ui.label({
                        text = tostring(d),
                        fontSize = 13,
                        fontWeight = fontWeight,
                        color = textColor,
                        textAlign = "center",
                        maxLines = 1,
                    }),
                }))
                dayNum += 1
            end
        end
        table.insert(weekRows, ui.row({
            key = string.format("cal-week-%d-%d-%d", calYear, calMonth, w),
            gap = 2,
            align = "center",
        }, cells))
    end

    local calBody = {
        quickPills,
        ui.box({ key = "cal-sep", height = 1, fill = "on_surface/0.16" }),
        monthHeader,
        weekdayRow,
    }
    for _, wr in ipairs(weekRows) do
        table.insert(calBody, wr)
    end

    return ui.column({
        key = "floating-calendar-card",
        gap = 8,
        padding = 12,
        radius = 14,
        fill = "surface_container_highest",
        border = "outline_variant/0.55",
        borderWidth = 1,
        align = "stretch",
    }, calBody)
end

-- Full floating composer overlay shown when adding or editing a task
local function taskComposerView(phaseColor: string, onPhaseColor: string, panelHeight: number)
    local isNew = (editMode == "new_task")
    local selectedBadge = common.formatDeadlineBadge(draftDeadline)

    local statusChip
    if selectedBadge ~= "" then
        statusChip = ui.row({
            key = "composer-date-chip",
            gap = 6,
            align = "center",
            paddingH = 8,
            paddingV = 3,
            radius = 8,
            fill = phaseColor .. "/0.2",
            border = phaseColor .. "/0.5",
            borderWidth = 1,
        }, {
            ui.glyph({ name = "calendar", size = 12, color = phaseColor }),
            ui.label({
                text = selectedBadge,
                fontSize = 11,
                fontWeight = "bold",
                color = phaseColor,
                maxLines = 1,
            }),
            ui.row({
                key = "composer-date-clear",
                width = 16,
                height = 16,
                align = "center",
                justify = "center",
                onClick = function()
                    draftDeadline = ""
                    render()
                end,
            }, {
                ui.glyph({ name = "x", size = 11, color = phaseColor }),
            }),
        })
    else
        statusChip = ui.row({
            key = "composer-no-date",
            gap = 5,
            align = "center",
        }, {
            ui.glyph({ name = "calendar", size = 12, color = "on_surface/0.45" }),
            ui.label({
                text = noctalia.tr("deadline.pick_hint"),
                fontSize = 11,
                color = "on_surface/0.5",
                maxLines = 1,
            }),
        })
    end

    return ui.column({
        key = "koncentrate-task-composer",
        height = panelHeight,
        gap = 12,
        align = "stretch",
    }, {
        -- Top bar: Back / Title / Save
        ui.row({ key = "composer-header", gap = 8, align = "center" }, {
            ui.button({
                key = "composer-back",
                glyph = "arrow-left",
                variant = "ghost",
                controlSize = "sm",
                tooltip = noctalia.tr("todo.cancel"),
                onClick = function()
                    clearEdit()
                    render()
                end,
            }),
            ui.label({
                text = isNew and noctalia.tr("todo.new_task") or noctalia.tr("menu.edit"),
                fontSize = 15,
                fontWeight = "bold",
                color = "on_surface",
                flexGrow = 1,
            }),
            ui.button({
                key = "composer-save",
                glyph = "check",
                text = noctalia.tr("todo.save"),
                variant = "primary",
                controlSize = "sm",
                onClick = function()
                    commitEdit()
                end,
            }),
        }),

        -- Scrollable composer body so the calendar stays usable even at minimum panel_height (400px)
        ui.scroll({
            key = "composer-scroll",
            flexGrow = 1,
            gap = 10,
            align = "stretch",
            justify = "start",
        }, {
            ui.column({ key = "composer-input-wrap", gap = 6, align = "stretch" }, {
                ui.input({
                    key = "composer-name-" .. tostring(editTargetId),
                    value = draftName,
                    placeholder = noctalia.tr("todo.task_placeholder"),
                    controlSize = "md",
                    focus = true,
                    onChange = function(v)
                        draftName = v or ""
                    end,
                    onSubmit = function(v)
                        draftName = v or ""
                        commitEdit()
                    end,
                }),
                ui.row({ key = "composer-date-row", align = "center", gap = 6 }, {
                    statusChip,
                }),
            }),
            floatingCalendarCard(phaseColor, onPhaseColor),
        }),
    })
end

-- Compact inline group editor card (groups have no deadline)
local function groupEditorCard(keySuffix: string, tintColor: string?)
    return ui.row({
        key = "edit-group-" .. keySuffix,
        gap = 6,
        padding = 8,
        radius = 12,
        fill = tintColor or "surface_container_high",
        border = "primary/0.45",
        borderWidth = 1,
        align = "center",
    }, {
        ui.input({
            key = "edit-gname-" .. keySuffix,
            value = draftName,
            placeholder = noctalia.tr("todo.group_placeholder"),
            controlSize = "sm",
            flexGrow = 1,
            focus = true,
            onChange = function(v)
                draftName = v or ""
            end,
            onSubmit = function(v)
                draftName = v or ""
                commitEdit()
            end,
        }),
        ui.button({
            key = "edit-gsave-" .. keySuffix,
            glyph = "check",
            variant = "primary",
            controlSize = "sm",
            tooltip = noctalia.tr("todo.save"),
            onClick = function()
                commitEdit()
            end,
        }),
        ui.button({
            key = "edit-gcancel-" .. keySuffix,
            glyph = "x",
            variant = "ghost",
            controlSize = "sm",
            tooltip = noctalia.tr("todo.cancel"),
            onClick = function()
                clearEdit()
                render()
            end,
        }),
    })
end

-- ── Task & Group Rows ────────────────────────────────────────────────────────

local function effectiveColors(item: any, parentGroup: any?, phaseColor: string): (string, string)
    local hex = common.resolveColorHex(item.backgroundColor)
    if hex == "" and parentGroup then
        hex = common.resolveColorHex(parentGroup.backgroundColor)
    end
    if hex ~= "" then
        return hex .. "38", hex
    end
    return "surface_container", phaseColor
end

local function taskRow(task: any, parentGroup: any?, phaseColor: string, onPhaseColor: string)
    local isChild = parentGroup ~= nil
    local tintColor, accentColor = effectiveColors(task, parentGroup, phaseColor)
    local isDone = task.done == true
    local titleText = isDone and common.strike(task.taskName or "") or (task.taskName or "")
    local deadlineBadge = common.formatDeadlineBadge(task.deadline)

    local checkbox = ui.row({
        key = "chk-" .. task.id .. (isDone and "-1" or "-0"),
        width = 16,
        height = 16,
        radius = 4,
        align = "center",
        justify = "center",
        fill = isDone and accentColor or "surface_container/0.0",
        border = isDone and accentColor or "on_surface/0.45",
        borderWidth = 1,
        onClick = function()
            common.sendCmd("task_toggle", { id = task.id })
        end,
    }, isDone and {
        ui.glyph({ name = "check", size = 11, color = onPhaseColor }),
    } or {})

    local textStack = {
        ui.button({
            key = "lbl-" .. task.id,
            text = titleText,
            variant = "ghost",
            contentAlign = "start",
            height = 22,
            fontSize = 13,
            opacity = isDone and 0.48 or 1.0,
            onClick = function()
                beginEditExisting(task)
            end,
            onRightClick = function()
                openItemMenu(task)
            end,
        }),
    }

    if deadlineBadge ~= "" then
        table.insert(textStack, ui.row({
            key = "dl-wrap-" .. task.id,
            paddingH = 8,
            gap = 4,
            align = "center",
        }, {
            ui.row({
                key = "dl-pill-" .. task.id,
                paddingH = 7,
                paddingV = 1,
                radius = 8,
                fill = "on_surface/0.12",
                onClick = function()
                    beginEditExisting(task)
                end,
            }, {
                ui.label({
                    text = deadlineBadge,
                    fontSize = 10,
                    color = "on_surface/0.7",
                    maxLines = 1,
                }),
            }),
        }))
    end

    local rowFill = isChild
        and (common.resolveColorHex(task.backgroundColor) ~= "" and tintColor or "surface_container/0.0")
        or tintColor

    local leadingControls = {}
    if isChild then
        table.insert(leadingControls, ui.box({ width = 10 }))
    end
    table.insert(leadingControls, ui.dragSource({
        key = "grip-" .. task.id,
        dragType = DRAG_TASK,
        payload = task.id,
        previewAncestor = 2,
        liftFromLayout = true,
        width = 14,
        height = 20,
        align = "center",
        justify = "center",
        tooltip = noctalia.tr("todo.drag_hint"),
    }, {
        ui.glyph({ name = "grip-vertical", size = 13, color = "on_surface/0.32" }),
    }))
    table.insert(leadingControls, checkbox)

    local rowChildren = {
        ui.row({
            key = "tlead-" .. task.id,
            gap = 5,
            align = "center",
        }, leadingControls),
        ui.column({
            key = "txt-" .. task.id,
            flexGrow = 1,
            gap = 2,
            align = "stretch",
        }, textStack),
        ui.row({
            key = "del-" .. task.id,
            width = 20,
            height = 20,
            radius = 6,
            align = "center",
            justify = "center",
            tooltip = noctalia.tr("menu.delete"),
            onClick = function()
                common.sendCmd("item_remove", { id = task.id })
            end,
        }, {
            ui.glyph({ name = "x", size = 13, color = "on_surface/0.4" }),
        }),
    }

    return ui.row({
        key = "task-row-" .. task.id .. (isDone and "-d" or "") .. (task.backgroundColor or ""),
        gap = 0,
        align = "center",
        paddingV = 5,
        paddingH = 8,
        radius = isChild and 8 or 12,
        fill = rowFill,
        border = isChild and nil or "outline_variant/0.25",
        borderWidth = isChild and 0 or 1,
    }, rowChildren)
end

local function childInsertZone(groupId: string, index: number)
    return ui.dropZone({
        key = string.format("cdrop-%s-%d", groupId, index),
        accepts = { DRAG_TASK },
        value = string.format("child:%s:%d", groupId, index),
        onDrop = "onItemDropped",
        height = 2,
        radius = 4,
        expandOnDrag = true,
        hitSlop = 12,
    })
end

local function groupCard(group: any, phaseColor: string, onPhaseColor: string)
    local tintColor, accentColor = effectiveColors(group, nil, phaseColor)
    local doneCount, totalCount = common.getGroupStats(group)
    local isCollapsed = group.isCollapsed == true
    local children = type(group.children) == "table" and group.children or {}

    local headerNode
    if editMode == "edit" and editIsGroup and editTargetId == group.id then
        headerNode = groupEditorCard(group.id, tintColor)
    else
        headerNode = ui.dropZone({
            key = "grp-nest-" .. group.id,
            accepts = { DRAG_TASK },
            value = "nest:" .. group.id,
            onDrop = "onItemDropped",
            radius = 10,
            align = "stretch",
        }, {
            ui.row({
                key = "grp-hdr-" .. group.id .. (isCollapsed and "-c" or "-o") .. (group.backgroundColor or ""),
                gap = 0,
                align = "center",
                paddingV = 5,
                paddingH = 8,
            }, {
                ui.row({
                    key = "glead-" .. group.id,
                    gap = 4,
                    align = "center",
                }, {
                    ui.dragSource({
                        key = "grip-" .. group.id,
                        dragType = DRAG_GROUP,
                        payload = group.id,
                        previewAncestor = 3,
                        liftFromLayout = true,
                        width = 14,
                        height = 20,
                        align = "center",
                        justify = "center",
                        tooltip = noctalia.tr("todo.drag_hint"),
                    }, {
                        ui.glyph({ name = "grip-vertical", size = 13, color = "on_surface/0.32" }),
                    }),
                    ui.row({
                        key = "chev-" .. group.id,
                        width = 14,
                        height = 18,
                        align = "center",
                        justify = "center",
                        onClick = function()
                            common.sendCmd("group_toggle", { id = group.id })
                        end,
                    }, {
                        ui.glyph({
                            name = isCollapsed and "chevron-right" or "chevron-down",
                            size = 14,
                            color = "on_surface/0.65",
                        }),
                    }),
                    ui.row({
                        key = "fld-" .. group.id,
                        width = 15,
                        height = 18,
                        align = "center",
                        justify = "center",
                        onClick = function()
                            common.sendCmd("group_toggle", { id = group.id })
                        end,
                    }, {
                        ui.glyph({
                            name = isCollapsed and "folder" or "folder-open",
                            size = 15,
                            color = accentColor,
                        }),
                    }),
                }),
                ui.button({
                    key = "gtitle-" .. group.id,
                    text = group.taskName or "",
                    variant = "ghost",
                    contentAlign = "start",
                    height = 24,
                    fontSize = 13,
                    flexGrow = 1,
                    onClick = function()
                        beginEditExisting(group)
                    end,
                    onRightClick = function()
                        openItemMenu(group)
                    end,
                }),
                ui.row({
                    key = "gtrail-" .. group.id,
                    gap = 5,
                    align = "center",
                }, {
                    ui.row({
                        key = "gbadge-" .. group.id,
                        paddingH = 7,
                        paddingV = 1,
                        radius = 9,
                        fill = phaseColor .. "/0.85",
                        align = "center",
                        justify = "center",
                    }, {
                        ui.label({
                            text = string.format("%d/%d", doneCount, totalCount),
                            fontSize = 10,
                            fontWeight = "bold",
                            color = onPhaseColor,
                            maxLines = 1,
                        }),
                    }),
                    ui.row({
                        key = "gdel-" .. group.id,
                        width = 20,
                        height = 20,
                        radius = 6,
                        align = "center",
                        justify = "center",
                        tooltip = noctalia.tr("menu.delete"),
                        onClick = function()
                            common.sendCmd("item_remove", { id = group.id })
                        end,
                    }, {
                        ui.glyph({ name = "x", size = 13, color = "on_surface/0.4" }),
                    }),
                }),
            }),
        })
    end

    local cardChildren = { headerNode }
    if not isCollapsed and #children > 0 then
        for idx, child in ipairs(children) do
            table.insert(cardChildren, childInsertZone(group.id, idx))
            table.insert(cardChildren, taskRow(child, group, phaseColor, onPhaseColor))
        end
        table.insert(cardChildren, childInsertZone(group.id, #children + 1))
    end

    return ui.column({
        key = "grp-card-" .. group.id .. (isCollapsed and "-c" or "-o") .. (group.backgroundColor or ""),
        gap = 0,
        paddingV = (not isCollapsed and #children > 0) and 2 or 0,
        radius = 12,
        fill = tintColor,
        border = "outline_variant/0.25",
        borderWidth = 1,
        align = "stretch",
    }, cardChildren)
end

local function rootInsertZone(index: number)
    return ui.dropZone({
        key = "rdrop-" .. tostring(index),
        accepts = { DRAG_TASK, DRAG_GROUP },
        value = "root:" .. tostring(index),
        onDrop = "onItemDropped",
        height = 1,
        radius = 4,
        expandOnDrag = true,
        hitSlop = 12,
    })
end

-- ── Main Panel Render ────────────────────────────────────────────────────────

render = function()
    local timer = timerData or {
        timerState = 0,
        stateVal = 1,
        counterSeconds = 1500,
        initialSeconds = 1500,
        progress = 1,
        numberOfSessions = 5,
        timerStyle = "circle",
        display = "25:00",
    }
    local tasks = tasksData or { tree = {}, done = 0, total = 0 }
    local tree = tasks.tree or {}

    local phaseColor, onPhaseColor = common.phaseColors(timer.stateVal or 1, timer.numberOfSessions or 5)
    local panelHeight = math.max(400, math.min(860, math.floor(tonumber(noctalia.getConfig("panel_height")) or 580)))

    -- When adding or editing a task, present the floating composer + calendar card cleanly
    if editMode == "new_task" or (editMode == "edit" and not editIsGroup) then
        panel.render(taskComposerView(phaseColor, onPhaseColor, panelHeight))
        return
    end

    -- To-Do header (Tier 1: 15px bold section title; Tier 3: 11px counter)
    local todoHeader = ui.row({
        key = "todo-header",
        gap = 6,
        align = "center",
    }, {
        ui.label({
            text = noctalia.tr("todo.title"),
            fontSize = 15,
            fontWeight = "bold",
            color = "on_surface",
        }),
        ui.label({
            text = string.format("(%d/%d)", tasks.done or 0, tasks.total or 0),
            fontSize = 11,
            color = "on_surface/0.55",
            flexGrow = 1,
        }),
        ui.button({
            key = "btn-settings",
            glyph = "settings",
            glyphSize = 14,
            variant = "ghost",
            width = 24,
            height = 24,
            opacity = 0.75,
            tooltip = noctalia.tr("panel.settings"),
            onClick = function()
                noctalia.openSettings()
            end,
        }),
    })

    -- Task list items + drag-and-drop insertion zones
    local listItems = {}
    if editMode == "new_group" then
        table.insert(listItems, groupEditorCard("new-group", nil))
    end

    for idx, item in ipairs(tree) do
        table.insert(listItems, rootInsertZone(idx))
        if item.type == "group" then
            table.insert(listItems, groupCard(item, phaseColor, onPhaseColor))
        else
            table.insert(listItems, taskRow(item, nil, phaseColor, onPhaseColor))
        end
    end
    table.insert(listItems, rootInsertZone(#tree + 1))

    if #tree == 0 and editMode == nil then
        table.insert(listItems, ui.column({
            key = "todo-empty",
            paddingV = 20,
            align = "center",
            justify = "center",
        }, {
            ui.label({
                text = noctalia.tr("todo.empty"),
                fontSize = 12,
                color = "on_surface/0.45",
                textAlign = "center",
            }),
        }))
    end

    -- Footer (Tier 3: compact 11px secondary actions so they stay subordinate to header & tasks)
    local footer = ui.row({
        key = "todo-footer",
        gap = 4,
        align = "center",
    }, {
        ui.button({
            key = "btn-new-task",
            glyph = "plus",
            glyphSize = 13,
            text = noctalia.tr("todo.new_task"),
            fontSize = 11,
            variant = "ghost",
            height = 24,
            opacity = 0.75,
            onClick = function()
                beginNewTask()
            end,
        }),
        ui.button({
            key = "btn-new-group",
            glyph = "folder-plus",
            glyphSize = 13,
            text = noctalia.tr("todo.new_group"),
            fontSize = 11,
            variant = "ghost",
            height = 24,
            opacity = 0.75,
            onClick = function()
                beginNewGroup()
            end,
        }),
        ui.spacer({ flexGrow = 1 }),
        ui.button({
            key = "btn-clear-done",
            glyph = "trash",
            glyphSize = 13,
            variant = "ghost",
            width = 24,
            height = 24,
            opacity = 0.75,
            enabled = (tasks.done or 0) > 0,
            tooltip = noctalia.tr("todo.clear_done"),
            onClick = function()
                common.sendCmd("tasks_clear_done")
            end,
        }),
    })

    local todoSection = ui.column({
        key = "todo-section",
        flexGrow = 1,
        gap = 3,
        align = "stretch",
    }, {
        todoHeader,
        ui.box({ key = "todo-top-sep", height = 1, fill = "on_surface/0.16" }),
        ui.scroll({
            key = "todo-scroll",
            flexGrow = 1,
            gap = 1,
            align = "stretch",
            justify = "start",
        }, listItems),
        ui.box({ key = "todo-bot-sep", height = 1, fill = "on_surface/0.16" }),
        footer,
    })

    panel.render(ui.column({
        key = "koncentrate-panel-root",
        height = panelHeight,
        gap = 8,
        align = "stretch",
    }, {
        timerUi.render(timer, "panel"),
        todoSection,
    }))
end

-- ── Lifecycle & Intent Handling ──────────────────────────────────────────────

local function consumePanelIntent(intent: any)
    if type(intent) ~= "table" or type(intent.action) ~= "string" then
        return
    end
    if type(intent.nonce) == "string" and intent.nonce == lastIntentNonce then
        return
    end
    if type(intent.sentAtMs) == "number" and (noctalia.nowMs() - intent.sentAtMs) > 5000 then
        noctalia.state.set(common.STATE_PANEL_INTENT, nil)
        return
    end
    lastIntentNonce = intent.nonce or ""
    noctalia.state.set(common.STATE_PANEL_INTENT, nil)

    if intent.action == "new_task" then
        beginNewTask()
    elseif intent.action == "new_group" then
        beginNewGroup()
    elseif intent.action == "edit" and type(intent.id) == "string" then
        local item = findItemInTree(intent.id)
        if item then
            beginEditExisting(item)
        end
    end
end

function onOpen(_context)
    noctalia.state.set(common.STATE_PANEL_OPEN, true)
    timerData = noctalia.state.get(common.STATE_TIMER)
    tasksData = noctalia.state.get(common.STATE_TASKS)
    consumePanelIntent(noctalia.state.get(common.STATE_PANEL_INTENT))
    render()
end

function onClose()
    noctalia.state.set(common.STATE_PANEL_OPEN, false)
    clearEdit()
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

noctalia.state.watch(common.STATE_PANEL_INTENT, function(v)
    consumePanelIntent(v)
end)

noctalia.state.set(common.STATE_PANEL_OPEN, false)
timerData = noctalia.state.get(common.STATE_TIMER)
tasksData = noctalia.state.get(common.STATE_TASKS)
render()
