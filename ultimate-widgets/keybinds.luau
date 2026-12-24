--!nonstrict
local K = require("./lib/kit.luau")
local list, query, page, render = {}, "", 0, nil
local PER = K.cfg("count", 12)

-- Umbriel: lines of [keybinds] in config.toml, using the comment as the description.
local function umbriel(text)
    local inside = false
    for _, l in ipairs(K.lines(text)) do
        local c = l:sub(1, 1)
        if c == "[" then
            inside = l:sub(1, 10) == "[keybinds]"
        elseif inside and c == '"' then
            local stop = l:find('"', 2, true)
            local rest = l:sub(stop + 1)
            local from = rest:find('"', 1, true)
            local to = from and rest:find('"', from + 1, true)
            if to then
                local hash = rest:find("#", to, true)
                local note = hash and K.trim(rest:sub(hash + 1)) or ""
                table.insert(
                    list,
                    { keys = l:sub(2, stop - 1), what = note ~= "" and note or rest:sub(from + 1, to - 1) }
                )
            end
        end
    end
end
local function niri(text)
    local inside = false
    for _, l in ipairs(K.lines(text)) do
        l = K.trim(l)
        if l:sub(1, 5) == "binds" then
            inside = true
        elseif inside and l == "}" then
            inside = false
        elseif inside and l:sub(1, 2) ~= "//" then
            local open = l:find("{", 1, true)
            if open then
                local head = l:sub(1, open - 1)
                table.insert(
                    list,
                    {
                        keys = head:match("^%S+") or head,
                        what = head:match('hotkey%-overlay%-title="([^"]+)"')
                            or K.trim((l:sub(open + 1):gsub("[;}]", ""))),
                    }
                )
            end
        end
    end
end

local function match(b)
    return query == "" or (b.keys .. " " .. b.what):lower():find(query:lower(), 1, true) ~= nil
end
function render()
    local found = {}
    for _, b in ipairs(list) do
        if match(b) then
            table.insert(found, b)
        end
    end
    local pages = math.max(1, math.ceil(#found / PER))
    page %= pages
    local rows = {}
    for i = page * PER + 1, math.min(#found, page * PER + PER) do
        local b, keys = found[i], {}
        for _, k in ipairs(string.split(b.keys, "+")) do
            if k ~= "" then
                table.insert(
                    keys,
                    ui.row(
                        {
                            paddingH = 6,
                            paddingV = 2,
                            radius = K.r(6),
                            fill = K.alpha(K.accent, 0.14),
                            border = K.alpha(K.accent, 0.3),
                            borderWidth = 1,
                        },
                        { K.text((k:gsub("^XF86", "")), 10, K.accent, "bold") }
                    )
                )
            end
        end
        table.insert(
            rows,
            K.row({ K.row(keys, { gap = 3 }), K.space(), K.line(b.what, 175, 11) }, { key = "k" .. i, height = 22 })
        )
    end
    if #rows == 0 then
        rows = {
            K.empty(
                "keyboard",
                #list > 0 and "Nothing matches."
                    or "No keybinds found. This reads the config of Umbriel, niri or Hyprland."
            ),
        }
    end
    K.show(
        "command",
        query ~= "" and '"' .. query .. '"' or "Keybinds",
        rows,
        {
            width = 360,
            gap = 5,
            right = {
                query ~= "" and K.icon("x", function()
                    query = ""
                    render()
                end) or nil,
                K.icon("search", function()
                    K.ask1("Find a keybind", "search", "workspace", nil, function(q)
                        query, page = q, 0
                        render()
                    end, "Search")
                end),
                pages > 1 and K.icon("chevron-left", function()
                    page -= 1
                    render()
                end) or nil,
                pages > 1 and K.icon("chevron-right", function()
                    page += 1
                    render()
                end) or nil,
            },
        }
    )
end

local name = noctalia.compositor.name()
local conf = noctalia.getenv("XDG_CONFIG_HOME") or "~/.config"
if name == "umbriel" then
    umbriel(noctalia.readFile(conf .. "/umbriel/config.toml") or "")
elseif name == "niri" then
    niri(noctalia.readFile(conf .. "/niri/config.kdl") or "")
elseif name == "hyprland" then
    K.run({ "hyprctl", "-j", "binds" }, function(out)
        for _, b in ipairs(noctalia.json.decode(out) or {}) do
            local m = b.modmask
            local keys = (bit32.btest(m, 64) and "Super+" or "")
                .. (bit32.btest(m, 4) and "Ctrl+" or "")
                .. (bit32.btest(m, 8) and "Alt+" or "")
                .. (bit32.btest(m, 1) and "Shift+" or "")
                .. b.key
            table.insert(
                list,
                { keys = keys, what = b.description ~= "" and b.description or b.dispatcher .. " " .. b.arg }
            )
        end
        render()
    end)
end
render()
