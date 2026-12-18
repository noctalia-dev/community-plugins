--!nonstrict
-- Vikunja manager panel: today, upcoming, per-project browsing, quick add,
-- row actions, multi-selection with bulk actions, task editing, filtering/sorting.

local STATE_KEY = "vk_snapshot"
local REV_KEY = "vk_rev"
local COMMAND_KEY = "vk_command"
local RESULT_KEY = "vk_action_result"

local snapshot = noctalia.state.get(STATE_KEY) or {
  configured = false,
  available = false,
  loading = true,
  busy = false,
  projectsLoading = false,
  error = "",
  host = "",
  counts = { overdue = 0, today = 0, soon = 0 },
  today = {},
  upcoming = {},
  doneTasks = {},
  projects = {},
  defaultProject = nil,
  projectOpen = nil,
  projectTasks = {},
  projectBuckets = {},
  projectLoading = false,
  addProject = nil,
  addBuckets = {},
}

local tab = "today"
local selectedIds = {}       -- set of task IDs (as strings)
local selectionAnchor = nil  -- task ID for range/toggle anchoring
local projectIndex = 0
local bucketIndex = 0
local addText = ""
local addKey = 0
local addDueDefault = tonumber(noctalia.getConfig("add_due_default")) or 0
local addDueDays = addDueDefault
local addDueText = ""
local addDueKey = 0
local addDueCustom = false
-- A non-preset default (only reachable by hand-editing the setting) starts
-- in Custom mode so the select and the days field agree.
if addDueDays ~= 0 and addDueDays ~= 1 and addDueDays ~= 3 and addDueDays ~= 7 then
  addDueCustom = true
end
local focusedField = "title"
local focusRev = 0
local addPriority = math.max(0, math.min(5, math.floor(tonumber(noctalia.getConfig("add_priority_default")) or 0)))
local requestCounter = 0
local feedback = ""
local feedbackTimestamp = 0
local feedbackError = false
local samePriorityState = false
local dirty = true
local opened = false
local bulkBusy = false
local editingTaskId = nil
local editTitle = ""
local editDescription = ""
local editDueDate = ""
local editPriority = 0
local filterText = ""
local filterDone = noctalia.getConfig("show_completed_default") == true
local sortBy = "due"       -- due, priority, title
local sortOrder = "asc"    -- asc, desc
do
  local configuredSort = noctalia.getConfig("default_sort")
  if configuredSort == "priority" or configuredSort == "title" then
    sortBy = configuredSort
  elseif configuredSort == "completed" and filterDone then
    sortBy = "completed"
  end
  local configuredOrder = noctalia.getConfig("default_sort_order")
  if configuredOrder == "desc" then
    sortOrder = "desc"
  end
end
local kanbanCompact = noctalia.getConfig("compact_default") == true
local lastArrowMoveMs = 0
local heldArrow = 0

local render
local moveSelection
local warnSamePriority
local visibleTasksInOrder

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function lower(s)
  return string.lower(tostring(s or ""))
end

local function nextRequestId()
  requestCounter += 1
  return `panel-{requestCounter}`
end

local function send(action, values)
  local command = { action = action, requestId = nextRequestId() }
  if type(values) == "table" then
    for k, v in pairs(values) do
      command[k] = v
    end
  end
  noctalia.state.set(COMMAND_KEY, command)
  return command.requestId
end

local function projectOpen()
  return snapshot.projectOpen
end

local function findTaskById(id)
  for _, list in ipairs({ snapshot.today or {}, snapshot.upcoming or {}, snapshot.projectTasks or {}, snapshot.doneTasks or {} }) do
    for _, task in ipairs(list) do
      if task.id == id then
        return task
      end
    end
  end
  return nil
end

local function tasksForTab()
  local base
  if tab == "upcoming" then
    base = snapshot.upcoming or {}
  elseif tab == "projects" then
    base = snapshot.projectTasks or {}
  else
    base = snapshot.today or {}
  end
  -- Merge completed tasks (fetched on demand) when "Show completed" is on.
  if filterDone and tab ~= "projects" then
    local merged = {}
    local seen = {}
    for _, t in ipairs(base) do
      seen[tostring(t.id)] = true
      table.insert(merged, t)
    end
    for _, t in ipairs(snapshot.doneTasks or {}) do
      if not seen[tostring(t.id)] and ((tab == "today" and (t.bucket == "overdue" or t.bucket == "today")) or (tab == "upcoming" and t.bucket == "soon")) then
        seen[tostring(t.id)] = true
        table.insert(merged, t)
      end
    end
    return merged
  end
  return base
end

local function matchesFilter(task)
  if filterText == "" then
    return true
  end
  local needle = lower(filterText)
  if lower(task.title):find(needle, 1, true) then
    return true
  end
  if lower(task.project):find(needle, 1, true) then
    return true
  end
  if task.dueText and lower(task.dueText):find(needle, 1, true) then
    return true
  end
  return false
end

local function applyFilterAndSort(tasks)
  local result = {}
  for _, task in ipairs(tasks) do
    local keep = matchesFilter(task)
    -- Hide done tasks only on the due-date tabs when "Show completed" is off.
    -- The project board always shows every state.
    if keep and tab ~= "projects" and not filterDone and task.done == true then
      keep = false
    end
    if keep then
      table.insert(result, task)
    end
  end
  table.sort(result, function(a, b)
    local at = lower(a.title)
    local bt = lower(b.title)
    if sortBy == "due" then
      if a.due ~= b.due then
        if a.due == nil then
          return sortOrder == "desc"
        elseif b.due == nil then
          return sortOrder == "asc"
        elseif sortOrder == "asc" then
          return a.due < b.due
        else
          return a.due > b.due
        end
      end
    elseif sortBy == "priority" then
      if a.priority ~= b.priority then
        if sortOrder == "asc" then
          return a.priority < b.priority
        else
          return a.priority > b.priority
        end
      end
    elseif sortBy == "completed" then
      local av = a.done == true and 1 or 0
      local bv = b.done == true and 1 or 0
      if av ~= bv then
        if sortOrder == "asc" then
          return av < bv
        else
          return av > bv
        end
      end
    elseif sortBy == "title" then
      if at ~= bt then
        if sortOrder == "asc" then
          return at < bt
        else
          return at > bt
        end
      end
    end
    if at ~= bt then
      if sortOrder == "asc" then
        return at < bt
      end
      return at > bt
    end
    return a.title < b.title
  end)
  return result
end

local function selectedTask()
  local firstKey = next(selectedIds)
  if firstKey == nil then
    return nil
  end
  return findTaskById(tonumber(firstKey))
end

local function selectedTasks()
  if next(selectedIds) == nil then
    return {}
  end
  local result = {}
  local seen = {}
  for _, list in ipairs({ snapshot.today or {}, snapshot.upcoming or {}, snapshot.projectTasks or {}, snapshot.doneTasks or {} }) do
    for _, task in ipairs(list) do
      if selectedIds[tostring(task.id)] and not seen[tostring(task.id)] then
        seen[tostring(task.id)] = true
        table.insert(result, task)
      end
    end
  end
  return result
end

local function isSelected(taskId)
  return selectedIds[tostring(taskId)] == true
end

local function selectionCount()
  local count = 0
  for _ in pairs(selectedIds) do
    count += 1
  end
  return count
end

local function clearSelection()
  selectedIds = {}
  selectionAnchor = nil
end

local function selectOnly(taskId)
  clearSelection()
  selectedIds[tostring(taskId)] = true
  selectionAnchor = taskId
end

local function toggleSelection(taskId)
  local key = tostring(taskId)
  if selectedIds[key] then
    selectedIds[key] = nil
    if selectionAnchor == taskId then
      local firstKey = next(selectedIds)
      selectionAnchor = tonumber(firstKey)
    end
  else
    selectedIds[key] = true
    if selectionAnchor == nil then
      selectionAnchor = taskId
    end
  end
end

local function selectedProject()
  local list = snapshot.projects or {}
  return list[projectIndex + 1] or snapshot.defaultProject
end

local function selectedBucket()
  return (snapshot.addBuckets or {})[bucketIndex] or nil
end

local function projectOptions()
  local options = {}
  for _, project in ipairs(snapshot.projects or {}) do
    table.insert(options, project.title ~= "" and project.title or ("#" .. tostring(project.id)))
  end
  return options
end

local function bucketOptions()
  local options = { tr("panel.bucket_any") }
  for _, bucket in ipairs(snapshot.addBuckets or {}) do
    table.insert(options, bucket.title ~= "" and bucket.title or ("#" .. tostring(bucket.id)))
  end
  return options
end
local function dueOffsetLabels()
  return {
    tr("panel.due_today"),
    tr("panel.due_tomorrow"),
    tr("panel.due_offset_3_days"),
    tr("panel.due_offset_7_days"),
    tr("panel.due_custom"),
  }
end

local function dueOffsetIndex()
  if addDueCustom then return 4 end
  if addDueDays == 1 then return 1 end
  if addDueDays == 3 then return 2 end
  if addDueDays == 7 then return 3 end
  if addDueDays == 0 then return 0 end
  return 4
end

local function dueOffsetDays(index)
  local values = { 0, 1, 3, 7 }
  local position = (tonumber(index) or 0) + 1
  return values[position] or 0
end

-- The custom days field is a digits-only input between static "+" and
-- "days" labels, so the caret lands between them and neither can be deleted.
local function dueDigits(text)
  return (tostring(text or ""):gsub("[^%d]", ""))
end

local function clampedDueDays(text)
  local digits = dueDigits(text)
  if digits == "" then
    return nil
  end
  return math.max(0, math.min(365, math.floor(tonumber(digits) or 0)))
end

local function addPriorityOptions()
  return {
    tr("priority.none"),
    tr("priority.low"),
    tr("priority.medium"),
    tr("priority.high"),
    tr("priority.urgent"),
    tr("priority.do_now"),
  }
end

local function dueLabel(task)
  return task.dueText ~= "" and task.dueText or tr("task.no_due")
end

-- Priority colours: green (low) through orange to red (highest).
local function priorityColor(p)
  if p == 1 then return "#2e7d32" end
  if p == 2 then return "#f9a825" end
  if p == 3 then return "#ef6c00" end
  if p == 4 then return "#c62828" end
  if p == 5 then return "#b71c1c" end
  return nil
end

local function priorityBadge(p)
  local color = priorityColor(p)
  if color == nil then
    return nil
  end
  local labels = {
    tr("priority.low"), tr("priority.medium"), tr("priority.high"),
    tr("priority.urgent"), tr("priority.do_now"),
  }
  local label = labels[p]
  if label == nil then
    return nil
  end
  return ui.label({ text = label, color = color, fontWeight = "bold", fontSize = 11 })
end

-- In kanban the circle/tick is a real drag handle (grab hand); elsewhere there
-- is nowhere to drop, so it is a plain clickable item (pointer cursor).
local function statusGlyphNode(task, statusGlyph, statusColor, inKanban)
  local glyph = ui.glyph({ name = statusGlyph, size = 18, color = statusColor })
  if statusGlyph == "circle" or statusGlyph == "check" then
    return ui.dragSource({
      dragType = "vk-task",
      payload = tostring(task.id),
      grabCursor = inKanban == true,
      enabled = snapshot.busy ~= true,
      onClick = function()
        send("complete", { taskId = task.id })
      end,
    }, { glyph })
  end
  return glyph
end

local function taskRow(task)
  local selected = isSelected(task.id)
  local overdue = task.bucket == "overdue"
  local statusGlyph
  if task.done == true then
    statusGlyph = "check"
  else
    statusGlyph = "circle"
  end
  local statusColor = (task.done == true or selected) and "primary" or (overdue and "error" or "tertiary")
  local rowChildren = {
    statusGlyphNode(task, statusGlyph, statusColor, false),
  }
  local badge = priorityBadge(task.priority)
  if badge ~= nil then
    table.insert(rowChildren, badge)
  end
  table.insert(rowChildren, ui.button({
    key = "taskbtn-" .. tostring(task.id),
    text = task.title .. "  ·  " .. task.project .. "  ·  " .. dueLabel(task),
    contentAlign = "start",
    flexGrow = 1,
    variant = selected and "primary" or "outline",
    selected = selected,
    onClick = function()
      selectOnly(task.id)
      feedback = ""
      panel.setNeedsFrameTick(false)
      render()
    end,
    onRightClick = function()
      toggleSelection(task.id)
      feedback = ""
      panel.setNeedsFrameTick(false)
      render()
    end,
  }))
  return ui.row({
    key = "task-" .. tostring(task.id),
    gap = 8,
    align = "center",
    fill = selected and "primary/0.12" or "transparent",
    radius = 6,
    padding = kanbanCompact and 0 or 2,
  }, rowChildren)
end

local function taskRows(list)
  local rows = {}
  for _, task in ipairs(list) do
    table.insert(rows, taskRow(task))
  end
  return rows
end

local function projectRows()
  local rows = {}
  local matching = {}
  for index, project in ipairs(snapshot.projects or {}) do
    if filterText == "" or lower(project.title):find(lower(filterText), 1, true) then
      table.insert(matching, { project = project, index = index })
    end
  end
  if sortBy == "title" then
    table.sort(matching, function(a, b)
      local at = lower(a.project.title)
      local bt = lower(b.project.title)
      if sortOrder == "asc" then
        return at < bt
      end
      return at > bt
    end)
  end
  for _, entry in ipairs(matching) do
    local project = entry.project
    local selected = (entry.index - 1) == projectIndex
    table.insert(rows, ui.button({
      key = "project-" .. tostring(project.id),
      text = project.open ~= nil and `{project.title}  ·  {tostring(project.open)} open` or project.title,
      glyph = "stack-2",
      contentAlign = "start",
      variant = selected and "primary" or "outline",
      selected = selected,
      onClick = function()
        feedback = ""
        send("open_project", { projectId = project.id })
        render()
      end,
    }))
  end
  return rows
end

-- One project's tasks: kanban projects render their buckets as drop zones, so a
-- row can be dragged onto another bucket.
local function projectTaskList()
  local rows = {}
  local buckets = snapshot.projectBuckets or {}
  if #buckets > 0 then
    for _, bucket in ipairs(buckets) do
      local visibleTasks = applyFilterAndSort(bucket.tasks or {})
      local children = {
        ui.row({ key = "bucket-" .. tostring(bucket.id), gap = 6, align = "center", paddingH = 2 }, {
          ui.glyph({ name = "columns-3", size = 14, color = "on_surface_variant" }),
          ui.label({
            text = `{bucket.title ~= "" and bucket.title or tr("panel.bucket_any")} · {#visibleTasks}`,
            color = "on_surface_variant",
            fontSize = 12,
            fontWeight = "bold",
          }),
        }),
      }
      for _, task in ipairs(visibleTasks) do
        local selected = isSelected(task.id)
        local overdue = task.bucket == "overdue"
        local statusGlyph
        if task.done == true then
          statusGlyph = "check"
        else
          statusGlyph = "circle"
        end
        local statusColor = (task.done == true or selected) and "primary" or (overdue and "error" or "tertiary")
        local rowChildren = {
          ui.dragSource({
            dragType = "vk-task",
            payload = tostring(task.id),
            previewAncestor = 1,
            enabled = snapshot.busy ~= true,
          }, {
            ui.glyph({ name = "grip-vertical", size = 14, color = "on_surface_variant" }),
          }),
          statusGlyphNode(task, statusGlyph, statusColor, true),
        }
        local badge = priorityBadge(task.priority)
        if badge ~= nil then
          table.insert(rowChildren, badge)
        end
        table.insert(rowChildren, ui.button({
          key = "taskbtn-" .. tostring(task.id),
          text = task.title .. "  ·  " .. task.project .. "  ·  " .. dueLabel(task),
          contentAlign = "start",
          flexGrow = 1,
          variant = selected and "primary" or "outline",
          selected = selected,
          onClick = function()
            selectOnly(task.id)
            feedback = ""
            panel.setNeedsFrameTick(false)
            render()
          end,
          onRightClick = function()
            toggleSelection(task.id)
            feedback = ""
            panel.setNeedsFrameTick(false)
            render()
          end,
        }))
        table.insert(children, ui.row({
          key = "taskline-" .. tostring(task.id),
          gap = 8,
          align = "center",
          fill = selected and "primary/0.12" or "transparent",
          radius = 6,
          padding = kanbanCompact and 0 or 2,
        }, rowChildren))
      end
      if filterText == "" or #visibleTasks > 0 then
        table.insert(rows, ui.dropZone({
        key = "zone-" .. tostring(bucket.id),
        accepts = { "vk-task" },
        value = tostring(bucket.id),
        onDrop = "onDropTask",
        direction = "column",
        gap = kanbanCompact and 0 or 8,
        align = "stretch",
        expandOnDrag = true,
        hitSlop = 24,
        }, children))
      end
    end
    return rows
  end
  for _, task in ipairs(applyFilterAndSort(snapshot.projectTasks or {})) do
    table.insert(rows, taskRow(task))
  end
  return rows
end

local function projectHeader()
  if tab ~= "projects" then
    return nil
  end
  local open = projectOpen()
  if open == nil then
    return nil
  end
  local view = open.view ~= "" and open.view or open.kind
  local openCount = 0
  for _, p in ipairs(snapshot.projects or {}) do
    if p.id == open.id then
      openCount = p.open or 0
      break
    end
  end
  return ui.row({ gap = 8, align = "center" }, {
    ui.button({
      text = tr("panel.project_back"),
      glyph = "arrow-left",
      variant = "ghost",
      controlSize = "sm",
      onClick = "onProjectBack",
    }),
    ui.label({ text = open.title, fontWeight = "bold", flexGrow = 1, maxLines = 1 }),
    ui.label({
      text = `{view} · {tr("panel.project_open", { n = openCount })}`,
      color = "on_surface_variant",
      fontSize = 12,
    }),
    ui.button({
      text = tr("actions.open"),
      glyph = "external-link",
      variant = "outline",
      controlSize = "sm",
      onClick = "onOpenProject",
    }),
  })
end

-- The bucket currently holding the task, if any (kanban board view).
local function currentBucketId(task)
  for _, bucket in ipairs(snapshot.projectBuckets or {}) do
    for _, candidate in ipairs(bucket.tasks or {}) do
      if candidate.id == task.id then
        return bucket.id
      end
    end
  end
  return nil
end

local function taskToolbar(busy)
  local task = selectedTask()
  if task == nil then
    return ui.spacer({ flexGrow = 0, height = 0 })
  end
  local overdue = task.bucket == "overdue"
  local statusGlyph = task.done == true and "check" or "circle"
  local statusColor = "primary"
  local headerChildren = {
    ui.glyph({ name = statusGlyph, size = 18, color = statusColor }),
  }
  local badge = priorityBadge(task.priority)
  if badge ~= nil then
    table.insert(headerChildren, badge)
  end
  table.insert(headerChildren, ui.label({ text = task.title .. "  ·  " .. dueLabel(task), fontWeight = "bold", maxLines = 1, textAlign = "start" }))
  local actions = {
    ui.button({
      text = task.done == true and tr("actions.reopen") or tr("actions.complete"),
      glyph = "check",
      variant = "primary",
      controlSize = "sm",
      enabled = not busy,
      onClick = "onComplete",
    }),
  }
  -- In the project board view, moving between buckets replaces postponing:
  -- one button per bucket the task is not already in.
  local inKanban = tab == "projects" and projectOpen() ~= nil and #(snapshot.projectBuckets or {}) > 0
  if inKanban then
    local currentId = currentBucketId(task)
    for _, bucket in ipairs(snapshot.projectBuckets) do
      if bucket.id ~= currentId then
        table.insert(actions, ui.button({
          text = tr("actions.move_to") .. " " .. (bucket.title ~= "" and bucket.title or tr("panel.bucket_any")),
          variant = "outline",
          controlSize = "sm",
          enabled = not busy,
          onClick = function()
            send("move_task", { taskId = task.id, bucketId = bucket.id })
          end,
        }))
      end
    end
  else
    table.insert(actions, ui.button({ text = tr("actions.postpone_1"), variant = "outline", controlSize = "sm", enabled = not busy, onClick = "onPostpone1" }))
    table.insert(actions, ui.button({ text = tr("actions.postpone_3"), variant = "outline", controlSize = "sm", enabled = not busy, onClick = "onPostpone3" }))
  end
  table.insert(actions, ui.button({ glyph = "external-link", tooltip = tr("actions.open"), variant = "outline", controlSize = "sm", onClick = "onOpenTask" }))
  table.insert(actions, ui.button({ glyph = "stack-2", tooltip = tr("actions.open_project"), variant = "outline", controlSize = "sm", onClick = "onOpenTaskProject" }))
  table.insert(actions, ui.button({ glyph = "copy", tooltip = tr("actions.copy"), variant = "outline", controlSize = "sm", onClick = "onCopyTask" }))
  table.insert(actions, ui.button({ glyph = "pencil", tooltip = tr("actions.edit"), variant = "outline", controlSize = "sm", onClick = "onEditTask" }))
  return ui.column({ gap = 4, padding = 10, fill = "surface_container/0.45", radius = 10, align = "stretch" }, {
    ui.row({ gap = 8, align = "center" }, headerChildren),
    ui.row({ gap = 6, align = "center" }, actions),
  })
end

local function bulkToolbar(busy)
  local tasks = selectedTasks()
  local count = #tasks
  if count == 0 then
    return ui.label({ text = tr("panel.select_hint"), color = "on_surface_variant" })
  end
  local hasIncomplete = false
  local hasComplete = false
  local hasDueDate = false
  local canMove = projectOpen() ~= nil and #(snapshot.projectBuckets or {}) > 0
  for _, task in ipairs(tasks) do
    if task.done == true then
      hasComplete = true
    else
      hasIncomplete = true
    end
    if task.due ~= nil then
      hasDueDate = true
    end
  end
  local buttons = {}
  if hasIncomplete then
    table.insert(buttons, ui.button({
      text = tr("actions.bulk_complete"),
      glyph = "check",
      variant = "primary",
      enabled = not busy and not bulkBusy,
      onClick = "onBulkComplete",
    }))
  end
  if hasComplete then
    table.insert(buttons, ui.button({
      text = tr("actions.bulk_reopen"),
      glyph = "rotate-ccw",
      variant = "primary",
      enabled = not busy and not bulkBusy,
      onClick = "onBulkReopen",
    }))
  end
  if hasDueDate then
    table.insert(buttons, ui.button({
      text = tr("actions.bulk_postpone_1"),
      variant = "outline",
      enabled = not busy and not bulkBusy,
      onClick = "onBulkPostpone1",
    }))
    table.insert(buttons, ui.button({
      text = tr("actions.bulk_postpone_3"),
      variant = "outline",
      enabled = not busy and not bulkBusy,
      onClick = "onBulkPostpone3",
    }))
  end
  if canMove then
    local moveButtons = { ui.label({ text = tr("actions.bulk_move"), color = "on_surface_variant", fontSize = 12 }) }
    local taskIds = {}
    for _, task in ipairs(tasks) do
      table.insert(taskIds, task.id)
    end
    for _, bucket in ipairs(snapshot.projectBuckets) do
      table.insert(moveButtons, ui.button({
        text = bucket.title ~= "" and bucket.title or tr("panel.bucket_any"),
        variant = "outline",
        controlSize = "sm",
        enabled = not busy and not bulkBusy,
        onClick = function()
          bulkBusy = true
          send("bulk_move", { bucketId = bucket.id, taskIds = taskIds })
          render()
        end,
      }))
    end
    table.insert(buttons, ui.row({ gap = 6, align = "center" }, moveButtons))
  end
  table.insert(buttons, ui.button({ glyph = "external-link", tooltip = tr("actions.open"), variant = "outline", controlSize = "sm", onClick = "onBulkOpen" }))
  table.insert(buttons, ui.button({ glyph = "copy", tooltip = tr("actions.copy"), variant = "outline", controlSize = "sm", onClick = "onBulkCopy" }))
  return ui.column({ gap = 4, padding = 10, fill = "surface_container/0.45", radius = 10, align = "stretch" }, {
    ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "checkbox", size = 18, color = "primary" }),
      ui.label({ text = tr("panel.multi_select_hint", { n = count }), fontWeight = "bold", maxLines = 1, textAlign = "start" }),
    }),
    ui.row({ gap = 6, align = "center" }, buttons),
  })
end

local function filterSortToolbar()
  local sortByOptions = { tr("panel.sort_due"), tr("panel.sort_priority"), tr("panel.sort_title") }
  if filterDone then
    table.insert(sortByOptions, tr("panel.sort_completed"))
  end
  local sortOrderOptions = { tr("panel.sort_asc"), tr("panel.sort_desc") }
  local sortIndex = 0
  if sortBy == "priority" then
    sortIndex = 1
  elseif sortBy == "title" then
    sortIndex = 2
  elseif sortBy == "completed" and filterDone then
    sortIndex = 3
  end
  return ui.row({ gap = 8, align = "center", padding = 6, fill = "surface_container/0.3", radius = 8 }, {
    ui.input({
      key = `filter-input-{focusRev}`,
      value = filterText,
      placeholder = tr("panel.filter_placeholder"),
      flexGrow = 1,
      controlSize = "sm",
      focus = focusedField == "filter",
      onChange = "onFilterChange",
    }),
    ui.toggle({ checked = filterDone, visible = tab ~= "projects", onChange = "onFilterDoneChange" }),
    ui.label({ text = tr("panel.filter_done"), fontSize = 12, color = "on_surface_variant", visible = tab ~= "projects" }),
    ui.label({ text = tr("panel.sort_by"), fontSize = 12, color = "on_surface_variant", width = 50 }),
    ui.select({
      options = sortByOptions,
      selectedIndex = sortIndex,
      flexGrow = 1,
      controlSize = "sm",
      onChange = "onSortByChange",
    }),
    ui.select({
      options = sortOrderOptions,
      selectedIndex = sortOrder == "asc" and 0 or 1,
      controlSize = "sm",
      onChange = "onSortOrderChange",
    }),
  })
end

local function taskDetailView()
  local task = findTaskById(editingTaskId)
  if task == nil then
    return ui.label({ text = tr("panel.select_hint"), color = "on_surface_variant" })
  end
  local priorityLabels = {
    tr("priority.none"), tr("priority.low"), tr("priority.medium"), tr("priority.high"), tr("priority.urgent"), tr("priority.do_now"),
  }
  return ui.column({ gap = 12, padding = 16, fill = "surface_container/0.45", radius = 10, align = "stretch" }, {
    ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "pencil", size = 20, color = "primary" }),
      ui.label({ text = tr("panel.edit_task"), fontWeight = "bold", fontSize = 16, flexGrow = 1 }),
      ui.button({ glyph = "close", variant = "ghost", onClick = "onCancelEdit" }),
    }),
    ui.input({
      key = "edit-title",
      value = editTitle,
      placeholder = tr("panel.edit_title_placeholder"),
      flexGrow = 1,
      controlSize = "md",
      onChange = "onEditTitleChange",
      onSubmit = "onSaveEdit",
    }),
    ui.label({ text = tr("panel.edit_description"), fontWeight = "medium", color = "on_surface_variant" }),
    ui.input({
      key = "edit-description",
      value = editDescription,
      placeholder = tr("panel.edit_description_placeholder"),
      flexGrow = 1,
      controlSize = "md",
      multiline = true,
      onChange = "onEditDescriptionChange",
    }),
    ui.row({ gap = 12, align = "center" }, {
      ui.label({ text = tr("panel.edit_due_date"), fontWeight = "medium", color = "on_surface_variant", width = 100 }),
      ui.input({
        key = "edit-due-date",
        value = editDueDate,
        placeholder = "YYYY-MM-DD",
        flexGrow = 1,
        controlSize = "md",
        onChange = "onEditDueDateChange",
        onSubmit = "onSaveEdit",
      }),
      ui.button({ text = tr("actions.clear"), variant = "ghost", controlSize = "sm", onClick = "onClearDueDate" }),
    }),
    ui.row({ gap = 12, align = "center" }, {
      ui.label({ text = tr("panel.edit_priority"), fontWeight = "medium", color = "on_surface_variant", width = 100 }),
      ui.select({
        key = "edit-priority",
        options = priorityLabels,
        selectedIndex = editPriority,
        flexGrow = 1,
        controlSize = "md",
        onChange = "onEditPriorityChange",
      }),
    }),
    ui.row({ gap = 8, align = "end" }, {
      ui.button({ text = tr("actions.cancel"), variant = "ghost", onClick = "onCancelEdit" }),
      ui.button({ text = tr("actions.save"), glyph = "check", variant = "primary", onClick = "onSaveEdit" }),
    }),
  })
end

-- Projects tab: either the project list (with open counts) or one project's tasks.
local function toolbar()
  local busy = snapshot.busy == true
  if tab == "projects" and projectOpen() == nil then
    return ui.label({ text = tr("panel.projects_hint"), color = "on_surface_variant" })
  end
  if selectionCount() > 1 then
    return bulkToolbar(busy)
  end
  return taskToolbar(busy)
end

local function emptyList(message)
  return ui.column({ key = "empty-" .. tab, align = "center", justify = "center", padding = 24, gap = 8, flexGrow = 1 }, {
    ui.glyph({ name = "checkbox", size = 34, color = "on_surface_variant" }),
    ui.label({ text = message, color = "on_surface_variant", textAlign = "center" }),
  })
end

-- Returns an array of nodes: ui.scroll reads its second argument as an array.
local function itemList()
  if tab == "projects" then
    if projectOpen() ~= nil then
      if #(snapshot.projectTasks or {}) == 0 and #(snapshot.projectBuckets or {}) == 0 then
        return { emptyList(snapshot.projectLoading and tr("panel.loading") or tr("panel.empty")) }
      end
      local rows = projectTaskList()
      if #rows == 0 then
        return { emptyList(tr("panel.empty")) }
      end
      return rows
    end
    local rows = projectRows()
    if #rows == 0 then
      return { emptyList(snapshot.projectsLoading and tr("panel.projects_loading") or tr("panel.empty")) }
    end
    return rows
  end
  local tasks = applyFilterAndSort(tasksForTab())
  local rows = taskRows(tasks)
  if #rows == 0 then
    return { emptyList(tr("panel.empty")) }
  end
  return rows
end

local function tabButton(label, id, cb)
  return ui.button({
    text = label,
    selected = tab == id,
    variant = tab == id and "primary" or "ghost",
    controlSize = "sm",
    onClick = cb,
  })
end

-- Row key of the anchored (selected) task, for scroll reveal.
local function selectedRowKey()
  if selectionAnchor == nil then
    return nil
  end
  if tab == "projects" and #(snapshot.projectBuckets or {}) > 0 then
    return "taskline-" .. tostring(selectionAnchor)
  end
  return "task-" .. tostring(selectionAnchor)
end

render = function()
  dirty = false
  local stats = snapshot.counts or { overdue = 0, today = 0, soon = 0 }
  local notes = {}
  if not snapshot.configured then
    table.insert(notes, ui.label({ text = tr("panel.not_configured"), color = "error", maxLines = 3 }))
  end
  if snapshot.loading or snapshot.projectLoading then
    table.insert(notes, ui.label({ text = tr("panel.loading"), color = "on_surface_variant" }))
  end
  if snapshot.busy then
    table.insert(notes, ui.label({ text = tr("panel.busy"), color = "primary" }))
  end
  if type(snapshot.error) == "string" and snapshot.error ~= "" then
    table.insert(notes, ui.label({ text = snapshot.error, color = "error", maxLines = 3 }))
  end
  if feedback ~= "" then
    table.insert(notes, ui.label({
      text = feedback,
      color = feedbackError and "error" or "tertiary",
      maxLines = 2,
    }))
  end

  local subtitleParts = {}
  if snapshot.host ~= "" then
    table.insert(subtitleParts, snapshot.host)
  end
  if (snapshot.updatedAt or 0) > 0 then
    table.insert(subtitleParts, tr("panel.updated", { time = noctalia.formatTime("%H:%M:%S", snapshot.updatedAt) }))
  end
  table.insert(subtitleParts, tr("panel.summary", {
    today = tonumber(stats.today) or 0,
    overdue = tonumber(stats.overdue) or 0,
    soon = tonumber(stats.soon) or 0,
  }))

  -- The due box is always 130 wide (enough for "Tomorrow" uncropped) and
  -- always contains the preset select. In Custom mode the days input is
  -- translated over the select's text, leaving its arrow exposed: the
  -- arrow still opens the identical native preset dropdown (no layout
  -- shift), and nothing to the right (bucket select, Add button) ever
  -- moves or resizes when toggling Custom.
  -- Suffix for the custom days field. The host caches translations at
  -- plugin load, so a newly added key resolves to its raw name until
  -- the plugin is reloaded; fall back to deriving it from the existing
  -- "+3 days" label in that case.
  local dueDaysSuffix = tr("panel.due_days_suffix")
  if dueDaysSuffix == "panel.due_days_suffix" then
    dueDaysSuffix = tr("panel.due_offset_3_days"):gsub("^%+?3%s+", "")
  end


  local addColumnChildren = {
    ui.row({ gap = 8, align = "center" }, {
      ui.select({
        options = addPriorityOptions(),
        selectedIndex = addPriority,
        width = 110,
        controlSize = "sm",
        onChange = "onAddPriorityChange",
      }),
      ui.select({
        options = projectOptions(),
        selectedIndex = projectIndex,
        placeholder = "—",
        width = 160,
        controlSize = "sm",
        onChange = "onProjectChange",
      }),
      ui.row({ gap = 0, width = 130, clip = true, align = "center" }, {
        ui.select({
          options = dueOffsetLabels(),
          selectedIndex = dueOffsetIndex(),
          width = 130,
          controlSize = "sm",
          onChange = "onAddDueChange",
        }),
        addDueCustom and ui.column({ gap = 0, width = 85, align = "start", translateX = -130 }, {
          ui.row({ gap = 1, width = 85, align = "center", fill = "surface_container", radius = 6 }, {
            ui.spacer({ width = 2, flexGrow = 0 }),
            ui.label({ text = "+", fontSize = 16, color = "on_surface_variant", width = 12, maxLines = 1, textAlign = "end" }),
            ui.input({
              key = `add-due-{addDueKey}`,
              value = addDueText,
              placeholder = tostring(addDueDefault),
              width = 70,
              controlSize = "sm",
              frameVisible = false,
              translateX = -12,
              focus = true,
              onChange = "onAddDueTextChange",
              onSubmit = "onAddSubmit",
            }),
            ui.label({ text = dueDaysSuffix, fontSize = 11, color = "on_surface_variant", width = 20, maxLines = 1, textAlign = "end", translateX = -40 }),
          }),
          ui.box({ height = 1, width = 27, fill = "outline_variant", translateY = -7, translateX = 14 }),
        }) or ui.spacer({ width = 0, flexGrow = 0 }),
      }),
      -- minWidth floor: the bucket box must never shrink when the due box
      -- changes mode (its select is 150 wide in both modes).
      ui.row({ width = 150, minWidth = 150, flexGrow = 0, visible = #(snapshot.addBuckets or {}) > 0 }, {
        ui.select({
          options = bucketOptions(),
          selectedIndex = bucketIndex,
          placeholder = tr("panel.bucket_any"),
          width = 150,
          flexGrow = 0,
          controlSize = "sm",
          onChange = "onBucketChange",
        }),
      }),
      ui.row({ flexGrow = 0, minWidth = 60 }, {
        ui.button({
          text = tr("panel.add_button"),
          glyph = "plus",
          variant = "primary",
          controlSize = "sm",
          enabled = #(snapshot.projects or {}) > 0,
          onClick = "onAddSubmit",
        }),
      }),
    }),
  }
  table.insert(addColumnChildren, ui.input({
    key = `add-{addKey}-{focusRev}`,
    value = addText,
    placeholder = tr("panel.add_placeholder"),
    flexGrow = 1,
    controlSize = "sm",
    focus = focusedField == "title",
    onChange = "onAddChange",
    onSubmit = "onAddSubmit",
  }))

  local children = {
    ui.row({ align = "center", gap = 10 }, {
      ui.image({
        path = snapshot.configured == true and "assets/vikunja.png" or "assets/vikunja-grey.png",
        width = 52,
        height = 52,
        fit = "contain",
      }),
      ui.column({ flexGrow = 1, gap = 6 }, {
        ui.label({
          text = table.concat(subtitleParts, " · "),
          fontSize = 11,
          color = "on_surface_variant",
          maxLines = 1,
        }),
        ui.row({ align = "center", gap = 10 }, {
          ui.label({ text = tr("title"), fontSize = 18, fontWeight = "bold" }),
          ui.row({ gap = 4, align = "center" }, {
            tabButton(tr("tabs.today"), "today", "onTabToday"),
            tabButton(tr("tabs.upcoming"), "upcoming", "onTabUpcoming"),
            tabButton(tr("tabs.projects"), "projects", "onTabProjects"),
          }),
        }),
      }),
      ui.button({ glyph = "refresh", variant = "ghost", onClick = "onRefresh" }),
      ui.button({
        glyph = "layout-rows",
        tooltip = tr("panel.compact"),
        variant = kanbanCompact and "primary" or "ghost",
        onClick = "onToggleCompact",
      }),
      ui.button({ glyph = "close", onClick = "onClose" }),
    }),

    ui.column({
      fill = "surface_container/0.3",
      radius = 10,
      padding = 10,
      gap = 8,
      align = "stretch",
    }, addColumnChildren),
  }
  if not editingTaskId then
    table.insert(children, 2, filterSortToolbar())
  end
  if tab == "projects" then
    local header = projectHeader()
    if header ~= nil then
      table.insert(children, header)
    end
  end
  table.insert(children, editingTaskId and taskDetailView() or toolbar())
  if #notes > 0 then
    table.insert(children, ui.column({ gap = 3, align = "stretch" }, notes))
  end
  if not editingTaskId then
    table.insert(children, ui.scroll({ flexGrow = 1, gap = kanbanCompact and 0 or 6, align = "stretch", revealKey = selectedRowKey() }, itemList()))
  end

  panel.render(ui.column({ flexGrow = 1, gap = 6, fill = "surface", radius = 12, onClick = "onBackgroundClick" }, children))
end

local requestBuckets
local requestBucketsForSelection
local requestedBucketsFor = nil

requestBuckets = function()
  local project = selectedProject()
  if project ~= nil then
    requestedBucketsFor = project.id
    send("load_buckets", { projectId = project.id })
  end
end

function requestBucketsForSelection()
  if #(snapshot.addBuckets or {}) > 0 then
    return
  end
  local project = selectedProject()
  if project ~= nil and requestedBucketsFor ~= project.id then
    requestBuckets()
  end
end

local function applySnapshot(value)
  local previousRevision = snapshot.revision
  local previousBusy = snapshot.busy
  local previousLoading = snapshot.loading
  local previousProjectsLoading = snapshot.projectsLoading
  local previousError = snapshot.error
  local previousOverdue = (snapshot.counts or {}).overdue
  local previousProjectCount = #(snapshot.projects or {})
  local previousProjectTitle = (selectedProject() or {}).title
  local previousOpen = snapshot.projectOpen ~= nil and snapshot.projectOpen.id or nil
  local previousOpenTasks = #(snapshot.projectTasks or {})
  local previousOpenBuckets = #(snapshot.projectBuckets or {})
  local previousProjectLoading = snapshot.projectLoading
  local previousAddBuckets = #(snapshot.addBuckets or {})
  local previousAnchorIndex = nil
  if selectionAnchor ~= nil then
    for i, task in ipairs(visibleTasksInOrder()) do
      if task.id == selectionAnchor then
        previousAnchorIndex = i
        break
      end
    end
  end

  snapshot = value
  if #(snapshot.projects or {}) ~= previousProjectCount then
    projectIndex = math.max(0, math.min(projectIndex, #(snapshot.projects or {}) - 1))
  end
  if #(snapshot.addBuckets or {}) ~= previousAddBuckets then
    bucketIndex = math.max(0, math.min(bucketIndex, #(snapshot.addBuckets or {})))
  end
  -- Remove selected tasks that no longer exist in the new snapshot.
  for id in pairs(selectedIds) do
    local taskId = tonumber(id)
    local exists = false
    if taskId ~= nil then
      for _, list in ipairs({ snapshot.today or {}, snapshot.upcoming or {}, snapshot.projectTasks or {}, snapshot.doneTasks or {} }) do
        for _, task in ipairs(list) do
          if task.id == taskId then
            exists = true
            break
          end
        end
        if exists then break end
      end
    end
    if not exists then
      selectedIds[id] = nil
    end
  end
  if next(selectedIds) == nil then
    selectionAnchor = nil
  end
  -- Keep the same spot when the anchored task leaves the list (e.g. completed):
  -- select the task that took its place so the view does not jump to the top.
  if previousAnchorIndex ~= nil and selectionAnchor == nil then
    local newVisible = visibleTasksInOrder()
    if #newVisible > 0 then
      local index = math.max(1, math.min(previousAnchorIndex, #newVisible))
      selectOnly(newVisible[index].id)
    end
  end
  if (snapshot.projectOpen ~= nil and snapshot.projectOpen.id or nil) ~= previousOpen
    and snapshot.projectOpen ~= nil then
    for index, project in ipairs(snapshot.projects or {}) do
      if project.id == snapshot.projectOpen.id then
        projectIndex = index - 1
        bucketIndex = 0
      end
    end
  end

  if value.revision ~= previousRevision
    or value.busy ~= previousBusy
    or value.loading ~= previousLoading
    or value.projectsLoading ~= previousProjectsLoading
    or value.error ~= previousError
    or (snapshot.counts or {}).overdue ~= previousOverdue
    or (selectedProject() or {}).title ~= previousProjectTitle
    or (snapshot.projectOpen ~= nil and snapshot.projectOpen.id or nil) ~= previousOpen
    or #(snapshot.projectTasks or {}) ~= previousOpenTasks
    or #(snapshot.projectBuckets or {}) ~= previousOpenBuckets
    or snapshot.projectLoading ~= previousProjectLoading then
    dirty = true
    if opened then
      render()
    end
  end
  if opened then
    warnSamePriority()
  end
  requestBucketsForSelection()
end

-- The snapshot is re-read on every revision push: the big table itself is not
-- guaranteed to be delivered to the panel.
noctalia.state.watch(REV_KEY, function(value)
  if value == nil or value == snapshot.revision then
    return
  end
  local fresh = noctalia.state.get(STATE_KEY)
  if type(fresh) == "table" then
    applySnapshot(fresh)
    if opened then
      render()
    end
  end
end)

noctalia.state.watch(STATE_KEY, function(value)
  if type(value) == "table" then
    applySnapshot(value)
  end
end)

noctalia.state.watch(RESULT_KEY, function(result)
  if type(result) ~= "table" then
    return
  end
  if type(result.requestId) ~= "string" or not result.requestId:match("^panel%-") then
    return
  end
  if (result.action or "") == "close_project" and result.ok == true then
    return
  end
  feedback = tostring(result.message or "")
  feedbackError = result.ok ~= true
  feedbackTimestamp = noctalia.nowMs()
  panel.setNeedsFrameTick(true)
  local action = result.action or ""
  if action == "complete" or action == "postpone" or action == "bulk_move"
    or action == "bulk_complete" or action == "bulk_postpone" then
    bulkBusy = false
  end
  dirty = true
  if opened then
    render()
  end
end)

function onOpen(_context)
  opened = true
  kanbanCompact = noctalia.getConfig("compact_default") == true
  addDueDefault = tonumber(noctalia.getConfig("add_due_default")) or 0
  filterDone = noctalia.getConfig("show_completed_default") == true
  focusedField = "title"
  focusRev += 1
  feedback = ""
  panel.setNeedsFrameTick(false)
  send("refresh")
  if filterDone then
    send("load_done")
  end
  if tab == "projects" then
    send("load_projects")
  end
  requestBuckets()
  samePriorityState = false
  warnSamePriority()
  render()
end

function onClose()
  heldArrow = 0
  clearSelection()
  opened = false
  panel.close()
end
-- Clicking empty space (not a button or input) clears the selection.
function onBackgroundClick()
  if next(selectedIds) ~= nil then
    clearSelection()
    feedback = ""
    panel.setNeedsFrameTick(false)
    render()
  end
end

-- Auto-hide action feedback after 3 seconds.
function onFrameTick(deltaMs)
  if heldArrow ~= 0 then
    moveSelection(heldArrow)
  end
  if feedback ~= "" and noctalia.nowMs() - feedbackTimestamp >= 3000 then
    feedback = ""
    feedbackError = false
    if heldArrow == 0 then
      panel.setNeedsFrameTick(false)
    end
    render()
  end
end

function onRefresh()
  send("refresh")
  if tab == "projects" then
    send("load_projects", { force = true })
  end
  if filterDone then
    send("load_done")
  end
  requestBuckets()
end

local function switchTab(next)
  tab = next
  clearSelection()
  if next == "projects" then
    send("load_projects")
  elseif projectOpen() ~= nil then
    snapshot.projectOpen = nil
    send("close_project")
  end
  warnSamePriority()
  render()
end

function onTabToday() switchTab("today") end
function onTabUpcoming() switchTab("upcoming") end
function onTabProjects() switchTab("projects") end

function onAddChange(value)
  addText = type(value) == "string" and value or ""
end
function onAddDueChange(index)
  local value = tonumber(index)
  if value == nil then
    return
  end
  if value >= 4 then
    -- Only seed the days field when entering Custom from a preset;
    -- re-picking Custom while already custom must keep the typed days.
    if not addDueCustom then
      addDueCustom = true
      addDueText = ""
      addDueKey += 1
    end
  else
    addDueCustom = false
    addDueDays = dueOffsetDays(value)
  end
  render()
end

function onAddDueTextChange(value)
  local raw = type(value) == "string" and value or ""
  -- Cap at 3 digits (max 365) so the typed numbers can never reach the
  -- "days" label painted over the right side of the field.
  local sanitized = dueDigits(raw):sub(1, 3)
  addDueText = sanitized
  local days = clampedDueDays(sanitized)
  if days ~= nil then
    addDueDays = days
  end
  if sanitized ~= raw then
    -- Letters, pasted punctuation, etc.: recreate the field seeded
    -- with the sanitized digits. Valid digit keystrokes keep the same
    -- key (host text/cursor survive) but still re-render so the
    -- underline tracks the digit count. (The "+"/"days" labels are
    -- separate nodes, so they can never be deleted.)
    addDueKey += 1
  end
  render()
end

function onAddPriorityChange(index)
  local value = tonumber(index)
  if value ~= nil then
    addPriority = math.max(0, math.min(5, math.floor(value)))
  end
  render()
end

function onAddSubmit()
  local title = noctalia.string.trim(addText)
  if title == "" then
    feedback = ""
    return
  end
  local project = selectedProject()
  local bucket = selectedBucket()
  local dueDays = addDueDays
  if addDueCustom then
    -- Empty field defaults to the configured default offset (the faint
    -- placeholder number), matching what the placeholder shows.
    dueDays = clampedDueDays(addDueText) or addDueDefault
  end
  send("add", {
    title = title,
    projectId = project ~= nil and project.id or nil,
    bucketId = bucket ~= nil and bucket.id or nil,
    days = dueDays,
    priority = addPriority,
  })
  addText = ""
  addKey += 1
  render()
end

function onProjectChange(index)
  local value = tonumber(index)
  if value == nil then
    return
  end
  projectIndex = math.max(0, math.floor(value))
  bucketIndex = 0
  addDueCustom = false
  addDueDays = 0
  addDueText = ""
  addDueKey += 1
  addPriority = 0
  requestBuckets()
  render()
end

function onBucketChange(index)
  local value = tonumber(index)
  if value == nil then
    return
  end
  bucketIndex = math.max(0, math.floor(value))
  render()
end

function onComplete()
  local task = selectedTask()
  if task then
    send("complete", { taskId = task.id })
  end
end

function onPostpone1()
  local task = selectedTask()
  if task then
    send("postpone", { taskId = task.id, days = 1 })
  end
end

function onPostpone3()
  local task = selectedTask()
  if task then
    send("postpone", { taskId = task.id, days = 3 })
  end
end

function onOpenTask()
  local task = selectedTask()
  if task then
    send("open", { taskId = task.id, url = task.url })
  end
end

function onCopyTask()
  local task = selectedTask()
  if task then
    send("copy", { text = task.title })
  end
end

function onOpenTaskProject()
  local task = selectedTask()
  if task and task.projectId then
    send("load_buckets", { projectId = task.projectId })
    send("open_project", { projectId = task.projectId })
  end
end

function onProjectBack()
  clearSelection()
  send("close_project")
  render()
end

function onToggleCompact()
  kanbanCompact = not kanbanCompact
  render()
end

function onOpenProject()
  local open = projectOpen()
  local project = selectedProject()
  local id = open ~= nil and open.id or (project ~= nil and project.id or nil)
  if id ~= nil then
    send("open", { url = `{snapshot.base or ""}/projects/{id}` })
  end
end

-- Dropping a row on a bucket moves the task there.
function onDropTask(payload, value)
  local taskId = tonumber(payload)
  local bucketId = tonumber(value)
  if taskId ~= nil and bucketId ~= nil then
    send("move_task", { taskId = taskId, bucketId = bucketId })
  end
end

-- Bulk actions: one command per batch so the service can process them serially.
function onBulkComplete()
  local tasks = selectedTasks()
  local ids = {}
  for _, task in ipairs(tasks) do
    if task.done ~= true then
      table.insert(ids, task.id)
    end
  end
  if #ids == 0 then
    feedback = tr("result.bulk_partial", { ok = 0, fail = #tasks })
    feedbackError = true
    render()
    return
  end
  bulkBusy = true
  feedback = ""
  send("bulk_complete", { taskIds = ids, target = true })
  render()
end

function onBulkReopen()
  local tasks = selectedTasks()
  local ids = {}
  for _, task in ipairs(tasks) do
    if task.done == true then
      table.insert(ids, task.id)
    end
  end
  if #ids == 0 then
    feedback = tr("result.bulk_partial", { ok = 0, fail = #tasks })
    feedbackError = true
    render()
    return
  end
  bulkBusy = true
  feedback = ""
  send("bulk_complete", { taskIds = ids, target = false })
  render()
end

function onBulkPostpone1()
  local tasks = selectedTasks()
  local ids = {}
  for _, task in ipairs(tasks) do
    if task.due ~= nil then
      table.insert(ids, task.id)
    end
  end
  if #ids == 0 then
    feedback = tr("result.bulk_partial", { ok = 0, fail = #tasks })
    feedbackError = true
    render()
    return
  end
  bulkBusy = true
  feedback = ""
  send("bulk_postpone", { taskIds = ids, days = 1 })
  render()
end

function onBulkPostpone3()
  local tasks = selectedTasks()
  local ids = {}
  for _, task in ipairs(tasks) do
    if task.due ~= nil then
      table.insert(ids, task.id)
    end
  end
  if #ids == 0 then
    feedback = tr("result.bulk_partial", { ok = 0, fail = #tasks })
    feedbackError = true
    render()
    return
  end
  bulkBusy = true
  feedback = ""
  send("bulk_postpone", { taskIds = ids, days = 3 })
  render()
end

function onBulkOpen()
  local tasks = selectedTasks()
  if #tasks > 0 then
    send("open", { taskId = tasks[1].id, url = tasks[1].url })
  end
end

function onBulkCopy()
  local tasks = selectedTasks()
  if #tasks > 0 then
    local titles = {}
    for _, task in ipairs(tasks) do
      table.insert(titles, task.title)
    end
    send("copy", { text = table.concat(titles, "\n") })
  end
end

-- Task editing
function onEditTask()
  local task = selectedTask()
  if task == nil then
    return
  end
  editingTaskId = task.id
  editTitle = task.title or ""
  editDescription = task.description or ""
  editDueDate = task.dueDate or ""
  editPriority = task.priority or 0
  render()
end

function onCancelEdit()
  editingTaskId = nil
  editTitle = ""
  editDescription = ""
  editDueDate = ""
  editPriority = 0
  render()
end

function onEditTitleChange(value)
  editTitle = type(value) == "string" and value or ""
end

function onEditDescriptionChange(value)
  editDescription = type(value) == "string" and value or ""
end

function onEditDueDateChange(value)
  editDueDate = type(value) == "string" and value or ""
end

function onClearDueDate()
  editDueDate = ""
  render()
end

function onEditPriorityChange(index)
  local value = tonumber(index)
  if value ~= nil then
    editPriority = math.max(0, math.min(5, math.floor(value)))
  end
end

function onSaveEdit()
  if editingTaskId == nil then
    return
  end
  local title = noctalia.string.trim(editTitle)
  if title == "" then
    feedback = tr("result.failed", { error = "missing title" })
    feedbackError = true
    render()
    return
  end
  -- One command applies every field in a single request (the service runs one
  -- action at a time, so separate commands would be rejected as busy).
  send("update_task", {
    taskId = editingTaskId,
    title = title,
    description = editDescription,
    due_date = editDueDate,
    priority = editPriority,
  })
  onCancelEdit()
end

-- Filter / sort
function onFilterChange(value)
  filterText = type(value) == "string" and value or ""
  warnSamePriority()
  render()
end

function onFilterDoneChange(value)
  filterDone = value == "true"
  if not filterDone and sortBy == "completed" then
    sortBy = "due"
  end
  if filterDone then
    send("load_done")
  end
  warnSamePriority()
  render()
end

function onSortByChange(index)
  local value = tonumber(index)
  if value == nil then
    return
  end
  if value == 0 then
    sortBy = "due"
  elseif value == 1 then
    sortBy = "priority"
  elseif value == 3 then
    sortBy = "completed"
  else
    sortBy = "title"
  end
  warnSamePriority()
  render()
end

function onSortOrderChange(index)
  local value = tonumber(index)
  if value == nil then
    return
  end
  sortOrder = value == 0 and "asc" or "desc"
  warnSamePriority()
  render()
end

-- Tasks in the order they are rendered in the current view (for arrow keys).
visibleTasksInOrder = function()
  if tab == "projects" then
    if projectOpen() == nil then
      return {}
    end
    if #(snapshot.projectBuckets or {}) > 0 then
      local out = {}
      for _, bucket in ipairs(snapshot.projectBuckets) do
        for _, task in ipairs(applyFilterAndSort(bucket.tasks or {})) do
          table.insert(out, task)
        end
      end
      return out
    end
    return applyFilterAndSort(snapshot.projectTasks or {})
  end
  return applyFilterAndSort(tasksForTab())
end

warnSamePriority = function()
  if sortBy ~= "priority" then
    samePriorityState = false
    return
  end
  local tasks = visibleTasksInOrder()
  local same = #tasks >= 2
  if same then
    local first = tasks[1].priority
    for _, task in ipairs(tasks) do
      if task.priority ~= first then
        same = false
        break
      end
    end
  end
  local wasSame = samePriorityState
  samePriorityState = same
  if same and not wasSame then
    feedback = tr("panel.same_priority_warning")
    feedbackError = true
    feedbackTimestamp = noctalia.nowMs()
    panel.setNeedsFrameTick(true)
    render()
  end
end

moveSelection = function(delta)
  if editingTaskId then
    return
  end
  local now = noctalia.nowMs()
  if now - lastArrowMoveMs < 143 then
    return
  end
  lastArrowMoveMs = now
  local tasks = visibleTasksInOrder()
  if #tasks == 0 then
    return
  end
  local currentIndex = nil
  if selectionAnchor ~= nil then
    for i, task in ipairs(tasks) do
      if task.id == selectionAnchor then
        currentIndex = i
        break
      end
    end
  end
  if currentIndex == nil then
    local firstKey = next(selectedIds)
    local selectedId = firstKey ~= nil and tonumber(firstKey) or nil
    if selectedId ~= nil then
      for i, task in ipairs(tasks) do
        if task.id == selectedId then
          currentIndex = i
          break
        end
      end
    end
  end
  local target
  if currentIndex == nil then
    target = delta > 0 and 1 or #tasks
  else
    target = currentIndex + delta
    if target > #tasks then
      target = #tasks
    end
    if target < 1 then
      target = 1
    end
  end
  selectOnly(tasks[target].id)
  feedback = ""
  if heldArrow == 0 then
    panel.setNeedsFrameTick(false)
  end
  render()
end

-- Keyboard: Ctrl+A toggles select-all, Escape clears, Up/Down move through tasks.
function onKey(chord, pressed)
  local isPress = pressed == true or pressed == "true"
  if chord == "Down" or chord == "Up" then
    local dir = chord == "Down" and 1 or -1
    if isPress then
      heldArrow = dir
      moveSelection(dir)
      panel.setNeedsFrameTick(true)
    elseif heldArrow == dir then
      heldArrow = 0
      if feedback == "" then
        panel.setNeedsFrameTick(false)
      end
    end
    return
  end
  if chord == "Tab" or chord == "Shift+Tab" then
    if isPress and not editingTaskId then
      focusedField = focusedField == "title" and "filter" or "title"
      focusRev += 1
      render()
    end
    return
  end
  if not isPress then
    return
  end
  if chord == "Ctrl+a" then
    local tasks = applyFilterAndSort(tasksForTab())
    if #tasks > 0 then
      local allSelected = true
      for _, task in ipairs(tasks) do
        if not selectedIds[tostring(task.id)] then
          allSelected = false
          break
        end
      end
      if allSelected then
        clearSelection()
      else
        clearSelection()
        for _, task in ipairs(tasks) do
          selectedIds[tostring(task.id)] = true
        end
        selectionAnchor = tasks[1].id
      end
      feedback = ""
      panel.setNeedsFrameTick(false)
      render()
    end
  elseif chord == "Escape" then
    if next(selectedIds) ~= nil then
      clearSelection()
      feedback = ""
      panel.setNeedsFrameTick(false)
      render()
    end
  end
end
