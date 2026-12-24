--!nonstrict
local K = require("./lib/kit.luau")
local folder = noctalia.expandPath(K.cfg("folder", "~"))
local results, query, busy, render = {}, "", false, nil
local GLYPH = {
    pdf = "file-type-pdf",
    png = "photo",
    jpg = "photo",
    jpeg = "photo",
    webp = "photo",
    mp4 = "movie",
    mkv = "movie",
    mp3 = "music",
    flac = "music",
    zip = "file-zip",
    md = "markdown",
    txt = "file-text",
}

local function search(q)
    query, busy = q, true
    render()
    local cmd
    if K.has("fd") then
        cmd = { "fd", "--fixed-strings", "--ignore-case", "--max-results", "50", "--", q, folder }
    elseif K.has("fdfind") then
        cmd = { "fdfind", "--fixed-strings", "--ignore-case", "--max-results", "50", "--", q, folder }
    else
        cmd = {
            "find",
            folder,
            "-maxdepth",
            "7",
            "-not",
            "-path",
            "*/.*",
            "-iname",
            "*" .. q:gsub("([%*%?%[%]\\])", "\\%1") .. "*",
        }
    end
    K.run(cmd, function(out)
        results, busy = K.lines(out), false
        table.sort(results, function(a, b)
            return #a < #b
        end)
        render()
    end, 20000)
end
local function ask()
    K.ask1("Find files", "file-search", "Part of a file name", query ~= "" and query or nil, search, "Search")
end

function render()
    local rows = {}
    for i, path in ipairs(results) do
        if i > 8 then
            break
        end
        local isDir = path:sub(-1) == "/"
        path = isDir and path:sub(1, -2) or path
        local dir, name = path:match("^(.*)/([^/]+)$")
        dir = (dir or ""):gsub("^" .. folder:gsub("%p", "%%%0"), "~")
        table.insert(
            rows,
            K.tile(
                {
                    K.glyph(isDir and "folder" or GLYPH[(name or ""):lower():match("%.(%w+)$") or ""] or "file", 18),
                    K.col(
                        { K.line(name or path, 200, 12, "on_surface", "bold"), K.line(dir, 200, 10, K.muted) },
                        { gap = 0 }
                    ),
                    K.space(),
                    K.icon("folder", function()
                        K.run({ "xdg-open", path:match("^(.*)/") })
                    end, { width = 24, height = 24, glyphSize = 13 }),
                },
                {
                    key = "f" .. i,
                    padding = 6,
                    onClick = function()
                        K.run({ "xdg-open", path })
                    end,
                }
            )
        )
    end
    if #rows == 0 then
        rows = {
            K.empty(
                "file-search",
                busy and "Searching..."
                    or query ~= "" and 'No files match "' .. query .. '".'
                    or "Search for files by name.",
                not busy and "Find files" or nil,
                ask
            ),
        }
    end
    K.show(
        "file-search",
        query ~= "" and '"' .. query .. '"' or "File Search",
        rows,
        {
            gap = 4,
            right = #results > 0 and {
                K.icon("x", function()
                    results, query = {}, ""
                    render()
                end),
                K.icon("search", ask),
            } or nil,
        }
    )
end
render()
