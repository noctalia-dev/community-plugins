--!nonstrict
-- Listens on the session bus. The list stays in memory only and is never written to disk.
local K = require("./lib/kit.luau")
local list = noctalia.state.get("notes") or {}
local max, render = K.cfg("count", 5), nil

local function plain(s)
    return K.trim(
        (s:sub(1, 400):gsub("<[^>]+>", ""):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&amp;", "&"))
    )
end
local function publish()
    noctalia.state.set("notes", list)
    render()
end

function render()
    local rows = {}
    for i, n in ipairs(list) do
        if i > max then
            break
        end
        table.insert(
            rows,
            K.box(
                {
                    K.row({
                        K.line(n.app, 150, 10, K.accent, "bold"),
                        K.space(),
                        K.note(K.ago(n.at), 10),
                        K.icon("x", function()
                            table.remove(list, i)
                            publish()
                        end, { width = 20, height = 20, glyphSize = 10 }),
                    }),
                    K.line(n.title, 280, 13, "on_surface", "bold"),
                    n.body ~= "" and K.wrap(n.body, 280, 2, 12, K.muted) or nil,
                },
                { key = "n" .. n.id, gap = 2, fill = n.urgent and "error/0.12" or K.soft }
            )
        )
    end
    if #rows == 0 then
        rows = { K.empty("bell", "No notifications since you logged in.") }
    end
    K.show(
        "bell",
        "Notifications",
        rows,
        {
            gap = 6,
            right = {
                #list > max and K.badge("+" .. #list - max) or nil,
                #list > 0 and K.icon("trash", function()
                    list = {}
                    publish()
                end) or nil,
            },
        }
    )
end

noctalia.runStream(
    [[exec busctl --user --json=short monitor --match="type='method_call',interface='org.freedesktop.Notifications',member='Notify'"]],
    function(line)
        local m = noctalia.json.decode(line)
        local d = m and m.member == "Notify" and m.payload and m.payload.data
        if not d then
            return
        end
        local urgency = type(d[7]) == "table" and d[7].urgency and d[7].urgency.data
        table.insert(
            list,
            1,
            {
                id = noctalia.nowMs() .. "-" .. math.random(1, 9999),
                app = d[1] ~= "" and d[1] or "App",
                title = plain(d[4] or ""),
                body = plain(d[5] or ""),
                at = os.time(),
                urgent = urgency == 2,
            }
        )
        while #list > 40 do
            table.remove(list)
        end
        publish()
    end
)
noctalia.state.watch("notes", function(v)
    if v then
        list = v
        render()
    end
end)
K.every(30, function()
    render()
end)
function update()
    K.tick()
end
