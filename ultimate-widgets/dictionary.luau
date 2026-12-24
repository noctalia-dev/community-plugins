--!nonstrict
local K = require("./lib/kit.luau")
local data, status, render = nil, nil, nil
local WORDS = {
    "serendipity",
    "ephemeral",
    "petrichor",
    "sonder",
    "halcyon",
    "mellifluous",
    "limerence",
    "quixotic",
    "luminous",
    "ineffable",
    "eloquence",
    "nefarious",
    "zenith",
    "wanderlust",
    "labyrinth",
    "ethereal",
    "sagacious",
    "aplomb",
    "bucolic",
    "cacophony",
    "dulcet",
    "effervescent",
    "furtive",
    "gossamer",
    "harbinger",
    "insouciant",
    "juxtapose",
    "kaleidoscope",
    "lagniappe",
    "murmuration",
    "nocturne",
}

local function look(word)
    status = "Looking up " .. word .. "..."
    data = nil
    render()
    K.get("https://api.dictionaryapi.dev/api/v2/entries/en/" .. K.enc(word), function(d, e)
        if d and d[1] then
            data = d[1]
        else
            status = e and e:find("404") and 'No entry for "' .. word .. '".' or e or "Nothing found."
        end
        render()
    end)
end
local function ask()
    K.ask1("Look up a word", "book-2", "ephemeral", nil, look, "Look up")
end

function render()
    if not data then
        return K.show("book-2", "Dictionary", { K.empty("book-2", status or "", "Look up a word", ask) })
    end
    local audio
    for _, p in ipairs(data.phonetics or {}) do
        if p.audio and p.audio ~= "" then
            audio = audio or p.audio
        end
    end
    local rows = {
        K.row({
            K.text(data.word, 22, "on_surface", "bold"),
            K.note(data.phonetic or "", 12),
            K.space(),
            audio and K.has("mpv") and K.icon("volume", function()
                K.run({ "mpv", "--no-video", "--no-terminal", "--", audio })
            end) or nil,
        }),
    }
    for i, m in ipairs(data.meanings or {}) do
        if i > 3 then
            break
        end
        table.insert(
            rows,
            K.box(
                {
                    K.text(m.partOfSpeech, 11, K.accent, "bold"),
                    K.wrap(m.definitions[1].definition, 280, 4, 12),
                    m.definitions[1].example and K.wrap('"' .. m.definitions[1].example .. '"', 280, 2, 11, K.muted)
                        or nil,
                },
                { key = "m" .. i, gap = 3 }
            )
        )
    end
    K.show(
        "book-2",
        "Dictionary",
        rows,
        {
            gap = 6,
            right = { K.icon("search", ask), K.icon("arrows-shuffle", function()
                look(WORDS[math.random(#WORDS)])
            end) },
        }
    )
end

look(WORDS[K.today() % #WORDS + 1])
