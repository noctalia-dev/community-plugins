--!nonstrict
-- Lorem ipsum launcher provider.
--   /lorem          common presets
--   /lorem 4        4 paragraphs, sentences or words
--   /lorem 20 w     only words (also s = sentences, p = paragraphs)
-- Enter copies the previewed text.

local WORDS = string.split(
  "lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor "
    .. "incididunt ut labore et dolore magna aliqua enim ad minim veniam quis nostrud "
    .. "exercitation ullamco laboris nisi aliquip ex ea commodo consequat duis aute irure "
    .. "in reprehenderit voluptate velit esse cillum eu fugiat nulla pariatur excepteur "
    .. "sint occaecat cupidatat non proident sunt culpa qui officia deserunt mollit anim "
    .. "id est laborum",
  " "
)
local OPENING = { "lorem", "ipsum", "dolor", "sit", "amet" }

-- In the order they are offered for a bare number.
local UNITS = {
  { key = "p", name = "paragraph", max = 50 },
  { key = "s", name = "sentence", max = 100 },
  { key = "w", name = "word", max = 1000 },
}
local PRESETS = { { 1, "p" }, { 3, "p" }, { 1, "s" }, { 10, "w" }, { 50, "w" } }
-- Shown while a row's SVG loads.
local FALLBACK_GLYPH = "square-letter-l"

-- Text behind each visible row, so Enter copies exactly what was previewed.
local generated = {}

local function words(count, opening)
  local out = {}
  for i = 1, count do
    out[i] = (opening and OPENING[i]) or WORDS[math.random(#WORDS)]
  end
  return out
end

local function sentence(opening)
  local list = words(math.random(6, 14), opening)
  if #list > 8 then
    list[math.random(3, #list - 3)] ..= ","
  end
  local text = table.concat(list, " ") .. "."
  return text:sub(1, 1):upper() .. text:sub(2)
end

local function sentences(count, opening)
  local out = {}
  for i = 1, count do
    out[i] = sentence(opening and i == 1)
  end
  return table.concat(out, " ")
end

local function generate(count, unit, opening)
  if unit == "w" then
    return table.concat(words(count, opening), " ")
  elseif unit == "s" then
    return sentences(count, opening)
  end
  local out = {}
  for i = 1, count do
    out[i] = sentences(math.random(4, 7), opening and i == 1)
  end
  return table.concat(out, "\n\n")
end

local function findUnit(key)
  for _, unit in UNITS do
    if unit.key == key then
      return unit
    end
  end
  return nil
end

local function icon(name)
  return `{noctalia.pluginDir()}/icons/{name}-glass.svg`
end

-- Turns the query into a list of { count, unit key }. Empty if it isn't understood.
local function parse(query)
  local number, suffix = query:lower():match("^%s*(%d*)%s*(%a*)%s*$")
  if number == nil then
    return {}
  end
  if number == "" and suffix == "" then
    return PRESETS
  end

  local count = tonumber(number) or 1
  if suffix ~= "" then
    local unit = findUnit(suffix:sub(1, 1))
    return if unit then { { count, unit.key } } else {}
  end

  local requests = {}
  for _, unit in UNITS do
    table.insert(requests, { count, unit.key })
  end
  return requests
end

function onQuery(query)
  local opening = noctalia.getConfig("start_with_lorem") ~= false
  local rows = {}
  generated = {}

  for i, request in parse(query) do
    local unit = findUnit(request[2])
    local count = math.clamp(request[1], 1, unit.max)
    local id = tostring(i)
    local text = generate(count, unit.key, opening)
    generated[id] = text
    rows[i] = {
      id = id,
      title = `{count} {unit.name}{if count == 1 then "" else "s"}`,
      subtitle = (text:sub(1, 100):gsub("%s+", " ")),
      glyph = FALLBACK_GLYPH,
      icon = icon(unit.name),
    }
  end

  if #rows == 0 then
    rows[1] = {
      id = "",
      title = "Try a number and a unit",
      subtitle = "For example: 3 p, 2 s, 25 w",
      glyph = FALLBACK_GLYPH,
      icon = icon("lorem"),
    }
  end
  launcher.setResults(query, rows)
end

function onActivate(id)
  local text = generated[id]
  if text then
    noctalia.copyToClipboard(text, "text/plain")
    noctalia.notify("Lorem Ipsum", "Copied to clipboard")
  end
end
