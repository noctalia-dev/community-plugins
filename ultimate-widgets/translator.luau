--!nonstrict
local K = require("./lib/kit.luau")
local LANGS = {
    { "en", "English" },
    { "es", "Spanish" },
    { "fr", "French" },
    { "de", "German" },
    { "it", "Italian" },
    { "pt", "Portuguese" },
    { "nl", "Dutch" },
    { "pl", "Polish" },
    { "sv", "Swedish" },
    { "tr", "Turkish" },
    { "ru", "Russian" },
    { "uk", "Ukrainian" },
    { "ar", "Arabic" },
    { "hi", "Hindi" },
    { "zh-CN", "Chinese" },
    { "ja", "Japanese" },
    { "ko", "Korean" },
}
local store = K.store("translator", { from = 1, to = 2, text = "", out = "" })
local busy, render = nil, nil

local function go()
    local d = store.data
    if d.text == "" or d.from == d.to then
        store.save()
        return render()
    end
    busy = true
    render()
    K.get(
        "https://api.mymemory.translated.net/get?q="
            .. K.enc(d.text:sub(1, 480))
            .. "&langpair="
            .. K.enc(LANGS[d.from][1] .. "|" .. LANGS[d.to][1]),
        function(r, e)
            busy = nil
            d.out = r and r.responseData and r.responseData.translatedText or e or "No translation"
            store.save()
            render()
        end
    )
end
local function ask()
    K.ask(
        "Translate",
        "language",
        { { key = "t", value = "", placeholder = "Text to translate. It is sent to MyMemory.", multiline = true } },
        function(v)
            store.data.text = K.trim(v.t)
            go()
        end,
        "Translate"
    )
end

function render()
    local d = store.data
    local function lang(which)
        return K.btn(LANGS[d[which]][2], function()
            d[which] = d[which] % #LANGS + 1
            go()
        end, { width = 124, height = 32 })
    end
    K.show("language", "Translate", {
        K.row(
            {
                lang("from"),
                K.icon("arrows-exchange", function()
                    d.from, d.to, d.text, d.out = d.to, d.from, d.out, d.text
                    go()
                end),
                lang("to"),
            },
            { justify = "space_between" }
        ),
        K.box(
            { K.wrap(d.text ~= "" and d.text or "Click to type", 280, 4, 13, d.text ~= "" and "on_surface" or K.muted) },
            { onClick = ask, padding = 10 }
        ),
        d.text ~= "" and K.box({ K.wrap(busy and "Translating..." or d.out, 280, 6, 15, K.accent, "medium") }, {
            padding = 10,
            fill = K.alpha(K.accent, 0.1),
            onClick = function()
                noctalia.copyToClipboard(d.out, "text/plain")
            end,
        }) or nil,
    }, { gap = 7, right = { K.icon("pencil", ask) } })
end

store.changed = function()
    render()
end
render()
