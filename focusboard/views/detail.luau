--!nonstrict
-- Full task detail view: title, tags, subtask checklist, and Markdown notes.

local Model = require("../lib/model.luau")

local Detail = {}

local TITLE_MAX_WIDTH = 660
local SUBTASK_TEXT_WIDTH = 240
local SUBTASK_PAGE_SIZE = 50
local MONTH_NAMES = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local HOUR_OPTIONS = { "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12" }

local function tr(key, fallback)
    local val = noctalia.tr(key)
    if (val == nil or val == "" or val == key) and fallback ~= nil then
        return fallback
    end
    return val
end

local function isEditing(uiState, kind, id)
    return uiState.editing ~= nil and uiState.editing.kind == kind and uiState.editing.id == id
end

local function hasTag(card, tagId)
    for _, tid in ipairs(card.tagIds or {}) do
        if tid == tagId then
            return true
        end
    end
    return false
end

local function titleSection(card, uiState, actions)
    if isEditing(uiState, "cardTitle", card.id) then
        return ui.row({ key = "detail-title-edit", gap = 4, align = "center", flexGrow = 1 }, {
            ui.input({
                key = "edit-card-title-" .. card.id,
                value = card.title,
                focus = true,
                flexGrow = 1,
                onSubmit = function(text)
                    actions.renameCard(card.id, text)
                end,
            }),
            ui.button({
                glyph = "close",
                variant = "ghost",
                controlSize = "sm",
                onClick = actions.cancelEdit,
            }),
        })
    end

    return ui.row({ key = "detail-title-view", gap = 4, align = "center", flexGrow = 1 }, {
        ui.label({
            text = card.title,
            fontSize = 16,
            fontWeight = "bold",
            color = "on_surface",
            maxWidth = isEditing(uiState, "deleteCard", card.id) and 420 or TITLE_MAX_WIDTH,
            maxLines = 2,
        }),
        ui.button({
            glyph = "pencil",
            variant = "ghost",
            controlSize = "sm",
            tooltip = tr("detail.rename"),
            onClick = function()
                actions.beginEdit("cardTitle", card.id)
            end,
        }),
        ui.spacer({ flexGrow = 1 }),
    })
end

local function tagsBar(data, card, actions)
    local items = {}
    if #(data.tags or {}) > 0 then
        items[#items + 1] = ui.label({ text = tr("detail.tags"), fontSize = 12, fontWeight = "bold", color = "on_surface_variant" })
        for _, tag in ipairs(data.tags) do
            local attached = hasTag(card, tag.id)
            local style = Model.tagStyle(tag)
            local colorKey = Model.normalizeTagColor(tag.color)
            items[#items + 1] = ui.column({
                key = "dtag-" .. tag.id .. "-" .. colorKey .. (attached and "-on" or ""),
                fill = attached and style.fill or "surface_container/0.35",
                border = attached and style.border or "outline_variant/0.45",
                borderWidth = 1,
                radius = 6,
                paddingH = 9,
                paddingV = 4,
                onClick = function()
                    actions.toggleCardTag(card.id, tag.id)
                end,
            }, {
                ui.label({
                    text = (attached and "✓ " or "+ ") .. tag.name,
                    fontSize = 11,
                    fontWeight = attached and "bold" or "medium",
                    color = attached and style.text or "on_surface_variant",
                }),
            })
        end
    end

    local boards = data.boards or {}
    if #boards > 1 then
        local names = {}
        local selIdx = 0
        for i, b in ipairs(boards) do
            names[i] = b.name
            if b.id == card.boardId then
                selIdx = i - 1
            end
        end
        items[#items + 1] = ui.spacer({ flexGrow = 1 })
        items[#items + 1] = ui.label({ text = tr("detail.board_label", "Board:"), fontSize = 12, color = "on_surface_variant" })
        items[#items + 1] = ui.select({
            key = "detail-board-" .. card.id .. "-" .. tostring(card.boardId) .. "-" .. tostring(#boards),
            options = names,
            selectedIndex = selIdx,
            width = 160,
            onChange = function(pos)
                actions.moveCardToBoardIndex(card.id, pos)
            end,
        })
    end

    if #items == 0 then
        return nil
    end
    return ui.row({ gap = 6, align = "center" }, items)
end

local function subtaskRow(card, sub, uiState, actions)
    if isEditing(uiState, "subtask", sub.id) then
        return ui.row({ key = "sub-edit-" .. sub.id, gap = 4, align = "center" }, {
            ui.input({
                key = "edit-sub-" .. sub.id,
                value = sub.title,
                focus = true,
                flexGrow = 1,
                onSubmit = function(text)
                    actions.renameSubtask(card.id, sub.id, text)
                end,
            }),
            ui.button({ glyph = "close", variant = "ghost", controlSize = "sm", onClick = actions.cancelEdit }),
        })
    end

    return ui.row({
        key = "sub-" .. sub.id,
        gap = 8,
        align = "center",
        paddingH = 8,
        paddingV = 6,
        fill = "surface_container/0.45",
        radius = 8,
    }, {
        ui.toggle({
            checked = sub.done == true,
            onChange = function(val)
                actions.setSubtaskDone(card.id, sub.id, val == "true")
            end,
        }),
        ui.label({
            text = sub.title,
            maxWidth = SUBTASK_TEXT_WIDTH,
            maxLines = 2,
            flexGrow = 1,
            color = sub.done and "on_surface_variant" or "on_surface",
        }),
        ui.button({
            glyph = "pencil",
            variant = "ghost",
            controlSize = "sm",
            tooltip = tr("detail.rename"),
            onClick = function()
                actions.beginEdit("subtask", sub.id)
            end,
        }),
        ui.button({
            glyph = "trash",
            variant = "ghost",
            controlSize = "sm",
            tooltip = tr("common.delete"),
            onClick = function()
                actions.deleteSubtask(card.id, sub.id)
            end,
        }),
    })
end

local function subtasksPanel(card, uiState, actions)
    local subs = card.subtasks or {}
    local doneCount, totalCount = Model.subtaskProgress(card)

    local totalPages = math.max(1, math.ceil(totalCount / SUBTASK_PAGE_SIZE))
    local page = math.max(1, math.min(totalPages, tonumber(uiState.subtaskPage) or 1))
    local startIdx = (page - 1) * SUBTASK_PAGE_SIZE + 1
    local endIdx = math.min(totalCount, startIdx + SUBTASK_PAGE_SIZE - 1)

    local rows = {}
    for i = startIdx, endIdx do
        rows[#rows + 1] = subtaskRow(card, subs[i], uiState, actions)
    end
    if #rows == 0 then
        rows[#rows + 1] = ui.label({
            text = tr("detail.no_subtasks"),
            fontSize = 12,
            color = "on_surface_variant",
            opacity = 0.7,
        })
    end

    local progressLabel = totalCount > 0 and string.format("%d/%d", doneCount, totalCount) or ""
    local children = {
        ui.row({ align = "center", gap = 6 }, {
            ui.glyph({ name = "list-check", size = 15, color = "primary" }),
            ui.label({ text = tr("detail.subtasks"), fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
            ui.label({
                text = progressLabel,
                fontSize = 12,
                fontWeight = "bold",
                color = (totalCount > 0 and doneCount == totalCount) and "primary" or "on_surface_variant",
            }),
        }),
        ui.input({
            key = "add-sub-" .. card.id .. "-" .. tostring(uiState.inputRev),
            placeholder = tr("detail.add_subtask_placeholder"),
            onSubmit = function(text)
                actions.addSubtask(card.id, text)
            end,
        }),
        ui.scroll({
            key = "sub-scroll-" .. card.id .. "-p" .. tostring(page),
            flexGrow = 1,
            gap = 4,
            revealKey = uiState.revealSubtaskId and ("sub-" .. uiState.revealSubtaskId) or nil,
        }, rows),
    }

    if totalPages > 1 then
        children[#children + 1] = ui.row({ key = "sub-pager-" .. tostring(page), align = "center", gap = 6 }, {
            ui.button({
                glyph = "chevron-left",
                variant = "ghost",
                controlSize = "sm",
                opacity = page > 1 and 0.9 or 0.3,
                onClick = function()
                    if page > 1 then
                        actions.setSubtaskPage(page - 1)
                    end
                end,
            }),
            ui.label({
                text = string.format(tr("detail.subtasks_range", "%d–%d of %d"), startIdx, endIdx, totalCount),
                fontSize = 11,
                color = "on_surface_variant",
                flexGrow = 1,
                textAlign = "center",
            }),
            ui.button({
                glyph = "chevron-right",
                variant = "ghost",
                controlSize = "sm",
                opacity = page < totalPages and 0.9 or 0.3,
                onClick = function()
                    if page < totalPages then
                        actions.setSubtaskPage(page + 1)
                    end
                end,
            }),
        })
    end

    return ui.column({
        flexGrow = 2,
        gap = 8,
        padding = 10,
        radius = 12,
        fill = "surface_container/0.22",
        border = "outline_variant/0.25",
        borderWidth = 1,
    }, children)
end

local function countdownSection(data, card, uiState, actions)
    if Model.isCardDone(data, card) then
        return nil
    end

    local now = Model.nowSec()
    local editing = uiState.timerEditorOpen == true

    if not editing then
        if type(card.dueAt) ~= "number" or card.dueAt <= 0 then
            return ui.row({ key = "timer-empty", gap = 6, align = "center" }, {
                ui.button({
                    glyph = "hourglass",
                    text = tr("detail.set_timer", "Set countdown"),
                    variant = "ghost",
                    controlSize = "sm",
                    opacity = 0.72,
                    onClick = function()
                        actions.openTimerEditor(card.id)
                    end,
                }),
            })
        end

        local label, urgency = Model.formatCountdown(card.dueAt, now)
        local style = Model.countdownStyle(urgency)
        return ui.row({ key = "timer-summary", gap = 12, align = "center" }, {
            ui.column({ gap = 2 }, {
                ui.label({
                    text = tr("detail.target_time", "Target Time"),
                    fontSize = 11,
                    color = "on_surface_variant",
                }),
                ui.button({
                    key = "timer-edit-btn-" .. tostring(card.dueAt),
                    text = Model.formatDateTime(card.dueAt),
                    variant = "outline",
                    controlSize = "sm",
                    onClick = function()
                        actions.openTimerEditor(card.id)
                    end,
                }),
            }),
            ui.column({ gap = 2 }, {
                ui.label({
                    text = tr("detail.countdown", "Countdown"),
                    fontSize = 11,
                    color = "on_surface_variant",
                }),
                ui.row({ gap = 4, align = "center" }, {
                    ui.row({
                        gap = 4,
                        align = "center",
                        fill = style.fill,
                        border = style.border,
                        borderWidth = 1,
                        radius = 6,
                        paddingH = 10,
                        paddingV = 5,
                    }, {
                        ui.glyph({ name = "hourglass", size = 12, color = style.text }),
                        ui.label({
                            text = label or "",
                            fontSize = 12,
                            fontWeight = "bold",
                            color = style.text,
                        }),
                    }),
                    ui.button({
                        glyph = "close",
                        variant = "ghost",
                        controlSize = "sm",
                        opacity = 0.7,
                        tooltip = tr("detail.clear_timer", "Remove countdown"),
                        onClick = function()
                            actions.clearCardTimer(card.id)
                        end,
                    }),
                }),
            }),
        })
    end

    -- Expanded Date & Time Picker
    local draft = uiState.timerDraft or {}
    local curYear = tonumber(os.date("%Y", now)) or 2026
    local yearOpts = {}
    local yearIdx = 0
    for i = 0, 3 do
        local y = curYear + i
        yearOpts[#yearOpts + 1] = tostring(y)
        if draft.year == y then
            yearIdx = i
        end
    end

    local monthNum = math.max(1, math.min(12, tonumber(draft.month) or 1))
    local maxDay = Model.daysInMonth(draft.year or curYear, monthNum)
    local dayOpts = {}
    for d = 1, maxDay do
        dayOpts[d] = tostring(d)
    end
    local dayNum = math.max(1, math.min(maxDay, tonumber(draft.day) or 1))
    local hourNum = math.max(1, math.min(12, tonumber(draft.hour12) or 12))
    local minStr = draft.minuteText or "00"
    local isPm = draft.isPm == true

    -- Live countdown preview
    local previewTs = actions.computeTimerDraftTs()
    local previewLabel, previewUrgency = Model.formatCountdown(previewTs, now)
    local previewStyle = Model.countdownStyle(previewUrgency)

    local function presetBtn(text, presetId)
        return ui.button({
            text = text,
            variant = "ghost",
            controlSize = "sm",
            onClick = function()
                actions.applyTimerPreset(presetId)
            end,
        })
    end

    local actionBtns = {
        ui.row({
            gap = 4,
            align = "center",
            fill = previewStyle.fill,
            border = previewStyle.border,
            borderWidth = 1,
            radius = 6,
            paddingH = 8,
            paddingV = 3,
        }, {
            ui.glyph({ name = "hourglass", size = 11, color = previewStyle.text }),
            ui.label({
                text = previewLabel or "",
                fontSize = 11,
                fontWeight = "bold",
                color = previewStyle.text,
            }),
        }),
        ui.label({
            text = previewTs and Model.formatDateTime(previewTs) or "",
            fontSize = 11,
            color = "on_surface_variant",
            maxWidth = 360,
            maxLines = 1,
            flexGrow = 1,
        }),
    }
    if type(card.dueAt) == "number" and card.dueAt > 0 then
        actionBtns[#actionBtns + 1] = ui.button({
            text = tr("detail.clear", "Clear"),
            variant = "ghost",
            controlSize = "sm",
            onClick = function()
                actions.clearCardTimer(card.id)
            end,
        })
    end
    actionBtns[#actionBtns + 1] = ui.button({
        text = tr("common.cancel"),
        variant = "ghost",
        controlSize = "sm",
        onClick = actions.closeTimerEditor,
    })
    actionBtns[#actionBtns + 1] = ui.button({
        text = tr("common.save"),
        variant = "primary",
        controlSize = "sm",
        onClick = function()
            actions.saveCardTimer(card.id)
        end,
    })

    return ui.column({
        key = "timer-editor",
        gap = 8,
        padding = 10,
        radius = 10,
        fill = "surface_container/0.35",
        border = "outline_variant/0.35",
        borderWidth = 1,
    }, {
        ui.row({ gap = 4, align = "center" }, {
            ui.glyph({ name = "hourglass", size = 13, color = "primary" }),
            ui.label({ text = tr("detail.target_time", "Target Time"), fontSize = 12, fontWeight = "bold", color = "on_surface" }),
            ui.spacer({ flexGrow = 1 }),
            presetBtn("+1h", "1h"),
            presetBtn("+3h", "3h"),
            presetBtn(tr("detail.preset_tonight", "Tonight"), "tonight"),
            presetBtn(tr("detail.preset_tomorrow", "Tomorrow"), "tomorrow"),
            presetBtn("+3d", "3d"),
            presetBtn("+1w", "1w"),
        }),
        ui.row({ gap = 6, align = "center" }, {
            ui.select({
                key = "tm-mon-" .. tostring(uiState.timerRev) .. "-" .. tostring(monthNum),
                options = MONTH_NAMES,
                selectedIndex = monthNum - 1,
                width = 80,
                onChange = actions.setTimerMonth,
            }),
            ui.select({
                key = "tm-day-" .. tostring(uiState.timerRev) .. "-" .. tostring(maxDay) .. "-" .. tostring(dayNum),
                options = dayOpts,
                selectedIndex = dayNum - 1,
                width = 64,
                onChange = actions.setTimerDay,
            }),
            ui.select({
                key = "tm-yr-" .. tostring(uiState.timerRev) .. "-" .. tostring(yearIdx),
                options = yearOpts,
                selectedIndex = yearIdx,
                width = 82,
                onChange = actions.setTimerYear,
            }),
            ui.box({ width = 8, height = 1, fill = "on_surface/0" }),
            ui.select({
                key = "tm-hr-" .. tostring(uiState.timerRev) .. "-" .. tostring(hourNum),
                options = HOUR_OPTIONS,
                selectedIndex = hourNum - 1,
                width = 62,
                onChange = actions.setTimerHour,
            }),
            ui.label({ text = ":", fontWeight = "bold", color = "on_surface_variant" }),
            ui.input({
                key = "tm-min-" .. tostring(uiState.timerRev),
                value = minStr,
                placeholder = "00",
                width = 50,
                controlSize = "sm",
                onChange = actions.setTimerMinute,
                onSubmit = function()
                    actions.saveCardTimer(card.id)
                end,
            }),
            ui.button({
                key = "tm-ampm-" .. (isPm and "pm" or "am"),
                text = isPm and "PM" or "AM",
                variant = "outline",
                controlSize = "sm",
                onClick = actions.toggleTimerAmPm,
            }),
        }),
        ui.row({ gap = 6, align = "center" }, actionBtns),
    })
end

local function notesPanel(data, card, uiState, actions)
    local editing = uiState.detailMode == "edit"
    local body
    if editing then
        body = ui.input({
            key = "notes-edit-" .. card.id,
            value = card.notes or "",
            multiline = true,
            focus = true,
            flexGrow = 1,
            placeholder = tr("detail.notes_placeholder"),
            onChange = function(text)
                actions.editCardNotes(card.id, text)
            end,
            onSubmit = function(text)
                actions.saveCardNotes(card.id, text)
            end,
        })
    elseif (card.notes or "") == "" then
        body = ui.column({ flexGrow = 1, justify = "center", align = "center", gap = 6 }, {
            ui.label({ text = tr("detail.notes_empty"), color = "on_surface_variant", fontSize = 12 }),
            ui.button({
                glyph = "pencil",
                text = tr("detail.add_notes"),
                variant = "outline",
                controlSize = "sm",
                onClick = actions.toggleDetailMode,
            }),
        })
    else
        body = ui.scroll({ flexGrow = 1 }, {
            ui.markdown({ text = card.notes }),
        })
    end

    local metaParts = {}
    if card.createdAt then
        metaParts[#metaParts + 1] = "Created " .. os.date("%b %d", card.createdAt)
    end
    if card.completedDay then
        metaParts[#metaParts + 1] = "Completed " .. card.completedDay
    end

    return ui.column({
        flexGrow = 3,
        gap = 8,
        padding = 10,
        radius = 12,
        fill = "surface_container/0.22",
        border = "outline_variant/0.25",
        borderWidth = 1,
    }, {
        ui.row({ align = "center", gap = 6 }, {
            ui.glyph({ name = "file-text", size = 15, color = "on_surface_variant" }),
            ui.label({ text = tr("detail.notes"), fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
            ui.button({
                key = "notes-mode-" .. uiState.detailMode,
                glyph = editing and "eye" or "pencil",
                text = editing and tr("detail.preview") or tr("detail.edit"),
                variant = "ghost",
                controlSize = "sm",
                onClick = actions.toggleDetailMode,
            }),
        }),
        body,
        ui.label({
            text = table.concat(metaParts, "  ·  "),
            fontSize = 11,
            color = "on_surface_variant",
            opacity = 0.75,
        }),
    })
end

function Detail.render(data, card, uiState, actions)
    local deleteControl
    if isEditing(uiState, "deleteCard", card.id) then
        deleteControl = ui.row({ key = "detail-delete-confirm", gap = 6, align = "center" }, {
            ui.label({
                text = tr("detail.delete_confirm"),
                fontSize = 12,
                fontWeight = "bold",
                color = "error",
            }),
            ui.button({
                text = tr("common.cancel"),
                variant = "ghost",
                controlSize = "sm",
                onClick = actions.cancelEdit,
            }),
            ui.button({
                glyph = "trash",
                text = tr("common.delete"),
                variant = "destructive",
                controlSize = "sm",
                onClick = function()
                    actions.deleteCard(card.id)
                end,
            }),
        })
    else
        deleteControl = ui.button({
            glyph = "trash",
            variant = "ghost",
            controlSize = "sm",
            tooltip = tr("common.delete"),
            onClick = function()
                if uiState.confirmDelete then
                    actions.beginEdit("deleteCard", card.id)
                else
                    actions.deleteCard(card.id)
                end
            end,
        })
    end

    local headerNodes = {
        ui.button({
            glyph = "chevron-left",
            text = tr("common.back"),
            variant = "ghost",
            controlSize = "sm",
            onClick = actions.closeCard,
        }),
        titleSection(card, uiState, actions),
        deleteControl,
    }

    local rows = {
        ui.row({ align = "center", gap = 6 }, headerNodes),
    }
    local tagsNode = tagsBar(data, card, actions)
    if tagsNode then
        rows[#rows + 1] = tagsNode
    end
    local timerNode = countdownSection(data, card, uiState, actions)
    if timerNode then
        rows[#rows + 1] = timerNode
    end
    rows[#rows + 1] = ui.row({ gap = 12, align = "stretch", flexGrow = 1 }, {
        subtasksPanel(card, uiState, actions),
        notesPanel(data, card, uiState, actions),
    })

    return ui.column({ key = "detail-view-root", flexGrow = 1, gap = 10 }, rows)
end

return Detail
