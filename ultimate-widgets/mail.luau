--!nonstrict
local K = require("./lib/kit.luau")
local host, user, pass = K.cfg("host", ""), K.cfg("user", ""), K.cfg("password", "")
local data, job, before, render = nil, nil, nil, nil

function render()
    if host == "" or user == "" or pass == "" then
        return K.show(
            "mail",
            "Mail",
            { K.empty("mail", "Add your IMAP server, user name and an app password in this widget's settings.") }
        )
    end
    if not data or data.error then
        return K.show(
            "mail",
            "Mail",
            { K.empty(data and "mail-off" or "mail", data and data.error or "Checking...") },
            { right = { K.icon("refresh", function()
                job.now()
            end) } }
        )
    end
    local rows = {}
    for i, m in ipairs(data.mail) do
        rows[i] = K.box(
            { K.line(m.from, 280, 12, "on_surface", "bold"), K.line(m.subject, 280, 12, K.muted) },
            { key = "m" .. i, gap = 1 }
        )
    end
    if #rows == 0 then
        rows = { K.empty("mail-opened", "No unread mail.") }
    end
    local web = K.cfg("webmail", "")
    K.show(
        "mail",
        "Mail",
        rows,
        {
            gap = 5,
            right = {
                data.count > 0 and K.badge(data.count .. " unread") or nil,
                web ~= "" and K.icon("external-link", function()
                    K.open(web)
                end) or nil,
                K.icon("refresh", function()
                    job.now()
                end),
            },
        }
    )
end

render()
if host ~= "" and user ~= "" and pass ~= "" then
    local function q(s)
        return "'" .. s:gsub("'", "'\\''") .. "'"
    end
    job = K.every(K.cfg("minutes", 5) * 60, function()
        -- The login goes through a file only you can read, which the command deletes before it
        -- connects, so the password never shows up in the process list.
        local file = noctalia.pluginDataDir() .. "/mail.env"
        K.run("umask 077; : > " .. q(file) .. "; chmod 600 " .. q(file), function(_, ok)
            if not ok then
                return
            end
            noctalia.writeFile(
                file,
                "export UW_HOST="
                    .. q(host)
                    .. " UW_PORT="
                    .. K.cfg("port", 993)
                    .. " UW_USER="
                    .. q(user)
                    .. " UW_PASS="
                    .. q(pass)
                    .. "\n"
            )
            K.run(
                ". "
                    .. q(file)
                    .. "; rm -f "
                    .. q(file)
                    .. "; exec python3 "
                    .. q(noctalia.pluginDir() .. "/helpers/unread.py"),
                function(out)
                    data = noctalia.json.decode(out) or { error = "The mail check failed." }
                    if data.count and before and data.count > before and K.cfg("notify", true) and data.mail[1] then
                        noctalia.notify(data.mail[1].from, data.mail[1].subject)
                    end
                    before = data.count or before
                    render()
                end,
                40000
            )
        end)
    end)
end
function update()
    K.tick()
end
