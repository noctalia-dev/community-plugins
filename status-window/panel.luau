--!nonstrict
-- Main Status Window Panel ([[panel]] id = "panel").
-- Tabs: STATUS | QUESTS (Daily + One-Off) | HABITS | ACTIVITY (Consistency Heatmap)

local Rpg = require("./lib/rpg.luau")
local Storage = require("./lib/storage.luau")
local Theme = require("./lib/theme.luau")

local activeTab = "status"

-- Quest form state (supports adding & editing both Daily and One-Off quests)
local formSeq = 1
local questFormOpen = false
local showOffDayQuests = false
local questKind = "daily" -- "daily" | "oneoff"
local editingQuestId = nil
local editingQuestKind = nil
local questTitle = ""
local questStats = { "DIS" }
local questRank = "C"
local questDays = { 1, 2, 3, 4, 5, 6, 7 }

-- Habit form state (supports adding & editing habits)
local habitFormOpen = false
local editingHabitId = nil
local habitTitle = ""
local habitStats = { "BDY" }
local habitRank = "E"

-- Activity tab interactive day inspector state
local selectedActivityDay = nil

-- 2-tap delete safety state (first click arms "?", second click deletes)
local pendingDeleteKey = nil

-- One-shot scroll reveal target when expanding/editing a form
local activeRevealKey = nil

-- Async radar chart PNG cache state
local radarSeq = 0
local radarImagePath = nil
local radarError = nil
local lastRadarSig = nil
local pendingRadarSig = nil

local render -- forward declaration

local function clearQuestForm()
    questFormOpen = false
    editingQuestId = nil
    editingQuestKind = nil
    questTitle = ""
    questDays = { 1, 2, 3, 4, 5, 6, 7 }
    activeRevealKey = nil
    formSeq = formSeq + 1
end

local function clearHabitForm()
    habitFormOpen = false
    editingHabitId = nil
    habitTitle = ""
    activeRevealKey = nil
    formSeq = formSeq + 1
end

local function ensureRadarImage(state, t)
    local defs = Rpg.getStatDefs(state)
    if state.statsView ~= "radar" or #defs < 3 then
        return
    end

    local mode = t.id or "manhwa_cyan"
    local accentHex = t.isManhwa and (t.radarAccent or "#00E0FF") or (noctalia.getColor("primary") or "#89B4FA")
    local webHex = t.isManhwa and (t.radarWeb or accentHex) or (noctalia.getColor("on_surface") or "#EBFBFF")
    local textHex = t.isManhwa and (t.radarText or "#FFFFFF") or (noctalia.getColor("on_surface") or "#EBFBFF")
    local mutedHex = t.isManhwa and (t.radarMuted or "#96DAF8") or (noctalia.getColor("on_surface_variant") or "#A0B0C8")

    local baseStats = (state.weekBaseline and state.weekBaseline.stats) or {}
    local baseProgs = (state.weekBaseline and state.weekBaseline.statProgress) or {}

    local items = {}
    local sigParts = { mode, accentHex, webHex, textHex }
    for _, sd in ipairs(defs) do
        local v = state.stats[sd.key] or 1
        local p = state.statProgress[sd.key] or 0
        local bv = baseStats[sd.key] or v
        local bp = baseProgs[sd.key] or p
        table.insert(items, {
            key = sd.key,
            name = sd.name,
            value = v,
            progress = p,
            baseValue = bv,
            baseProgress = bp,
        })
        table.insert(sigParts, sd.key .. ":" .. sd.name .. ":" .. tostring(v) .. ":" .. tostring(p) .. ":" .. tostring(bv) .. ":" .. tostring(bp))
    end
    local sig = table.concat(sigParts, "|")
    if sig == lastRadarSig or sig == pendingRadarSig then
        return
    end

    local pluginDir = noctalia.pluginDir()
    if not pluginDir then return end
    local scriptPath = pluginDir .. "/scripts/render_radar.py"
    radarSeq = radarSeq + 1
    local outPath = noctalia.pluginDataDir() .. "/radar_" .. tostring(noctalia.nowMs()) .. "_" .. tostring(radarSeq) .. ".png"
    local dataJson = noctalia.json.encode(items)
    pendingRadarSig = sig

    noctalia.runAsync({
        "python3", scriptPath,
        "--data", dataJson,
        "--out", outPath,
        "--mode", mode,
        "--accent", accentHex,
        "--web", webHex,
        "--text", textHex,
        "--muted", mutedHex,
        "--width", "410",
        "--height", "278",
    }, function(res)
        if pendingRadarSig == sig then
            pendingRadarSig = nil
        end
        if res and res.exitCode == 0 then
            radarImagePath = outPath
            radarError = nil
            lastRadarSig = sig
            render()
        else
            radarError = "Radar View requires Python Pillow (python3-pillow).\nInstall it or switch to Bars View in Settings."
            lastRadarSig = sig
            render()
        end
    end)
end

local function hasSelectedStat(list, key)
    for _, k in ipairs(list or {}) do
        if k == key then return true end
    end
    return false
end

local function toggleSelectedStat(list, key)
    local out = {}
    local found = false
    for _, k in ipairs(list or {}) do
        if k == key then
            found = true
        else
            table.insert(out, k)
        end
    end
    if found then
        -- Always keep at least 1 stat selected
        if #out == 0 then return list end
        return out
    else
        table.insert(out, key)
        return out
    end
end

local function sanitizeSelectedStats(state, list)
    local out = {}
    local seen = {}
    for _, k in ipairs(list or {}) do
        if Rpg.hasStat(state, k) and not seen[k] then
            seen[k] = true
            table.insert(out, k)
        end
    end
    if #out == 0 then
        table.insert(out, Rpg.firstStatKey(state))
    end
    return out
end

local function formatStatList(statsList)
    if type(statsList) ~= "table" or #statsList == 0 then return "" end
    if #statsList == 1 then
        return "[" .. tostring(statsList[1]) .. "]"
    end
    local subs = {}
    for i = 2, #statsList do
        table.insert(subs, "+" .. tostring(statsList[i]))
    end
    return "[★" .. tostring(statsList[1]) .. "] " .. table.concat(subs, " ")
end

local function formatStatTags(state, item)
    return formatStatList(Rpg.itemStats(state, item))
end

local function statPickerRow(state, selectedList, onToggle, t)
    local defs = Rpg.getStatDefs(state)
    local mainKey = selectedList and selectedList[1] or nil
    local rows = {}
    local current = {}
    for _, sd in ipairs(defs) do
        local key = sd.key
        local isMain = (mainKey == key)
        local isSub = (not isMain) and hasSelectedStat(selectedList, key)
        local btnText = isMain and ("★ " .. key) or (isSub and ("+ " .. key) or key)
        local tip = sd.name .. (isMain and " (Main 100% XP — click to remove)" or (isSub and " (Sub +30% XP — click to remove)" or " (click to add as Sub +30%)"))
        table.insert(current, Theme.button(t, {
            text = btnText,
            fontSize = 11,
            tooltip = tip,
            variant = isMain and "primary" or "default",
            customFill = isSub and t.accentSoft or nil,
            customBorder = isSub and t.accent or nil,
            customText = isSub and t.accentBright or nil,
            compact = true,
            flexGrow = 1,
            onClick = function()
                onToggle(key)
                render()
            end,
        }))
        if #current >= 5 then
            table.insert(rows, ui.row({ gap = 6, align = "center" }, current))
            current = {}
        end
    end
    if #current > 0 then
        table.insert(rows, ui.row({ gap = 6, align = "center" }, current))
    end

    local summaryText = formatStatList(selectedList)

    local wrapperChildren = {
        ui.row({ justify = "space_between", align = "center" }, {
            ui.label({ text = "STATS (★ MAIN 100%, +SUB 30%)", fontSize = 10, fontWeight = "bold", color = t.muted }),
            ui.label({ text = summaryText, fontSize = 11, fontWeight = "bold", color = t.accent }),
        }),
    }
    for _, r in ipairs(rows) do
        table.insert(wrapperChildren, r)
    end
    return ui.column({ gap = 6 }, wrapperChildren)
end

local function hasDaySelected(days, dayNum)
    for _, d in ipairs(days or {}) do
        if d == dayNum then return true end
    end
    return false
end

local function toggleDaySelected(days, dayNum)
    local out = {}
    local found = false
    for _, d in ipairs(days or {}) do
        if d == dayNum then
            found = true
        else
            table.insert(out, d)
        end
    end
    if found then
        if #out == 0 then return days end
        return Rpg.normalizeDays(out)
    else
        table.insert(out, dayNum)
        return Rpg.normalizeDays(out)
    end
end

local function daysPicker(selectedDays, onToggle, t)
    local dayBtns = {}
    for d = 1, 7 do
        local isSel = hasDaySelected(selectedDays, d)
        table.insert(dayBtns, Theme.button(t, {
            text = Rpg.WEEKDAY_LETTER[d],
            fontSize = 11,
            tooltip = Rpg.WEEKDAY_SHORT[d],
            variant = isSel and "primary" or "default",
            compact = true,
            flexGrow = 1,
            onClick = function()
                onToggle(d)
                render()
            end,
        }))
    end
    return ui.column({ gap = 6 }, {
        ui.row({ justify = "space_between", align = "center" }, {
            ui.label({ text = "ACTIVE DAYS", fontSize = 10, fontWeight = "bold", color = t.muted }),
            ui.label({
                text = Rpg.formatDaysLabel(selectedDays, true),
                fontSize = 11,
                fontWeight = "bold",
                color = t.accent,
            }),
        }),
        ui.row({ gap = 4 }, dayBtns),
    })
end

local function difficultyPicker(selected, onPick, t)
    local row1, row2 = {}, {}
    for i, r in ipairs(Rpg.DIFFICULTY_RANKS) do
        local isSel = (selected == r)
        local rs = Theme.rankStyle(r)
        local btn = Theme.button(t, {
            text = r,
            variant = isSel and "primary" or "default",
            compact = true,
            flexGrow = 1,
            customFill = isSel and rs.activeFill or rs.fill,
            customBorder = isSel and rs.activeBorder or rs.border,
            customText = isSel and "#FFFFFF" or rs.text,
            onClick = function()
                onPick(r)
                render()
            end,
        })
        if i <= 4 then
            table.insert(row1, btn)
        else
            table.insert(row2, btn)
        end
    end
    return ui.column({ gap = 6 }, {
        ui.row({ justify = "space_between", align = "center" }, {
            ui.label({ text = "DIFFICULTY", fontSize = 10, fontWeight = "bold", color = t.muted }),
            Theme.rankPill(t, selected, tostring(selected) .. "-RANK", true),
        }),
        ui.row({ gap = 6 }, row1),
        ui.row({ gap = 6 }, row2),
    })
end

local function buildStatusTab(state, t)
    local needed = Rpg.xpNeeded(state.level)
    local xpPct = math.min(1, (state.xp or 0) / math.max(1, needed))
    local rank = Rpg.rankForLevel(state.level)
    local done, total = Rpg.dailyProgress(state)
    local defs = Rpg.getStatDefs(state)
    local useRadar = (state.statsView == "radar") and (#defs >= 3)

    local statRows = {}
    if not useRadar then
        for _, sd in ipairs(defs) do
            local key = sd.key
            local val = state.stats[key] or 1
            local statXp = state.statProgress[key] or 0
            local prog = statXp / 30

            table.insert(statRows, ui.column({
                fill = t.cardFill,
                border = t.cardBorder,
                borderWidth = 1,
                radius = t.cardRadius,
                paddingH = 12,
                paddingV = 6,
                gap = 4,
            }, {
                ui.row({ justify = "space_between", align = "center" }, {
                    ui.row({ gap = 8, align = "center" }, {
                        ui.label({ text = key, fontSize = 14, fontWeight = "bold", color = t.accent }),
                        ui.label({ text = sd.name, fontSize = 12, color = t.muted }),
                    }),
                    ui.row({ gap = 8, align = "center" }, {
                        ui.label({
                            text = tostring(statXp) .. "/30",
                            fontSize = 11,
                            color = t.muted,
                        }),
                        ui.label({
                            text = tostring(val),
                            fontSize = 18,
                            fontWeight = "bold",
                            color = t.textBright,
                        }),
                    }),
                }),
                ui.progress({
                    progress = math.min(1, prog),
                    fill = t.xpFill,
                    track = t.track,
                    height = 4,
                    radius = 2,
                }),
            }))
        end
    else
        local radarContent
        if radarImagePath then
            radarContent = ui.image({
                path = radarImagePath,
                width = 410,
                height = 278,
                fit = "contain",
            })
        elseif radarError then
            radarContent = ui.label({
                text = radarError,
                fontSize = 11,
                color = t.muted,
                textAlign = "center",
            })
        else
            radarContent = ui.label({
                text = "Generating stat web...",
                fontSize = 12,
                color = t.muted,
            })
        end

        table.insert(statRows, ui.column({
            fill = t.cardFill,
            border = t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            paddingH = 8,
            paddingV = 6,
            align = "center",
            justify = "center",
            minHeight = 286,
        }, { radarContent }))

        local pillRows = {}
        local rowBuf = {}
        for _, sd in ipairs(defs) do
            local statXp = state.statProgress[sd.key] or 0
            table.insert(rowBuf, ui.row({
                fill = t.cardFill,
                border = t.cardBorder,
                borderWidth = 1,
                radius = t.cardRadius,
                paddingH = 7,
                paddingV = 4,
                gap = 4,
                align = "center",
                justify = "center",
                flexGrow = 1,
            }, {
                ui.label({ text = sd.key, fontSize = 10, fontWeight = "bold", color = t.accent }),
                ui.label({ text = tostring(statXp) .. "/30", fontSize = 10, color = t.muted }),
            }))
            if #rowBuf >= 5 then
                table.insert(pillRows, ui.row({ gap = 5 }, rowBuf))
                rowBuf = {}
            end
        end
        if #rowBuf > 0 then
            table.insert(pillRows, ui.row({ gap = 5 }, rowBuf))
        end
        for _, pr in ipairs(pillRows) do
            table.insert(statRows, pr)
        end
    end

    local todayXp = state.todayXp or 0
    local xpFooterLeft = "XP " .. tostring(state.xp or 0) .. " / " .. tostring(needed)
    if todayXp > 0 then
        xpFooterLeft = xpFooterLeft .. "  •  Today +" .. tostring(todayXp)
    end

    local statusRightText, statusRightColor
    if state.fatigued then
        statusRightText = "[STATUS: FATIGUED]"
        statusRightColor = t.danger
    elseif total > 0 and done == total then
        statusRightText = "Quest Cleared!"
        statusRightColor = t.gold
    elseif total == 0 and #(state.dailyQuests or {}) > 0 then
        statusRightText = "Rest Day"
        statusRightColor = t.muted
    else
        statusRightText = "Daily Quest: " .. tostring(done) .. "/" .. tostring(total)
        statusRightColor = t.success
    end

    local statusChildren = {}

    if not state.settingsTipSeen then
        table.insert(statusChildren, ui.row({
            key = "settings_first_tip",
            fill = t.cardFillStrong,
            border = t.accent,
            borderWidth = 1,
            radius = t.cardRadius,
            paddingH = 10,
            paddingV = 7,
            gap = 8,
            align = "center",
            justify = "space_between",
        }, {
            ui.column({ flexGrow = 1, gap = 1 }, {
                ui.label({ text = "[ TIP ]", fontSize = 10, fontWeight = "bold", color = t.accent }),
                ui.label({
                    text = "Right-click Status Window on bar for Settings",
                    fontSize = 11,
                    color = t.textBright,
                }),
            }),
            ui.row({ gap = 5, align = "center" }, {
                Theme.button(t, {
                    key = "tip_open_settings",
                    text = "Open",
                    fontSize = 11,
                    variant = "primary",
                    compact = true,
                    onClick = function()
                        Storage.mutate(function(s)
                            s.settingsTipSeen = true
                            return {}
                        end)
                        noctalia.togglePanel("ebadshelby/status-window:settings")
                        render()
                    end,
                }),
                Theme.button(t, {
                    key = "tip_dismiss",
                    text = "X",
                    fontSize = 10,
                    width = 24,
                    height = 24,
                    compact = true,
                    tooltip = "Dismiss tip",
                    onClick = function()
                        Storage.mutate(function(s)
                            s.settingsTipSeen = true
                            return {}
                        end)
                        render()
                    end,
                }),
            }),
        }))
    end

    table.insert(statusChildren, ui.column({
            fill = t.cardFillStrong,
            border = t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            padding = 12,
            gap = 8,
        }, {
            ui.row({ justify = "space_between", align = "center", gap = 10 }, {
                ui.row({ gap = 10, align = "center", flexGrow = 1 }, {
                    Theme.avatar(t, {
                        key = "status_avatar",
                        avatarPath = state.avatarPath,
                        shape = state.avatarShape,
                        playerName = state.playerName,
                        rank = rank,
                        size = 48,
                        tooltip = "Click to customize profile & picture",
                        onClick = function()
                            noctalia.togglePanel("ebadshelby/status-window:settings")
                        end,
                    }),
                    ui.column({ gap = 4, align = "start", flexGrow = 1 }, {
                        ui.label({
                            text = state.playerName or "Player",
                            fontSize = 18,
                            fontWeight = "bold",
                            color = t.textBright,
                        }),
                        Theme.rankPill(t, rank, rank .. "-RANK", false),
                    }),
                }),
                ui.label({
                    text = "LV. " .. tostring(state.level),
                    fontSize = 20,
                    fontWeight = "bold",
                    color = t.accent,
                }),
            }),
            ui.progress({
                progress = xpPct,
                fill = t.xpFill,
                track = t.track,
                height = 8,
                radius = 3,
            }),
            ui.row({ justify = "space_between", align = "center" }, {
                ui.label({
                    text = xpFooterLeft,
                    fontSize = 11,
                    color = t.muted,
                }),
                ui.label({
                    text = statusRightText,
                    fontSize = 11,
                    fontWeight = "bold",
                    color = statusRightColor,
                }),
            }),
        }))

    table.insert(statusChildren, ui.label({ text = "ATTRIBUTES", fontSize = 12, fontWeight = "bold", color = t.accent }))

    for _, row in ipairs(statRows) do
        table.insert(statusChildren, row)
    end

    return ui.column({ gap = 8 }, statusChildren)
end

local function submitQuestForm()
    if questTitle == "" then return end
    if editingQuestId then
        Storage.mutate(function(s)
            if editingQuestKind == "oneoff" then
                Rpg.updateOneOffQuest(s, editingQuestId, questTitle, questStats, questRank)
            else
                Rpg.updateDailyQuest(s, editingQuestId, questTitle, questStats, questRank, questDays)
            end
            return {}
        end)
    else
        Storage.mutate(function(s)
            if questKind == "oneoff" then
                Rpg.addOneOffQuest(s, questTitle, questStats, questRank)
            else
                Rpg.addDailyQuest(s, questTitle, questStats, questRank, questDays)
            end
            return {}
        end)
    end
    clearQuestForm()
    render()
end

local function dropSlot(keyPrefix, slotIdx, dragType, onReorder)
    return ui.dropZone({
        key = keyPrefix .. "_slot_" .. tostring(slotIdx),
        accepts = { dragType },
        value = tostring(slotIdx),
        height = 6,
        radius = 4,
        expandOnDrag = true,
        hitSlop = 16,
        onDrop = function(payload, value)
            if not payload or payload == "" then return end
            Storage.mutate(function(s)
                onReorder(s, payload, tonumber(value))
                return {}
            end)
            render()
        end,
    }, {})
end

local function buildQuestsTab(state, t)
    local done, total = Rpg.dailyProgress(state)
    local pct = total > 0 and (done / total) or 0

    local nodes = {
        ui.column({
            fill = t.cardFillStrong,
            border = t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            padding = 10,
            gap = 6,
        }, {
            ui.row({ justify = "space_between", align = "center" }, {
                ui.label({ text = "[ DAILY QUESTS ]", fontSize = 13, fontWeight = "bold", color = t.accent }),
                ui.label({
                    text = tostring(done) .. " / " .. tostring(total) .. (state.dailyBonusClaimed and "  CLEARED!" or ""),
                    fontSize = 11,
                    fontWeight = "bold",
                    color = state.dailyBonusClaimed and t.success or t.muted,
                }),
            }),
            ui.progress({
                progress = pct,
                fill = state.dailyBonusClaimed and t.success or t.xpFill,
                track = t.track,
                height = 6,
                radius = 3,
            }),
        }),
    }

    local todayWd = Rpg.todayWeekday()
    local activeDailies = {}
    local offDayDailies = {}
    for origIdx, q in ipairs(state.dailyQuests or {}) do
        if Rpg.isQuestActiveOnDay(q, todayWd) then
            table.insert(activeDailies, { q = q, origIdx = origIdx })
        else
            table.insert(offDayDailies, { q = q, origIdx = origIdx })
        end
    end

    if #(state.dailyQuests or {}) == 0 then
        table.insert(nodes, ui.label({ text = "No Daily Quests yet. Add one below!", fontSize = 12, color = t.muted }))
    elseif #activeDailies == 0 then
        table.insert(nodes, ui.label({
            text = "Rest day — no daily quests scheduled for " .. Rpg.WEEKDAY_SHORT[todayWd] .. ".",
            fontSize = 12,
            color = t.muted,
        }))
    else
        local dailyListNodes = {}
        for i, item in ipairs(activeDailies) do
            local q = item.q
            local origIdx = item.origIdx
            local isEditing = (editingQuestId == q.id and editingQuestKind == "daily")
            local schedLabel = Rpg.formatDaysLabel(q.days, false)
            local metaRowChildren = {
                Theme.rankPill(t, q.rank or "D", tostring(q.rank or "D") .. "-RANK", true),
                ui.label({
                    text = formatStatTags(state, q),
                    fontSize = 11,
                    color = t.accent,
                }),
            }
            if schedLabel ~= "" then
                table.insert(metaRowChildren, ui.label({
                    text = "•  " .. schedLabel,
                    fontSize = 10,
                    color = t.muted,
                }))
            end

            table.insert(dailyListNodes, dropSlot("dq", origIdx, "daily-quest", Rpg.reorderDailyQuest))
            table.insert(dailyListNodes, ui.row({
                key = "dq_row_" .. q.id,
                fill = isEditing and t.cardFillStrong or t.cardFill,
                border = isEditing and t.accent or t.cardBorder,
                borderWidth = 1,
                radius = t.cardRadius,
                paddingH = 8,
                paddingV = 7,
                gap = 6,
                align = "center",
                justify = "space_between",
            }, {
                Theme.button(t, {
                    key = "dq_chk_" .. q.id,
                    text = q.done and "✓" or " ",
                    variant = q.done and "primary" or "default",
                    width = 30,
                    height = 28,
                    compact = true,
                    onClick = function()
                        pendingDeleteKey = nil
                        Storage.mutate(function(s)
                            return Rpg.toggleDailyQuest(s, q.id)
                        end)
                        render()
                    end,
                }),
                ui.dragSource({
                    key = "dq_drag_" .. q.id,
                    dragType = "daily-quest",
                    payload = q.id,
                    previewAncestor = 1,
                    liftFromLayout = true,
                    flexGrow = 1,
                }, {
                    ui.column({ key = "dq_info_" .. q.id, flexGrow = 1, gap = 2 }, {
                        ui.label({
                            text = q.title,
                            fontSize = 13,
                            fontWeight = q.done and "normal" or "bold",
                            color = q.done and t.muted or t.textBright,
                        }),
                        ui.row({ gap = 6, align = "center" }, metaRowChildren),
                    }),
                }),
                ui.row({ key = "dq_act_" .. q.id, width = 60, gap = 4, align = "center", justify = "end" }, {
                    Theme.button(t, {
                        key = "dq_ed_" .. q.id,
                        glyph = "pencil",
                        glyphSize = 14,
                        variant = isEditing and "primary" or "default",
                        width = 28,
                        height = 28,
                        compact = true,
                        tooltip = "Edit Quest",
                        onClick = function()
                            pendingDeleteKey = nil
                            if isEditing then
                                clearQuestForm()
                                render()
                                return
                            end
                            questFormOpen = true
                            editingQuestId = q.id
                            editingQuestKind = "daily"
                            questKind = "daily"
                            questTitle = q.title
                            questStats = Rpg.itemStats(state, q)
                            questRank = q.rank or "C"
                            questDays = Rpg.normalizeDays(q.days)
                            formSeq = formSeq + 1
                            activeRevealKey = "quest_form_" .. tostring(formSeq)
                            render()
                        end,
                    }),
                    Theme.button(t, {
                        key = "dq_del_" .. q.id,
                        text = (pendingDeleteKey == ("dq:" .. q.id)) and "?" or "X",
                        fontSize = 11,
                        variant = "danger",
                        customFill = (pendingDeleteKey == ("dq:" .. q.id)) and t.danger or nil,
                        customBorder = (pendingDeleteKey == ("dq:" .. q.id)) and t.danger or nil,
                        customText = (pendingDeleteKey == ("dq:" .. q.id)) and "#FFFFFF" or nil,
                        width = 28,
                        height = 28,
                        compact = true,
                        tooltip = (pendingDeleteKey == ("dq:" .. q.id)) and "Click again to confirm delete" or "Remove Daily Quest",
                        onClick = function()
                            local dk = "dq:" .. q.id
                            if pendingDeleteKey ~= dk then
                                pendingDeleteKey = dk
                                render()
                                return
                            end
                            pendingDeleteKey = nil
                            Storage.mutate(function(s)
                                Rpg.removeDailyQuest(s, q.id)
                                return {}
                            end)
                            if editingQuestId == q.id then clearQuestForm() end
                            render()
                        end,
                    }),
                }),
            }))
            if i == #activeDailies then
                table.insert(dailyListNodes, dropSlot("dq", origIdx + 1, "daily-quest", Rpg.reorderDailyQuest))
            end
        end
        table.insert(nodes, ui.column({ gap = 0 }, dailyListNodes))
    end

    -- Optional collapsible off-day Daily Quests drawer (only visible when at least 1 quest is scheduled for other days)
    if #offDayDailies > 0 then
        table.insert(nodes, ui.row({
            key = "dq_offday_toggle",
            fill = t.cardFill,
            border = t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            paddingH = 10,
            paddingV = 6,
            align = "center",
            justify = "space_between",
            onClick = function()
                showOffDayQuests = not showOffDayQuests
                render()
            end,
        }, {
            ui.label({
                text = "Other Days (" .. tostring(#offDayDailies) .. ")",
                fontSize = 11,
                fontWeight = "bold",
                color = t.muted,
            }),
            ui.label({
                text = showOffDayQuests and "Hide ▴" or "Show ▾",
                fontSize = 10,
                color = t.muted,
            }),
        }))

        if showOffDayQuests then
            local offNodes = {}
            for _, item in ipairs(offDayDailies) do
                local q = item.q
                local isEditing = (editingQuestId == q.id and editingQuestKind == "daily")
                table.insert(offNodes, ui.row({
                    key = "dq_off_" .. q.id,
                    fill = isEditing and t.cardFillStrong or t.cardFill,
                    border = isEditing and t.accent or t.cardBorder,
                    borderWidth = 1,
                    radius = t.cardRadius,
                    paddingH = 10,
                    paddingV = 6,
                    gap = 6,
                    align = "center",
                    justify = "space_between",
                    opacity = isEditing and 1.0 or 0.72,
                }, {
                    ui.column({ flexGrow = 1, gap = 2 }, {
                        ui.label({
                            text = q.title,
                            fontSize = 12,
                            color = t.muted,
                        }),
                        ui.row({ gap = 6, align = "center" }, {
                            Theme.rankPill(t, q.rank or "D", tostring(q.rank or "D") .. "-RANK", true),
                            ui.label({
                                text = formatStatTags(state, q) .. "  •  " .. Rpg.formatDaysLabel(q.days, true),
                                fontSize = 10,
                                color = t.muted,
                            }),
                        }),
                    }),
                    ui.row({ key = "dq_off_act_" .. q.id, width = 60, gap = 4, align = "center", justify = "end" }, {
                        Theme.button(t, {
                            key = "dq_off_ed_" .. q.id,
                            glyph = "pencil",
                            glyphSize = 14,
                            variant = isEditing and "primary" or "default",
                            width = 28,
                            height = 28,
                            compact = true,
                            tooltip = "Edit Quest",
                            onClick = function()
                                pendingDeleteKey = nil
                                if isEditing then
                                    clearQuestForm()
                                    render()
                                    return
                                end
                                questFormOpen = true
                                editingQuestId = q.id
                                editingQuestKind = "daily"
                                questKind = "daily"
                                questTitle = q.title
                                questStats = Rpg.itemStats(state, q)
                                questRank = q.rank or "C"
                                questDays = Rpg.normalizeDays(q.days)
                                formSeq = formSeq + 1
                                activeRevealKey = "quest_form_" .. tostring(formSeq)
                                render()
                            end,
                        }),
                        Theme.button(t, {
                            key = "dq_off_del_" .. q.id,
                            text = (pendingDeleteKey == ("dq:" .. q.id)) and "?" or "X",
                            fontSize = 11,
                            variant = "danger",
                            customFill = (pendingDeleteKey == ("dq:" .. q.id)) and t.danger or nil,
                            customBorder = (pendingDeleteKey == ("dq:" .. q.id)) and t.danger or nil,
                            customText = (pendingDeleteKey == ("dq:" .. q.id)) and "#FFFFFF" or nil,
                            width = 28,
                            height = 28,
                            compact = true,
                            tooltip = (pendingDeleteKey == ("dq:" .. q.id)) and "Click again to confirm delete" or "Remove Daily Quest",
                            onClick = function()
                                local dk = "dq:" .. q.id
                                if pendingDeleteKey ~= dk then
                                    pendingDeleteKey = dk
                                    render()
                                    return
                                end
                                pendingDeleteKey = nil
                                Storage.mutate(function(s)
                                    Rpg.removeDailyQuest(s, q.id)
                                    return {}
                                end)
                                if editingQuestId == q.id then clearQuestForm() end
                                render()
                            end,
                        }),
                    }),
                }))
            end
            table.insert(nodes, ui.column({ gap = 5 }, offNodes))
        end
    end

    -- One-Off Quests section (shown cleanly whenever you have any, or when adding one)
    local oneOffs = state.oneOffQuests or {}
    local completedOneOffs = 0
    for _, oq in ipairs(oneOffs) do
        if oq.done then completedOneOffs = completedOneOffs + 1 end
    end

    if #oneOffs > 0 then
        local headerRight = {}
        if completedOneOffs > 0 then
            table.insert(headerRight, Theme.button(t, {
                text = "Clear Done (" .. tostring(completedOneOffs) .. ")",
                compact = true,
                onClick = function()
                    Storage.mutate(function(s)
                        Rpg.clearCompletedOneOffs(s)
                        return {}
                    end)
                    render()
                end,
            }))
        end
        table.insert(nodes, ui.row({ justify = "space_between", align = "center", paddingH = 2 }, {
            ui.label({ text = "[ ONE-OFF QUESTS ]", fontSize = 12, fontWeight = "bold", color = t.accent }),
            ui.row({ gap = 4 }, headerRight),
        }))

        local oneOffListNodes = {
            dropSlot("oq", 1, "oneoff-quest", Rpg.reorderOneOffQuest),
        }
        for idx, q in ipairs(oneOffs) do
            local isEditing = (editingQuestId == q.id and editingQuestKind == "oneoff")
            table.insert(oneOffListNodes, ui.row({
                key = "oq_row_" .. q.id,
                fill = isEditing and t.cardFillStrong or t.cardFill,
                border = isEditing and t.accent or t.cardBorder,
                borderWidth = 1,
                radius = t.cardRadius,
                paddingH = 8,
                paddingV = 7,
                gap = 6,
                align = "center",
                justify = "space_between",
            }, {
                Theme.button(t, {
                    key = "oq_chk_" .. q.id,
                    text = q.done and "✓" or " ",
                    variant = q.done and "primary" or "default",
                    width = 30,
                    height = 28,
                    compact = true,
                    onClick = function()
                        pendingDeleteKey = nil
                        Storage.mutate(function(s)
                            return Rpg.toggleOneOffQuest(s, q.id)
                        end)
                        render()
                    end,
                }),
                ui.dragSource({
                    key = "oq_drag_" .. q.id,
                    dragType = "oneoff-quest",
                    payload = q.id,
                    previewAncestor = 1,
                    liftFromLayout = true,
                    flexGrow = 1,
                }, {
                    ui.column({ key = "oq_info_" .. q.id, flexGrow = 1, gap = 2 }, {
                        ui.label({
                            text = q.title,
                            fontSize = 13,
                            fontWeight = q.done and "normal" or "bold",
                            color = q.done and t.muted or t.textBright,
                        }),
                        ui.row({ gap = 6, align = "center" }, {
                            Theme.rankPill(t, q.rank or "C", tostring(q.rank or "C") .. "-RANK", true),
                            ui.label({
                                text = formatStatTags(state, q) .. "  •  One-Off",
                                fontSize = 11,
                                color = t.muted,
                            }),
                        }),
                    }),
                }),
                ui.row({ key = "oq_act_" .. q.id, width = 60, gap = 4, align = "center", justify = "end" }, {
                    Theme.button(t, {
                        key = "oq_ed_" .. q.id,
                        glyph = "pencil",
                        glyphSize = 14,
                        variant = isEditing and "primary" or "default",
                        width = 28,
                        height = 28,
                        compact = true,
                        tooltip = "Edit Quest",
                        onClick = function()
                            pendingDeleteKey = nil
                            if isEditing then
                                clearQuestForm()
                                render()
                                return
                            end
                            questFormOpen = true
                            editingQuestId = q.id
                            editingQuestKind = "oneoff"
                            questKind = "oneoff"
                            questTitle = q.title
                            questStats = Rpg.itemStats(state, q)
                            questRank = q.rank or "C"
                            formSeq = formSeq + 1
                            activeRevealKey = "quest_form_" .. tostring(formSeq)
                            render()
                        end,
                    }),
                    Theme.button(t, {
                        key = "oq_del_" .. q.id,
                        text = (pendingDeleteKey == ("oq:" .. q.id)) and "?" or "X",
                        fontSize = 11,
                        variant = "danger",
                        customFill = (pendingDeleteKey == ("oq:" .. q.id)) and t.danger or nil,
                        customBorder = (pendingDeleteKey == ("oq:" .. q.id)) and t.danger or nil,
                        customText = (pendingDeleteKey == ("oq:" .. q.id)) and "#FFFFFF" or nil,
                        width = 28,
                        height = 28,
                        compact = true,
                        tooltip = (pendingDeleteKey == ("oq:" .. q.id)) and "Click again to confirm delete" or "Remove Quest",
                        onClick = function()
                            local dk = "oq:" .. q.id
                            if pendingDeleteKey ~= dk then
                                pendingDeleteKey = dk
                                render()
                                return
                            end
                            pendingDeleteKey = nil
                            Storage.mutate(function(s)
                                Rpg.removeOneOffQuest(s, q.id)
                                return {}
                            end)
                            if editingQuestId == q.id then clearQuestForm() end
                            render()
                        end,
                    }),
                }),
            }))
            table.insert(oneOffListNodes, dropSlot("oq", idx + 1, "oneoff-quest", Rpg.reorderOneOffQuest))
        end
        table.insert(nodes, ui.column({ gap = 0 }, oneOffListNodes))
    end

    -- Add / Edit Quest Form (collapsed into a single input bar until clicked or editing)
    if questFormOpen or editingQuestId then
        local formButtons = {
            Theme.button(t, {
                text = editingQuestId and "Save Changes" or (questKind == "oneoff" and "Add One-Off Quest" or "Add Daily Quest"),
                variant = "primary",
                flexGrow = 1,
                onClick = submitQuestForm,
            }),
            Theme.button(t, {
                text = "Cancel",
                width = 76,
                onClick = function()
                    clearQuestForm()
                    render()
                end,
            }),
        }

        local formNodes = {
            ui.row({ justify = "space_between", align = "center" }, {
                ui.label({
                    text = editingQuestId and "EDIT QUEST" or "+ NEW QUEST",
                    fontSize = 12,
                    fontWeight = "bold",
                    color = t.accent,
                }),
                not editingQuestId and ui.row({ gap = 5 }, {
                    Theme.button(t, {
                        text = "Daily",
                        variant = (questKind == "daily") and "primary" or "default",
                        compact = true,
                        onClick = function()
                            questKind = "daily"
                            render()
                        end,
                    }),
                    Theme.button(t, {
                        text = "One-Off",
                        variant = (questKind == "oneoff") and "primary" or "default",
                        compact = true,
                        onClick = function()
                            questKind = "oneoff"
                            render()
                        end,
                    }),
                }) or ui.label({
                    text = (editingQuestKind == "oneoff") and "One-Off" or "Daily",
                    fontSize = 11,
                    color = t.muted,
                }),
            }),
            Theme.input(t, {
                key = "quest_title_" .. tostring(formSeq),
                value = questTitle,
                focus = true,
                placeholder = (questKind == "oneoff") and "e.g., Ship PR, Finish assignment..." or "e.g., Workout 30m, Read 20 pages...",
                onChange = function(v) questTitle = v end,
                onSubmit = function(v)
                    questTitle = v
                    submitQuestForm()
                end,
            }),
            statPickerRow(state, questStats, function(k) questStats = toggleSelectedStat(questStats, k) end, t),
            difficultyPicker(questRank, function(r) questRank = r end, t),
        }
        if (editingQuestId and editingQuestKind == "daily") or (not editingQuestId and questKind == "daily") then
            table.insert(formNodes, daysPicker(questDays, function(d) questDays = toggleDaySelected(questDays, d) end, t))
        end
        table.insert(formNodes, ui.row({ gap = 8 }, formButtons))

        table.insert(nodes, ui.column({
            key = "quest_form_" .. tostring(formSeq),
            fill = t.cardFillStrong,
            border = editingQuestId and t.accent or t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            padding = 12,
            gap = 8,
        }, formNodes))
    else
        table.insert(nodes, ui.row({
            key = "quest_add_trigger",
            fill = t.inputFill,
            border = t.inputBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            paddingH = 12,
            paddingV = 9,
            gap = 8,
            align = "center",
            onClick = function()
                questFormOpen = true
                editingQuestId = nil
                editingQuestKind = nil
                questTitle = ""
                questDays = { 1, 2, 3, 4, 5, 6, 7 }
                formSeq = formSeq + 1
                activeRevealKey = "quest_form_" .. tostring(formSeq)
                render()
            end,
        }, {
            ui.glyph({ name = "plus", size = 14, color = t.accent }),
            ui.label({
                text = "Add a new quest...",
                fontSize = 12,
                color = t.muted,
            }),
        }))
    end

    return ui.column({ gap = 8 }, nodes)
end

local function submitHabitForm()
    if habitTitle == "" then return end
    if editingHabitId then
        Storage.mutate(function(s)
            Rpg.updateHabit(s, editingHabitId, habitTitle, habitStats, habitRank)
            return {}
        end)
    else
        Storage.mutate(function(s)
            Rpg.addHabit(s, habitTitle, habitStats, habitRank)
            return {}
        end)
    end
    clearHabitForm()
    render()
end

local function buildHabitsTab(state, t)
    local nodes = {
        ui.label({
            text = "[ HABITS ]",
            fontSize = 12,
            fontWeight = "bold",
            color = t.accent,
        }),
    }

    if #state.habits == 0 then
        table.insert(nodes, ui.label({ text = "No Habits yet. Create one below!", fontSize = 12, color = t.muted }))
    else
        local habitListNodes = {
            dropSlot("hb", 1, "habit", Rpg.reorderHabit),
        }
        for idx, h in ipairs(state.habits) do
            local isEditing = (editingHabitId == h.id)
            local tc = h.todayCount or 0
            local xpVal = Rpg.xpForDifficulty(h.rank)
            local todayText = (tc > 0) and ("Today: +" .. tostring(tc)) or ("Today: " .. tostring(tc))
            local todayColor = (tc > 0) and t.success or ((tc < 0) and t.danger or t.muted)

            table.insert(habitListNodes, ui.row({
                key = "hb_row_" .. h.id,
                fill = isEditing and t.cardFillStrong or t.cardFill,
                border = isEditing and t.accent or ((tc < 0) and t.btnDangerBorder or t.cardBorder),
                borderWidth = 1,
                radius = t.cardRadius,
                paddingH = 8,
                paddingV = 7,
                gap = 6,
                align = "center",
                justify = "space_between",
            }, {
                ui.dragSource({
                    key = "hb_drag_" .. h.id,
                    dragType = "habit",
                    payload = h.id,
                    previewAncestor = 1,
                    liftFromLayout = true,
                    flexGrow = 1,
                }, {
                    ui.column({ key = "hb_info_" .. h.id, flexGrow = 1, gap = 2 }, {
                        ui.label({ text = h.title, fontSize = 13, fontWeight = "bold", color = t.textBright }),
                        ui.row({ gap = 6, align = "center" }, {
                            Theme.rankPill(t, h.rank or "E", tostring(h.rank or "E") .. "-RANK", true),
                            ui.label({
                                text = formatStatTags(state, h) .. "  •",
                                fontSize = 11,
                                color = t.muted,
                            }),
                            ui.label({
                                text = todayText,
                                fontSize = 11,
                                fontWeight = (tc ~= 0) and "bold" or "normal",
                                color = todayColor,
                            }),
                        }),
                    }),
                }),
                -- Fixed-width action cluster with 4 identical 28x28 buttons (Minus / Check / Edit / Delete)
                ui.row({ key = "hb_act_" .. h.id, width = 124, gap = 4, align = "center", justify = "end" }, {
                    Theme.button(t, {
                        key = "hb_undo_" .. h.id,
                        glyph = "minus",
                        glyphSize = 14,
                        variant = "default",
                        customText = t.danger,
                        width = 28,
                        height = 28,
                        compact = true,
                        tooltip = (tc > 0) and ("Undo 1× (-" .. tostring(xpVal) .. " XP)") or ("Failed habit (-" .. tostring(xpVal) .. " XP)"),
                        onClick = function()
                            pendingDeleteKey = nil
                            Storage.mutate(function(s)
                                Rpg.failHabit(s, h.id)
                                return {}
                            end)
                            render()
                        end,
                    }),
                    Theme.button(t, {
                        key = "hb_add_" .. h.id,
                        glyph = "check",
                        glyphSize = 14,
                        variant = "primary",
                        width = 28,
                        height = 28,
                        compact = true,
                        tooltip = (tc < 0) and ("Recover fail (+" .. tostring(xpVal) .. " XP)") or ("Completed habit (+" .. tostring(xpVal) .. " XP)"),
                        onClick = function()
                            pendingDeleteKey = nil
                            Storage.mutate(function(s)
                                return Rpg.triggerHabit(s, h.id)
                            end)
                            render()
                        end,
                    }),
                    Theme.button(t, {
                        key = "hb_ed_" .. h.id,
                        glyph = "pencil",
                        glyphSize = 14,
                        variant = isEditing and "primary" or "default",
                        width = 28,
                        height = 28,
                        compact = true,
                        tooltip = "Edit Habit",
                        onClick = function()
                            pendingDeleteKey = nil
                            if isEditing then
                                clearHabitForm()
                                render()
                                return
                            end
                            habitFormOpen = true
                            editingHabitId = h.id
                            habitTitle = h.title
                            habitStats = Rpg.itemStats(state, h)
                            habitRank = h.rank or "E"
                            formSeq = formSeq + 1
                            activeRevealKey = "habit_form_" .. tostring(formSeq)
                            render()
                        end,
                    }),
                    Theme.button(t, {
                        key = "hb_del_" .. h.id,
                        text = (pendingDeleteKey == ("hb:" .. h.id)) and "?" or "X",
                        fontSize = 11,
                        variant = "danger",
                        customFill = (pendingDeleteKey == ("hb:" .. h.id)) and t.danger or nil,
                        customBorder = (pendingDeleteKey == ("hb:" .. h.id)) and t.danger or nil,
                        customText = (pendingDeleteKey == ("hb:" .. h.id)) and "#FFFFFF" or nil,
                        width = 28,
                        height = 28,
                        compact = true,
                        tooltip = (pendingDeleteKey == ("hb:" .. h.id)) and "Click again to confirm delete" or "Remove Habit",
                        onClick = function()
                            local dk = "hb:" .. h.id
                            if pendingDeleteKey ~= dk then
                                pendingDeleteKey = dk
                                render()
                                return
                            end
                            pendingDeleteKey = nil
                            Storage.mutate(function(s)
                                Rpg.removeHabit(s, h.id)
                                return {}
                            end)
                            if editingHabitId == h.id then clearHabitForm() end
                            render()
                        end,
                    }),
                }),
            }))
            table.insert(habitListNodes, dropSlot("hb", idx + 1, "habit", Rpg.reorderHabit))
        end
        table.insert(nodes, ui.column({ gap = 0 }, habitListNodes))
    end

    -- Add / Edit Habit Form (collapsed into a single input bar until clicked or editing)
    if habitFormOpen or editingHabitId then
        local formButtons = {
            Theme.button(t, {
                text = editingHabitId and "Save Changes" or "Add Habit",
                variant = "primary",
                flexGrow = 1,
                onClick = submitHabitForm,
            }),
            Theme.button(t, {
                text = "Cancel",
                width = 76,
                onClick = function()
                    clearHabitForm()
                    render()
                end,
            }),
        }

        table.insert(nodes, ui.column({
            key = "habit_form_" .. tostring(formSeq),
            fill = t.cardFillStrong,
            border = editingHabitId and t.accent or t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            padding = 12,
            gap = 8,
        }, {
            ui.label({
                text = editingHabitId and "EDIT HABIT" or "+ NEW HABIT",
                fontSize = 12,
                fontWeight = "bold",
                color = t.accent,
            }),
            Theme.input(t, {
                key = "habit_title_" .. tostring(formSeq),
                value = habitTitle,
                focus = true,
                placeholder = "e.g., +10 Pushups, +1 Water, +25m Focus...",
                onChange = function(v) habitTitle = v end,
                onSubmit = function(v)
                    habitTitle = v
                    submitHabitForm()
                end,
            }),
            statPickerRow(state, habitStats, function(k) habitStats = toggleSelectedStat(habitStats, k) end, t),
            difficultyPicker(habitRank, function(r) habitRank = r end, t),
            ui.row({ gap = 8 }, formButtons),
        }))
    else
        table.insert(nodes, ui.row({
            key = "habit_add_trigger",
            fill = t.inputFill,
            border = t.inputBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            paddingH = 12,
            paddingV = 9,
            gap = 8,
            align = "center",
            onClick = function()
                habitFormOpen = true
                editingHabitId = nil
                habitTitle = ""
                formSeq = formSeq + 1
                activeRevealKey = "habit_form_" .. tostring(formSeq)
                render()
            end,
        }, {
            ui.glyph({ name = "plus", size = 14, color = t.accent }),
            ui.label({
                text = "Add a new habit...",
                fontSize = 12,
                color = t.muted,
            }),
        }))
    end

    return ui.column({ gap = 8 }, nodes)
end

local function buildActivityTab(state, t)
    local hm = Rpg.buildHeatmapData(state, 16)
    local ramp = Theme.heatmapColors(t)

    local function summaryCard(label, valueText, valColor)
        return ui.column({
            fill = t.cardFillStrong,
            border = t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            paddingH = 8,
            paddingV = 8,
            gap = 2,
            align = "center",
            flexGrow = 1,
        }, {
            ui.label({ text = valueText, fontSize = 16, fontWeight = "bold", color = valColor or t.textBright }),
            ui.label({ text = label, fontSize = 10, color = t.muted }),
        })
    end

    -- Unique month labels across the 16-week span (cleanly spaced, never ellipsizes!)
    local monthLabels = {}
    for _, wk in ipairs(hm.weeks) do
        if wk.monthLabel ~= "" then
            table.insert(monthLabels, ui.label({
                text = wk.monthLabel,
                fontSize = 10,
                color = t.muted,
            }))
        end
    end

    -- Day-of-week column (M, W, F labels aligned with the 7 rows)
    local dayNames = { "M", "", "W", "", "F", "", "" }
    local dayLabelNodes = {}
    for _, dn in ipairs(dayNames) do
        table.insert(dayLabelNodes, ui.column({ width = 14, height = 18, align = "end", justify = "center" }, {
            ui.label({ text = dn, fontSize = 9, color = t.muted }),
        }))
    end

    -- 16 columns x 7 rows of clickable native squares
    local gridCols = { ui.column({ gap = 4 }, dayLabelNodes) }
    for _, wk in ipairs(hm.weeks) do
        local colBoxes = {}
        for _, cell in ipairs(wk.days) do
            local isSelected = (not cell.isFuture) and (selectedActivityDay == cell.dateKey)
            local boxProps = {
                key = "hm_" .. cell.dateKey,
                width = 18,
                height = 18,
                radius = 3,
                tooltip = cell.tooltip,
            }
            if cell.isFuture then
                boxProps.fill = ramp[1]
                boxProps.border = t.cardBorder
                boxProps.borderWidth = 1
                boxProps.opacity = 0.25
                table.insert(colBoxes, ui.box(boxProps))
            else
                boxProps.fill = ramp[(cell.level or 0) + 1] or ramp[1]
                if isSelected then
                    boxProps.border = t.gold
                    boxProps.borderWidth = 2
                elseif cell.isToday then
                    boxProps.border = t.accentBright
                    boxProps.borderWidth = 1.5
                elseif cell.level == 0 then
                    boxProps.border = t.cardBorder
                    boxProps.borderWidth = 1
                end
                local dateKey = cell.dateKey
                boxProps.onClick = function()
                    if selectedActivityDay == dateKey then
                        selectedActivityDay = nil
                    else
                        selectedActivityDay = dateKey
                    end
                    render()
                end
                table.insert(colBoxes, ui.column(boxProps, {}))
            end
        end
        table.insert(gridCols, ui.column({ gap = 4 }, colBoxes))
    end

    -- Intensity Legend (Less [0][1][2][3][4] More)
    local legendBoxes = {
        ui.label({ text = "Less", fontSize = 9, color = t.muted }),
    }
    for i = 1, 5 do
        table.insert(legendBoxes, ui.box({
            width = 11,
            height = 11,
            radius = 2,
            fill = ramp[i],
            border = (i == 1) and t.cardBorder or nil,
            borderWidth = (i == 1) and 1 or 0,
        }))
    end
    table.insert(legendBoxes, ui.label({ text = "More", fontSize = 9, color = t.muted }))

    -- Top 7-Day Stat Breakdown strip (only shown when stat XP was earned in the last 7 days)
    local activityBlocks = {
        -- Top summary stats row
        ui.row({ gap = 6 }, {
            summaryCard("ACTIVE DAYS", tostring(hm.activeDays), t.accent),
            summaryCard("BEST DAY", tostring(hm.bestDayXp) .. " XP", t.gold),
            summaryCard("TOTAL XP", tostring(state.totalXp or 0), t.textBright),
        }),

        -- 16-Week Heatmap Card (stretch headers cleanly, center only the grid)
        ui.column({
            fill = t.cardFillStrong,
            border = t.cardBorder,
            borderWidth = 1,
            radius = t.cardRadius,
            paddingH = 10,
            paddingV = 10,
            gap = 6,
        }, {
            ui.row({ justify = "space_between", align = "center" }, {
                ui.label({ text = "[ CONSISTENCY ]", fontSize = 12, fontWeight = "bold", color = t.accent }),
                ui.label({ text = "Last 16 weeks", fontSize = 10, color = t.muted }),
            }),
            ui.row({ justify = "space_between", align = "center", paddingH = 18 }, monthLabels),
            ui.column({ align = "center" }, {
                ui.row({ gap = 4, align = "start" }, gridCols),
            }),
            ui.row({ justify = "space_between", align = "center" }, {
                ui.label({ text = "Click any day to inspect", fontSize = 9, color = t.muted }),
                ui.row({ gap = 4, align = "center" }, legendBoxes),
            }),
        }),
    }

    local weekLevelStats = {}
    for _, ws in ipairs(hm.weekStats or {}) do
        if (ws.levels or 0) >= 1 then
            table.insert(weekLevelStats, ws)
        end
    end

    if #weekLevelStats > 0 then
        local pillNodes = {}
        for i = 1, math.min(5, #weekLevelStats) do
            local ws = weekLevelStats[i]
            local lv = ws.levels or 0
            table.insert(pillNodes, ui.row({
                fill = t.cardFill,
                border = t.cardBorder,
                borderWidth = 1,
                radius = t.cardRadius,
                paddingH = 7,
                paddingV = 4,
                gap = 4,
                align = "center",
                justify = "center",
                flexGrow = 1,
                tooltip = ws.key .. " +" .. tostring(lv) .. (lv == 1 and " level" or " levels") .. " (+" .. tostring(ws.xp) .. " stat XP)",
            }, {
                ui.label({ text = ws.key, fontSize = 10, fontWeight = "bold", color = t.accent }),
                ui.label({ text = "+" .. tostring(lv), fontSize = 10, fontWeight = "bold", color = t.textBright }),
            }))
        end
        table.insert(activityBlocks, ui.column({ gap = 5 }, {
            ui.label({ text = "LAST 7 DAYS BY STAT", fontSize = 10, fontWeight = "bold", color = t.muted }),
            ui.row({ gap = 5 }, pillNodes),
        }))
    end

    -- Either Selected Day Inspector OR Recent Active Days list
    local selDay = selectedActivityDay and hm.daysByKey and hm.daysByKey[selectedActivityDay] or nil
    if selDay then
        local headerLeft = {
            ui.label({ text = selDay.fullLabel, fontSize = 12, fontWeight = "bold", color = t.textBright }),
        }
        if selDay.cleared then
            table.insert(headerLeft, ui.label({ text = "DAILY CLEAR", fontSize = 10, fontWeight = "bold", color = t.gold }))
        end

        local detailChildren = {
            ui.row({ justify = "space_between", align = "center" }, {
                ui.row({ gap = 8, align = "center" }, headerLeft),
                ui.row({ gap = 8, align = "center" }, {
                    ui.label({
                        text = "+" .. tostring(selDay.xp) .. " XP",
                        fontSize = 11,
                        fontWeight = "bold",
                        color = selDay.cleared and t.gold or t.accent,
                    }),
                    Theme.button(t, {
                        text = "X",
                        fontSize = 10,
                        width = 24,
                        height = 24,
                        compact = true,
                        tooltip = "Back to Recent Activity",
                        onClick = function()
                            selectedActivityDay = nil
                            render()
                        end,
                    }),
                }),
            }),
        }

        local dayLevelStats = {}
        for _, ds in ipairs(selDay.stats or {}) do
            if (ds.levels or 0) >= 1 then
                table.insert(dayLevelStats, ds)
            end
        end
        if #dayLevelStats > 0 then
            local dayStatPills = {}
            for i = 1, math.min(6, #dayLevelStats) do
                local ds = dayLevelStats[i]
                local lv = ds.levels or 0
                table.insert(dayStatPills, ui.row({
                    fill = t.cardFill,
                    border = t.cardBorder,
                    borderWidth = 1,
                    radius = t.cardRadius,
                    paddingH = 6,
                    paddingV = 3,
                    gap = 4,
                    align = "center",
                    tooltip = ds.key .. " +" .. tostring(lv) .. (lv == 1 and " level" or " levels") .. " (+" .. tostring(ds.xp) .. " stat XP)",
                }, {
                    ui.label({ text = ds.key, fontSize = 10, fontWeight = "bold", color = t.accent }),
                    ui.label({ text = "+" .. tostring(lv), fontSize = 10, fontWeight = "bold", color = t.textBright }),
                }))
            end
            table.insert(detailChildren, ui.row({ gap = 5 }, dayStatPills))
        end

        if #(selDay.items or {}) > 0 then
            for _, it in ipairs(selDay.items) do
                local isFail = (it.kind == "habit_fail")
                local cnt = it.count or 1
                local prefix
                if isFail then
                    prefix = (cnt > 1) and (tostring(cnt) .. "× − ") or "− "
                else
                    prefix = (it.kind == "habit" and cnt > 1) and (tostring(cnt) .. "× ") or "✓ "
                end

                local metaChildren = {}
                if type(it.rank) == "string" and it.rank ~= "" then
                    table.insert(metaChildren, Theme.rankPill(t, it.rank, it.rank .. "-RANK", true))
                end
                if type(it.stats) == "table" and #it.stats > 0 then
                    table.insert(metaChildren, ui.label({
                        text = formatStatList(it.stats),
                        fontSize = 10,
                        color = isFail and t.muted or t.accent,
                    }))
                end
                if isFail then
                    table.insert(metaChildren, ui.label({ text = "•  Failed", fontSize = 10, fontWeight = "bold", color = t.danger }))
                elseif it.kind == "habit" then
                    table.insert(metaChildren, ui.label({ text = "•  Habit", fontSize = 10, color = t.muted }))
                elseif it.kind == "oneoff" then
                    table.insert(metaChildren, ui.label({ text = "•  One-Off", fontSize = 10, color = t.muted }))
                end

                local leftCol = {
                    ui.label({
                        text = prefix .. tostring(it.title or ""),
                        fontSize = 12,
                        fontWeight = "bold",
                        color = isFail and t.danger or t.textBright,
                    }),
                }
                if #metaChildren > 0 then
                    table.insert(leftCol, ui.row({ gap = 5, align = "center" }, metaChildren))
                end

                table.insert(detailChildren, ui.row({
                    fill = t.cardFill,
                    border = isFail and t.btnDangerBorder or t.cardBorder,
                    borderWidth = 1,
                    radius = t.cardRadius,
                    paddingH = 8,
                    paddingV = 6,
                    align = "center",
                    justify = "space_between",
                    gap = 6,
                }, {
                    ui.column({ flexGrow = 1, gap = 3 }, leftCol),
                    ui.label({
                        text = (isFail and "-" or "+") .. tostring(it.xp or 0) .. " XP",
                        fontSize = 11,
                        fontWeight = "bold",
                        color = isFail and t.danger or t.accent,
                    }),
                }))
            end
        elseif selDay.xp > 0 or selDay.tasks > 0 then
            table.insert(detailChildren, ui.label({
                text = tostring(selDay.tasks) .. (selDay.tasks == 1 and " task completed." or " tasks completed."),
                fontSize = 11,
                color = t.muted,
            }))
        else
            table.insert(detailChildren, ui.label({
                text = "No activity logged on this day.",
                fontSize = 11,
                color = t.muted,
            }))
        end

        table.insert(activityBlocks, ui.column({
            fill = t.cardFillStrong,
            border = t.accent,
            borderWidth = 1,
            radius = t.cardRadius,
            padding = 10,
            gap = 6,
        }, detailChildren))
    else
        local recentNodes = {
            ui.label({ text = "RECENT ACTIVITY", fontSize = 11, fontWeight = "bold", color = t.accent }),
        }
        if #hm.recent == 0 then
            table.insert(recentNodes, ui.label({
                text = "Complete a quest or habit today to light up your consistency grid.",
                fontSize = 11,
                color = t.muted,
            }))
        else
            for _, rec in ipairs(hm.recent) do
                local recDateKey = rec.dateKey
                table.insert(recentNodes, ui.row({
                    fill = t.cardFill,
                    border = t.cardBorder,
                    borderWidth = 1,
                    radius = t.cardRadius,
                    paddingH = 10,
                    paddingV = 6,
                    align = "center",
                    justify = "space_between",
                    tooltip = "Click to view details",
                    onClick = function()
                        selectedActivityDay = recDateKey
                        render()
                    end,
                }, {
                    ui.label({ text = rec.label, fontSize = 12, fontWeight = "bold", color = t.textBright }),
                    ui.row({ gap = 8, align = "center" }, {
                        ui.label({
                            text = tostring(rec.tasks) .. (rec.tasks == 1 and " task" or " tasks"),
                            fontSize = 11,
                            color = t.muted,
                        }),
                        ui.label({
                            text = "+" .. tostring(rec.xp) .. " XP",
                            fontSize = 11,
                            fontWeight = "bold",
                            color = rec.cleared and t.gold or t.accent,
                        }),
                    }),
                }))
            end
        end
        table.insert(activityBlocks, ui.column({ gap = 6 }, recentNodes))
    end

    return ui.column({ gap = 8 }, activityBlocks)
end

render = function()
    local state = Storage.load()
    local t = Theme.get(state)
    questStats = sanitizeSelectedStats(state, questStats)
    habitStats = sanitizeSelectedStats(state, habitStats)

    -- Always pre-render radar in background when stats/theme change so switching to STATUS has 0ms lag
    ensureRadarImage(state, t)

    local tabDefs = {
        { id = "status",   label = "STATUS" },
        { id = "quests",   label = "QUESTS" },
        { id = "habits",   label = "HABITS" },
        { id = "activity", label = "ACTIVITY" },
    }
    local tabButtons = {}
    for _, td in ipairs(tabDefs) do
        table.insert(tabButtons, Theme.button(t, {
            text = td.label,
            fontSize = 11,
            compact = true,
            variant = (activeTab == td.id) and "primary" or "default",
            flexGrow = 1,
            onClick = function()
                activeTab = td.id
                activeRevealKey = nil
                pendingDeleteKey = nil
                if questTitle == "" and not editingQuestId then questFormOpen = false end
                if habitTitle == "" and not editingHabitId then habitFormOpen = false end
                render()
            end,
        }))
    end

    local bodyNode
    if activeTab == "quests" then
        bodyNode = buildQuestsTab(state, t)
    elseif activeTab == "habits" then
        bodyNode = buildHabitsTab(state, t)
    elseif activeTab == "activity" then
        bodyNode = buildActivityTab(state, t)
    else
        bodyNode = buildStatusTab(state, t)
    end

    local scrollProps = { height = 472, flexGrow = 1 }
    if activeRevealKey then
        scrollProps.revealKey = activeRevealKey
    end

    local framed = Theme.wrapFrame(t, {
        isPanel = true,
        height = 576,
        paddingH = 14,
        paddingV = 10,
        gap = 8,
    }, {
        ui.row({ gap = 6 }, tabButtons),
        ui.scroll(scrollProps, { bodyNode }),
    })

    panel.render(framed)
end

noctalia.state.watch("rev", function()
    render()
end)

function onOpen()
    render()
end

function onClose()
    clearQuestForm()
    clearHabitForm()
    selectedActivityDay = nil
    pendingDeleteKey = nil
end
