--!nonstrict
local Model = require("./model.luau")
local Store = require("./store.luau")
local Board = require("./views/board.luau")
local Detail = require("./views/detail.luau")
local List = require("./views/list.luau")
local Transfer = require("./transfer.luau")
local TransferView = require("./views/transfer.luau")

-- update() runs once per second; the description saves after this many quiet ticks.
local AUTOSAVE_IDLE_TICKS = 2
-- Each failed save notifies, so the next automatic try waits longer.
local RETRY_TICKS = 30
local DEFAULT_TRANSFER_PATH = "~/llkanban-export.json"

local workspace = nil
local index = nil
local closeButton = true
local state = {
  editing = nil,
  inputRev = 0,
  force = false,
  openTaskId = nil,
  detailMode = "preview",
  detailFocus = "subtask",
  view = "board",
  query = "",
  allWorkspaces = false,
  transferPath = DEFAULT_TRANSFER_PATH,
  transferStatus = nil,
  -- Why the export needs a second click, or nil.
  exportWarning = nil,
  wipeConfirmed = false,
  -- Task ids picked in the column being selected, as a set.
  selected = {},
  confirmDelete = false,
  -- Closed columns whose hidden tasks are shown for now.
  revealed = {},
  -- Ids of the task and subtask to scroll into view.
  revealTask = nil,
  revealSubtask = nil,
}
-- Workspaces other than the active one, loaded when the list needs them.
local others = {}
local actions = {}
local detailDirty = false
local idleTicks = 0
local saveCount = 0

local function notifyFailure()
  noctalia.notify(noctalia.tr("board.save_failed"))
end

local function notifyLoadFailure(id)
  local name = id
  for _, entry in ipairs(index.workspaces) do
    if entry.id == id then
      name = entry.name
    end
  end
  noctalia.notifyError(noctalia.tr("board.title"), string.format(noctalia.tr("board.load_failed"), name, id .. ".json"))
end

local function publishChange()
  saveCount += 1
  noctalia.state.set("data_rev", string.format("%d:%d", noctalia.nowMs(), saveCount))
end

local function persist()
  if not Store.saveWorkspace(workspace) then
    idleTicks = AUTOSAVE_IDLE_TICKS - RETRY_TICKS
    notifyFailure()
    return
  end
  detailDirty = false
  publishChange()
end

local function flushDetail()
  if detailDirty then
    persist()
  end
end

local function persistIndex()
  if not Store.saveIndex(index) then
    notifyFailure()
    return false
  end
  publishChange()
  return true
end

local function createWorkspace(name)
  local columnIds = { Store.newId("c"), Store.newId("c"), Store.newId("c") }
  return Model.newWorkspace(Store.newId("ws"), name, columnIds)
end

local function rebuildIndex()
  if Store.indexExists() then
    local kept = Store.setIndexAside()
    local message = kept and string.format(noctalia.tr("board.index_recovered"), kept) or noctalia.tr("board.index_locked")
    noctalia.notifyError(noctalia.tr("board.title"), message)
  end
  local recovered = Store.recoverIndex()
  local legacy = Store.adoptLegacy()
  if legacy == nil then
    return recovered
  end
  if recovered == nil then
    return Model.newIndex(legacy.id, legacy.name)
  end
  Model.addEntry(recovered, legacy.id, legacy.name)
  return recovered
end

-- Tries the active workspace first, then the rest in order. An entry is only
-- dropped when its file is gone; one that cannot be read stays listed.
local function loadFirstReadable()
  local ids = { index.active }
  for _, entry in ipairs(index.workspaces) do
    if entry.id ~= index.active then
      ids[#ids + 1] = entry.id
    end
  end
  for _, id in ipairs(ids) do
    local loaded = Store.loadWorkspace(id)
    if loaded ~= nil then
      index.active = id
      return loaded
    end
    if Store.workspaceExists(id) then
      notifyLoadFailure(id)
    else
      Model.removeEntry(index, id)
    end
  end
  return nil
end

local function bootstrap()
  index = Store.loadIndex()
  local changed = index == nil
  if index == nil then
    index = rebuildIndex() or { version = 1, workspaces = {} }
  end
  local active, count = index.active, #index.workspaces
  workspace = loadFirstReadable()
  if workspace == nil then
    workspace = createWorkspace(noctalia.tr("board.default_workspace"))
    persist()
    Model.addEntry(index, workspace.id, workspace.name)
  end
  if changed or index.active ~= active or #index.workspaces ~= count then
    persistIndex()
  end
end

local function loadOthers()
  others = {}
  if not state.allWorkspaces then
    return
  end
  for _, entry in ipairs(index.workspaces) do
    if entry.id ~= workspace.id then
      others[entry.id] = Store.loadWorkspace(entry.id)
    end
  end
end

local function listedWorkspaces()
  if not state.allWorkspaces then
    return { workspace }
  end
  local list = {}
  for _, entry in ipairs(index.workspaces) do
    local listed = entry.id == workspace.id and workspace or others[entry.id]
    if listed ~= nil then
      list[#list + 1] = listed
    end
  end
  return list
end

function render()
  state.force = noctalia.getConfig("force_delete") == true
  local task = state.openTaskId and Model.findTask(workspace, state.openTaskId)
  if task then
    panel.render(Detail.render(workspace, task, state, actions))
    return
  end
  state.openTaskId = nil
  if state.view == "list" then
    local rows = Model.listTasks(listedWorkspaces(), state.query)
    panel.render(List.render(rows, state, actions, closeButton))
    return
  end
  if state.view == "transfer" then
    panel.render(TransferView.render(state, actions, closeButton))
    return
  end
  panel.render(Board.render(index, workspace, state, actions, closeButton))
end

local function finish(changed)
  state.editing = nil
  if changed then
    persist()
  end
  render()
end

function actions.close()
  panel.close()
end

function actions.beginEdit(kind, id)
  state.editing = { kind = kind, id = id }
  render()
end

function actions.cancel()
  finish(false)
end

function actions.showList()
  state.view = "list"
  loadOthers()
  finish(false)
end

function actions.showBoard()
  state.view = "board"
  finish(false)
end

function actions.showTransfer()
  state.view = "transfer"
  state.transferStatus = nil
  state.exportWarning = nil
  state.wipeConfirmed = false
  finish(false)
end

function actions.setTransferPath(text)
  state.transferPath = text
  if state.exportWarning ~= nil then
    state.exportWarning = nil
    render()
  end
end

local function reportTransfer(failed, text)
  state.exportWarning = nil
  state.transferStatus = { failed = failed, text = text }
  render()
end

-- Relative paths would resolve against the plugin directory, so only absolute and ~/ paths are accepted.
local function transferPath()
  local path = string.match(state.transferPath, "^%s*(.-)%s*$")
  if string.sub(path, 1, 1) ~= "/" and string.sub(path, 1, 2) ~= "~/" then
    reportTransfer(true, noctalia.tr("transfer.error_path"))
    return nil
  end
  return noctalia.expandPath(path)
end

-- Write-then-rename, so a failed export leaves the previous backup intact.
local function writeExport(path, encoded)
  local tmp = path .. ".tmp"
  local ok, err = noctalia.writeFile(tmp, encoded)
  if ok then
    ok, err = noctalia.renameFile(tmp, path)
  end
  if not ok then
    noctalia.removeFile(tmp)
  end
  return ok, err
end

local function exportTo(path, confirmed)
  local all, unreadable = {}, {}
  for _, entry in ipairs(index.workspaces) do
    local listed = entry.id == workspace.id and workspace or Store.loadWorkspace(entry.id)
    if listed ~= nil then
      all[#all + 1] = listed
    else
      unreadable[#unreadable + 1] = entry.name
    end
  end
  local skipped = table.concat(unreadable, ", ")

  local warnings = {}
  if noctalia.fileExists(path) then
    warnings[#warnings + 1] = string.format(noctalia.tr("transfer.export_exists"), path)
  end
  if #unreadable > 0 then
    warnings[#warnings + 1] = string.format(noctalia.tr("transfer.export_skips"), skipped)
  end
  if #warnings > 0 and not confirmed then
    state.transferStatus = nil
    state.exportWarning = table.concat(warnings, " ")
    render()
    return
  end

  local encoded = Transfer.encode(all)
  local ok, err = false, nil
  if encoded ~= nil then
    ok, err = writeExport(path, encoded)
  end
  if not ok then
    reportTransfer(true, string.format(noctalia.tr("transfer.error_write"), err or path))
  elseif #unreadable > 0 then
    reportTransfer(true, noctalia.trp("transfer.exported_partly", #all, { path = path, skipped = skipped }))
  else
    reportTransfer(false, noctalia.trp("transfer.exported", #all, { path = path }))
  end
end

function actions.exportData()
  local path = transferPath()
  if path ~= nil then
    exportTo(path, false)
  end
end

function actions.confirmExport()
  local path = transferPath()
  if path ~= nil then
    exportTo(path, true)
  end
end

function actions.cancelExport()
  state.exportWarning = nil
  render()
end

function actions.importData()
  local path = transferPath()
  if path == nil then
    return
  end
  local info, infoErr = noctalia.fileInfo(path)
  if info == nil or info.isDir then
    reportTransfer(true, string.format(noctalia.tr("transfer.error_read"), infoErr or path))
    return
  end
  if info.size > Transfer.MAX_BYTES then
    reportTransfer(true, string.format(noctalia.tr("transfer.error_size"), Transfer.MAX_BYTES // (1024 * 1024)))
    return
  end
  local raw, err = noctalia.readFile(path)
  if raw == nil then
    reportTransfer(true, string.format(noctalia.tr("transfer.error_read"), err or path))
    return
  end
  local imported, reason = Transfer.decode(raw)
  if imported == nil then
    reportTransfer(true, noctalia.tr(reason))
    return
  end

  local takenNames = {}
  for _, entry in ipairs(index.workspaces) do
    takenNames[entry.name] = true
  end
  local active = index.active
  local added, tasks = 0, 0
  for _, source in ipairs(imported) do
    local adopted = Transfer.adopt(source, Store.newId, takenNames)
    if not Store.saveWorkspace(adopted) then
      break
    end
    Model.addEntry(index, adopted.id, adopted.name)
    index.active = active
    added += 1
    tasks += #adopted.tasks
  end
  local listed = added == 0 or persistIndex()
  if added < #imported or not listed then
    reportTransfer(true, noctalia.tr("board.save_failed"))
    return
  end
  reportTransfer(false, noctalia.trp("transfer.imported", added, { tasks = noctalia.trp("transfer.task_count", tasks) }))
end

function actions.setWipeConfirm(text)
  local confirmed = string.lower(string.match(text, "^%s*(.-)%s*$")) == string.lower(noctalia.tr("transfer.wipe_word"))
  if confirmed ~= state.wipeConfirmed then
    state.wipeConfirmed = confirmed
    render()
  end
end

function actions.wipeAll()
  if not state.wipeConfirmed then
    return
  end
  for _, entry in ipairs(index.workspaces) do
    Store.deleteWorkspace(entry.id)
  end
  workspace = createWorkspace(noctalia.tr("board.default_workspace"))
  index = Model.newIndex(workspace.id, workspace.name)
  others = {}
  persist()
  persistIndex()
  state.wipeConfirmed = false
  state.inputRev += 1
  reportTransfer(false, noctalia.tr("transfer.wiped"))
end

function actions.setQuery(text)
  state.query = text
  render()
end

function actions.setAllWorkspaces(value)
  state.allWorkspaces = value == "true"
  loadOthers()
  render()
end

-- The description opens ready to type; it only takes the cursor when it is empty.
local function beginDetail(taskId)
  local task = Model.findTask(workspace, taskId)
  state.openTaskId = taskId
  state.revealTask = taskId
  state.revealSubtask = nil
  state.detailMode = "edit"
  state.detailFocus = task.detail == "" and "description" or "subtask"
  state.inputRev += 1
end

function actions.openListedTask(workspaceId, taskId)
  if workspaceId ~= workspace.id then
    local target = others[workspaceId] or Store.loadWorkspace(workspaceId)
    if target == nil then
      notifyLoadFailure(workspaceId)
      return
    end
    -- The list still shows the workspace being left.
    others[workspace.id] = workspace
    workspace = target
    index.active = workspaceId
    persistIndex()
  end
  beginDetail(taskId)
  finish(false)
end

function actions.openTask(id)
  beginDetail(id)
  finish(false)
end

function actions.closeTask()
  flushDetail()
  state.openTaskId = nil
  state.inputRev += 1
  finish(false)
end

local function currentTask()
  return Model.findTask(workspace, state.openTaskId)
end

function actions.addSubtask(text)
  local title = Model.cleanTitle(text)
  if title == nil then
    return
  end
  state.revealSubtask = Store.newId("s")
  Model.addSubtask(currentTask(), state.revealSubtask, title)
  state.detailFocus = "subtask"
  state.inputRev += 1
  finish(true)
end

function actions.editDetail(text)
  local task = currentTask()
  if task ~= nil then
    Model.setDetail(task, text)
    detailDirty = true
    idleTicks = 0
  end
end

function actions.saveDetail(text)
  actions.editDetail(text)
  flushDetail()
end

function actions.toggleDetailMode()
  flushDetail()
  state.detailMode = state.detailMode == "edit" and "preview" or "edit"
  state.detailFocus = state.detailMode == "edit" and "description" or "subtask"
  finish(false)
end

-- position is the 0-based index reported by the column select.
function actions.moveTaskTo(position)
  local column = workspace.columns[(tonumber(position) or -1) + 1]
  local task = currentTask()
  if column == nil or task == nil or column.id == task.columnId then
    return
  end
  finish(Model.moveTask(workspace, task.id, column.id, nil))
end

function actions.shiftTask(delta)
  finish(Model.shiftTask(workspace, state.openTaskId, delta))
end

function actions.setSubtaskDone(id, done)
  finish(Model.setSubtaskDone(currentTask(), id, done))
end

function actions.renameSubtask(id, text)
  local title = Model.cleanTitle(text)
  finish(title ~= nil and Model.renameSubtask(currentTask(), id, title))
end

function actions.deleteSubtask(id)
  finish(Model.deleteSubtask(currentTask(), id))
end

function actions.deleteOpenTask()
  local deleted = Model.deleteTask(workspace, state.openTaskId)
  state.openTaskId = nil
  state.inputRev += 1
  finish(deleted)
end

function actions.deleteColumn(id)
  finish(Model.deleteColumn(workspace, id, state.force))
end

function actions.switchWorkspace(id)
  if id == index.active then
    return
  end
  local target = Store.loadWorkspace(id)
  if target == nil then
    notifyLoadFailure(id)
    return
  end
  workspace = target
  index.active = id
  persistIndex()
  state.inputRev += 1
  finish(false)
end

function actions.addWorkspace(text)
  local name = Model.cleanTitle(text)
  if name == nil then
    finish(false)
    return
  end
  workspace = createWorkspace(name)
  persist()
  Model.addEntry(index, workspace.id, workspace.name)
  persistIndex()
  state.inputRev += 1
  finish(false)
end

function actions.renameWorkspace(text)
  local name = Model.cleanTitle(text)
  if name ~= nil then
    workspace.name = name
    Model.renameEntry(index, workspace.id, name)
    persist()
    persistIndex()
  end
  finish(false)
end

function actions.deleteWorkspace()
  if (#workspace.tasks > 0 and not state.force) or #index.workspaces <= 1 then
    return
  end
  local removed = workspace.id
  Model.removeEntry(index, removed)
  Store.deleteWorkspace(removed)
  persistIndex()
  workspace = Store.loadWorkspace(index.active)
  if workspace == nil then
    bootstrap()
  end
  state.inputRev += 1
  finish(false)
end

function actions.addTask(text)
  local title = Model.cleanTitle(text)
  if title == nil then
    return
  end
  state.revealTask = Store.newId("t")
  Model.addTask(workspace, workspace.columns[1].id, title, state.revealTask)
  state.inputRev += 1
  finish(true)
end

function actions.renameTask(id, text)
  local title = Model.cleanTitle(text)
  finish(title ~= nil and Model.renameTask(workspace, id, title))
end

function actions.addColumn(text)
  local name = Model.cleanTitle(text)
  if name ~= nil then
    Model.addColumn(workspace, Store.newId("c"), name)
  end
  finish(name ~= nil)
end

function actions.renameColumn(id, text)
  local name = Model.cleanTitle(text)
  finish(name ~= nil and Model.renameColumn(workspace, id, name))
end

function actions.setColumnClosed(id, closed)
  if Model.setColumnClosed(workspace, id, closed) then
    persist()
  end
  render()
end

function actions.beginSelect(columnId)
  state.selected = {}
  state.confirmDelete = false
  actions.beginEdit("select", columnId)
end

function actions.toggleSelected(taskId)
  state.selected[taskId] = not state.selected[taskId] or nil
  state.confirmDelete = false
  render()
end

-- Selects every task of the column, or none when all already are.
function actions.selectAll(columnId)
  local tasks = Model.tasksIn(workspace, columnId)
  local all = #tasks > 0
  for _, task in ipairs(tasks) do
    all = all and state.selected[task.id] == true
  end
  state.selected = {}
  if not all then
    for _, task in ipairs(tasks) do
      state.selected[task.id] = true
    end
  end
  state.confirmDelete = false
  render()
end

-- Only tasks still in the column being selected, which is what the header counts.
local function selectedIds()
  local ids = {}
  if state.editing == nil then
    return ids
  end
  for _, task in ipairs(Model.tasksIn(workspace, state.editing.id)) do
    if state.selected[task.id] then
      ids[#ids + 1] = task.id
    end
  end
  return ids
end

function actions.hideSelected(hidden)
  finish(Model.setTasksHidden(workspace, selectedIds(), hidden) > 0)
end

function actions.askDeleteSelected()
  state.confirmDelete = next(state.selected) ~= nil
  render()
end

function actions.cancelDelete()
  state.confirmDelete = false
  render()
end

function actions.deleteSelected()
  finish(Model.deleteTasks(workspace, selectedIds()) > 0)
end

function actions.toggleRevealed(columnId)
  state.revealed[columnId] = not state.revealed[columnId] or nil
  render()
end

function actions.moveColumn(id, delta)
  if Model.moveColumn(workspace, id, delta) then
    persist()
  end
  render()
end

-- value is "<columnId>" (append) or "<columnId>:<slot>" (insert before slot).
function onTaskDropped(taskId, value)
  local columnId, slot = string.match(value, "^(.-):(%d+)$")
  if columnId == nil then
    columnId = value
  end
  if Model.moveTask(workspace, taskId, columnId, slot and tonumber(slot) or nil) then
    persist()
  end
  render()
end

function onClose()
  flushDetail()
end

function onExit()
  flushDetail()
end

function update()
  if not detailDirty then
    return
  end
  idleTicks += 1
  if idleTicks >= AUTOSAVE_IDLE_TICKS then
    flushDetail()
  end
end

function onOpen(_context)
  closeButton = noctalia.getSetting("shell.show_close_buttons") ~= false
  panel.setWantsSecondTicks(true)
  -- Text whose last save failed would be lost by reloading from disk.
  flushDetail()
  bootstrap()
  state.editing = nil
  state.openTaskId = nil
  detailDirty = false
  state.view = "board"
  state.query = ""
  state.allWorkspaces = false
  state.transferStatus = nil
  state.exportWarning = nil
  state.wipeConfirmed = false
  state.revealed = {}
  state.revealTask = nil
  -- The task field only grabs focus when created, so each open remounts it.
  state.inputRev += 1
  render()
end
