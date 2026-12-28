-- Panel: Todo.txt task list. Add (input + Enter), Complete/Return (toggle "x").
--
-- File refresh: the panel ticks via update() every update interval. Each tick we
-- re-read the file and compare content to the model; on a change we re-parse and
-- re-render. No update_interval exists in the manifest, so the host's fixed
-- tick + a content comparison (the mtime proxy) is the refresh mechanism.
--
-- Safety: every mutation re-reads the file and verifies the model reflects the
-- current content (fresh == model.content) before writing. If the file changed
-- since the last render we abort the action and re-render so the UI is fresh
-- (line numbers can't go stale).

local M = require("./lib/parse.luau")

local panelPath = noctalia.expandPath(noctalia.getConfig("file") or "~/Tasks.todotxt")

local model = {
  content    = nil,
  tasks      = {},
  open       = 0,
  total      = 0,
  taskByLine = {},
}
local inputText  = ""
local addCounter = 0
local isOpen     = false

local function readContent()
  if not noctalia.fileExists(panelPath) then return nil end
  local content = noctalia.readFile(panelPath)
  if not content then return "" end
  return content:gsub("\r\n", "\n"):gsub("\r", "\n")
end

local function rebuild()
  local tasks, open, total = M.parse(model.content)

  -- Sink completed tasks to the bottom: open tasks first, then done tasks,
  -- each group kept in file (line) order. t.line still points at the real
  -- file line, so toggling stays correct regardless of display order.
  local ordered, done = {}, {}
  for _, t in ipairs(tasks) do
    if t.done then
      table.insert(done, t)
    else
      table.insert(ordered, t)
    end
  end
  for _, t in ipairs(done) do
    table.insert(ordered, t)
  end

  model.tasks    = ordered
  model.open     = open
  model.total    = total
  model.taskByLine = {}
  for _, t in ipairs(ordered) do
    model.taskByLine[t.line] = t
  end
end

-- Read the fresh file; if it differs from the model, adopt it and mark dirty.
local function refresh()
  local fresh = readContent()
  local changed = (fresh ~= model.content)
  if changed then
    model.content = fresh
    rebuild()
  end
  return changed
end

-- Returns true when the model matches the current file (safe to mutate),
-- refreshing the model (and returning false) if the file changed.
local function isCurrent()
  local fresh = readContent()
  if fresh ~= model.content then
    model.content = fresh
    rebuild()
    return false
  end
  return true
end

-- Build and apply the full UI tree.
local function render()
  local fileExists = (model.content ~= nil)
  local open, total = model.open, model.total

  -- Read the setting fresh each render so a change in Noctalia's settings is
  -- reflected as soon as the panel re-renders (open, tick, add, or toggle).
  local hideCompleted = (noctalia.getConfig("hide_completed") == true)
  local hideOpenFile = (noctalia.getConfig("hide_open_file") == true)
local openPrefix = (noctalia.getConfig("open_prefix") or "open: "):gsub("%%", "%%%%")

  local rows = {}

  local function taskRow(t)
    local lineNum = t.line
    return ui.row({
      key     = "task-" .. lineNum,
      gap     = 8,
      padding = 4,
      align   = "center",
    }, {
      ui.label({
        text     = t.text,
        flexGrow = 1,
      }),
      ui.button({
        text        = t.done and "Return" or "Done",
        controlSize = "sm",
        tooltip     = t.done and "Return to active" or "Mark done",
        onClick     = function() onToggle(lineNum) end,
      }),
    })
  end

  -- model.tasks is already sorted: open first, done second.
  for i = 1, model.open do
    table.insert(rows, taskRow(model.tasks[i]))
  end

  -- The completed section (and its separator) only appears when the user has
  -- not enabled 'Hide completed'.
  if not hideCompleted then
    -- Separator marks the completed section (only shown when both groups are non-empty).
    if open > 0 and total > open then
      table.insert(rows, ui.separator({ orientation = "horizontal" }))
    end
    for i = model.open + 1, total do
      table.insert(rows, taskRow(model.tasks[i]))
    end
  end

  if #rows == 0 then
    local msg
    if not fileExists then
      if hideOpenFile then
        msg = "Tasks.todotxt not found. Unhide the 'Open file' button in settings to create it, or create the file manually."
      else
        msg = "Tasks.todotxt not found. Press Open file to create it."
      end
    elseif hideCompleted and open == 0 and total > 0 then
      msg = "No open tasks. Turn off 'Hide completed' to show completed tasks."
    else
      msg = "No tasks yet. Type one below and press Enter."
    end
    table.insert(rows, ui.label({ text = msg }))
  end

  -- Bottom row: path label + "Open file" button.
  -- When 'hide_open_file' is on, hide the whole bottom row (path + button).
  local bottomRow
  if not hideOpenFile then
    bottomRow = {
      ui.label({ text = panelPath }),
      ui.button({
        text    = "Open file",
        onClick = function()
          if not fileExists then
            -- create an empty file so an editor can open it
            noctalia.writeFile(panelPath, "")
            model.content = ""
            rebuild()
          end
          noctalia.openPath(panelPath)
        end,
      }),
    }
  end

  local children = {
    ui.row({ gap = 12, justify = "space_between" }, {
      ui.label({ text = "Tasks", fontSize = 16, fontWeight = "bold", color = "primary" }),
      ui.label({ text = (openPrefix .. "%d / %d"):format(open, total) }),
    }),

    -- Uncontrolled input: stable `key` keeps the user's text across renders;
    -- bumping addCounter on add creates a fresh (empty) input = "clear after add".
    ui.input({
      key           = "add-input-" .. addCounter,
      placeholder   = "Add a task and press Enter",
      submitOnEnter = true,
      onChange      = function(text) inputText = text end,
      onSubmit      = function(text) onAdd(text or inputText or "") end,
    }),

    ui.scroll({
      flexGrow = 1,
      gap = 16,
      align = "stretch",
    }, rows),

  }

  if bottomRow then
    table.insert(children, ui.row({ gap = 8, justify = "space_between" }, bottomRow))
  end

  local tree = ui.column({ gap = 12, padding = 14 }, children)

  panel.render(tree)
end

-- Complete a task (add "x ") or return it (remove "x ") on the given file line.
function onToggle(lineNum)
  if not isCurrent() then render() return end
  model.content = M.toggleDone(model.content, lineNum)
  noctalia.writeFile(panelPath, model.content)
  rebuild()
  render()
end

-- Append a new task from the input text.
function onAdd(text)
  local text = (text or inputText or ""):match("^%s*(.-)%s*$") or ""
  if text == "" then return end
  if not isCurrent() then render() return end

  model.content = M.append(model.content, text)
  noctalia.writeFile(panelPath, model.content)
  addCounter = addCounter + 1 -- fresh (empty) input for the next task
  rebuild()
  render()
end

-- Panel lifecycle.
function onOpen(context)
  isOpen = true
  refresh()
  render()
end

function onClose()
  isOpen = false
end

-- Tick (only while the panel is open).
function update()
  if not isOpen then return end
  if refresh() then
    render()
  end
end

-- Initial load (runs when the plugin enables, not when the panel opens).
model.content = readContent()
rebuild()
