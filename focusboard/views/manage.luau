--!nonstrict
-- Manage view: Board motto, custom category tags, pure-Luau JSON Export/Import backup, and maintenance.

local Model = require("../lib/model.luau")

local Manage = {}

local function tr(key, fallback)
    local val = noctalia.tr(key)
    if (val == nil or val == "" or val == key) and fallback ~= nil then
        return fallback
    end
    return val
end

local function mottoCard(data, uiState, actions)
    local boards = data.boards or {}
    local curBoard = Model.activeBoard(data)
    local curId = curBoard and curBoard.id or ""
    local canDeleteBoard = #boards > 1
    local armedBoardDelete = uiState.pendingDeleteKey == ("board:" .. curId)

    local renameRowItems = {
        ui.input({
            key = "motto-input-" .. tostring(uiState.manageRev) .. "-" .. curId,
            value = uiState.mottoDraft,
            placeholder = tr("manage.board_name_placeholder", "Board name..."),
            flexGrow = 1,
            onChange = actions.setMottoDraft,
            onSubmit = actions.saveMotto,
        }),
        ui.button({
            text = tr("common.save"),
            variant = "primary",
            controlSize = "sm",
            onClick = function()
                actions.saveMotto()
            end,
        }),
    }
    if canDeleteBoard then
        renameRowItems[#renameRowItems + 1] = ui.button({
            key = "del-board-" .. curId .. (armedBoardDelete and "-arm" or ""),
            glyph = armedBoardDelete and "alert-triangle" or "trash",
            variant = armedBoardDelete and "destructive" or "ghost",
            controlSize = "sm",
            tooltip = armedBoardDelete and tr("common.confirm_delete_tap") or tr("manage.delete_board", "Delete board"),
            onClick = function()
                actions.deleteBoard(curId)
            end,
        })
    end

    local cardNodes = {
        ui.row({ align = "center", gap = 6 }, {
            ui.label({ text = tr("manage.boards_title", "Boards"), fontSize = 13, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
            ui.button({
                glyph = "plus",
                text = tr("header.new_board", "New board"),
                variant = "ghost",
                controlSize = "sm",
                onClick = function()
                    actions.beginEdit("newBoard", "new")
                end,
            }),
        }),
    }

    if #boards > 1 then
        local names = {}
        local selIdx = 0
        for i, b in ipairs(boards) do
            names[i] = b.name
            if b.id == data.activeBoardId then
                selIdx = i - 1
            end
        end
        cardNodes[#cardNodes + 1] = ui.select({
            key = "mboard-sel-" .. tostring(data.activeBoardId) .. "-" .. tostring(#boards) .. "-" .. tostring(uiState.manageRev),
            options = names,
            selectedIndex = selIdx,
            onChange = actions.selectBoardByIndex,
        })
    end

    cardNodes[#cardNodes + 1] = ui.row({ gap = 6, align = "center" }, renameRowItems)
    cardNodes[#cardNodes + 1] = ui.separator()
    cardNodes[#cardNodes + 1] = ui.row({ gap = 8, align = "center" }, {
        ui.column({ flexGrow = 1, gap = 1 }, {
            ui.label({
                text = tr("manage.show_subtasks_label", "Show subtasks on board"),
                fontSize = 12,
                fontWeight = "medium",
                color = "on_surface",
            }),
            ui.label({
                text = tr("manage.show_subtasks_hint", "Expand checkable subtasks directly under tasks in TODO and DOING."),
                fontSize = 11,
                color = "on_surface_variant",
                maxWidth = 360,
            }),
        }),
        ui.toggle({
            checked = data.showSubtasksOnBoard ~= false,
            onChange = function(val)
                actions.setShowSubtasksOnBoard(val == "true")
            end,
        }),
    })
    cardNodes[#cardNodes + 1] = ui.row({ gap = 8, align = "center" }, {
        ui.column({ flexGrow = 1, gap = 1 }, {
            ui.label({
                text = tr("manage.show_bar_count_label", "Show task count in bar"),
                fontSize = 12,
                fontWeight = "medium",
                color = "on_surface",
            }),
            ui.label({
                text = tr("manage.show_bar_count_hint", "Display doing and daily counts next to the bar icon."),
                fontSize = 11,
                color = "on_surface_variant",
                maxWidth = 360,
            }),
        }),
        ui.toggle({
            checked = data.showBarCount ~= false,
            onChange = function(val)
                actions.setShowBarCount(val == "true")
            end,
        }),
    })
    cardNodes[#cardNodes + 1] = ui.row({ gap = 8, align = "center" }, {
        ui.column({ flexGrow = 1, gap = 1 }, {
            ui.label({
                text = tr("manage.completion_sound_label", "Completion sound"),
                fontSize = 12,
                fontWeight = "medium",
                color = "on_surface",
            }),
            ui.label({
                text = tr("manage.completion_sound_hint", "Play a subtle chime when completing tasks, habits, or timers."),
                fontSize = 11,
                color = "on_surface_variant",
                maxWidth = 360,
            }),
        }),
        ui.toggle({
            checked = data.completionSound ~= false,
            onChange = function(val)
                actions.setCompletionSound(val == "true")
            end,
        }),
    })

    return ui.column({
        gap = 8,
        padding = 10,
        radius = 12,
        fill = "surface_container/0.22",
        border = "outline_variant/0.25",
        borderWidth = 1,
    }, cardNodes)
end

local function tagsCard(data, uiState, actions)
    local tagRows = {}
    for _, tag in ipairs(data.tags) do
        local armed = uiState.pendingDeleteKey == ("tag:" .. tag.id)
        local style = Model.tagStyle(tag)
        local colorKey = Model.normalizeTagColor(tag.color)
        tagRows[#tagRows + 1] = ui.row({
            key = "mtag-" .. tag.id .. "-" .. colorKey,
            gap = 8,
            align = "center",
            paddingH = 8,
            paddingV = 5,
            radius = 8,
            fill = "surface_container/0.45",
        }, {
            ui.column({
                key = "mtag-pill-" .. tag.id .. "-" .. colorKey,
                fill = style.fill,
                border = style.border,
                borderWidth = 1,
                radius = 5,
                paddingH = 8,
                paddingV = 3,
                tooltip = tr("manage.cycle_color_hint"),
                onClick = function()
                    actions.cycleTagColor(tag.id)
                end,
            }, {
                ui.label({
                    text = tag.name,
                    fontSize = 11,
                    fontWeight = "bold",
                    color = style.text,
                }),
            }),
            ui.spacer({ flexGrow = 1 }),
            ui.button({
                key = "mtag-del-" .. tag.id .. (armed and "-arm" or ""),
                glyph = armed and "alert-triangle" or "trash",
                variant = armed and "destructive" or "ghost",
                controlSize = "sm",
                tooltip = armed and tr("common.confirm_delete_tap") or tr("common.delete"),
                onClick = function()
                    actions.deleteTag(tag.id)
                end,
            }),
        })
    end

    local selectedColor = Model.normalizeTagColor(uiState.newTagColor)
    local colorDots = {}
    for _, entry in ipairs(Model.TAG_COLORS) do
        local isSel = selectedColor == entry.id
        colorDots[#colorDots + 1] = ui.column({
            key = "tcol-" .. entry.id .. (isSel and "-on" or ""),
            width = 20,
            height = 20,
            radius = 10,
            fill = entry.swatch,
            border = isSel and "on_surface" or nil,
            borderWidth = isSel and 2 or 0,
            tooltip = entry.label,
            onClick = function()
                actions.setNewTagColor(entry.id)
            end,
        }, {})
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
        ui.label({ text = tr("manage.tags_title"), fontSize = 13, fontWeight = "bold", color = "on_surface" }),
        ui.row({ gap = 6, align = "center" }, {
            ui.input({
                key = "new-tag-name-" .. tostring(uiState.manageRev),
                value = uiState.newTagName,
                placeholder = tr("manage.tag_input_placeholder", "New tag name..."),
                flexGrow = 1,
                onChange = actions.setNewTagName,
                onSubmit = actions.createTag,
            }),
            ui.button({
                glyph = "plus",
                text = tr("common.add"),
                variant = "primary",
                controlSize = "sm",
                onClick = function()
                    actions.createTag()
                end,
            }),
        }),
        ui.row({ gap = 6, align = "center" }, colorDots),
        ui.scroll({ flexGrow = 1, gap = 4 }, tagRows),
    })
end

local function backupCard(uiState, actions)
    local nodes = {
        ui.label({ text = tr("manage.backup_heading", "Backup & Restore"), fontSize = 13, fontWeight = "bold", color = "on_surface" }),
        ui.label({
            text = tr("manage.backup_desc", "Save or restore your tasks, habits, and history locally. A safety copy is saved before importing."),
            fontSize = 11,
            color = "on_surface_variant",
            maxWidth = 440,
        }),
        ui.input({
            key = "backup-path-in",
            value = uiState.backupPath,
            placeholder = "~/focusboard-backup.json",
            onChange = actions.setBackupPath,
        }),
        ui.row({ gap = 6, align = "center" }, {
            ui.button({
                glyph = "file-export",
                text = tr("manage.export_btn", "Export"),
                variant = "primary",
                controlSize = "sm",
                onClick = actions.exportBackup,
            }),
            ui.button({
                glyph = "file-import",
                text = tr("manage.import_btn", "Import"),
                variant = "outline",
                controlSize = "sm",
                onClick = actions.importBackup,
            }),
        }),
    }

    if uiState.exportOverwritePath then
        nodes[#nodes + 1] = ui.row({ gap = 6, align = "center" }, {
            ui.label({
                text = tr("manage.overwrite_confirm"),
                fontSize = 11,
                color = "error",
                flexGrow = 1,
                maxWidth = 280,
            }),
            ui.button({
                text = tr("manage.overwrite"),
                variant = "destructive",
                controlSize = "sm",
                onClick = actions.confirmExportOverwrite,
            }),
            ui.button({
                text = tr("common.cancel"),
                variant = "ghost",
                controlSize = "sm",
                onClick = actions.cancelExportOverwrite,
            }),
        })
    end

    if uiState.backupStatus then
        nodes[#nodes + 1] = ui.label({
            text = uiState.backupStatus.text,
            fontSize = 11,
            color = uiState.backupStatus.isErr and "error" or "primary",
            maxWidth = 440,
        })
    end

    return ui.column({
        gap = 8,
        padding = 10,
        radius = 12,
        fill = "surface_container/0.22",
        border = "outline_variant/0.25",
        borderWidth = 1,
    }, nodes)
end

local function resetCard(uiState, actions)
    local wipeReady = uiState.wipeText == "Reset All Data" or uiState.wipeText == "RESET"

    return ui.column({
        gap = 8,
        padding = 10,
        radius = 12,
        fill = "surface_container/0.22",
        border = "outline_variant/0.25",
        borderWidth = 1,
    }, {
        ui.label({ text = tr("manage.reset_heading", "Reset All Data"), fontSize = 13, fontWeight = "bold", color = "error" }),
        ui.label({
            text = tr("manage.reset_confirm_hint", "Type \"Reset All Data\" below to clear all tasks, habits, and heatmap history."),
            fontSize = 11,
            color = "on_surface_variant",
            maxWidth = 440,
        }),
        ui.row({ gap = 6, align = "center" }, {
            ui.input({
                key = "wipe-in-" .. tostring(uiState.manageRev),
                value = uiState.wipeText,
                placeholder = tr("manage.reset_input_placeholder", "Reset All Data"),
                flexGrow = 1,
                onChange = actions.setWipeText,
            }),
            ui.button({
                key = "wipe-btn-" .. (wipeReady and "on" or "off"),
                glyph = "trash",
                text = tr("manage.reset_button"),
                variant = "destructive",
                controlSize = "sm",
                enabled = wipeReady,
                onClick = actions.resetAllData,
            }),
        }),
    })
end

function Manage.render(data, uiState, actions)
    return ui.column({ key = "manage-root", flexGrow = 1, gap = 10 }, {
        ui.row({ align = "center", gap = 8 }, {
            ui.button({
                glyph = "chevron-left",
                text = tr("common.back"),
                variant = "ghost",
                controlSize = "sm",
                onClick = actions.closeManage,
            }),
            ui.label({ text = tr("manage.title"), fontSize = 15, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
        }),
        ui.row({ gap = 12, align = "stretch", flexGrow = 1 }, {
            ui.column({ flexGrow = 1, gap = 10 }, {
                mottoCard(data, uiState, actions),
                tagsCard(data, uiState, actions),
            }),
            ui.column({ flexGrow = 1, gap = 10 }, {
                backupCard(uiState, actions),
                resetCard(uiState, actions),
            }),
        }),
    })
end

return Manage
