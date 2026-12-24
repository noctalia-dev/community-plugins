--!nonstrict
local K = require("./lib/kit.luau")
K.useChime()
local mins = { work = K.cfg("work", 25), short = K.cfg("short_break", 5), long = K.cfg("long_break", 15) }
local rounds = K.cfg("rounds", 4)
local NAMES = { work = "Focus", short = "Short break", long = "Long break" }
local COLORS = { work = K.accent, short = "secondary", long = "tertiary" }
local store = K.store("pomodoro", { stage = "work", left = mins.work * 60, ends = 0, done = 0, day = 0, today = 0 })
local render

local function go(stage, run)
    local d = store.data
    d.stage, d.left = stage, mins[stage] * 60
    d.ends = run and noctalia.nowMs() / 1000 + d.left or 0
    store.save()
    render()
end

local function advance()
    local d = store.data
    if d.stage == "work" then
        d.done += 1
        if d.day ~= K.today() then
            d.day, d.today = K.today(), 0
        end
        d.today += 1
        go(d.done % rounds == 0 and "long" or "short", K.cfg("auto_start", true))
    else
        go("work", K.cfg("auto_start", true))
    end
end

function render()
    local d = store.data
    local running = d.ends > 0
    local left = running and d.ends - noctalia.nowMs() / 1000 or d.left
    if running and left <= 0 then
        local was = d.stage
        K.chime()
        noctalia.notify(
            was == "work" and "Focus session done" or "Break is over",
            was == "work" and "Time for a break." or "Back to work."
        )
        return advance()
    end
    local dots = {}
    for i = 1, rounds do
        local filled = i <= d.done % rounds or (d.stage == "long" and true)
        dots[i] = ui.box({
            key = "r" .. i,
            width = 10,
            height = 10,
            radius = 5,
            fill = filled and K.accent or "on_surface/0.15",
        })
    end
    local color = COLORS[d.stage]
    K.show("brain", "Pomodoro", {
        K.chips({ { "work", "Focus" }, { "short", "Short break" }, { "long", "Long break" } }, d.stage, function(s)
            go(s, false)
        end, { grow = true }),
        K.row(
            {
                K.ring(
                    left / (mins[d.stage] * 60),
                    170,
                    K.col(
                        {
                            K.text(K.hms(math.ceil(left)), 36, "on_surface", "bold"),
                            K.text(NAMES[d.stage], 12, color, "bold"),
                            K.row(dots, { gap = 5 }),
                        },
                        { gap = 5, align = "center" }
                    ),
                    color,
                    10
                ),
            },
            { justify = "center" }
        ),
        K.row({
            K.icon("refresh", function()
                go(d.stage, false)
            end, { variant = "secondary", width = 40, height = 40 }),
            K.icon(running and "player-pause" or "player-play", function()
                if running then
                    d.left, d.ends = left, 0
                else
                    d.ends = noctalia.nowMs() / 1000 + d.left
                end
                store.save()
                render()
            end, { variant = "primary", width = 52, height = 52, glyphSize = 22 }),
            K.icon("player-skip-forward", function()
                go(d.stage == "work" and "short" or "work", false)
            end, { variant = "secondary", width = 40, height = 40 }),
        }, { justify = "center" }),
    }, { right = { K.badge((d.day == K.today() and d.today or 0) .. " today") } })
end

store.changed = render
K.every(0.5, function()
    if store.data.ends > 0 then
        render()
    end
end)
render()
function update()
    K.tick()
end
