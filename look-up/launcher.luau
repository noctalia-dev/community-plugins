--!nonstrict
-- Look Up - launcher provider: /define <word>.
--
-- Shows the first senses from the dictionaries (WordNet, then Wiktionary) as results.
-- Choosing any of them opens the full popover on the word.

local helper = require("./lib/helper.luau")
local request = require("./lib/request.luau")
local term = require("./lib/term.luau")

local SENSES_PER_SOURCE = 3
local queryId = 0

local function openResult(word)
  return {
    id = "open:" .. word,
    title = word,
    subtitle = noctalia.tr("launcher.open"),
    glyph = "book",
    score = 1000,
  }
end

local function senseResults(word, data, results)
  local count = 0
  for _, group in data.groups or {} do
    for _, sense in group.senses or {} do
      if count >= SENSES_PER_SOURCE then
        return
      end
      count += 1
      table.insert(results, {
        id = "open:" .. word,
        title = sense.text,
        subtitle = `{group.pos} · {data.label}`,
        glyph = "book",
        score = 900 - #results,
      })
    end
  end
end

local function unavailableResult(word, failures)
  return {
    id = "open:" .. word,
    title = noctalia.tr("launcher.unavailable", { sources = table.concat(failures, ", ") }),
    glyph = "cloud-off",
    score = 0,
  }
end

function onQuery(text)
  local word = term.clean(text)
  if word == nil then
    launcher.setResults(text, {
      { id = "hint", title = noctalia.tr("launcher.hint_title"), subtitle = noctalia.tr("launcher.hint_subtitle"), glyph = "book" },
    })
    return
  end
  queryId += 1
  local id = queryId
  launcher.setResults(text, {
    openResult(word),
    { id = "open:" .. word, title = noctalia.tr("launcher.looking_up"), glyph = "loader-2", score = 0 },
  })
  local sources = helper.dictionarySources(helper.hasWordnet())
  local started = noctalia.runAsync(helper.argv(word, id, sources, true), function(outcome)
    if id ~= queryId then
      return
    end
    local results = { openResult(word) }
    local parsed = helper.parse(outcome.stdout)
    local failures = {}
    for _, source in sources do
      local data = parsed[source]
      if data == nil then
        table.insert(failures, noctalia.tr(`sources.{source}`))
      elseif data.ok ~= true then
        if not (data.error == "missing" and #sources > 1) then
          table.insert(failures, noctalia.tr(`sources.{source}`))
        end
      elseif data.found == true then
        senseResults(word, data, results)
      end
    end
    if #failures > 0 then
      table.insert(results, unavailableResult(word, failures))
    elseif #results == 1 then
      table.insert(results, {
        id = "open:" .. word,
        title = noctalia.tr("launcher.no_results", { term = word }),
        glyph = "info-circle",
        score = 0,
      })
    end
    launcher.setResults(text, results)
  end, helper.TIMEOUT_MS)
  if not started then
    local failures = {}
    for _, source in sources do
      table.insert(failures, noctalia.tr(`sources.{source}`))
    end
    launcher.setResults(text, { openResult(word), unavailableResult(word, failures) })
  end
end

function onActivate(id)
  if string.sub(id, 1, 5) == "open:" then
    request.open(string.sub(id, 6))
  end
end
