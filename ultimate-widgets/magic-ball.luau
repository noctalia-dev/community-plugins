--!nonstrict
local K = require("./lib/kit.luau")
local ANSWERS = {
    "It is certain",
    "Without a doubt",
    "Yes, definitely",
    "You may rely on it",
    "As I see it, yes",
    "Most likely",
    "Outlook good",
    "Yes",
    "Signs point to yes",
    "Reply hazy, try again",
    "Ask again later",
    "Better not tell you now",
    "Cannot predict now",
    "Concentrate and ask again",
    "Don't count on it",
    "My reply is no",
    "My sources say no",
    "Outlook not so good",
    "Very doubtful",
}
local answer, shake, render = nil, 0, nil

function render()
    local x = shake > 0 and math.sin(shake * 2.4) * 10 or 0
    K.show(
        "crystal-ball",
        "Magic 8 Ball",
        {
            ui.column(
                {
                    align = "center",
                    onClick = function()
                        if shake == 0 then
                            shake = 18
                            answer = nil
                        end
                    end,
                },
                {
                    K.stack(180, 170, {
                        ui.box({
                            key = "ball",
                            width = 160,
                            height = 160,
                            radius = 80,
                            fill = "#15131c",
                            border = K.alpha(K.accent, 0.4),
                            borderWidth = 2,
                            translateX = x,
                        }),
                        ui.box({
                            key = "shine",
                            width = 46,
                            height = 24,
                            radius = 12,
                            fill = "#ffffff14",
                            rotation = -35,
                            translateX = x - 38,
                            translateY = -52,
                        }),
                        ui.box({
                            key = "win",
                            width = 104,
                            height = 104,
                            radius = 52,
                            fill = answer and K.alpha(K.accent, 0.22) or "#ffffff",
                            translateX = x,
                        }),
                        answer and K.wrap(answer, 86, 4, 13, "#ffffff", "bold", { textAlign = "center" })
                            or K.text("8", 58, "#15131c", "heavy", { translateX = x }),
                    }),
                }
            ),
            K.note("Think of a question, then click the ball", 11, { textAlign = "center" }),
        },
        { width = 230 }
    )
end
render()
K.every(0.05, function()
    if shake <= 0 then
        return
    end
    shake -= 1
    if shake == 0 then
        answer = ANSWERS[math.random(#ANSWERS)]
    end
    render()
end)
function update()
    K.tick()
end
