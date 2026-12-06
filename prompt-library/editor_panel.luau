--!nonstrict
-- Add/edit form in its own panel, so the text area keeps arrow keys and
-- Shift+Enter that the library panel captures for list navigation.
local library = require("./library.luau")
local editor = require("./editor.luau")
local tr = noctalia.tr

local form, sequence = nil, 0
local render

local function backToLibrary(expandPrompt)
  if expandPrompt and expandPrompt.category ~= "" then
    local view = noctalia.state.get("return_view") or {}
    local keys = view.expanded or {}
    table.insert(keys, "c:" .. expandPrompt.category)
    if expandPrompt.subcategory ~= "" then
      table.insert(keys, "s:" .. expandPrompt.category .. "\0" .. expandPrompt.subcategory)
    end
    view.expanded = keys
    noctalia.state.set("return_view", view)
  end
  noctalia.togglePanel("ghillb/prompt-library:library")
end

-- Re-reads the file before writing, so a save never drops changes made since
-- the form opened, and refuses to overwrite a library it cannot parse.
local function writeWith(change)
  local path = library.path()
  local prompts, err = library.load(path)
  if not prompts then return false, err end
  return library.save(path, change(prompts))
end

local function save()
  form.errors = library.validate(form)
  if next(form.errors) ~= nil then render(); return end
  local prompt = library.fromForm(form)
  local ok, err = writeWith(function(prompts) return library.upsert(prompts, prompt) end)
  if not ok then form.error = tr("errors.save_failed", { error = tostring(err) }); render(); return end
  backToLibrary(prompt)
end

local function delete()
  local ok, err = writeWith(function(prompts) return library.remove(prompts, form.id) end)
  if not ok then form.error = tr("errors.save_failed", { error = tostring(err) }); render(); return end
  backToLibrary(nil)
end

function render()
  if not form then return end
  panel.render(editor.render(form, {
    changed = function() render() end,
    cancel = function() backToLibrary(nil) end,
    save = save,
    delete = function() form.confirmDelete = true; render() end,
    cancelDelete = function() form.confirmDelete = nil; render() end,
    confirmDelete = delete,
  }))
end

function onOpen()
  -- A request is used once, so opening the editor directly adds a new prompt.
  local request = noctalia.state.get("edit_request") or {}
  noctalia.state.set("edit_request", nil)
  local prompts, err = library.load(library.path())
  local existing = nil
  for _, prompt in ipairs(prompts or {}) do
    if prompt.id == request.id then existing = prompt end
  end
  sequence += 1
  form = {
    session = tostring(sequence), existing = existing ~= nil, id = existing and existing.id or library.newPromptId(),
    title = existing and existing.title or "", category = existing and existing.category or "",
    subcategory = existing and existing.subcategory or "", text = existing and existing.text or "",
    pinned = existing and existing.pinned or false, categories = library.categoryNames(prompts or {}),
    subcategories = library.subcategoryNames(prompts or {}), errors = {},
    error = err and tr("errors.save_failed", { error = tostring(err) }) or nil,
  }
  render()
end
