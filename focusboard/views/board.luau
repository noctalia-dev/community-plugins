--!nonstrict
-- Tab 1: Minimal 3-column Kanban Board (TODO / DOING / DONE) with drag-and-drop,
-- theme-native tags, subtasks, aging badges, soft WIP nudge, and archive-to-history.

local Model = require("../lib/model.luau")
local Storage = require("../lib/storage.luau")

local Board = {}

Board.DRAG_TYPE = "focusboard-card"

local PANEL_WIDTH = 980 -- keep synced with [[panel]] width in plugin.toml
local PANEL_PADDING = 14
local COLUMN_COUNT = 3
local DONE_VISIBLE_LIMIT = 5
local MAX_INLINE_SUBTASKS = 6
local INLINE_TODO_CARD_CAP = 20
local COLUMN_GAP = 10
local COLUMN_PADDING = 8
local SCROLLBAR_GUTTER = 14
local CARD_PADDING = 10
local DONE_GREEN = "#57D18C"
local DONE_GREEN_FILL = "#57D18C2E"
local DONE_CARD_FILL = "#57D18C18"
local DONE_CARD_BORDER = "#57D18C4A"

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

local function columnInnerWidth()
    local usable = PANEL_WIDTH - 2 * PANEL_PADDING - COLUMN_GAP * (COLUMN_COUNT - 1)
    return math.floor(usable / COLUMN_COUNT - 2 * COLUMN_PADDING)
end

local function cardTextWidth()
    return math.max(160, columnInnerWidth() - SCROLLBAR_GUTTER - 2 * CARD_PADDING)
end

local function effectiveWip(column, defaultWip)
    if column.role ~= "doing" then
        return 0
    end
    return defaultWip or 0
end

local function tagChipsRow(data, card)
    local tagIds = card.tagIds or {}
    if #tagIds == 0 then
        return nil
    end
    local chips = {}
    for _, tid in ipairs(tagIds) do
        local tag = Model.getTag(data, tid)
        if tag then
            local style = Model.tagStyle(tag)
            chips[#chips + 1] = ui.column({
                fill = style.fill,
                border = style.border,
                borderWidth = 1,
                radius = 5,
                paddingH = 6,
                paddingV = 1,
            }, {
                ui.label({
                    text = tag.name,
                    fontSize = 10,
                    fontWeight = "bold",
                    color = style.text,
                }),
            })
        end
    end
    if #chips == 0 then
        return nil
    end
    return ui.row({ gap = 4, align = "center" }, chips)
end

local function cardMetaRow(column, card, nowSec)
    local items = {}
    local subDone, subTotal = Model.subtaskProgress(card)
    if subTotal > 0 then
        local allSubDone = subDone == subTotal
        items[#items + 1] = ui.row({
            gap = 3,
            align = "center",
            fill = allSubDone and "primary/0.20" or "surface_container_high/0.6",
            radius = 4,
            paddingH = 5,
            paddingV = 1,
        }, {
            ui.glyph({
                name = allSubDone and "square-check" or "list-check",
                size = 11,
                color = allSubDone and "primary" or "on_surface_variant",
            }),
            ui.label({
                text = string.format("%d/%d", subDone, subTotal),
                fontSize = 11,
                color = allSubDone and "primary" or "on_surface_variant",
            }),
        })
    end

    if type(card.notes) == "string" and card.notes ~= "" then
        items[#items + 1] = ui.row({ tooltip = tr("board.has_notes") }, {
            ui.glyph({
                name = "file-text",
                size = 13,
                color = "on_surface_variant",
            }),
        })
    end

    -- Show countdown remaining badge if the task has a target timer (cleared automatically in DONE)
    if column.role ~= "done" and type(card.dueAt) == "number" and card.dueAt > 0 then
        local label, urgency = Model.formatCountdown(card.dueAt, nowSec)
        if label then
            local style = Model.countdownStyle(urgency)
            items[#items + 1] = ui.row({
                gap = 3,
                align = "center",
                fill = style.fill,
                border = style.border,
                borderWidth = 1,
                radius = 5,
                paddingH = 6,
                paddingV = 1,
                tooltip = string.format(tr("board.countdown_tooltip", "Target: %s"), Model.formatDateTime(card.dueAt)),
            }, {
                ui.glyph({
                    name = "hourglass",
                    size = 11,
                    color = style.text,
                }),
                ui.label({
                    text = label,
                    fontSize = 11,
                    fontWeight = "bold",
                    color = style.text,
                }),
            })
        end
    end

    if #items == 0 then
        return nil
    end
    return ui.row({ gap = 6, align = "center" }, items)
end

local function inlineSubtasksList(card, actions, textW)
    local subs = card.subtasks or {}
    if #subs == 0 then
        return nil
    end

    -- For large checklists (> MAX_INLINE_SUBTASKS), show the next unchecked subtasks first
    -- so users can work through long lists smoothly without crowding the board.
    local visible = {}
    if #subs <= MAX_INLINE_SUBTASKS then
        visible = subs
    else
        for _, sub in ipairs(subs) do
            if not sub.done then
                visible[#visible + 1] = sub
                if #visible >= MAX_INLINE_SUBTASKS then
                    break
                end
            end
        end
        if #visible == 0 then
            for i = math.max(1, #subs - MAX_INLINE_SUBTASKS + 1), #subs do
                visible[#visible + 1] = subs[i]
            end
        end
    end

    local rows = {}
    for _, sub in ipairs(visible) do
        rows[#rows + 1] = ui.row({
            key = "bsub-" .. card.id .. "-" .. sub.id .. (sub.done and "-on" or ""),
            gap = 4,
            align = "center",
        }, {
            ui.button({
                key = "bsub-chk-" .. sub.id .. (sub.done and "-on" or ""),
                glyph = sub.done and "square-check" or "square",
                variant = "ghost",
                controlSize = "sm",
                opacity = sub.done and 0.65 or 0.9,
                onClick = function()
                    actions.setSubtaskDone(card.id, sub.id, not sub.done)
                end,
            }),
            ui.label({
                text = sub.title,
                fontSize = 12,
                color = sub.done and "on_surface_variant" or "on_surface",
                opacity = sub.done and 0.65 or 0.92,
                maxWidth = math.max(100, textW - 30),
                maxLines = 1,
                flexGrow = 1,
            }),
        })
    end

    local hidden = #subs - #visible
    if hidden > 0 then
        rows[#rows + 1] = ui.row({ paddingH = 6 }, {
            ui.label({
                text = string.format(tr("board.more_subtasks_detail", "+%d more in task detail"), hidden),
                fontSize = 11,
                color = "on_surface_variant",
                opacity = 0.65,
            }),
        })
    end

    return ui.column({
        gap = 2,
        paddingH = CARD_PADDING,
        paddingV = 6,
    }, rows)
end

local function cardNode(data, column, card, actions, nowSec, allowInlineSubs)
    local isDone = column.role == "done"
    local textW = cardTextWidth()

    local bodyNodes = {}
    local tagsRow = tagChipsRow(data, card)
    if tagsRow then
        bodyNodes[#bodyNodes + 1] = tagsRow
    end

    local titleRowNodes = {}
    if isDone then
        titleRowNodes[#titleRowNodes + 1] = ui.glyph({
            name = "circle-check",
            size = 14,
            color = DONE_GREEN,
        })
    end
    titleRowNodes[#titleRowNodes + 1] = ui.label({
        text = card.title,
        maxWidth = isDone and math.max(80, textW - 20) or textW,
        maxLines = 2,
        fontSize = 13,
        color = isDone and "on_surface_variant" or "on_surface",
    })
    bodyNodes[#bodyNodes + 1] = ui.row({ gap = 6, align = "center" }, titleRowNodes)

    local meta = cardMetaRow(column, card, nowSec)
    if meta then
        bodyNodes[#bodyNodes + 1] = meta
    end

    local progressNode = nil
    if column.role == "doing" then
        local subDone, subTotal = Model.subtaskProgress(card)
        if subTotal > 0 then
            local allSubDone = subDone == subTotal
            local pct = subDone > 0 and math.max(2, math.min(100, math.floor((subDone / subTotal) * 100 + 0.5))) or 0
            local trackChildren = {}
            if pct > 0 then
                trackChildren[#trackChildren + 1] = ui.box({
                    flexGrow = pct,
                    height = 3,
                    radius = 2,
                    fill = allSubDone and DONE_GREEN or "primary",
                })
            end
            if pct < 100 then
                trackChildren[#trackChildren + 1] = ui.box({
                    flexGrow = 100 - pct,
                    height = 3,
                    fill = "on_surface/0",
                })
            end
            progressNode = ui.column({ paddingH = CARD_PADDING, align = "stretch" }, {
                ui.row({
                    height = 3,
                    radius = 2,
                    fill = "on_surface/0.10",
                    align = "center",
                }, trackChildren),
                ui.box({ height = 8, fill = "on_surface/0" }),
            })
        end
    end

    local cardFill = "surface_container/0.55"
    local cardBorder = "outline_variant/0.35"
    if column.role == "doing" then
        cardFill = "error/0.09"
        cardBorder = "error/0.36"
    elseif isDone then
        cardFill = DONE_CARD_FILL
        cardBorder = DONE_CARD_BORDER
    end

    local roleSuffix = "-" .. tostring(column.role)
    local dragPart = ui.dragSource({
        key = "drag-" .. card.id .. roleSuffix,
        dragType = Board.DRAG_TYPE,
        payload = card.id,
        previewAncestor = 1,
        liftFromLayout = true,
        grabCursor = false,
        onClick = function()
            actions.openCard(card.id)
        end,
    }, {
        ui.column({
            gap = 5,
            paddingH = CARD_PADDING,
            paddingV = progressNode and 8 or CARD_PADDING,
        }, bodyNodes),
    })

    local cardChildren = { dragPart }
    if progressNode then
        cardChildren[#cardChildren + 1] = progressNode
    end
    if allowInlineSubs and data.showSubtasksOnBoard ~= false and not isDone then
        if card.subtasksExternal then
            Storage.ensureCardSubtasks(card)
        end
        local subList = inlineSubtasksList(card, actions, textW)
        if subList then
            cardChildren[#cardChildren + 1] = ui.separator()
            cardChildren[#cardChildren + 1] = subList
        end
    end

    return ui.column({
        key = "card-" .. card.id .. roleSuffix,
        fill = cardFill,
        border = cardBorder,
        borderWidth = 1,
        radius = 10,
        align = "stretch",
    }, cardChildren)
end

local function insertionZone(column, slot)
    return ui.dropZone({
        key = string.format("slot-%s-%d", column.id, slot),
        accepts = { Board.DRAG_TYPE },
        value = string.format("%s:%d", column.id, slot),
        onDrop = "onCardDropped",
        height = 3,
        radius = 6,
        expandOnDrag = true,
        hitSlop = 26,
    })
end

local function columnAccent(role)
    if role == "done" then
        return {
            glyph = "circle-check",
            color = DONE_GREEN,
            titleColor = DONE_GREEN,
            badgeFill = DONE_GREEN_FILL,
            badgeText = DONE_GREEN,
        }
    elseif role == "doing" then
        return {
            glyph = "flame",
            color = "error",
            titleColor = "error",
            badgeFill = "error/0.18",
            badgeText = "error",
        }
    end
    return {
        glyph = "circle",
        color = "primary",
        titleColor = "on_surface",
        badgeFill = "primary/0.15",
        badgeText = "primary",
    }
end

local function columnHeader(column, cards, uiState)
    local count = #cards
    local wip = effectiveWip(column, uiState.defaultWip)
    local overWip = wip > 0 and count > wip
    local accent = columnAccent(column.role)
    local countBadgeText = (wip > 0) and string.format("%d/%d", count, wip) or tostring(count)

    return ui.column({ key = "head-" .. column.id, gap = 6 }, {
        ui.row({ align = "center", gap = 6, paddingH = 2 }, {
            ui.glyph({ name = accent.glyph, size = 14, color = accent.color }),
            ui.label({
                text = column.name,
                fontSize = 13,
                fontWeight = "bold",
                color = accent.titleColor,
                flexGrow = 1,
            }),
            ui.column({
                fill = overWip and "error" or accent.badgeFill,
                radius = 6,
                paddingH = 7,
                paddingV = 1,
                tooltip = overWip and tr("board.wip_exceeded") or nil,
            }, {
                ui.label({
                    text = countBadgeText,
                    fontSize = 11,
                    fontWeight = "bold",
                    color = overWip and "on_error" or accent.badgeText,
                }),
            }),
        }),
        ui.box({ height = 1, fill = "outline_variant/0.22" }),
    })
end

local function columnNode(data, column, uiState, actions, nowSec)
    local cards = Model.cardsInColumn(data, column.id)
    local isDoneCol = column.role == "done"
    local collapsedCount = 0
    local visibleLimit = #cards
    if isDoneCol and #cards > DONE_VISIBLE_LIMIT and not uiState.showAllDone then
        visibleLimit = DONE_VISIBLE_LIMIT
        collapsedCount = #cards - DONE_VISIBLE_LIMIT
    end

    -- Keep large TODO backlogs (> 20 cards) compact so scrolling stays fast; DOING always expands.
    local allowInlineSubs = (column.role == "doing") or (#cards <= INLINE_TODO_CARD_CAP)

    local cardNodes = {}
    for i = 1, visibleLimit do
        local card = cards[i]
        cardNodes[#cardNodes + 1] = insertionZone(column, i)
        cardNodes[#cardNodes + 1] = cardNode(data, column, card, actions, nowSec, allowInlineSubs)
    end
    cardNodes[#cardNodes + 1] = insertionZone(column, visibleLimit + 1)

    if isDoneCol and #cards > DONE_VISIBLE_LIMIT then
        local expanded = uiState.showAllDone == true
        local label = expanded
            and tr("board.show_less", "Show less")
            or string.format(tr("board.show_more", "Show %d more"), collapsedCount)
        cardNodes[#cardNodes + 1] = ui.button({
            key = "done-more-" .. (expanded and "on" or "off"),
            glyph = expanded and "chevron-up" or "chevron-down",
            text = label,
            variant = "ghost",
            controlSize = "sm",
            opacity = 0.72,
            onClick = actions.toggleShowAllDone,
        })
    end

    if #cards == 0 then
        local emptyHint = (column.role == "done") and tr("board.empty_done") or tr("board.empty_col")
        cardNodes[#cardNodes + 1] = ui.column({ paddingV = 14, align = "center" }, {
            ui.label({
                text = emptyHint,
                fontSize = 12,
                color = "on_surface_variant",
                opacity = 0.65,
                maxWidth = columnInnerWidth() - 16,
                textAlign = "center",
            }),
        })
    end

    local footerNodes = {}
    if column.role == "done" then
        if #cards > 0 then
            footerNodes[#footerNodes + 1] = ui.button({
                key = "archive-done-" .. column.id,
                glyph = "archive",
                text = string.format(tr("board.archive_done"), #cards),
                variant = "ghost",
                controlSize = "sm",
                opacity = 0.72,
                tooltip = tr("board.archive_done_hint"),
                onClick = actions.archiveDoneNow,
            })
        end
    elseif isEditing(uiState, "addCard", column.id) then
        footerNodes[#footerNodes + 1] = ui.row({ key = "add-row-" .. column.id, gap = 4, align = "center" }, {
            ui.input({
                key = "quick-add-" .. column.id .. "-" .. tostring(uiState.inputRev),
                placeholder = tr("board.add_card_placeholder"),
                controlSize = "sm",
                focus = true,
                flexGrow = 1,
                onSubmit = function(text)
                    actions.addCard(column.id, text)
                end,
            }),
            ui.button({
                glyph = "close",
                variant = "ghost",
                controlSize = "sm",
                tooltip = tr("common.cancel"),
                onClick = actions.cancelEdit,
            }),
        })
    else
        footerNodes[#footerNodes + 1] = ui.button({
            key = "open-add-" .. column.id,
            glyph = "plus",
            text = tr("board.add_task_btn", "Add task"),
            variant = "ghost",
            controlSize = "sm",
            contentAlign = "start",
            opacity = 0.62,
            onClick = function()
                actions.beginEdit("addCard", column.id)
            end,
        })
    end

    local colChildren = {
        columnHeader(column, cards, uiState),
        ui.scroll({
            flexGrow = 1,
            gap = 4,
            revealKey = uiState.revealCardId and ("card-" .. uiState.revealCardId .. "-" .. tostring(column.role)) or nil,
        }, cardNodes),
    }
    if #footerNodes > 0 then
        colChildren[#colChildren + 1] = ui.column({ gap = 4 }, footerNodes)
    end

    return ui.dropZone({
        key = "col-" .. column.id,
        accepts = { Board.DRAG_TYPE },
        value = column.id,
        onDrop = "onCardDropped",
        gap = 8,
        padding = COLUMN_PADDING,
        radius = 12,
        fill = "surface_container/0.22",
        border = "outline_variant/0.28",
        borderWidth = 1,
        flexGrow = 1,
    }, colChildren)
end

function Board.render(data, uiState, actions)
    local nowSec = Model.nowSec()
    local colNodes = {}
    for _, col in ipairs(data.columns) do
        colNodes[#colNodes + 1] = columnNode(data, col, uiState, actions, nowSec)
    end

    return ui.row({
        key = "board-tab-root",
        gap = COLUMN_GAP,
        align = "stretch",
        flexGrow = 1,
    }, colNodes)
end

return Board
