--!nonstrict
local K = require("./lib/kit.luau")
local store = K.store("password", { length = 20, upper = true, digits = true, symbols = true })
local value, shown, copied, render = "", true, false, nil
local SETS = {
    lower = "abcdefghijkmnopqrstuvwxyz",
    upper = "ABCDEFGHJKLMNPQRSTUVWXYZ",
    digits = "23456789",
    symbols = "!@#$%^&*()-_=+[]{}:,.?",
}

-- Bytes come from the kernel. Values past the last full multiple are skipped, so every
-- character is equally likely; math.random is never used here.
local function make()
    local d = store.data
    local set = SETS.lower
        .. (d.upper and SETS.upper or "")
        .. (d.digits and SETS.digits or "")
        .. (d.symbols and SETS.symbols or "")
    K.run("head -c 1024 /dev/urandom | od -An -v -tu1", function(out)
        local limit, chars = 256 - 256 % #set, {}
        for _, w in ipairs(string.split((out:gsub("\n", " ")), " ")) do
            local n = tonumber(w)
            if n and n < limit and #chars < d.length then
                table.insert(chars, string.sub(set, n % #set + 1, n % #set + 1))
            end
        end
        local p = table.concat(chars)
        local ok = #p == d.length
            and p:find("%l")
            and (not d.upper or p:find("%u"))
            and (not d.digits or p:find("%d"))
            and (not d.symbols or p:find("%p"))
        if not ok then
            return make()
        end
        value, copied = p, false
        render()
    end)
end

function render()
    local d = store.data
    local size = 25 + (d.upper and 24 or 0) + (d.digits and 8 or 0) + (d.symbols and 22 or 0)
    local entropy = d.length * math.log(size, 2)
    local name, color = "Weak", "error"
    if entropy >= 100 then
        name, color = "Very strong", "tertiary"
    elseif entropy >= 75 then
        name, color = "Strong", "tertiary"
    elseif entropy >= 55 then
        name, color = "Fair", "secondary"
    end
    local function opt(key, label)
        return ui.row({
            key = key,
            height = 28,
            flexGrow = 1,
            radius = K.r(9),
            align = "center",
            justify = "center",
            fill = d[key] and K.alpha(K.accent, 0.22) or K.soft,
            onClick = function()
                d[key] = not d[key]
                store.save()
                make()
            end,
        }, { K.text(label, 12, d[key] and K.accent or K.muted, "bold") })
    end
    K.show(
        "password",
        "Password",
        {
            K.box(
                {
                    K.text(
                        shown and value or ("•"):rep(math.min(#value, 32)),
                        d.length > 24 and 13 or 16,
                        "on_surface",
                        "bold",
                        { maxWidth = 276, maxLines = 3, textAlign = "center" }
                    ),
                },
                {
                    align = "center",
                    justify = "center",
                    minHeight = 56,
                    padding = 12,
                    onClick = function()
                        copied = noctalia.copyToClipboard(value, "text/plain")
                        render()
                    end,
                }
            ),
            K.row({
                K.bar(entropy / 128, color, { width = 190 }),
                K.space(),
                K.text(copied and "Copied" or name, 11, color, "bold"),
            }),
            K.row(
                {
                    K.note("Length"),
                    K.slider(215, {
                        min = 8,
                        max = 64,
                        step = 1,
                        value = d.length,
                        onChange = function(v)
                            d.length = tonumber(v)
                            render()
                        end,
                        onDragEnd = function()
                            store.save()
                            make()
                        end,
                    }),
                    K.text(d.length, 13, "on_surface", "bold"),
                },
                { justify = "space_between" }
            ),
            K.row({ opt("upper", "ABC"), opt("digits", "123"), opt("symbols", "#$&") }, { gap = 6 }),
        },
        {
            right = {
                K.icon(shown and "eye" or "eye-off", function()
                    shown = not shown
                    render()
                end),
                K.icon("refresh", make),
                K.icon("copy", function()
                    copied = noctalia.copyToClipboard(value, "text/plain")
                    render()
                end),
            },
        }
    )
end

make()
render()
