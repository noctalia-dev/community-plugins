--!nonstrict
local K = require("./lib/kit.luau")
local counts, names, checking, checked, job, render = {}, {}, true, nil, nil, nil
-- Each entry: name, command that must exist, command that prints one update per line, command that installs them.
local SOURCES = {
    { "Pacman", "checkupdates", "checkupdates 2>/dev/null | awk '{print $1}'", "sudo pacman -Syu" },
    { "AUR", "paru", "paru -Qua 2>/dev/null | awk '{print $1}'", "paru -Sua" },
    { "AUR", "yay", "yay -Qua 2>/dev/null | awk '{print $1}'", "yay -Sua" },
    { "DNF", "dnf", "dnf -q check-update 2>/dev/null | awk '/^Obsoleting/{exit} NF==3{print $1}'", "sudo dnf upgrade" },
    { "APT", "apt", "apt list --upgradable 2>/dev/null | awk -F/ 'NR>1{print $1}'", "sudo apt upgrade" },
    { "Zypper", "zypper", "zypper -q lu 2>/dev/null | awk -F'|' 'NR>2{print $3}'", "sudo zypper update" },
    {
        "Flatpak",
        "flatpak",
        "flatpak remote-ls --updates --columns=application 2>/dev/null | grep .",
        "flatpak update",
    },
}

function render()
    local rows, total, all = {}, 0, {}
    for i, s in ipairs(SOURCES) do
        if counts[i] then
            total += counts[i]
            if counts[i] > 0 then
                table.insert(all, s[4])
            end
            table.insert(
                rows,
                K.tile(
                    {
                        K.glyph(s[1] == "Flatpak" and "box" or "package", 17),
                        K.col(
                            {
                                K.text(s[1], 13, "on_surface", "bold"),
                                names[i] ~= "" and K.line(names[i], 190, 10, K.muted) or nil,
                            },
                            { gap = 0 }
                        ),
                        K.space(),
                        K.text(counts[i], 16, counts[i] > 0 and K.accent or K.muted, "bold"),
                    },
                    { key = "s" .. i }
                )
            )
        end
    end
    local head = K.row(
        {
            K.text(checking and "…" or total, 34, total > 0 and K.accent or "on_surface", "bold"),
            K.col(
                {
                    K.text(
                        checking and "Checking for updates"
                            or total == 0 and "Everything is up to date"
                            or total == 1 and "update available"
                            or "updates available",
                        14,
                        "on_surface",
                        "medium"
                    ),
                    checked and K.note("Checked " .. K.ago(checked)) or nil,
                },
                { gap = 0 }
            ),
        },
        { gap = 12 }
    )
    table.insert(rows, 1, head)
    if total > 0 and not checking then
        table.insert(
            rows,
            K.btn("Update in a terminal", function()
                noctalia.runInTerminal(table.concat(all, " && ") .. "; echo; read -p 'Done. Press Enter to close.'")
            end, { variant = "primary" })
        )
    end
    K.show(
        "refresh-dot",
        "Updates",
        rows,
        { gap = 6, right = { K.icon("refresh", function()
            job.now()
        end, { enabled = not checking }) } }
    )
end

local function check()
    checking = true
    local waiting = 1
    local function finish()
        waiting -= 1
        if waiting == 0 then
            checking = false
            checked = os.time()
            render()
        end
    end
    for i, s in ipairs(SOURCES) do
        if K.has(s[2]) then
            waiting += 1
            K.run(s[3], function(out)
                local l = K.lines(out)
                counts[i], names[i] = #l, table.concat(l, ", ", 1, math.min(4, #l))
                finish()
            end, 60000)
        end
    end
    finish()
end

render()
job = K.every(K.cfg("hours", 3) * 3600, check)
K.every(60, function()
    render()
end)
function update()
    K.tick()
end
