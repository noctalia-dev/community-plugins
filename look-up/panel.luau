--!nonstrict
-- Look Up - the popover.
--
-- Layout, top to bottom, after the macOS Look Up popover:
--   search field (with Back after following a link)
--   headword, syllables, pronunciation, and a speaker button
--   DICTIONARY   WordNet (offline) and/or Wiktionary: numbered senses grouped by part of
--                speech, examples, and the origin
--   THESAURUS    synonyms and opposites grouped by sense; each word looks itself up
--   WIKIPEDIA    thumbnail, title, description, and the summary
--   Open in Wiktionary / Open in Wikipedia
--
-- A lookup starts the helper jobs from lib/helper.luau and renders each source as its job
-- returns. Sources that find nothing are left out, like on macOS; sources that fail say why.

local helper = require("./lib/helper.luau")
local request = require("./lib/request.luau")
local term = require("./lib/term.luau")

-- Panel width 440 minus the panel padding and a scrollbar gutter.
local TEXT_W = 390
local NUMBER_W = 22
local SENSES_SHOWN = 4 -- per part of speech, until "Show all"
local THESAURUS_SHOWN = 4 -- sense groups, until "Show all"
local HISTORY_MAX = 20
local CACHE_MAX = 20

local isOpen = false
local handledSeq = 0
local lookupId = 0
local current = nil -- { term, id, results = { [source] = data }, running, failedToStart }
local emptyReason = nil -- "nothing_selected" while the panel has no term
local history = {} -- terms to go Back to
local expanded = {} -- [section key] = true once "Show all" is pressed
local cache = {} -- [term] = results of a finished lookup without errors
local cacheOrder = {}
local inputRev = 0
local inputText = ""
local hovered = nil
local speech = { status = nil } -- "loading" or "error" while the speaker is busy or failed
local loadedSounds = {}

local render

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function log(msg)
  noctalia.log(`look-up: {msg}`)
end

-- ── Results ──────────────────────────────────────────────────────────────────

local function result(source)
  return current and current.results[source]
end

local function found(source)
  local data = result(source)
  if data ~= nil and data.ok == true and data.found == true then
    return data
  end
  return nil
end

local function remember(entry)
  for _, data in entry.results do
    if data.ok ~= true or data.partial ~= nil then
      return -- keep failures out, so the next lookup tries again
    end
  end
  if cache[entry.key] == nil then
    table.insert(cacheOrder, entry.key)
    if #cacheOrder > CACHE_MAX then
      cache[table.remove(cacheOrder, 1)] = nil
    end
  end
  cache[entry.key] = entry.results
end

local function onJobDone(id, job, outcome)
  if current == nil or current.id ~= id then
    return -- an answer to an earlier lookup
  end
  current.running -= 1
  local results = helper.parse(outcome.stdout)
  for _, source in job do
    current.results[source] = results[source] or helper.missingResult(outcome)
  end
  if current.running == 0 then
    remember(current)
  end
  render()
end

local function lookup(text, pushHistory)
  local clean = term.clean(text)
  if clean == nil then
    return
  end
  if pushHistory and current ~= nil and current.term ~= clean then
    table.insert(history, current.term)
    if #history > HISTORY_MAX then
      table.remove(history, 1)
    end
  end
  lookupId += 1
  local jobs = helper.jobs(helper.hasWordnet())
  current = { term = clean, key = helper.cacheKey(clean, jobs), id = lookupId, results = {}, running = 0 }
  emptyReason = nil
  expanded = {}
  speech = {}
  inputRev += 1
  inputText = clean

  local cached = cache[current.key]
  if cached ~= nil then
    for source, data in cached do
      current.results[source] = data
    end
    render()
    return
  end

  local id = lookupId
  for _, job in jobs do
    current.running += 1
    local started = noctalia.runAsync(helper.argv(clean, id, job, false), function(outcome)
      onJobDone(id, job, outcome)
    end, helper.TIMEOUT_MS)
    if not started then
      current.running -= 1
      for _, source in job do
        current.results[source] = { ok = false, error = "spawn", message = "" }
      end
    end
  end
  render()
end

local function goBack()
  local previous = table.remove(history)
  if previous ~= nil then
    lookup(previous, false)
  end
end

local function openUrl(url)
  if type(url) ~= "string" or string.match(url, "^https://") == nil then
    return
  end
  noctalia.runAsync({ "xdg-open", url })
  panel.close()
end

-- ── Pronunciation audio ──────────────────────────────────────────────────────

-- fallback, when given, runs instead of reporting an error if the file can't be played.
local function play(name, path, fallback)
  if loadedSounds[name] then
    noctalia.sound.play(name)
    speech.status = nil
    render()
    return
  end
  local function failed(err)
    log(`could not play {path}: {err}`)
    if fallback then
      fallback()
    else
      speech.status = "error"
      render()
    end
  end
  local accepted = noctalia.sound.load(name, path, function(ok, err)
    if ok then
      loadedSounds[name] = true
      noctalia.sound.play(name)
      speech.status = nil
      render()
    else
      failed(err)
    end
  end)
  if not accepted then
    failed("load was not accepted")
  end
end

local function speakLocally(word)
  local dir = helper.cacheDir()
  if dir == nil or not noctalia.commandExists("espeak-ng") then
    speech.status = "error"
    render()
    return
  end
  local path = `{dir}/espeak-{term.hash(word)}.wav`
  local name = `espeak-{term.hash(word)}`
  if loadedSounds[name] or noctalia.fileExists(path) then
    play(name, path)
    return
  end
  speech.status = "loading"
  render()
  noctalia.runAsync({ "espeak-ng", "-v", "en-us", "-w", path, "--", word }, function(outcome)
    if outcome.exitCode == 0 then
      play(name, path)
    else
      log(`espeak-ng failed: {helper.firstLine(outcome.stderr)}`)
      speech.status = "error"
      render()
    end
  end)
end

local function speak(word)
  local wiktionary = found("wiktionary")
  local recording = wiktionary and wiktionary.audio
  local dir = helper.cacheDir()
  if recording == nil or dir == nil then
    speakLocally(word)
    return
  end
  local name = `wiktionary-{recording.file}`
  local path = `{dir}/audio-{recording.file}`
  -- If the recording is out of reach or unreadable, the local voice still works.
  local function fallback()
    speakLocally(word)
  end
  if loadedSounds[name] or noctalia.fileExists(path) then
    play(name, path, fallback)
    return
  end
  speech.status = "loading"
  render()
  local started = noctalia.download(recording.url, path, function(ok)
    if ok then
      play(name, path, fallback)
    else
      log(`could not download {recording.url}`)
      fallback()
    end
  end)
  if not started then
    fallback()
  end
end

-- ── Building blocks ──────────────────────────────────────────────────────────

local function muted(text, size, props)
  local p = props or {}
  p.text = text
  p.fontSize = size or 13
  p.color = p.color or "on_surface_variant"
  p.maxWidth = p.maxWidth or TEXT_W
  return ui.label(p)
end

local function body(text, size, props)
  local p = props or {}
  p.text = text
  p.fontSize = size or 14
  p.color = p.color or "on_surface"
  p.maxWidth = p.maxWidth or TEXT_W
  return ui.label(p)
end

-- An uppercase caption standing in for the small caps of the macOS popover.
local function caption(text, props)
  local p = props or {}
  p.text = string.upper(text)
  p.fontSize = p.fontSize or 11
  p.fontWeight = "bold"
  p.color = p.color or "on_surface_variant"
  return ui.label(p)
end

local function link(key, text, onClick, size)
  return ui.row({
    key = key,
    paddingH = 3,
    radius = 4,
    fill = if hovered == key then "primary/0.12" else nil,
    onClick = onClick,
    onHover = function(state)
      local next = if state == "true" then key else nil
      if hovered ~= next and (next ~= nil or hovered == key) then
        hovered = next
        render()
      end
    end,
  }, {
    ui.label({ text = text, fontSize = size or 13, color = "primary" }),
  })
end

-- Words laid out in lines like wrapped text. Labels do not wrap as a group, so widths are
-- estimated from the character count, which is close enough for the system font.
local function wordFlow(keyPrefix, words)
  local lines, line, width = {}, {}, 0
  for i, word in words do
    local text = if i < #words then word .. "," else word
    local estimate = (utf8.len(text) or #text) * 7.4 + 12
    if width + estimate > TEXT_W and #line > 0 then
      table.insert(lines, ui.row({ key = `{keyPrefix}-line{#lines}`, gap = 2 }, line))
      line, width = {}, 0
    end
    table.insert(line, link(`{keyPrefix}-{i}`, text, function()
      lookup(word, true)
    end))
    width += estimate
  end
  if #line > 0 then
    table.insert(lines, ui.row({ key = `{keyPrefix}-line{#lines}`, gap = 2 }, line))
  end
  return ui.column({ gap = 2 }, lines)
end

local function showAll(key, count, noun)
  return link(`{key}-more`, tr(`panel.show_all_{noun}`, { count = count }), function()
    expanded[key] = true
    render()
  end, 12)
end

local function sectionHeader(titleKey, source)
  return ui.row({ align = "center" }, {
    caption(tr(titleKey)),
    ui.spacer({ flexGrow = 1 }),
    ui.label({ text = source or "", fontSize = 11, color = "on_surface_variant/0.75" }),
  })
end

local function errorText(source, data)
  local name = tr(`sources.{source}`)
  if data.error == "offline" then
    return tr("errors.offline", { source = name })
  elseif data.error == "network" then
    return tr("errors.network", { source = name })
  elseif data.error == "missing" then
    return tr("errors.wordnet_missing")
  elseif data.error == "spawn" then
    return tr("errors.spawn")
  elseif data.error == "timeout" then
    return tr("errors.timeout", { source = name })
  elseif data.error == "partial" then
    return tr("errors.partial", { source = name })
  end
  local detail = data.message or ""
  if detail == "" then
    detail = data.error or "?"
  end
  return tr("errors.failed", { source = name, detail = detail })
end

local function errorRow(key, source, data)
  local children = {
    ui.glyph({ name = if data.error == "offline" or data.error == "network" then "cloud-off" else "alert-circle", size = 14, color = "on_surface_variant" }),
    muted(errorText(source, data), 12, { maxWidth = TEXT_W - 60, flexGrow = 1 }),
  }
  if data.error == "network" or data.error == "timeout" or data.error == "helper" or data.error == "spawn" or data.error == "partial" then
    table.insert(children, link(`{key}-retry`, tr("panel.retry"), function()
      cache[current.key] = nil
      lookup(current.term, false)
    end, 12))
  end
  return ui.row({ key = key, gap = 6, align = "center" }, children)
end

-- ── Header ───────────────────────────────────────────────────────────────────

local function searchBar()
  local children = {}
  if #history > 0 then
    table.insert(children, ui.button({
      key = "back",
      glyph = "chevron-left",
      variant = "ghost",
      controlSize = "sm",
      width = 32,
      tooltip = tr("panel.back", { word = history[#history] }),
      onClick = goBack,
    }))
  end
  table.insert(children, ui.input({
    key = `search-{inputRev}`,
    value = inputText,
    placeholder = tr("panel.search_placeholder"),
    controlSize = "sm",
    focus = true,
    flexGrow = 1,
    onChange = function(value)
      inputText = value
    end,
    onSubmit = function(value)
      lookup(value, current ~= nil)
    end,
  }))
  return ui.row({ key = "search", gap = 6, align = "center" }, children)
end

local function headword()
  local wiktionary = found("wiktionary")
  local wordnet = found("wordnet")
  local word = (wiktionary and wiktionary.headword) or (wordnet and wordnet.headword) or current.term

  local titleRow = {
    ui.label({ text = word, fontSize = 26, fontWeight = "bold", color = "on_surface", maxWidth = TEXT_W - 44, flexGrow = 1 }),
  }
  local recording = wiktionary and wiktionary.audio
  if recording ~= nil or noctalia.commandExists("espeak-ng") then
    table.insert(titleRow, ui.button({
      key = "speak",
      glyph = if speech.status == "error" then "volume-off" else "volume",
      variant = "ghost",
      controlSize = "sm",
      width = 34,
      enabled = speech.status ~= "loading",
      tooltip = if speech.status == "error"
        then tr("panel.listen_failed")
        elseif recording ~= nil then tr("panel.listen_recording")
        else tr("panel.listen_voice"),
      onClick = function()
        speak(word)
      end,
    }))
  end

  local details = {}
  if wiktionary ~= nil then
    if type(wiktionary.syllables) == "string" and string.find(wiktionary.syllables, "·", 1, true) then
      table.insert(details, wiktionary.syllables)
    end
    for _, pronunciation in wiktionary.pronunciations or {} do
      if pronunciation.label ~= nil and pronunciation.label ~= "" then
        table.insert(details, `{pronunciation.label}  {pronunciation.ipa}`)
      else
        table.insert(details, pronunciation.ipa)
      end
    end
  end

  local children = { ui.row({ key = "title", align = "center", gap = 6 }, titleRow) }
  if #details > 0 then
    table.insert(children, muted(table.concat(details, "   |   "), 13, { key = "pronunciation" }))
  end
  return ui.column({ key = "headword", gap = 2 }, children)
end

-- ── Dictionary ───────────────────────────────────────────────────────────────

local function sense(key, number, entry)
  local lines = { body(entry.text, 14, { maxWidth = TEXT_W - NUMBER_W - 6 }) }
  for i, example in entry.examples or {} do
    table.insert(lines, muted(`“{example}”`, 13, { key = `ex{i}`, maxWidth = TEXT_W - NUMBER_W - 6 }))
  end
  for i, sub in entry.subsenses or {} do
    table.insert(lines, ui.row({ key = `sub{i}`, gap = 6, align = "start" }, {
      ui.label({ text = string.char(96 + i) .. ".", fontSize = 13, color = "on_surface_variant", width = 18 }),
      body(sub.text, 13, { maxWidth = TEXT_W - NUMBER_W - 30 }),
    }))
  end
  local column = ui.column({ gap = 3, flexGrow = 1 }, lines)
  if number == nil then
    return ui.row({ key = key }, { column })
  end
  return ui.row({ key = key, gap = 6, align = "start" }, {
    ui.label({ text = `{number}`, fontSize = 13, fontWeight = "bold", color = "on_surface", width = NUMBER_W - 6, textAlign = "end" }),
    column,
  })
end

local function partOfSpeech(source, index, group, headwordText)
  local key = `{source}-pos{index}`
  local label = group.pos
  if group.lemma ~= nil and string.lower(group.lemma) ~= string.lower(headwordText) then
    label ..= ` · {group.lemma}`
  end
  local children = { ui.label({ text = label, fontSize = 14, fontWeight = "bold", color = "on_surface" }) }
  local senses = group.senses or {}
  local limit = if expanded[key] then #senses else math.min(#senses, SENSES_SHOWN)
  for i = 1, limit do
    table.insert(children, sense(`s{i}`, if #senses > 1 then i else nil, senses[i]))
  end
  if limit < #senses then
    table.insert(children, showAll(key, #senses, "senses"))
  end
  return ui.column({ key = key, gap = 6 }, children)
end

local function dictionarySection(source)
  local data = result(source)
  if data == nil then
    return nil
  end
  if data.ok ~= true then
    -- WordNet is optional with both dictionaries on; say it is missing only when it is the
    -- only dictionary asked for.
    if data.error == "missing" and noctalia.getConfig("dictionaries") ~= "wordnet" then
      return nil
    end
    return ui.column({ key = `dict-{source}`, gap = 8 }, {
      sectionHeader("sections.dictionary", tr(`sources.{source}`)),
      errorRow(`dict-{source}-error`, source, data),
    })
  end
  if data.found ~= true then
    return nil
  end
  local children = { sectionHeader("sections.dictionary", data.label) }
  for i, group in data.groups or {} do
    table.insert(children, partOfSpeech(source, i, group, data.headword or current.term))
  end
  if data.origin ~= nil and #data.origin > 0 then
    local origin = { caption(tr("panel.origin"), { fontSize = 10 }) }
    for i, paragraph in data.origin do
      table.insert(origin, body(paragraph, 13, { key = `o{i}` }))
    end
    table.insert(children, ui.column({ key = "origin", gap = 3 }, origin))
  end
  if data.partial ~= nil then
    table.insert(children, errorRow(`dict-{source}-partial`, source, { error = "partial" }))
  end
  return ui.column({ key = `dict-{source}`, gap = 10 }, children)
end

-- ── Thesaurus ────────────────────────────────────────────────────────────────

local function thesaurusSection()
  local data = result("thesaurus")
  if data == nil then
    return nil
  end
  local source = if helper.hasWordnet() then "wordnet" else "wiktionary"
  if data.ok ~= true then
    return ui.column({ key = "thesaurus", gap = 8 }, {
      sectionHeader("sections.thesaurus", tr(`sources.{source}`)),
      errorRow("thesaurus-error", source, data),
    })
  end
  if data.found ~= true then
    return nil
  end
  local children = { sectionHeader("sections.thesaurus", data.label) }
  local groups = data.groups or {}
  local limit = if expanded.thesaurus then #groups else math.min(#groups, THESAURUS_SHOWN)
  local lastPos = nil
  for i = 1, limit do
    local group = groups[i]
    local block = {}
    if group.pos ~= lastPos then
      table.insert(block, ui.label({ text = group.pos, fontSize = 14, fontWeight = "bold", color = "on_surface" }))
      lastPos = group.pos
    end
    if group.sense ~= nil and group.sense ~= "" then
      table.insert(block, muted(group.sense, 12, { maxLines = 2 }))
    end
    if #group.synonyms > 0 then
      table.insert(block, wordFlow(`syn{i}`, group.synonyms))
    end
    if #group.antonyms > 0 then
      table.insert(block, ui.column({ key = "opposites", gap = 2 }, {
        caption(tr("panel.opposites"), { fontSize = 10 }),
        wordFlow(`ant{i}`, group.antonyms),
      }))
    end
    table.insert(children, ui.column({ key = `group{i}`, gap = 4 }, block))
  end
  if limit < #groups then
    table.insert(children, showAll("thesaurus", #groups, "groups"))
  end
  return ui.column({ key = "thesaurus", gap = 10 }, children)
end

-- ── Wikipedia ────────────────────────────────────────────────────────────────

local function wikipediaSection()
  local data = result("wikipedia")
  if data == nil then
    return nil
  end
  if data.ok ~= true then
    return ui.column({ key = "wikipedia", gap = 8 }, {
      sectionHeader("sections.wikipedia", ""),
      errorRow("wikipedia-error", "wikipedia", data),
    })
  end
  if data.found ~= true then
    return nil
  end
  local titleBlock = {
    ui.label({ text = data.title, fontSize = 15, fontWeight = "bold", color = "on_surface", maxWidth = TEXT_W - 86 }),
  }
  if data.description ~= "" then
    table.insert(titleBlock, muted(data.description, 12, { maxWidth = TEXT_W - 86, maxLines = 3 }))
  end
  local top = {}
  if type(data.thumbnail) == "string" and noctalia.fileExists(data.thumbnail) then
    table.insert(top, ui.image({ key = "thumb", path = data.thumbnail, width = 72, height = 72, radius = 8, fit = "cover" }))
  end
  table.insert(top, ui.column({ key = "title", gap = 2, flexGrow = 1 }, titleBlock))
  local children = {
    sectionHeader("sections.wikipedia", ""),
    ui.row({ key = "top", gap = 12, align = "center" }, top),
  }
  if data.disambiguation then
    table.insert(children, muted(tr("panel.disambiguation"), 13))
  elseif data.extract ~= "" then
    table.insert(children, body(data.extract, 13, { maxLines = 9 }))
  end
  return ui.column({ key = "wikipedia", gap = 8 }, children)
end

-- ── Panel ────────────────────────────────────────────────────────────────────

local function emptyState()
  local text = if emptyReason == "nothing_selected" then tr("panel.nothing_selected") else tr("panel.empty")
  return ui.column({ key = "empty", gap = 10, align = "center", paddingV = 28 }, {
    ui.glyph({ name = "book", size = 34, color = "on_surface_variant/0.6" }),
    muted(text, 13, { maxWidth = TEXT_W - 40, textAlign = "center" }),
  })
end

local function anythingShown()
  for _, data in current.results do
    if data.ok ~= true or data.found == true then
      if not (data.error == "missing" and noctalia.getConfig("dictionaries") ~= "wordnet") then
        return true
      end
    end
  end
  return false
end

local function footer()
  local buttons = {}
  local wiktionary = found("wiktionary")
  local wikipedia = found("wikipedia")
  if wiktionary ~= nil and wiktionary.url ~= nil then
    table.insert(buttons, ui.button({
      key = "open-wiktionary",
      text = tr("panel.open_wiktionary"),
      glyph = "external-link",
      variant = "ghost",
      controlSize = "sm",
      onClick = function()
        openUrl(wiktionary.url)
      end,
    }))
  end
  if wikipedia ~= nil and wikipedia.url ~= nil then
    table.insert(buttons, ui.button({
      key = "open-wikipedia",
      text = tr("panel.open_wikipedia"),
      glyph = "external-link",
      variant = "ghost",
      controlSize = "sm",
      onClick = function()
        openUrl(wikipedia.url)
      end,
    }))
  end
  if #buttons == 0 then
    return nil
  end
  table.insert(buttons, 2, ui.spacer({ key = "gap", flexGrow = 1 }))
  return ui.row({ key = "footer", align = "center" }, buttons)
end

local function separator(key)
  return ui.separator({ key = key, color = "outline_variant/0.6" })
end

function render()
  if not isOpen then
    return
  end
  local content = {}
  if current == nil then
    table.insert(content, emptyState())
  else
    table.insert(content, headword())
    local sections = {}
    local choice = noctalia.getConfig("dictionaries")
    if choice ~= "wiktionary" then
      table.insert(sections, dictionarySection("wordnet"))
    end
    if choice ~= "wordnet" then
      table.insert(sections, dictionarySection("wiktionary"))
    end
    table.insert(sections, thesaurusSection())
    table.insert(sections, wikipediaSection())
    for i = 1, 4 do
      local section = sections[i]
      if section ~= nil then
        table.insert(content, separator(`sep{i}`))
        table.insert(content, section)
      end
    end
    if current.running > 0 then
      table.insert(content, ui.row({ key = "loading", gap = 6, align = "center" }, {
        ui.glyph({ name = "loader-2", size = 13, color = "on_surface_variant" }),
        muted(tr("panel.looking_up"), 12),
      }))
    elseif not anythingShown() then
      table.insert(content, muted(tr("panel.no_results", { term = current.term }), 13, { key = "none" }))
    end
  end

  local children = {
    searchBar(),
    ui.scroll({ key = "body", gap = 12, flexGrow = 1 }, content),
  }
  local actions = if current ~= nil and current.running == 0 then footer() else nil
  if actions ~= nil then
    table.insert(children, separator("footer-sep"))
    table.insert(children, actions)
  end
  panel.render(ui.column({ gap = 10, flexGrow = 1 }, children))
end

local function handleRequest(pending)
  handledSeq = pending.seq or 0
  local requested = term.clean(pending.term)
  if requested ~= nil then
    lookup(requested, false)
    return
  end
  current = nil
  emptyReason = "nothing_selected"
  inputRev += 1
  inputText = ""
  render()
end

local function pendingRequest()
  local pending = noctalia.state.get("request")
  if type(pending) == "table" and (pending.seq or 0) > handledSeq then
    return pending
  end
  return nil
end

-- context is request.CONTEXT when the service, widget, or launcher asks for a lookup (the
-- term is in noctalia.state), a word from
-- `noctalia msg panel-open voltcrash/look-up:panel <word>`, or empty for a plain open.
-- The host calls onOpen again, without onClose, when an open panel gets a new context.
function onOpen(context)
  isOpen = true
  hovered = nil
  local pending = pendingRequest()
  if context == request.CONTEXT then
    if pending ~= nil then
      history = {}
      handleRequest(pending)
    else
      render()
    end
  elseif type(context) == "string" and term.clean(context) ~= nil then
    history = {}
    lookup(context, false)
  else
    render() -- reopened: show the last lookup
  end
end

-- Alt+Left goes Back, as in a browser.
function onKey(chord, pressed)
  if chord == "alt+Left" and pressed then
    goBack()
  end
end

function onClose()
  isOpen = false
end
