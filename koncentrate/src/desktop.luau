--!nonstrict
-- Desktop widget for Koncentrate (pinned on the desktop background, just like Plasma).
-- Timer controls, task checkoffs, group expand/collapse, and clearing completed tasks
-- all work directly on the desktop; actions requiring keyboard input hand off to the panel.

local common = require("./src/common.luau")
local timerUi = require("./src/timer_ui.luau")

local timerData: any = nil
local tasksData: any = nil

local function openPanelFor(action: string, payload: { [string]: any }?)
    common.sendPanelIntent(action, payload)
    if noctalia.state.get(common.STATE_PANEL_OPEN) ~= true then
        noctalia.togglePanel(common.PANEL_ID)
    end
end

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

local function desktopTaskRow(task: any, parentGroup: any?, phaseColor: string, onPhaseColor: string)
    local isChild = parentGroup ~= nil
    local tintColor, accentColor = effectiveColors(task, parentGroup, phaseColor)
    local isDone = task.done == true
    local titleText = isDone and common.strike(task.taskName or "") or (task.taskName or "")
    local deadlineBadge = common.formatDeadlineBadge(task.deadline)

    local checkbox = ui.row({
        key = "dchk-" .. task.id .. (isDone and "-1" or "-0"),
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
        ui.label({
            text = titleText,
            fontSize = 13,
            color = isDone and "on_surface/0.48" or "on_surface",
            maxLines = 1,
        }),
    }
    if deadlineBadge ~= "" then
        table.insert(textStack, ui.row({
            key = "ddl-wrap-" .. task.id,
            align = "center",
        }, {
            ui.row({
                key = "ddl-" .. task.id,
                paddingH = 6,
                paddingV = 1,
                radius = 8,
                fill = "on_surface/0.12",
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

    local rowChildren = {}
    if isChild then
        table.insert(rowChildren, ui.box({ width = 10 }))
    end
    table.insert(rowChildren, checkbox)
    table.insert(rowChildren, ui.column({
            key = "dtxt-" .. task.id,
            flexGrow = 1,
            gap = 2,
            onClick = function()
                common.sendCmd("task_toggle", { id = task.id })
            end,
        }, textStack))
    table.insert(rowChildren, ui.row({
            key = "dedit-" .. task.id,
            width = 20,
            height = 20,
            radius = 6,
            align = "center",
            justify = "center",
            tooltip = noctalia.tr("menu.edit"),
            onClick = function()
                openPanelFor("edit", { id = task.id })
            end,
        }, {
            ui.glyph({ name = "pencil", size = 12, color = "on_surface/0.4" }),
        }))
    table.insert(rowChildren, ui.row({
            key = "ddel-" .. task.id,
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
        }))

    return ui.row({
        key = "dtask-" .. task.id .. (isDone and "-d" or "") .. (task.backgroundColor or ""),
        gap = 8,
        align = "center",
        paddingV = 6,
        paddingH = 10,
        radius = isChild and 8 or 12,
        fill = rowFill,
        border = isChild and nil or "outline_variant/0.25",
        borderWidth = isChild and 0 or 1,
    }, rowChildren)
end

local function desktopGroupCard(group: any, phaseColor: string, onPhaseColor: string)
    local tintColor, accentColor = effectiveColors(group, nil, phaseColor)
    local doneCount, totalCount = common.getGroupStats(group)
    local isCollapsed = group.isCollapsed == true
    local children = type(group.children) == "table" and group.children or {}

    local cardChildren = {
        ui.row({
            key = "dgrp-hdr-" .. group.id .. (isCollapsed and "-c" or "-o"),
            gap = 6,
            align = "center",
            paddingV = 7,
            paddingH = 10,
        }, {
            ui.row({
                key = "dgrp-tgl-" .. group.id,
                gap = 6,
                align = "center",
                flexGrow = 1,
                onClick = function()
                    common.sendCmd("group_toggle", { id = group.id })
                end,
            }, {
                ui.glyph({
                    name = isCollapsed and "chevron-right" or "chevron-down",
                    size = 14,
                    color = "on_surface/0.65",
                }),
                ui.glyph({
                    name = isCollapsed and "folder" or "folder-open",
                    size = 15,
                    color = accentColor,
                }),
                ui.label({
                    text = group.taskName or "",
                    fontSize = 13,
                    fontWeight = "bold",
                    color = "on_surface",
                    flexGrow = 1,
                    maxLines = 1,
                }),
            }),
            ui.row({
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
                key = "dgedit-" .. group.id,
                width = 20,
                height = 20,
                radius = 6,
                align = "center",
                justify = "center",
                tooltip = noctalia.tr("menu.edit"),
                onClick = function()
                    openPanelFor("edit", { id = group.id })
                end,
            }, {
                ui.glyph({ name = "pencil", size = 12, color = "on_surface/0.4" }),
            }),
            ui.row({
                key = "dgdel-" .. group.id,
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
    }

    if not isCollapsed and #children > 0 then
        for _, child in ipairs(children) do
            table.insert(cardChildren, desktopTaskRow(child, group, phaseColor, onPhaseColor))
        end
    end

    return ui.column({
        key = "dgrp-card-" .. group.id .. (isCollapsed and "-c" or "-o") .. (group.backgroundColor or ""),
        gap = 2,
        paddingV = (not isCollapsed and #children > 0) and 2 or 0,
        radius = 12,
        fill = tintColor,
        border = "outline_variant/0.25",
        borderWidth = 1,
        align = "stretch",
    }, cardChildren)
end

local function render()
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

    local width = math.max(260, math.min(720, math.floor(tonumber(noctalia.getConfig("widget_width")) or 320)))
    local height = math.max(380, math.min(960, math.floor(tonumber(noctalia.getConfig("widget_height")) or 540)))
    local phaseColor, onPhaseColor = common.phaseColors(timer.stateVal or 1, timer.numberOfSessions or 5)

    local listItems = {}
    for _, item in ipairs(tree) do
        if item.type == "group" then
            table.insert(listItems, desktopGroupCard(item, phaseColor, onPhaseColor))
        else
            table.insert(listItems, desktopTaskRow(item, nil, phaseColor, onPhaseColor))
        end
    end
    if #listItems == 0 then
        table.insert(listItems, ui.column({
            paddingV = 16,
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

    desktopWidget.render(ui.column({
        key = "koncentrate-desktop-root",
        width = width,
        height = height,
        padding = 6,
        gap = 10,
        align = "stretch",
    }, {
        timerUi.render(timer, "desk"),
        ui.column({
            key = "desk-todo-section",
            flexGrow = 1,
            gap = 3,
            align = "stretch",
        }, {
            ui.row({ gap = 6, align = "center" }, {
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
                    key = "desk-settings",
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
            }),
            ui.box({ key = "desk-top-sep", height = 1, fill = "on_surface/0.16" }),
            ui.scroll({
                key = "desk-todo-scroll",
                flexGrow = 1,
                gap = 4,
                align = "stretch",
                justify = "start",
            }, listItems),
            ui.box({ key = "desk-bot-sep", height = 1, fill = "on_surface/0.16" }),
            ui.row({ gap = 4, align = "center" }, {
                ui.button({
                    key = "desk-new-task",
                    glyph = "plus",
                    glyphSize = 13,
                    text = noctalia.tr("todo.new_task"),
                    fontSize = 11,
                    variant = "ghost",
                    height = 24,
                    opacity = 0.75,
                    onClick = function()
                        openPanelFor("new_task")
                    end,
                }),
                ui.button({
                    key = "desk-new-group",
                    glyph = "folder-plus",
                    glyphSize = 13,
                    text = noctalia.tr("todo.new_group"),
                    fontSize = 11,
                    variant = "ghost",
                    height = 24,
                    opacity = 0.75,
                    onClick = function()
                        openPanelFor("new_group")
                    end,
                }),
                ui.spacer({ flexGrow = 1 }),
                ui.button({
                    key = "desk-clear-done",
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
            }),
        }),
    }))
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
