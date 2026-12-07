--!nonstrict
-- Prompt storage and the pure transforms the panel renders from.
local M = {}

local FORMAT_VERSION = 1

local function trim(value)
  return noctalia.string.trim(value or "")
end

local function sortKey(value)
  return string.lower(value or "")
end

local function newId()
  return "p-" .. tostring(noctalia.nowMs()) .. "-" .. tostring(math.random(10000, 99999))
end

local function normalize(raw, seen)
  if type(raw) ~= "table" then return nil end
  local prompt = {
    id = type(raw.id) == "string" and raw.id ~= "" and raw.id or newId(),
    title = trim(raw.title),
    category = trim(raw.category),
    subcategory = trim(raw.subcategory),
    text = type(raw.text) == "string" and raw.text or "",
    pinned = raw.pinned == true,
  }
  if prompt.category == "" then prompt.subcategory = "" end
  if prompt.title == "" or prompt.text == "" then return nil end
  while seen[prompt.id] do prompt.id = newId() end
  seen[prompt.id] = true
  return prompt
end

function M.path()
  local configured = trim(noctalia.getConfig("library_file"))
  if configured ~= "" then return noctalia.expandPath(configured) end
  local dir = noctalia.pluginDataDir()
  return dir and (dir .. "/prompts.json") or nil
end

-- What a load saw beyond the prompts, keyed by path, so a save writes the file
-- back without losing anything: the original records (unknown fields and
-- records the plugin cannot read included) and other top-level keys.
local loaded = {}

-- Noctalia decodes JSON null as nil, which drops object fields and cuts lists
-- short, so a null outside a string means the file cannot be saved unchanged.
local function hasNull(raw)
  local inString, escaped = false, false
  for i = 1, #raw do
    local byte = string.byte(raw, i)
    if inString then
      if escaped then escaped = false
      elseif byte == 92 then escaped = true -- backslash
      elseif byte == 34 then inString = false end -- quote
    elseif byte == 34 then
      inString = true
    elseif byte == 110 and string.sub(raw, i, i + 3) == "null" then
      return true
    end
  end
  return false
end

-- Noctalia encodes an empty table as an object, so empty lists would change.
local function hasEmptyTable(value)
  if type(value) ~= "table" then return false end
  if next(value) == nil then return true end
  for _, child in pairs(value) do
    if hasEmptyTable(child) then return true end
  end
  return false
end

local function holdsEmptyTable(container)
  for _, child in pairs(container) do
    if hasEmptyTable(child) then return true end
  end
  return false
end

-- Returns prompts, or nil and an error. A missing file is an empty library.
function M.load(path)
  if not path then return nil, noctalia.tr("errors.no_data_dir") end
  if not noctalia.fileExists(path) then loaded[path] = nil; return {}, nil end
  local raw, readError = noctalia.readFile(path)
  if not raw then return nil, readError end
  local decoded, decodeError = noctalia.json.decode(raw)
  if type(decoded) ~= "table" then
    return nil, noctalia.tr("errors.invalid_json", { error = tostring(decodeError or "") })
  end
  local list = decoded.prompts
  if type(list) ~= "table" then return nil, noctalia.tr("errors.missing_prompts") end
  local top = table.clone(decoded)
  top.prompts = nil
  local prompts, originals, unreadable, seen = {}, {}, {}, {}
  for _, item in ipairs(list) do
    local prompt = normalize(item, seen)
    if prompt then
      table.insert(prompts, prompt)
      originals[prompt.id] = item
    else
      table.insert(unreadable, item)
    end
  end
  loaded[path] = {
    top = top,
    originals = originals,
    unreadable = unreadable,
    readOnly = hasNull(raw) or holdsEmptyTable(top) or holdsEmptyTable(list),
  }
  return prompts, nil
end

-- Picks an unused sibling name; writeFile cannot create a file exclusively, so
-- a random name keeps the write off files that do not belong to the plugin.
local function temporaryPath(path)
  for _ = 1, 10 do
    local candidate = string.format("%s.%d-%d.tmp", path, noctalia.nowMs(), math.random(100000, 999999))
    if not noctalia.fileExists(candidate) then return candidate end
  end
  return nil
end

-- Writes atomically so an interrupted save never truncates the library.
-- Call load(path) first; save keeps what it saw and refuses files it cannot
-- write back unchanged.
function M.save(path, prompts)
  if not path then return false, noctalia.tr("errors.no_data_dir") end
  local previous = loaded[path] or { top = {}, originals = {}, unreadable = {} }
  if previous.readOnly then return false, noctalia.tr("errors.read_only") end
  local items = {}
  for _, prompt in ipairs(prompts) do
    local item = table.clone(previous.originals[prompt.id] or {})
    item.id, item.title, item.text = prompt.id, prompt.title, prompt.text
    item.category = prompt.category ~= "" and prompt.category or nil
    item.subcategory = prompt.subcategory ~= "" and prompt.subcategory or nil
    item.pinned = prompt.pinned or nil
    table.insert(items, item)
  end
  for _, item in ipairs(previous.unreadable) do table.insert(items, item) end
  local document = table.clone(previous.top)
  document.version, document.prompts = FORMAT_VERSION, items
  local encoded, encodeError = noctalia.json.encode(document, true)
  if not encoded then return false, encodeError end
  local temporary = temporaryPath(path)
  if not temporary then return false, "no free temporary file name" end
  local written, writeError = noctalia.writeFile(temporary, encoded .. "\n")
  if not written then noctalia.removeFile(temporary); return false, writeError end
  local renamed, renameError = noctalia.renameFile(temporary, path)
  if not renamed then noctalia.removeFile(temporary); return false, renameError end
  return true, nil
end

function M.upsert(prompts, prompt)
  local updated, replaced = {}, false
  for _, existing in ipairs(prompts) do
    if existing.id == prompt.id then
      table.insert(updated, prompt)
      replaced = true
    else
      table.insert(updated, existing)
    end
  end
  if not replaced then table.insert(updated, prompt) end
  return updated
end

function M.remove(prompts, id)
  local updated = {}
  for _, prompt in ipairs(prompts) do
    if prompt.id ~= id then table.insert(updated, prompt) end
  end
  return updated
end

function M.newPromptId()
  return newId()
end

function M.validate(form)
  local errors = {}
  if trim(form.title) == "" then errors.title = noctalia.tr("validation.title") end
  if trim(form.text) == "" then errors.text = noctalia.tr("validation.text") end
  if trim(form.category) == "" and trim(form.subcategory) ~= "" then
    errors.subcategory = noctalia.tr("validation.subcategory")
  end
  return errors
end

function M.fromForm(form)
  local category = trim(form.category)
  return {
    id = form.id,
    title = trim(form.title),
    category = category,
    subcategory = category ~= "" and trim(form.subcategory) or "",
    text = form.text,
    pinned = form.pinned == true,
  }
end

function M.pathLabel(prompt)
  if prompt.category == "" then return "" end
  if prompt.subcategory == "" then return prompt.category end
  return prompt.category .. " › " .. prompt.subcategory
end

local function byTitle(a, b)
  local left, right = sortKey(a.title), sortKey(b.title)
  if left == right then return a.id < b.id end
  return left < right
end

-- Flat list ordered by path, then title, so flattened view keeps groups together.
function M.flat(prompts)
  local list = table.clone(prompts)
  table.sort(list, function(a, b)
    local left, right = sortKey(M.pathLabel(a)), sortKey(M.pathLabel(b))
    if left ~= right then
      if left == "" then return false end
      if right == "" then return true end
      return left < right
    end
    return byTitle(a, b)
  end)
  return list
end

-- Fuzzy matches on title first, then path and text; best score first.
function M.search(prompts, query)
  local needle = trim(query)
  if needle == "" then return M.flat(prompts) end
  local scored = {}
  for _, prompt in ipairs(prompts) do
    local score = noctalia.fuzzyScore(needle, prompt.title)
    local pathScore = noctalia.fuzzyScore(needle, M.pathLabel(prompt))
    if pathScore and (not score or pathScore * 0.8 > score) then score = pathScore * 0.8 end
    if not score and string.find(string.lower(prompt.text), string.lower(needle), 1, true) then score = 0.01 end
    if score then table.insert(scored, { prompt = prompt, score = score }) end
  end
  table.sort(scored, function(a, b)
    if a.score == b.score then return byTitle(a.prompt, b.prompt) end
    return a.score > b.score
  end)
  local result = {}
  for _, entry in ipairs(scored) do table.insert(result, entry.prompt) end
  return result
end

-- Two-level tree: uncategorized prompts first, then categories with their own
-- prompts before subcategories.
function M.tree(prompts)
  local root, categories, index = {}, {}, {}
  for _, prompt in ipairs(prompts) do
    if prompt.category == "" then
      table.insert(root, prompt)
    else
      local category = index[prompt.category]
      if not category then
        category = { name = prompt.category, prompts = {}, subcategories = {}, subIndex = {}, count = 0 }
        index[prompt.category] = category
        table.insert(categories, category)
      end
      category.count += 1
      if prompt.subcategory == "" then
        table.insert(category.prompts, prompt)
      else
        local sub = category.subIndex[prompt.subcategory]
        if not sub then
          sub = { name = prompt.subcategory, prompts = {} }
          category.subIndex[prompt.subcategory] = sub
          table.insert(category.subcategories, sub)
        end
        table.insert(sub.prompts, prompt)
      end
    end
  end
  local byName = function(a, b) return sortKey(a.name) < sortKey(b.name) end
  table.sort(root, byTitle)
  table.sort(categories, byName)
  for _, category in ipairs(categories) do
    table.sort(category.prompts, byTitle)
    table.sort(category.subcategories, byName)
    for _, sub in ipairs(category.subcategories) do table.sort(sub.prompts, byTitle) end
    category.subIndex = nil
  end
  return { prompts = root, categories = categories }
end

function M.groupKeys(prompts)
  local keys = {}
  for _, prompt in ipairs(prompts) do
    if prompt.category ~= "" then
      keys["c:" .. prompt.category] = true
      if prompt.subcategory ~= "" then keys["s:" .. prompt.category .. "\0" .. prompt.subcategory] = true end
    end
  end
  return keys
end

function M.categoryNames(prompts)
  local names, seen = {}, {}
  for _, prompt in ipairs(prompts) do
    if prompt.category ~= "" and not seen[prompt.category] then
      seen[prompt.category] = true
      table.insert(names, prompt.category)
    end
  end
  table.sort(names, function(a, b) return sortKey(a) < sortKey(b) end)
  return names
end

-- Subcategory names per category, for the editor's dropdowns.
function M.subcategoryNames(prompts)
  local names, seen = {}, {}
  for _, prompt in ipairs(prompts) do
    if prompt.subcategory ~= "" then
      names[prompt.category] = names[prompt.category] or {}
      local key = prompt.category .. "\0" .. prompt.subcategory
      if not seen[key] then
        seen[key] = true
        table.insert(names[prompt.category], prompt.subcategory)
      end
    end
  end
  for _, list in pairs(names) do
    table.sort(list, function(a, b) return sortKey(a) < sortKey(b) end)
  end
  return names
end

function M.byId(prompts, ids)
  local index, result = {}, {}
  for _, prompt in ipairs(prompts) do index[prompt.id] = prompt end
  for _, id in ipairs(ids or {}) do
    if index[id] then table.insert(result, index[id]) end
  end
  return result
end

return M
