--!nonstrict
-- Habits Panel: clean, essential habit tracking with dedicated viewing & management tabs.

local store = require("./store.luau")

local DRAG_TYPE = "mumenosman-habit"

local ICON_ROWS = {
  {
    { id = "none", labelKey = "icons.none", glyph = "circle" },
    { id = "target", labelKey = "icons.target", glyph = "target" },
    { id = "book", labelKey = "icons.book", glyph = "book" },
    { id = "run", labelKey = "icons.run", glyph = "run" },
    { id = "droplet", labelKey = "icons.droplet", glyph = "droplet" },
  },
  {
    { id = "code", labelKey = "icons.code", glyph = "code" },
    { id = "sun", labelKey = "icons.sun", glyph = "sun" },
    { id = "moon", labelKey = "icons.moon", glyph = "moon" },
    { id = "heart", labelKey = "icons.heart", glyph = "heart" },
    { id = "star", labelKey = "icons.star", glyph = "star" },
  },
}

local data = { habits = {} }
local activeTab = "habits" -- "habits" | "add"
local newHabitText = ""
local selectedIcon = "none"
local inputRev = 0
local cornerRadiusScale = 1.0
local pendingDeleteId = nil
local isOpen = false
local lastRenderedDate = nil
local loadError = nil
local statusError = nil
local nextIdSeq = 0

local render

local function reload()
  local loaded, err = store.load()
  data = loaded
  loadError = err
  if err == nil and statusError == noctalia.tr("error.load_failed") then
    statusError = nil
  end
end

local function persistOrRollback(rollbackFn)
  if loadError ~= nil then
    rollbackFn()
    statusError = noctalia.tr("error.load_failed")
    noctalia.notifyError(noctalia.tr("title"), statusError)
    return false
  end

  local ok, _err = store.save(data)
  if not ok then
    rollbackFn()
    statusError = noctalia.tr("error.save_failed")
    noctalia.notifyError(noctalia.tr("title"), statusError)
    return false
  end

  statusError = nil
  return true
end

local function toggleHabit(id)
  local today = store.today()
  for _, h in ipairs(data.habits) do
    if h.id == id then
      local hadHistory = type(h.history) == "table"
      if not hadHistory then
        h.history = {}
      end
      local prev = h.history[today]
      if prev == true then
        h.history[today] = nil
      else
        h.history[today] = true
      end
      persistOrRollback(function()
        if not hadHistory then
          h.history = nil
        else
          h.history[today] = prev
        end
      end)
      render()
      return
    end
  end
end

local function addHabit(name)
  local trimmed = noctalia.string.trim(name or "")
  if trimmed == "" then
    return
  end
  nextIdSeq += 1
  local id = string.format("h_%d_%d", noctalia.nowMs(), nextIdSeq)
  local icon = selectedIcon ~= "none" and selectedIcon or nil

  table.insert(data.habits, {
    id = id,
    name = trimmed,
    icon = icon,
    created_at = store.today(),
    history = {},
  })

  if persistOrRollback(function()
    table.remove(data.habits)
  end) then
    newHabitText = ""
    selectedIcon = "none"
    inputRev += 1
    activeTab = "habits"
  end
  render()
end

local function deleteHabit(id)
  for i, h in ipairs(data.habits) do
    if h.id == id then
      local removed = table.remove(data.habits, i)
      persistOrRollback(function()
        table.insert(data.habits, i, removed)
      end)
      pendingDeleteId = nil
      render()
      return
    end
  end
end

local function moveHabitTo(id, insertAt)
  local fromIndex = nil
  for i, h in ipairs(data.habits) do
    if h.id == id then
      fromIndex = i
      break
    end
  end
  if fromIndex == nil or type(insertAt) ~= "number" then
    return
  end
  if fromIndex == insertAt or fromIndex == insertAt - 1 then
    return
  end

  local moved = table.remove(data.habits, fromIndex)
  local target = insertAt
  if fromIndex < target then
    target -= 1
  end
  target = math.max(1, math.min(target, #data.habits + 1))
  if target == fromIndex then
    table.insert(data.habits, fromIndex, moved)
    return
  end

  table.insert(data.habits, target, moved)
  persistOrRollback(function()
    table.remove(data.habits, target)
    table.insert(data.habits, fromIndex, moved)
  end)
  render()
end

local function moveHabitUp(index)
  if index <= 1 or index > #data.habits then
    return
  end
  local h = table.remove(data.habits, index)
  table.insert(data.habits, index - 1, h)
  persistOrRollback(function()
    table.remove(data.habits, index - 1)
    table.insert(data.habits, index, h)
  end)
  render()
end

local function moveHabitDown(index)
  if index < 1 or index >= #data.habits then
    return
  end
  local h = table.remove(data.habits, index)
  table.insert(data.habits, index + 1, h)
  persistOrRollback(function()
    table.remove(data.habits, index + 1)
    table.insert(data.habits, index, h)
  end)
  render()
end

function onHabitDrop(payload, value)
  local id = tostring(payload)
  local insertAt = tonumber(value)
  if id == nil or insertAt == nil then
    return
  end
  moveHabitTo(id, insertAt)
end

function onNewHabitChange(value)
  newHabitText = value
end

function onNewHabitSubmit(value)
  addHabit(value or newHabitText)
end

function onAddClicked()
  addHabit(newHabitText)
end

-- Insertion zone for drag-and-drop reordering
local function insertionZone(index)
  return ui.dropZone({
    key = "gap-" .. tostring(index),
    accepts = { DRAG_TYPE },
    value = tostring(index),
    onDrop = "onHabitDrop",
    height = 3,
    radius = 4,
    expandOnDrag = true,
    hitSlop = 20,
  })
end

-- Clean minimal completion metric: numbers above, thin hairline below
local function completionHeader(summary)
  local isComplete = summary.total > 0 and summary.completed == summary.total
  local progressFill = isComplete and "primary" or "on_surface"

  return ui.column({
    key = "completion_header",
    gap = 6,
    align = "stretch",
  }, {
    ui.row({ align = "center" }, {
      ui.label({
        text = noctalia.tr("daily_completion"),
        fontSize = 11,
        fontWeight = "bold",
        color = "on_surface_variant",
        flexGrow = 1,
      }),
      ui.label({
        text = string.format("%d/%d  ·  %d%%", summary.completed, summary.total, summary.percent),
        fontSize = 12,
        fontWeight = "bold",
        color = isComplete and "primary" or "on_surface",
      }),
    }),
    ui.progress({
      progress = summary.total > 0 and (summary.completed / summary.total) or 0,
      height = 2,
      fill = progressFill,
    }),
  })
end

-- Tab 1: Viewing, checking off, and drag-and-drop reordering habits
local function viewingTab(today, cornerRadius)
  if #data.habits == 0 then
    return ui.column({
      key = "empty_habits_view",
      gap = 8,
      align = "center",
      padding = 32,
      flexGrow = 1,
    }, {
      ui.glyph({ name = "circle-check", size = 28, color = "on_surface_variant" }),
      ui.label({
        text = noctalia.tr("empty_habits_title"),
        fontSize = 13,
        fontWeight = "medium",
        color = "on_surface",
      }),
      ui.label({
        text = noctalia.tr("empty_habits_hint"),
        fontSize = 11,
        color = "on_surface_variant",
      }),
    })
  end

  local rows = {}
  for i, h in ipairs(data.habits) do
    table.insert(rows, insertionZone(i))

    local isDone = h.history and h.history[today] == true

    local rowChildren = {
      ui.dragSource({
        key = "grip_" .. h.id,
        dragType = DRAG_TYPE,
        payload = tostring(h.id),
        previewAncestor = 1,
        liftFromLayout = true,
        width = 18,
        height = 18,
        align = "center",
        justify = "center",
        tooltip = noctalia.tr("tooltip.drag_reorder"),
      }, {
        ui.glyph({
          name = "grip-vertical",
          size = 14,
          color = "outline_variant",
        }),
      }),
      -- Green icon when completed, muted outline when unfinished
      ui.glyph({
        name = isDone and "circle-check" or "circle",
        size = 18,
        color = isDone and "primary" or "outline_variant",
      }),
    }

    if h.icon and h.icon ~= "" and h.icon ~= "none" then
      table.insert(rowChildren, ui.glyph({
        name = h.icon,
        size = 15,
        color = isDone and "primary" or "on_surface",
      }))
    end

    table.insert(rowChildren, ui.label({
      text = h.name,
      fontSize = 13,
      fontWeight = isDone and "normal" or "medium",
      color = isDone and "on_surface_variant" or "on_surface",
      flexGrow = 1,
      maxLines = 1,
    }))

    table.insert(rows, ui.row({
      key = "habit_view_" .. h.id .. (isDone and "_done" or ""),
      gap = 10,
      align = "center",
      padding = 10,
      paddingH = 12,
      fill = isDone and "surface_container/0.2" or "surface_container/0.4",
      radius = 6 * cornerRadius,
      onClick = function()
        toggleHabit(h.id)
      end,
    }, rowChildren))
  end

  table.insert(rows, insertionZone(#data.habits + 1))

  return ui.scroll({
    key = "scroll_habits_list",
    flexGrow = 1,
    gap = 4,
  }, rows)
end

-- Tab 2: Adding and managing habits (with arrow reordering and delete)
local function addTab(cornerRadius)
  local function makeIconRow(options)
    local buttons = {}
    for _, opt in ipairs(options) do
      local isSelected = selectedIcon == opt.id
      table.insert(buttons, ui.button({
        glyph = opt.glyph,
        variant = isSelected and "secondary" or "ghost",
        controlSize = "sm",
        flexGrow = 1,
        tooltip = noctalia.tr(opt.labelKey),
        onClick = function()
          selectedIcon = opt.id
          render()
        end,
      }))
    end
    return ui.row({ gap = 4, align = "center" }, buttons)
  end

  local manageRows = {}
  for i, h in ipairs(data.habits) do
    local isPendingDelete = pendingDeleteId == h.id
    local itemChildren = {}

    if h.icon and h.icon ~= "" and h.icon ~= "none" then
      table.insert(itemChildren, ui.glyph({
        name = h.icon,
        size = 14,
        color = "on_surface_variant",
      }))
    else
      table.insert(itemChildren, ui.glyph({
        name = "circle",
        size = 12,
        color = "outline_variant",
      }))
    end

    table.insert(itemChildren, ui.label({
      text = h.name,
      fontSize = 13,
      fontWeight = "medium",
      color = "on_surface",
      flexGrow = 1,
      maxLines = 1,
    }))

    if isPendingDelete then
      table.insert(itemChildren, ui.label({ text = noctalia.tr("confirm_delete"), color = "error", fontSize = 11 }))
      table.insert(itemChildren, ui.button({
        glyph = "check",
        variant = "destructive",
        controlSize = "sm",
        tooltip = noctalia.tr("tooltip.confirm_delete"),
        onClick = function()
          deleteHabit(h.id)
        end,
      }))
      table.insert(itemChildren, ui.button({
        glyph = "x",
        variant = "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr("tooltip.cancel_delete"),
        onClick = function()
          pendingDeleteId = nil
          render()
        end,
      }))
    else
      table.insert(itemChildren, ui.button({
        glyph = "arrow-up",
        variant = "ghost",
        controlSize = "sm",
        enabled = i > 1,
        tooltip = noctalia.tr("tooltip.move_up"),
        onClick = function()
          moveHabitUp(i)
        end,
      }))
      table.insert(itemChildren, ui.button({
        glyph = "arrow-down",
        variant = "ghost",
        controlSize = "sm",
        enabled = i < #data.habits,
        tooltip = noctalia.tr("tooltip.move_down"),
        onClick = function()
          moveHabitDown(i)
        end,
      }))
      table.insert(itemChildren, ui.button({
        glyph = "trash",
        variant = "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr("tooltip.delete_habit"),
        onClick = function()
          pendingDeleteId = h.id
          render()
        end,
      }))
    end

    table.insert(manageRows, ui.row({
      key = "manage_" .. h.id,
      gap = 6,
      align = "center",
      padding = 8,
      paddingH = 10,
      fill = "surface_container/0.3",
      radius = 6 * cornerRadius,
    }, itemChildren))
  end

  return ui.column({
    key = "add_tab_column",
    flexGrow = 1,
    gap = 12,
    align = "stretch",
  }, {
    -- New Habit Input Form
    ui.column({ gap = 8, align = "stretch" }, {
      ui.row({ gap = 8, align = "center" }, {
        ui.input({
          key = "new_habit_input_" .. tostring(inputRev),
          value = newHabitText,
          placeholder = noctalia.tr("input_placeholder"),
          flexGrow = 1,
          onChange = "onNewHabitChange",
          onSubmit = "onNewHabitSubmit",
        }),
        ui.button({
          glyph = "plus",
          variant = "primary",
          tooltip = noctalia.tr("add_button"),
          onClick = "onAddClicked",
        }),
      }),
      -- Icon Picker in 2 balanced rows (5 icons each)
      makeIconRow(ICON_ROWS[1]),
      makeIconRow(ICON_ROWS[2]),
    }),

    -- Manage Existing Habits Section
    ui.label({
      text = noctalia.tr("manage_habits"),
      fontSize = 11,
      fontWeight = "bold",
      color = "on_surface_variant",
    }),

    #manageRows > 0 and ui.scroll({
      key = "scroll_manage_list",
      flexGrow = 1,
      gap = 6,
    }, manageRows) or ui.label({
      text = noctalia.tr("no_habits_created"),
      fontSize = 12,
      color = "on_surface_variant",
    }),
  })
end

render = function()
  local today = store.today()
  lastRenderedDate = today
  local summary = store.summary(data, today)

  local tabBar = ui.row({
    key = "main_tab_bar",
    gap = 3,
    fill = "surface_container/0.5",
    radius = 6 * cornerRadiusScale,
    padding = 3,
    align = "center",
  }, {
    ui.button({
      key = "btn_tab_habits",
      text = noctalia.tr("tab_habits"),
      variant = activeTab == "habits" and "secondary" or "ghost",
      controlSize = "sm",
      flexGrow = 1,
      opacity = activeTab == "habits" and 1.0 or 0.45,
      onClick = function()
        activeTab = "habits"
        pendingDeleteId = nil
        render()
      end,
    }),
    ui.button({
      key = "btn_tab_add",
      text = noctalia.tr("tab_add"),
      variant = activeTab == "add" and "secondary" or "ghost",
      controlSize = "sm",
      flexGrow = 1,
      opacity = activeTab == "add" and 1.0 or 0.45,
      onClick = function()
        activeTab = "add"
        pendingDeleteId = nil
        render()
      end,
    }),
  })

  local tabBody
  if activeTab == "habits" then
    tabBody = ui.column({
      key = "tab_body_habits",
      flexGrow = 1,
      gap = 12,
      align = "stretch",
    }, {
      completionHeader(summary),
      viewingTab(today, cornerRadiusScale),
    })
  else
    tabBody = ui.column({
      key = "tab_body_add",
      flexGrow = 1,
      gap = 12,
      align = "stretch",
    }, {
      addTab(cornerRadiusScale),
    })
  end

  local rootChildren = { tabBar }
  if loadError ~= nil or statusError ~= nil then
    local bannerChildren = {
      ui.glyph({ name = "alert-circle", size = 16, color = "on_error_container" }),
      ui.label({
        text = statusError or noctalia.tr("error.load_failed"),
        fontSize = 11,
        color = "on_error_container",
        flexGrow = 1,
        maxLines = 2,
      }),
    }
    if loadError == nil then
      table.insert(bannerChildren, ui.button({
        glyph = "x",
        variant = "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr("tooltip.dismiss"),
        onClick = function()
          statusError = nil
          render()
        end,
      }))
    end
    table.insert(rootChildren, ui.row({
      key = "error_banner",
      gap = 8,
      align = "center",
      padding = 8,
      paddingH = 10,
      fill = "error_container",
      radius = 6 * cornerRadiusScale,
    }, bannerChildren))
  end
  table.insert(rootChildren, tabBody)

  panel.render(ui.column({
    key = "root_panel_column",
    flexGrow = 1,
    gap = 12,
    align = "stretch",
    padding = 16,
  }, rootChildren))
end

function onOpen(_context)
  isOpen = true
  cornerRadiusScale = noctalia.getSetting("shell.corner_radius_scale") or 1.0
  pendingDeleteId = nil
  activeTab = "habits"
  noctalia.setUpdateInterval(30000)
  reload()
  render()
end

function onClose()
  isOpen = false
  pendingDeleteId = nil
  noctalia.setUpdateInterval(0)
end

function update()
  if not isOpen then
    return
  end
  if store.today() ~= lastRenderedDate then
    render()
  end
end

reload()
