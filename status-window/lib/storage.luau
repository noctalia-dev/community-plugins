--!nonstrict
-- Persistent JSON storage + cross-entry state broadcast + alert banner & sound dispatch.

local Rpg = require("./rpg.luau")

local Storage = {}

local loadedSounds = {}

local function statePath()
    return noctalia.pluginDataDir() .. "/state.json"
end

function Storage.load()
    local raw = noctalia.readFile(statePath())
    local parsed = nil
    if raw and raw ~= "" then
        local ok, data = pcall(noctalia.json.decode, raw)
        if ok and type(data) == "table" then
            parsed = data
        end
    end
    local state, migrated = Rpg.ensureSchema(parsed)

    if migrated and raw and raw ~= "" then
        noctalia.writeFile(statePath(), noctalia.json.encode(state))
    end

    return state
end

function Storage.publishSummary(state)
    local done, total = Rpg.dailyProgress(state)
    noctalia.state.set("summary", {
        rev = state.rev,
        level = state.level,
        rank = Rpg.rankForLevel(state.level),
        xp = state.xp,
        xpNeeded = Rpg.xpNeeded(state.level),
        todayXp = state.todayXp or 0,
        dailyDone = done,
        dailyTotal = total,
        fatigued = state.fatigued == true,
        playerName = state.playerName,
        barDisplay = state.barDisplay or "text",
        barIcon = state.barIcon or "swords",
    })
    noctalia.state.set("rev", state.rev)
end

function Storage.save(state)
    state.rev = (state.rev or 0) + 1
    local encoded = noctalia.json.encode(state)
    noctalia.writeFile(statePath(), encoded)
    Storage.publishSummary(state)
    return state
end

function Storage.playSound(state, name)
    if not state or state.soundsEnabled == false then return end
    if not noctalia or not noctalia.sound then return end
    local relPath = (name == "levelup") and "sounds/levelup.wav" or "sounds/complete.wav"
    if loadedSounds[name] then
        noctalia.sound.play(name)
    else
        noctalia.sound.load(name, relPath, function(ok)
            if ok then
                loadedSounds[name] = true
                noctalia.sound.play(name)
            end
        end)
    end
end

function Storage.triggerBanner(event, state)
    if not event then return end
    local st = state or Storage.load()
    if st.showBanners == false then return end

    local bannerPayload = {
        id = tostring(noctalia.nowMs()),
        kind = event.kind or "info",
        rank = event.rank,
        title = event.title or "[ SYSTEM ]",
        subtitle = event.subtitle or "",
    }
    noctalia.state.set("banner", bannerPayload)
    noctalia.layer.show("banner")
end

-- Helper: load -> mutate(state) -> save -> dispatch highest-priority banner & sound chime
function Storage.mutate(fn)
    local state = Storage.load()
    local events, playCompleteChime = fn(state)
    Storage.save(state)

    local hasMajor = false
    if type(events) == "table" and #events > 0 then
        local chosen = events[#events]
        for _, ev in ipairs(events) do
            if ev.kind == "level_up" then
                chosen = ev
                hasMajor = true
                break
            elseif ev.kind == "daily_clear" then
                hasMajor = true
            end
        end
        Storage.triggerBanner(chosen, state)
    end

    if hasMajor then
        Storage.playSound(state, "levelup")
    elseif playCompleteChime then
        Storage.playSound(state, "complete")
    end

    return state, events
end

return Storage
