--!nonstrict
-- Look Up - runs look_up.py.
--
-- Each lookup starts up to three short helper processes so every source shows up as soon
-- as it is ready: the local WordNet answers in about 100 ms, Wiktionary and Wikipedia in a
-- second or two. Arguments go through argv, never a shell, so selected text is never
-- interpreted as shell syntax.

local M = {}

local SCRIPT = (noctalia.pluginDir() or ".") .. "/look_up.py"

-- runAsync stops a process after 5 s by default; a slow Wiktionary page can take longer.
M.TIMEOUT_MS = 20000

function M.hasWordnet()
  return noctalia.commandExists("wn")
end

function M.cacheDir()
  local dir = noctalia.pluginDataDir()
  if type(dir) ~= "string" then
    return nil
  end
  return dir .. "/cache"
end

local function offline()
  return noctalia.getSetting("shell.offline_mode") == true
end

local function wikiLanguage()
  local lang = string.lower(noctalia.string.trim(tostring(noctalia.getConfig("wikipedia_language") or "")))
  if string.match(lang, "^[a-z][a-z%-]+$") == nil or #lang > 16 then
    return "en"
  end
  return lang
end

-- The dictionary sources the settings ask for, local first.
function M.dictionarySources(hasWordnet)
  local choice = noctalia.getConfig("dictionaries")
  local sources = {}
  -- With "both", a missing WordNet is skipped quietly; asked for alone, it reports that it
  -- is missing so the panel can say how to install it.
  if choice == "wordnet" or (choice ~= "wiktionary" and hasWordnet) then
    table.insert(sources, "wordnet")
  end
  if choice ~= "wordnet" then
    table.insert(sources, "wiktionary")
  end
  return sources
end

-- The helper processes for one lookup, as lists of sources.
function M.jobs(hasWordnet)
  local localJob, wiktionaryJob, wikipediaJob = {}, {}, {}
  for _, source in M.dictionarySources(hasWordnet) do
    table.insert(if source == "wordnet" then localJob else wiktionaryJob, source)
  end
  if noctalia.getConfig("show_thesaurus") ~= false then
    -- WordNet's thesaurus is local; without it the helper reads Wiktionary's synonym lists,
    -- from the same page fetch as the definitions.
    table.insert(if hasWordnet then localJob else wiktionaryJob, "thesaurus")
  end
  if noctalia.getConfig("show_wikipedia") ~= false then
    table.insert(wikipediaJob, "wikipedia")
  end
  local jobs = {}
  for _, job in { localJob, wiktionaryJob, wikipediaJob } do
    if #job > 0 then
      table.insert(jobs, job)
    end
  end
  return jobs
end

-- Cached results are only valid for the settings they were fetched with.
function M.cacheKey(term, jobs)
  local parts = { term, wikiLanguage(), tostring(offline()) }
  for _, job in jobs do
    table.insert(parts, table.concat(job, ","))
  end
  return table.concat(parts, "\n")
end

function M.argv(term, id, sources, brief)
  local argv = {
    "python3", "-I", SCRIPT, "lookup",
    "--id", tostring(id),
    "--sources", table.concat(sources, ","),
    "--wiki-lang", wikiLanguage(),
  }
  local cache = M.cacheDir()
  if cache ~= nil then
    table.insert(argv, "--cache")
    table.insert(argv, cache)
  end
  if offline() then
    table.insert(argv, "--offline")
  end
  if brief then
    table.insert(argv, "--brief")
  end
  table.insert(argv, "--")
  table.insert(argv, term)
  return argv
end

-- Decodes the helper's JSON lines into { [source] = result }.
function M.parse(stdout)
  local results = {}
  for line in string.gmatch(stdout or "", "[^\n]+") do
    local data = noctalia.json.decode(line)
    if type(data) == "table" and type(data.source) == "string" then
      results[data.source] = data
    end
  end
  return results
end

-- The first line of the helper's stderr, for an error message.
function M.firstLine(text)
  local line = string.match(text or "", "[^\n]+")
  return line or ""
end

-- What to show for a source the helper did not answer for.
function M.missingResult(outcome)
  if outcome.timedOut then
    return { ok = false, error = "timeout", message = "" }
  end
  return { ok = false, error = "helper", message = M.firstLine(outcome.stderr) }
end

return M
