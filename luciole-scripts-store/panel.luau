--!nonstrict
-- Luciole Scripts Store panel.
--
-- This entry is a thin view over store.luau:
--   * startScan() asks the store for rows and render() draws them.
--   * A toggle or action button runs one store operation, then rescans.
--   * Scans are coalesced (scanning/scanAgain) and tagged with a generation
--     number so a result that arrives after the panel closed is ignored.
--   * stateSignature() skips redraws when nothing visible changed, so the
--     two-second watch does not make the list flicker.
--   * Documentation opens in the separate "doc" layer; the panel only publishes
--     the selected text through shared plugin state.

local Store = require("./store.luau")

-- Scan control: one scan at a time, with a pending "scan again" flag and a
-- generation counter used to discard stale async results.
local panelOpen = false
local scanning = false
local scanAgain = false
local scanGeneration = 0
local closeButton = true

-- The latest scan snapshot, copied into module state so render() can be called
-- from callbacks without another scan.
local query = ""
local searchRevision = 0
local rows = {}
local available = 0
local enabled = 0
local visibleCount = 0
local hiddenNonScripts = 0
local entryCount = 0
local folderIssue = nil

-- Transient UI state: inline errors and the set of rows with an action running.
local errorMessage = nil
local pending = {}
local updateFailed = {}
local updating = false
local folderPending = false
local tickCounter = 0

-- Signature of the last rendered tree; see stateSignature().
local lastSignature = ""

local render
local startScan

-- Store warning codes map to translation keys so the renderer stays generic.
local WARNING_KEYS = {
  collision_modified = "warning_collision_modified",
  collision_folder = "warning_collision_folder",
  collision_broken = "warning_collision_broken",
  collision_other = "warning_collision_other",
  collision_owner = "warning_collision_owner",
  collision_symlink = "warning_collision_symlink",
  collision_unreadable = "warning_collision_unreadable",
  collision_manual = "warning_collision_manual",
  managed_not_exec = "warning_managed_not_exec",
  unsafe_mode = "warning_unsafe_mode",
  unsafe_owner = "warning_unsafe_owner",
  symlink = "warning_symlink",
  update_available = "warning_update_available",
}

-- Labels for the small action button attached to warning rows.
local ACTION_LABELS = {
  fix = "fix_permissions",
  update = "update_now",
}

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function sanitize(text)
  return (tostring(text):gsub("%c", "?"))
end

local function actionErrorText(err)
  if err == nil or err == "" then
    return tr("unknown_error")
  end
  if err == "changed_on_disk" then
    return tr("changed_on_disk")
  end
  if err == "identity_failed" then
    return tr("identity_failed")
  end
  if err == "stat_timeout" or err == "stat_failed" or err == "identity_parse"
    or err == "exec_timeout" or err == "exec_failed" then
    return tr("identity_check_failed")
  end
  if err == "symlink" then
    return tr("symlink_error")
  end
  if err == "not_managed" then
    return tr("not_managed")
  end
  if err == "link_failed" then
    return tr("link_failed")
  end
  return sanitize(err)
end

local function scanErrorText(err)
  if err == "invalid_scripts_dir" then
    return tr("invalid_scripts_dir")
  end
  if err == "no_home" then
    return tr("no_home")
  end
  if err == "scripts_dir_inside_plugin" then
    return tr("scripts_dir_inside_plugin")
  end
  return tr("scan_failed", { error = sanitize(err or "") })
end

local function warningText(row)
  local parts = {}
  for _, code in ipairs(row.warnings or {}) do
    local key = WARNING_KEYS[code]
    if key ~= nil then
      table.insert(parts, tr(key))
    end
  end
  if row.state == "collision" then
    table.insert(parts, tr("collision_hint"))
  end
  return table.concat(parts, " ")
end

local function warningGlyph(row)
  local warnings = row.warnings or {}
  for _, code in ipairs(warnings) do
    if code == "unsafe_owner" then
      return "lock"
    end
  end
  for _, code in ipairs(warnings) do
    if code == "symlink" then
      return "link"
    end
  end
  return "alert-triangle"
end

local function warningColor(row)
  local warnings = row.warnings or {}
  for _, code in ipairs(warnings) do
    if code == "unsafe_mode" or code == "unsafe_owner" or code == "collision_modified"
      or code == "collision_folder" or code == "collision_broken"
      or code == "collision_other" or code == "collision_owner"
      or code == "collision_symlink" or code == "collision_unreadable"
      or code == "collision_manual" then
      return "error"
    end
  end
  if row.action == "update" then
    return "primary"
  end
  return "on_surface_variant"
end

-- Cheap description of everything render() depends on. When it is unchanged,
-- renderIfChanged() skips the redraw; without this the watch would rebuild the
-- same tree every two seconds and reset hover/focus state.
local function stateSignature()
  local parts = {
    "scanning=" .. tostring(scanning),
    "error=" .. (errorMessage or ""),
    "query=" .. query,
    "available=" .. tostring(available),
    "enabled=" .. tostring(enabled),
    "visible=" .. tostring(visibleCount),
    "hidden=" .. tostring(hiddenNonScripts),
    "entries=" .. tostring(entryCount),
    "folder=" .. (folderIssue ~= nil and (folderIssue.kind .. ":" .. folderIssue.path) or ""),
    "folderPending=" .. tostring(folderPending),
  }
  local pendingKeys = {}
  for key in pairs(pending) do
    table.insert(pendingKeys, key)
  end
  table.sort(pendingKeys)
  table.insert(parts, "pending=" .. table.concat(pendingKeys, ","))
  for _, row in ipairs(rows) do
    table.insert(parts, table.concat({
      row.key,
      row.enabled and "1" or "0",
      row.state or "",
      table.concat(row.warnings or {}, "+"),
      row.action or "",
      row.readOnly and "ro" or "",
      row.path or "",
      row.hasDoc and "doc" or "",
    }, "|"))
  end
  return table.concat(parts, "\n")
end

local function renderIfChanged()
  if stateSignature() ~= lastSignature then
    render()
  end
end

local function setError(message)
  errorMessage = message
  render()
end

local function onFix(row)
  if pending[row.key] then
    return
  end
  pending[row.key] = true
  render()
  local mode
  if row.kind == "plugin" then
    mode = row.enabled and "744" or "644"
  else
    mode = "go-w"
  end
  Store.chmodPath(row.path, mode, function(ok, err)
    pending[row.key] = nil
    if not panelOpen then
      return
    end
    if ok then
      errorMessage = nil
    else
      errorMessage = tr("chmod_failed", { name = row.display, error = actionErrorText(err) })
    end
    startScan()
  end)
end

local function onUpdate(row)
  if pending[row.key] or row.expected == nil then
    return
  end
  updateFailed[row.name] = nil
  pending[row.key] = true
  render()
  Store.updateManaged({
    name = row.name,
    content = row.managedContent,
    expected = row.expected,
    path = row.path,
  }, function(ok, err)
    pending[row.key] = nil
    if not panelOpen then
      return
    end
    if ok then
      errorMessage = nil
    else
      updateFailed[row.name] = true
      errorMessage = tr("update_failed", { name = row.display, error = actionErrorText(err) })
    end
    startScan()
  end)
end

-- Handle a toggle from the UI. Plugin rows install/remove managed copies;
-- local rows only change the execute bit. Every path ends in a rescan so the
-- row reflects what actually happened on disk.
local function onToggle(row, wantEnabled)
  if pending[row.key] or row.readOnly then
    return
  end

  if row.kind == "plugin" then
    if row.state == "collision" then
      if wantEnabled then
        errorMessage = tr("collision")
        render()
      end
      return
    end
    if wantEnabled then
      if row.state == "missing" then
        pending[row.key] = true
        render()
        Store.install(row.name, row.managedContent, function(ok, err)
          pending[row.key] = nil
          if not panelOpen then
            return
          end
          if ok then
            errorMessage = nil
          else
            errorMessage = tr("install_failed", { name = row.display, error = actionErrorText(err) })
          end
          startScan()
        end)
      elseif row.state == "managed" or row.state == "outdated" then
        pending[row.key] = true
        render()
        Store.chmodPath(row.path, "744", function(ok, err)
          pending[row.key] = nil
          if not panelOpen then
            return
          end
          if ok then
            errorMessage = nil
          else
            errorMessage = tr("chmod_failed", { name = row.display, error = actionErrorText(err) })
          end
          startScan()
        end)
      end
    elseif row.state == "managed" or row.state == "outdated" then
      pending[row.key] = true
      render()
      Store.removeManaged(row.name, row.targetContent, function(ok, err)
        pending[row.key] = nil
        if not panelOpen then
          return
        end
        if ok then
          errorMessage = nil
        else
          errorMessage = tr("remove_failed", { name = row.display, error = actionErrorText(err) })
        end
        startScan()
      end)
    end
    return
  end

  pending[row.key] = true
  render()
  Store.chmodPath(row.path, wantEnabled and "u+x,go-w" or "a-x", function(ok, err)
    pending[row.key] = nil
    if not panelOpen then
      return
    end
    if ok then
      errorMessage = nil
    else
      errorMessage = tr("chmod_failed", { name = row.display, error = actionErrorText(err) })
    end
    startScan()
  end)
end

-- Apply the store's queued auto-updates one at a time. A failed update is
-- remembered by script name so later scans show a manual "Update now" button
-- instead of retrying forever.
local function applyUpdates(updates)
  if updating then
    return
  end
  local queue = {}
  for _, item in ipairs(updates) do
    if updateFailed[item.name] ~= true then
      table.insert(queue, item)
    end
  end
  if #queue == 0 then
    return
  end
  updating = true
  local index = 1
  local function nextUpdate()
    if not panelOpen then
      updating = false
      return
    end
    local item = queue[index]
    if item == nil then
      updating = false
      startScan()
      return
    end
    index += 1
    local key = "plugin:" .. item.name
    pending[key] = true
    render()
    Store.updateManaged(item, function(ok, err)
      pending[key] = nil
      if not panelOpen then
        updating = false
        return
      end
      if not ok then
        updateFailed[item.name] = true
        errorMessage = tr("update_failed", { name = sanitize(item.name), error = actionErrorText(err) })
      end
      render()
      nextUpdate()
    end)
  end
  nextUpdate()
end

-- Request a scan. If one is already running, set scanAgain so the current
-- result triggers another pass instead of running two stats at once.
startScan = function()
  if not panelOpen then
    return
  end
  if scanning then
    scanAgain = true
    return
  end
  scanning = true
  local generation = scanGeneration + 1
  scanGeneration = generation
  render()
  Store.scan({ skipUpdates = updateFailed }, function(result, err)
    if generation ~= scanGeneration or not panelOpen then
      return
    end
    scanning = false
    if result == nil then
      errorMessage = scanErrorText(err)
      scanAgain = false
      render()
      return
    end
    rows = result.rows
    available = result.available
    enabled = result.enabled
    visibleCount = result.visibleCount
    hiddenNonScripts = result.hiddenNonScripts
    entryCount = result.entryCount
    folderIssue = result.folderIssue
    if #result.updates > 0 then
      applyUpdates(result.updates)
    end
    renderIfChanged()
    if scanAgain then
      scanAgain = false
      startScan()
    end
  end)
end

local function onFixFolder()
  if folderPending then
    return
  end
  folderPending = true
  render()
  Store.fixFolder(function(ok, err)
    folderPending = false
    if not panelOpen then
      return
    end
    if not ok then
      errorMessage = tr("folder_fix_failed", { error = actionErrorText(err) })
    end
    startScan()
  end)
end

local function onOpenFolder()
  Store.openFolder(function(ok)
    if not panelOpen then
      return
    end
    if not ok then
      setError(tr("open_folder_failed"))
    end
  end)
end

local function onDismissError()
  errorMessage = nil
  render()
end

-- The info button publishes the bundled Markdown doc into shared plugin state
-- and shows the full-screen "doc" overlay layer. The panel itself stays open
-- behind the layer's dimmed scrim.
local function onShowDoc(row)
  local text, err = Store.readDoc(row.name)
  if text == nil then
    setError(tr("doc_read_failed", { name = row.display, error = sanitize(err or "") }))
    return
  end
  noctalia.state.set("doc", { title = row.display, text = text })
  noctalia.layer.show("doc")
end

local function onSearch(value)
  query = value
  render()
end

local function matches(row, q)
  if q == "" then
    return true
  end
  if string.find(string.lower(row.display), q, 1, true) ~= nil then
    return true
  end
  if row.kind == "local" and string.find("(local)", q, 1, true) ~= nil then
    return true
  end
  return false
end

-- One list row. Left to right: toggle, name (plus the local tag), a warning
-- icon or fix/update action, and finally the info button when the bundled
-- script has a readme/<name>.md document.
local function rowNode(row)
  local children = {}
  table.insert(children, ui.toggle({
    key = "toggle:" .. row.key,
    checked = row.enabled,
    -- A collision means another file already owns this name; the switch stays
    -- greyed out instead of failing when pressed. Symlink rows are read-only
    -- because toggling them would change the link target's permissions.
    enabled = pending[row.key] ~= true and row.state ~= "collision" and row.readOnly ~= true,
    onChange = function(value)
      onToggle(row, value == "true")
    end,
  }))

  local nameChildren = {
    ui.label({
      text = row.display,
      fontSize = 14,
      color = row.enabled and "on_surface" or "on_surface_variant",
      flexGrow = 1,
      maxLines = 2,
    }),
  }
  if row.kind == "local" then
    table.insert(nameChildren, ui.label({
      text = tr("local_tag"),
      fontSize = 11,
      color = "on_surface_variant",
    }))
  end
  table.insert(children, ui.row({ gap = 6, align = "center", flexGrow = 1 }, nameChildren))

  if #(row.warnings or {}) > 0 then
    local tooltip = warningText(row)
    local glyph = warningGlyph(row)
    local color = warningColor(row)
    if row.action ~= nil then
      local actionKey = ACTION_LABELS[row.action]
      local actionLabel = actionKey ~= nil and tr(actionKey) or row.action
      table.insert(children, ui.button({
        glyph = row.action == "update" and "download" or "tool",
        variant = "ghost",
        tooltip = tooltip .. " " .. actionLabel,
        enabled = pending[row.key] ~= true,
        onClick = function()
          if row.action == "update" then
            onUpdate(row)
          else
            onFix(row)
          end
        end,
      }))
    else
      table.insert(children, ui.row({ tooltip = tooltip, align = "center" }, {
        ui.glyph({ name = glyph, size = 16, color = color }),
      }))
    end
  end

  -- Right-most control: open the script's Markdown doc when the plugin ships
  -- one in readme/<script name>.md.
  if row.kind == "plugin" and row.hasDoc == true then
    table.insert(children, ui.button({
      key = "doc:" .. row.key,
      glyph = "info-circle",
      variant = "ghost",
      tooltip = tr("doc_tooltip", { name = row.display }),
      onClick = function()
        onShowDoc(row)
      end,
    }))
  end

  return ui.row({
    key = "row:" .. row.key,
    gap = 10,
    align = "center",
    paddingH = 10,
    paddingV = 8,
    fill = "surface_container/0.25",
    radius = 8,
  }, children)
end

local function banner(fill, glyph, text, color, action)
  local children = {
    ui.glyph({ name = glyph, size = 16, color = color }),
    ui.label({ text = text, fontSize = 12, color = color, flexGrow = 1, maxLines = 3 }),
  }
  if action ~= nil then
    table.insert(children, action)
  end
  return ui.row({
    fill = fill,
    radius = 8,
    paddingH = 10,
    paddingV = 8,
    align = "center",
    gap = 8,
  }, children)
end

-- Build the full panel tree from the latest snapshot. This is called often, so
-- it only reads module state and never starts async work itself.
render = function()
  local header = {
    ui.label({
      text = tr("title"),
      fontSize = 16,
      fontWeight = "bold",
      color = "on_surface",
      flexGrow = 1,
    }),
    ui.button({
      glyph = "folder",
      variant = "ghost",
      tooltip = tr("folder_tooltip"),
      onClick = onOpenFolder,
    }),
    ui.button({
      glyph = "refresh",
      variant = "ghost",
      tooltip = tr("refresh_tooltip"),
      enabled = not scanning and not updating,
      onClick = startScan,
    }),
    ui.button({
      glyph = "settings",
      variant = "ghost",
      tooltip = tr("settings_tooltip"),
      onClick = function()
        noctalia.openSettings()
      end,
    }),
  }
  if closeButton then
    table.insert(header, ui.button({
      glyph = "close",
      variant = "ghost",
      tooltip = tr("close_tooltip"),
      onClick = function()
        panel.close()
      end,
    }))
  end

  local children = {
    ui.row({ align = "center", gap = 8 }, header),
    ui.input({
      key = "search-" .. tostring(searchRevision),
      value = query,
      placeholder = tr("search_placeholder"),
      onChange = onSearch,
    }),
  }

  if errorMessage ~= nil then
    table.insert(children, banner("error/0.12", "alert-triangle", errorMessage, "error", ui.button({
      glyph = "close",
      variant = "ghost",
      onClick = onDismissError,
    })))
  end

  if folderIssue ~= nil then
    local text
    if folderIssue.kind == "owner" then
      text = tr("folder_owner", { path = sanitize(folderIssue.path) })
    else
      text = tr("folder_mode", { path = sanitize(folderIssue.path) })
    end
    local fix = nil
    if folderIssue.canFix then
      fix = ui.button({
        text = tr("fix_permissions"),
        variant = "secondary",
        enabled = not folderPending,
        onClick = onFixFolder,
      })
    end
    table.insert(children, banner("error/0.12", "alert-triangle", text, "error", fix))
  end

  if visibleCount > 64 then
    table.insert(children, banner(
      "primary/0.12",
      "alert-circle",
      tr("cap_warning", { count = visibleCount - 64 }),
      "primary",
      nil
    ))
  end
  if entryCount > 1024 then
    table.insert(children, banner(
      "primary/0.12",
      "alert-circle",
      tr("entry_cap_warning"),
      "primary",
      nil
    ))
  end

  local q = noctalia.string.trim(query):lower()
  local filtered = {}
  for _, row in ipairs(rows) do
    if matches(row, q) then
      table.insert(filtered, row)
    end
  end

  if scanning and #rows == 0 then
    table.insert(children, ui.column({ flexGrow = 1, align = "center", justify = "center" }, {
      ui.label({ text = tr("loading"), fontSize = 13, color = "on_surface_variant" }),
    }))
  elseif #rows == 0 then
    table.insert(children, ui.column({ flexGrow = 1, align = "center", justify = "center", gap = 6 }, {
      ui.glyph({ name = "script", size = 28, color = "on_surface_variant" }),
      ui.label({ text = tr("empty"), fontSize = 14, color = "on_surface" }),
      ui.label({
        text = tr("empty_hint"),
        fontSize = 11,
        color = "on_surface_variant",
        textAlign = "center",
        maxWidth = 420,
        maxLines = 3,
      }),
    }))
  elseif #filtered == 0 then
    table.insert(children, ui.column({ flexGrow = 1, align = "center", justify = "center" }, {
      ui.label({ text = tr("no_matches"), fontSize = 13, color = "on_surface_variant" }),
    }))
  else
    local list = {}
    for _, row in ipairs(filtered) do
      table.insert(list, rowNode(row))
    end
    table.insert(children, ui.scroll({
      key = "list",
      flexGrow = 1,
      gap = 6,
      paddingV = 2,
    }, list))
  end

  local footer = {
    ui.label({
      text = q ~= ""
        and tr("filtered_count", { shown = #filtered, total = #rows })
        or tr("count", { enabled = enabled, total = available }),
      fontSize = 11,
      color = "on_surface_variant",
      flexGrow = 1,
    }),
  }
  if hiddenNonScripts > 0 then
    table.insert(footer, ui.label({
      text = tr("hidden_nonscripts", { count = hiddenNonScripts }),
      fontSize = 11,
      color = "on_surface_variant",
    }))
  end
  if scanning then
    table.insert(footer, ui.label({
      text = tr("refreshing"),
      fontSize = 11,
      color = "on_surface_variant",
    }))
  end
  table.insert(children, ui.row({ align = "center", gap = 8 }, footer))

  lastSignature = stateSignature()
  panel.render(ui.column({
    flexGrow = 1,
    gap = 10,
    align = "stretch",
    padding = 12,
  }, children))
end

-- Panel lifecycle. onOpen resets every piece of per-open state, including the
-- scan flags, so a scan interrupted by a previous close cannot leave the panel
-- stuck in "scanning".
function onOpen(context)
  panelOpen = true
  closeButton = noctalia.getSetting("shell.show_close_buttons") ~= false
  query = ""
  searchRevision += 1
  rows = {}
  available = 0
  enabled = 0
  visibleCount = 0
  hiddenNonScripts = 0
  entryCount = 0
  folderIssue = nil
  errorMessage = nil
  pending = {}
  updateFailed = {}
  scanning = false
  scanAgain = false
  updating = false
  folderPending = false
  tickCounter = 0
  scanGeneration += 1
  lastSignature = ""
  Store.cleanupTemps()
  -- A doc overlay must never outlive the panel it belongs to.
  noctalia.layer.hide("doc")
  panel.setWantsSecondTicks(true)
  render()
  startScan()
end

-- Closing invalidates in-flight scans and actions and dismisses the doc layer.
function onClose()
  panelOpen = false
  scanGeneration += 1
  panel.setWantsSecondTicks(false)
  updating = false
  pending = {}
  noctalia.layer.hide("doc")
end

-- Second tick: refresh only when watch is on, nothing else is running, and this
-- is an even tick. That keeps the idle cost low while still noticing files
-- created outside the panel within a couple of seconds.
function update()
  if not panelOpen or scanning or updating or folderPending then
    return
  end
  for _ in pairs(pending) do
    return
  end
  tickCounter += 1
  if noctalia.getConfig("watch") ~= false and tickCounter % 2 == 0 then
    startScan()
  end
end

