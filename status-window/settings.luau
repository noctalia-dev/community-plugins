--!nonstrict
-- Unified Settings Panel ([[panel]] id = "settings").
-- Opened by right-clicking "Status Window" on the taskbar.
-- Tabs: GENERAL (Player Name, Stats View, Color Scheme, Toggles, Reset) | STATS (Custom Stats)

local Rpg = require("./lib/rpg.luau")
local Storage = require("./lib/storage.luau")
local Theme = require("./lib/theme.luau")

local activeTab = "general"

local formSeq = 1
local playerNameSeq = 1
local playerNameDraft = ""
local playerNameMsg = ""
local playerNameIsErr = false
local editingKey = nil
local codeDraft = ""
local nameDraft = ""
local statusMsg = ""
local statusIsErr = false
local confirmReset = false
local pendingDeleteStat = nil

local render -- forward declaration

local function clearEditor()
    editingKey = nil
    codeDraft = ""
    nameDraft = ""
    formSeq = formSeq + 1
end

local function savePlayerName(raw)
    local trimmed = string.gsub(tostring(raw or playerNameDraft or ""), "^%s*(.-)%s*$", "%1")
    if trimmed == "" then
        playerNameMsg = "Name cannot be empty."
        playerNameIsErr = true
        render()
        return
    end
    Storage.mutate(function(s)
        s.playerName = trimmed
        s.customNameSet = true
        return {}
    end)
    playerNameDraft = trimmed
    playerNameMsg = "Saved as " .. trimmed
    playerNameIsErr = false
    playerNameSeq = playerNameSeq + 1
    local av = noctalia.state.get("avatarStatus")
    if type(av) ~= "table" or not av.busy then
        noctalia.state.set("avatarStatus", { busy = false, msg = "" })
    end
    render()
end

local function requestAvatarPick(shape, align)
    playerNameMsg = ""
    playerNameIsErr = false
    noctalia.state.set("avatarReq", {
        id = tostring(noctalia.nowMs()),
        action = "pick",
        shape = shape or "square",
        align = align or "center",
    })
    render()
end

local function submitStatForm()
    local ok, msg
    if editingKey then
        Storage.mutate(function(s)
            ok, msg = Rpg.updateStat(s, editingKey, codeDraft, nameDraft)
            return {}
        end)
    else
        Storage.mutate(function(s)
            ok, msg = Rpg.addStat(s, codeDraft, nameDraft)
            return {}
        end)
    end
    statusMsg = msg or ""
    statusIsErr = not ok
    if ok then
        clearEditor()
    end
    render()
end

local function toggleRow(t, title, subtitle, isOn, onToggle)
    return ui.row({
        fill = t.cardFill,
        border = t.cardBorder,
        borderWidth = 1,
        radius = t.cardRadius,
        paddingH = 10,
        paddingV = 8,
        gap = 8,
        align = "center",
        justify = "space_between",
    }, {
        ui.column({ flexGrow = 1, gap = 2 }, {
            ui.label({ text = title, fontSize = 12, fontWeight = "bold", color = t.textBright }),
            ui.label({ text = subtitle, fontSize = 10, color = t.muted }),
        }),
        Theme.button(t, {
            text = isOn and "ON" or "OFF",
            variant = isOn and "primary" or "default",
            width = 56,
            compact = true,
            onClick = onToggle,
        }),
    })
end

local BAR_ICONS = {
    { name = "swords",   tip = "Swords" },
    { name = "shield",   tip = "Shield" },
    { name = "hexagon",  tip = "Hexagon" },
    { name = "sparkles", tip = "Sparkles" },
    { name = "flame",    tip = "Flame" },
    { name = "bolt",     tip = "Bolt" },
}

local function buildGeneralTab(state, t)
    local currentView = (state.statsView == "radar") and "radar" or "bars"
    local currentBarDisplay = state.barDisplay or "text"
    local currentBarIcon = state.barIcon or "swords"
    local currentTheme = state.theme or "manhwa_cyan"
    local currentShape = (state.avatarShape == "circle") and "circle" or "square"
    local currentAlign = (state.avatarAlign == "top" or state.avatarAlign == "bottom") and state.avatarAlign or "center"
    local hasAvatar = type(state.avatarPath) == "string" and state.avatarPath ~= ""
    local reCropSource = (type(state.avatarOrigPath) == "string" and state.avatarOrigPath ~= "") and state.avatarOrigPath or (state.avatarRawPath or "")
    local rank = Rpg.rankForLevel(state.level)
    local avStatus = noctalia.state.get("avatarStatus")
    local avatarBusy = type(avStatus) == "table" and avStatus.busy == true

    -- Unified Profile Card (Avatar preview + Player Name + Choose Picture / Shape / Crop Align / Remove)
    local avatarActionBtns = {
        Theme.button(t, {
            text = avatarBusy and "Picking..." or (hasAvatar and "Change Picture" or "Choose Picture"),
            variant = "default",
            compact = true,
            disabled = avatarBusy,
            flexGrow = 1,
            onClick = function()
                requestAvatarPick(currentShape, currentAlign)
            end,
        }),
    }
    table.insert(avatarActionBtns, Theme.button(t, {
        text = (currentShape == "circle") and "Circle" or "Square",
        variant = "default",
        compact = true,
        width = 64,
        tooltip = "Switch between Square and Circle portrait",
        onClick = function()
            local nextShape = (currentShape == "circle") and "square" or "circle"
            Storage.mutate(function(s)
                s.avatarShape = nextShape
                return {}
            end)
            if reCropSource ~= "" then
                noctalia.state.set("avatarReq", {
                    id = tostring(noctalia.nowMs()),
                    action = "reshape",
                    shape = nextShape,
                    align = currentAlign,
                    source = reCropSource,
                })
            end
            render()
        end,
    }))
    if hasAvatar then
        table.insert(avatarActionBtns, Theme.button(t, {
            text = "X",
            fontSize = 11,
            variant = "danger",
            width = 28,
            height = 28,
            compact = true,
            tooltip = "Remove custom picture",
            onClick = function()
                Storage.mutate(function(s)
                    s.avatarPath = ""
                    s.avatarRawPath = ""
                    s.avatarOrigPath = ""
                    s.avatarAlign = "center"
                    return {}
                end)
                noctalia.state.set("avatarStatus", { busy = false, msg = "Picture removed" })
                noctalia.state.set("avatarReq", {
                    id = tostring(noctalia.nowMs()),
                    action = "clear",
                })
                render()
            end,
        }))
    end

    local profileFeedback = playerNameMsg
    local profileFeedbackErr = playerNameIsErr
    if type(avStatus) == "table" and type(avStatus.msg) == "string" and avStatus.msg ~= "" then
        profileFeedback = avStatus.msg
        profileFeedbackErr = avStatus.isErr == true
    end

    local nameCardChildren = {
        ui.label({ text = "PROFILE", fontSize = 11, fontWeight = "bold", color = t.accent }),
        ui.row({ gap = 10, align = "center" }, {
            Theme.avatar(t, {
                key = "settings_avatar",
                avatarPath = state.avatarPath,
                shape = currentShape,
                playerName = state.playerName,
                rank = rank,
                size = 56,
                tooltip = "Click to choose profile picture",
                onClick = function()
                    if not avatarBusy then
                        requestAvatarPick(currentShape, currentAlign)
                    end
                end,
            }),
            ui.column({ flexGrow = 1, gap = 6 }, {
                ui.row({ gap = 6, align = "center" }, {
                    Theme.input(t, {
                        key = "settings_player_name_" .. tostring(playerNameSeq),
                        value = state.playerName or "Player",
                        placeholder = "Enter player name...",
                        flexGrow = 1,
                        onChange = function(v) playerNameDraft = v end,
                        onSubmit = function(v) savePlayerName(v) end,
                    }),
                    Theme.button(t, {
                        text = "Save",
                        variant = "primary",
                        width = 58,
                        onClick = function() savePlayerName(playerNameDraft) end,
                    }),
                }),
                ui.row({ gap = 6, align = "center" }, avatarActionBtns),
            }),
        }),
    }
    if hasAvatar and reCropSource ~= "" then
        local alignBtns = {}
        for _, al in ipairs({ { id = "top", label = "Top" }, { id = "center", label = "Center" }, { id = "bottom", label = "Bottom" } }) do
            local alignId = al.id
            table.insert(alignBtns, Theme.button(t, {
                text = al.label,
                variant = (currentAlign == alignId) and "primary" or "default",
                compact = true,
                flexGrow = 1,
                tooltip = "Align crop to " .. al.label,
                onClick = function()
                    Storage.mutate(function(s)
                        s.avatarAlign = alignId
                        return {}
                    end)
                    noctalia.state.set("avatarReq", {
                        id = tostring(noctalia.nowMs()),
                        action = "reshape",
                        shape = currentShape,
                        align = alignId,
                        source = reCropSource,
                    })
                    render()
                end,
            }))
        end
        table.insert(nameCardChildren, ui.row({ gap = 6, align = "center" }, {
            ui.label({ text = "CROP", fontSize = 10, fontWeight = "bold", color = t.muted, width = 36 }),
            ui.row({ gap = 5, flexGrow = 1 }, alignBtns),
        }))
    end
    if profileFeedback ~= "" then
        table.insert(nameCardChildren, ui.label({
            text = profileFeedback,
            fontSize = 11,
            fontWeight = "bold",
            color = profileFeedbackErr and t.danger or (avatarBusy and t.muted or t.success),
        }))
    end

    -- Taskbar Display Card (Text / Icon / Both + live icon glyph picker)
    local barCardChildren = {
        ui.label({ text = "TASKBAR DISPLAY", fontSize = 11, fontWeight = "bold", color = t.accent }),
        ui.row({ gap = 6 }, {
            Theme.button(t, {
                text = "Text",
                variant = (currentBarDisplay == "text") and "primary" or "default",
                compact = true,
                flexGrow = 1,
                onClick = function()
                    Storage.mutate(function(s)
                        s.barDisplay = "text"
                        return {}
                    end)
                    render()
                end,
            }),
            Theme.button(t, {
                text = "Icon",
                variant = (currentBarDisplay == "icon") and "primary" or "default",
                compact = true,
                flexGrow = 1,
                onClick = function()
                    Storage.mutate(function(s)
                        s.barDisplay = "icon"
                        return {}
                    end)
                    render()
                end,
            }),
            Theme.button(t, {
                text = "Both",
                variant = (currentBarDisplay == "both") and "primary" or "default",
                compact = true,
                flexGrow = 1,
                onClick = function()
                    Storage.mutate(function(s)
                        s.barDisplay = "both"
                        return {}
                    end)
                    render()
                end,
            }),
        }),
    }

    if currentBarDisplay == "icon" or currentBarDisplay == "both" then
        local iconBtns = {}
        for _, ic in ipairs(BAR_ICONS) do
            local isSel = (currentBarIcon == ic.name)
            table.insert(iconBtns, ui.column({
                key = "bar_ic_" .. ic.name,
                fill = isSel and t.btnPrimaryFill or t.btnFill,
                border = isSel and t.btnPrimaryBorder or t.btnBorder,
                borderWidth = isSel and 1.5 or 1,
                radius = t.cardRadius,
                height = 30,
                flexGrow = 1,
                align = "center",
                justify = "center",
                tooltip = ic.tip,
                onClick = function()
                    Storage.mutate(function(s)
                        s.barIcon = ic.name
                        return {}
                    end)
                    render()
                end,
            }, {
                ui.glyph({
                    name = ic.name,
                    size = 16,
                    color = isSel and t.btnPrimaryText or t.btnText,
                }),
            }))
        end
        table.insert(barCardChildren, ui.row({ gap = 6 }, iconBtns))
    end

    -- HUD Color Scheme Picker
    local presetBtns = {}
    for _, p in ipairs(Theme.PRESETS) do
        local isSel = (currentTheme == p.id)
        table.insert(presetBtns, Theme.button(t, {
            text = p.label,
            variant = isSel and "primary" or "default",
            compact = true,
            flexGrow = 1,
            customBorder = (not isSel and t.isManhwa) and p.accent or nil,
            onClick = function()
                Storage.mutate(function(s)
                    s.theme = p.id
                    return {}
                end)
                render()
            end,
        }))
    end

    local bkStatus = noctalia.state.get("backupStatus")
    local backupBusy = type(bkStatus) == "table" and bkStatus.busy == true
    local backupMsg = (type(bkStatus) == "table" and type(bkStatus.msg) == "string") and bkStatus.msg or ""
    local backupIsErr = type(bkStatus) == "table" and bkStatus.isErr == true

    local backupCardChildren = {
        ui.label({ text = "BACKUP & RESTORE", fontSize = 11, fontWeight = "bold", color = t.accent }),
        ui.row({ gap = 8 }, {
            Theme.button(t, {
                text = backupBusy and "Working..." or "Export Backup",
                variant = "default",
                disabled = backupBusy,
                flexGrow = 1,
                tooltip = "Save your progress, quests & activity history to JSON",
                onClick = function()
                    noctalia.state.set("backupReq", {
                        id = tostring(noctalia.nowMs()),
                        action = "export",
                    })
                    render()
                end,
            }),
            Theme.button(t, {
                text = "Import Backup",
                variant = "default",
                disabled = backupBusy,
                flexGrow = 1,
                tooltip = "Restore progress from a saved JSON backup",
                onClick = function()
                    noctalia.state.set("backupReq", {
                        id = tostring(noctalia.nowMs()),
                        action = "import",
                    })
                    render()
                end,
            }),
        }),
    }
    if backupMsg ~= "" then
        table.insert(backupCardChildren, ui.label({
            text = backupMsg,
            fontSize = 11,
            fontWeight = "bold",
            color = backupIsErr and t.danger or (backupBusy and t.muted or t.success),
        }))
    end

    -- Reset Progress Row (2-step safety confirmation)
    local resetControls
    if confirmReset then
        resetControls = ui.row({ gap = 6 }, {
            Theme.button(t, {
                text = "Confirm Reset",
                variant = "danger",
                flexGrow = 1,
                onClick = function()
                    Storage.mutate(function(s)
                        Rpg.resetProgress(s)
                        return {}
                    end)
                    confirmReset = false
                    render()
                end,
            }),
            Theme.button(t, {
                text = "Cancel",
                width = 76,
                onClick = function()
                    confirmReset = false
                    render()
                end,
            }),
        })
    else
        resetControls = Theme.button(t, {
            text = "Reset Level, XP & Stats",
            variant = "danger",
            onClick = function()
                confirmReset = true
                render()
            end,
        })
    end

    return ui.column({ gap = 8 }, {
        ui.column({
            fill = t.cardFillStrong,
            border = t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            padding = 10,
            gap = 7,
        }, nameCardChildren),

        -- Stats View Switcher
        ui.column({
            fill = t.cardFillStrong,
            border = t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            padding = 10,
            gap = 7,
        }, {
            ui.label({ text = "STATS DISPLAY VIEW", fontSize = 11, fontWeight = "bold", color = t.accent }),
            ui.row({ gap = 8 }, {
                Theme.button(t, {
                    text = "Bars View",
                    variant = (currentView == "bars") and "primary" or "default",
                    flexGrow = 1,
                    onClick = function()
                        Storage.mutate(function(s)
                            s.statsView = "bars"
                            return {}
                        end)
                        render()
                    end,
                }),
                Theme.button(t, {
                    text = "Radar View",
                    variant = (currentView == "radar") and "primary" or "default",
                    flexGrow = 1,
                    onClick = function()
                        Storage.mutate(function(s)
                            s.statsView = "radar"
                            return {}
                        end)
                        render()
                    end,
                }),
            }),
        }),

        -- Taskbar Display Switcher (Text / Icon / Both)
        ui.column({
            fill = t.cardFillStrong,
            border = t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            padding = 10,
            gap = 7,
        }, barCardChildren),

        -- HUD Color Scheme Picker
        ui.column({
            fill = t.cardFillStrong,
            border = t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            padding = 10,
            gap = 7,
        }, {
            ui.label({ text = "HUD COLOR SCHEME", fontSize = 11, fontWeight = "bold", color = t.accent }),
            ui.row({ gap = 5 }, presetBtns),
        }),

        -- System Behavior Toggles
        toggleRow(t, "Alert Banners", "Floating [LEVEL UP!] & [DAILY CLEAR] popups", state.showBanners ~= false, function()
            Storage.mutate(function(s)
                s.showBanners = not (s.showBanners ~= false)
                return {}
            end)
            render()
        end),

        toggleRow(t, "System Sound Chimes", "Soft audio chime on task clear & level up", state.soundsEnabled ~= false, function()
            Storage.mutate(function(s)
                s.soundsEnabled = not (s.soundsEnabled ~= false)
                return {}, s.soundsEnabled
            end)
            render()
        end),

        toggleRow(t, "Daily Fatigue Penalty", "Show [FATIGUED] status if dailies are missed", state.penaltyEnabled ~= false, function()
            Storage.mutate(function(s)
                s.penaltyEnabled = not (s.penaltyEnabled ~= false)
                if not s.penaltyEnabled then s.fatigued = false end
                return {}
            end)
            render()
        end),

        -- Backup & Restore Card
        ui.column({
            fill = t.cardFillStrong,
            border = t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            padding = 10,
            gap = 7,
        }, backupCardChildren),

        -- Safe 2-click Reset Progress Card
        ui.column({
            fill = t.cardFill,
            border = t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            padding = 10,
            gap = 6,
        }, {
            ui.label({
                text = confirmReset and "This resets Level, XP, & Stats to 1 (keeps your quests & custom stats)." or "RESET PROGRESS",
                fontSize = 10,
                fontWeight = "bold",
                color = confirmReset and t.danger or t.muted,
            }),
            resetControls,
        }),
    })
end

local function statDropSlot(slotIdx)
    return ui.dropZone({
        key = "st_slot_" .. tostring(slotIdx),
        accepts = { "stat-def" },
        value = tostring(slotIdx),
        height = 6,
        radius = 4,
        expandOnDrag = true,
        hitSlop = 16,
        onDrop = function(payload, value)
            if not payload or payload == "" then return end
            Storage.mutate(function(s)
                Rpg.reorderStat(s, payload, tonumber(value))
                return {}
            end)
            render()
        end,
    }, {})
end

local function buildStatsTab(state, t)
    local defs = Rpg.getStatDefs(state)

    local listNodes = { statDropSlot(1) }
    for idx, sd in ipairs(defs) do
        local key = sd.key
        local val = state.stats[key] or 1
        local isEditing = (editingKey == key)

        local actionBtns = {
            Theme.button(t, {
                key = "st_ed_" .. key,
                glyph = "pencil",
                glyphSize = 14,
                variant = isEditing and "primary" or "default",
                width = 28,
                height = 28,
                compact = true,
                tooltip = "Edit " .. sd.name,
                onClick = function()
                    pendingDeleteStat = nil
                    editingKey = key
                    codeDraft = key
                    nameDraft = sd.name
                    statusMsg = ""
                    formSeq = formSeq + 1
                    render()
                end,
            }),
        }
        if #defs > 1 then
            local armed = (pendingDeleteStat == key)
            table.insert(actionBtns, Theme.button(t, {
                key = "st_del_" .. key,
                text = armed and "?" or "X",
                fontSize = 11,
                variant = "danger",
                customFill = armed and t.danger or nil,
                customBorder = armed and t.danger or nil,
                customText = armed and "#FFFFFF" or nil,
                width = 28,
                height = 28,
                compact = true,
                tooltip = armed and ("Click again to remove " .. sd.name) or ("Remove " .. sd.name),
                onClick = function()
                    if pendingDeleteStat ~= key then
                        pendingDeleteStat = key
                        render()
                        return
                    end
                    pendingDeleteStat = nil
                    local ok, msg
                    Storage.mutate(function(s)
                        ok, msg = Rpg.removeStat(s, key)
                        return {}
                    end)
                    if editingKey == key then clearEditor() end
                    statusMsg = msg or ""
                    statusIsErr = not ok
                    render()
                end,
            }))
        end

        table.insert(listNodes, ui.row({
            key = "st_row_" .. key,
            fill = isEditing and t.cardFillStrong or t.cardFill,
            border = isEditing and t.accent or t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            paddingH = 10,
            paddingV = 7,
            gap = 8,
            align = "center",
            justify = "space_between",
        }, {
            ui.dragSource({
                key = "st_drag_" .. key,
                dragType = "stat-def",
                payload = key,
                previewAncestor = 1,
                liftFromLayout = true,
                flexGrow = 1,
            }, {
                ui.row({ key = "st_info_" .. key, gap = 8, align = "center", flexGrow = 1 }, {
                    ui.label({ text = key, fontSize = 13, fontWeight = "bold", color = t.accent }),
                    ui.label({ text = sd.name, fontSize = 13, color = t.textBright }),
                    ui.label({ text = "Lv." .. tostring(val), fontSize = 11, color = t.muted }),
                }),
            }),
            ui.row({ key = "st_act_" .. key, width = 62, gap = 6, align = "center", justify = "end" }, actionBtns),
        }))
        table.insert(listNodes, statDropSlot(idx + 1))
    end

    local formButtons = {
        Theme.button(t, {
            text = editingKey and "Save Stat" or "Add Stat",
            variant = "primary",
            flexGrow = 1,
            onClick = submitStatForm,
        }),
    }
    if editingKey then
        table.insert(formButtons, Theme.button(t, {
            text = "Cancel",
            onClick = function()
                clearEditor()
                statusMsg = ""
                render()
            end,
        }))
    end

    local formChildren = {
        ui.label({
            text = editingKey and ("EDIT STAT [" .. editingKey .. "]") or "+ ADD CUSTOM STAT",
            fontSize = 12,
            fontWeight = "bold",
            color = t.accent,
        }),
        ui.row({ gap = 8, align = "center" }, {
            Theme.input(t, {
                key = "stat_code_" .. tostring(formSeq),
                value = codeDraft,
                placeholder = "Code (auto)",
                width = 110,
                onChange = function(v) codeDraft = v end,
                onSubmit = function(v)
                    codeDraft = v
                    submitStatForm()
                end,
            }),
            Theme.input(t, {
                key = "stat_name_" .. tostring(formSeq),
                value = nameDraft,
                placeholder = "Name (e.g., Articulate, Finance)...",
                flexGrow = 1,
                onChange = function(v) nameDraft = v end,
                onSubmit = function(v)
                    nameDraft = v
                    submitStatForm()
                end,
            }),
        }),
        ui.label({
            text = "Tip: Leave Code empty to auto-generate 3 letters from Name.",
            fontSize = 10,
            color = t.muted,
        }),
        ui.row({ gap = 8 }, formButtons),
    }

    if statusMsg ~= "" then
        table.insert(formChildren, ui.label({
            text = statusMsg,
            fontSize = 11,
            fontWeight = "bold",
            color = statusIsErr and t.danger or t.success,
        }))
    end

    local nodes = {
        ui.row({ justify = "space_between", align = "center" }, {
            ui.label({ text = "CUSTOM STATS (" .. tostring(#defs) .. ")", fontSize = 12, fontWeight = "bold", color = t.accent }),
            Theme.button(t, {
                text = "Reset Defaults",
                compact = true,
                onClick = function()
                    local ok, msg
                    Storage.mutate(function(s)
                        ok, msg = Rpg.resetDefaultStats(s)
                        return {}
                    end)
                    clearEditor()
                    statusMsg = msg or ""
                    statusIsErr = not ok
                    render()
                end,
            }),
        }),
    }

    table.insert(nodes, ui.column({ gap = 0 }, listNodes))

    table.insert(nodes, ui.column({
        fill = t.cardFillStrong,
        border = t.cardBorder,
        borderWidth = 1,
        radius = t.cardRadius,
        padding = 12,
        gap = 8,
    }, formChildren))

    return ui.column({ gap = 8 }, nodes)
end

render = function()
    local state = Storage.load()
    local t = Theme.get(state)

    local tabRow = ui.row({ gap = 6 }, {
        Theme.button(t, {
            text = "GENERAL",
            variant = (activeTab == "general") and "primary" or "default",
            flexGrow = 1,
            onClick = function()
                activeTab = "general"
                confirmReset = false
                pendingDeleteStat = nil
                render()
            end,
        }),
        Theme.button(t, {
            text = "STATS",
            variant = (activeTab == "stats") and "primary" or "default",
            flexGrow = 1,
            onClick = function()
                activeTab = "stats"
                confirmReset = false
                pendingDeleteStat = nil
                render()
            end,
        }),
    })

    local body = (activeTab == "stats") and buildStatsTab(state, t) or buildGeneralTab(state, t)

    local framed = Theme.wrapFrame(t, {
        isPanel = true,
        height = 556,
        paddingH = 14,
        paddingV = 10,
        gap = 8,
    }, {
        ui.row({ justify = "space_between", align = "center" }, {
            ui.label({ text = "[ SETTINGS ]", fontSize = 14, fontWeight = "bold", color = t.textBright }),
            ui.label({ text = "Status Window", fontSize = 11, color = t.muted }),
        }),
        tabRow,
        ui.scroll({ height = 430, flexGrow = 1 }, { body }),
    })

    panel.render(framed)
end

noctalia.state.watch("rev", function()
    render()
end)

noctalia.state.watch("avatarStatus", function()
    render()
end)

noctalia.state.watch("backupStatus", function()
    render()
end)

function onOpen()
    local st = Storage.load()
    if not st.settingsTipSeen then
        Storage.mutate(function(s)
            s.settingsTipSeen = true
            return {}
        end)
    end
    playerNameDraft = st.playerName or "Player"
    playerNameMsg = ""
    playerNameIsErr = false
    playerNameSeq = playerNameSeq + 1
    local av = noctalia.state.get("avatarStatus")
    if type(av) == "table" and not av.busy then
        noctalia.state.set("avatarStatus", { busy = false, msg = "" })
    end
    local bk = noctalia.state.get("backupStatus")
    if type(bk) == "table" and not bk.busy then
        noctalia.state.set("backupStatus", { busy = false, msg = "" })
    end
    statusMsg = ""
    confirmReset = false
    pendingDeleteStat = nil
    render()
end

function onClose()
    clearEditor()
    confirmReset = false
    pendingDeleteStat = nil
end
