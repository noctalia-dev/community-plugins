--!nonstrict
local K = require("./lib/kit.luau")
local hosts, page, render = {}, 0, nil

local function load()
    hosts = {}
    local cur = {}
    for _, l in ipairs(K.lines(noctalia.readFile("~/.ssh/config") or "")) do
        local key, value = l:match("^%s*(%a+)[%s=]+(.-)%s*$")
        key = key and key:lower()
        if key == "host" then
            cur = {}
            for _, h in ipairs(string.split(value, " ")) do
                -- Patterns are not hosts, and the name ends up in a command, so keep it plain.
                if h:match("^[%w][%w%._%-]*$") then
                    local e = { name = h }
                    table.insert(cur, e)
                    table.insert(hosts, e)
                end
            end
        elseif key == "match" then
            cur = {}
        elseif key == "hostname" then
            for _, e in ipairs(cur) do
                e.host = value
            end
        elseif key == "user" then
            for _, e in ipairs(cur) do
                e.user = value
            end
        end
    end
end

function render()
    local rows, pages = {}, math.max(1, math.ceil(#hosts / 6))
    page %= pages
    for i = page * 6 + 1, math.min(#hosts, page * 6 + 6) do
        local h = hosts[i]
        table.insert(
            rows,
            K.tile(
                {
                    K.glyph("server", 18),
                    K.col(
                        {
                            K.line(h.name, 210, 13, "on_surface", "bold"),
                            K.line((h.user and h.user .. "@" or "") .. (h.host or h.name), 210, 10, K.muted),
                        },
                        { gap = 0 }
                    ),
                    K.space(),
                    K.glyph("terminal-2", 16, K.muted),
                },
                {
                    key = h.name,
                    onClick = function()
                        noctalia.runInTerminal("ssh " .. h.name)
                    end,
                }
            )
        )
    end
    if #rows == 0 then
        rows = { K.empty("server", "Hosts from ~/.ssh/config show up here.") }
    end
    K.show(
        "terminal-2",
        "SSH",
        rows,
        {
            gap = 5,
            right = {
                K.icon("refresh", function()
                    load()
                    render()
                end),
                pages > 1 and K.icon("chevron-right", function()
                    page += 1
                    render()
                end) or nil,
            },
        }
    )
end
load()
render()
