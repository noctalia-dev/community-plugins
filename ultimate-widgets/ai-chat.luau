--!nonstrict
local K = require("./lib/kit.luau")
local cmd = K.cfg("command", {})
local question, answer, busy, serial, render = "", "", false, 0, nil
local function q(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function ask()
    K.ask("Ask", "sparkles", { { key = "t", placeholder = "Ask anything", multiline = true } }, function(v)
        local text = K.trim(v.t)
        if text == "" then
            return
        end
        serial += 1
        local mine, parts = serial, {}
        question, answer, busy = text, "", true
        for i, c in ipairs(cmd) do
            parts[i] = q(c)
        end
        render()
        -- A stream, because answers can take longer than a normal command may run.
        noctalia.runStream(
            "cd ~ && " .. table.concat(parts, " ") .. " " .. q(text) .. " 2>&1 </dev/null; echo; echo __UW_END__",
            function(line)
                if mine ~= serial then
                    return
                end
                if line == "__UW_END__" then
                    busy = false
                elseif #answer < 6000 then
                    answer ..= line .. "\n"
                end
                render()
            end
        )
    end, "Ask")
end

function render()
    if #cmd == 0 or not K.has(cmd[1]) then
        return K.show(
            "sparkles",
            "Ask AI",
            {
                K.empty(
                    "sparkles",
                    "Set a command in this widget's settings, such as claude -p or ollama run llama3. Your question is added at the end."
                ),
            }
        )
    end
    if question == "" then
        return K.show(
            "sparkles",
            "Ask AI",
            { K.empty("sparkles", "Uses " .. cmd[1] .. " on this computer.", "Ask something", ask) }
        )
    end
    K.show(
        "sparkles",
        "Ask AI",
        {
            K.box({ K.wrap(question, 320, 3, 12, K.accent, "medium") }, { fill = K.alpha(K.accent, 0.12) }),
            K.trim(answer) ~= "" and ui.scroll(
                { key = "s", height = 240 },
                { ui.markdown({ key = "a", text = K.trim(answer), width = 330 }) }
            ) or K.note("Thinking...", 13),
        },
        {
            width = 350,
            right = {
                K.trim(answer) ~= "" and K.icon("copy", function()
                    noctalia.copyToClipboard(K.trim(answer), "text/plain")
                end) or nil,
                K.icon("message-plus", ask, { enabled = not busy }),
            },
        }
    )
end
render()
