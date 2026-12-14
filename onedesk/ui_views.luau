--!nonstrict
-- Declarative UI view builders for OneDesk panel.
-- Uses only production-verified ui.* primitives and global callback names
-- provided by panel.luau via ctx.cb / ctx.rowCb.

local shared = require("./shared.luau")

local M = {}

local fileRowCache = {}
local filteredCache = {}

function M.clearFileRowCache()
  fileRowCache = {}
  filteredCache = {}
end

function M.clearRowCache()
  fileRowCache = {}
  filteredCache = {}
end

local function tr(key, values)
  return noctalia.tr(key, values)
end

-- Wrap ui.label in a fixed-height ui.column when vertical bounds are required,
-- because Noctalia v5.4.1 accepts label.height without applying it in layout.
local function fixedLabel(key, text, props, height)
  local node = ui.label({
    key = key,
    text = text,
    fontSize = props.fontSize,
    fontFamily = props.fontFamily,
    fontWeight = props.fontWeight,
    color = props.color,
    width = props.width,
    maxWidth = props.maxWidth,
    maxLines = props.maxLines,
    textAlign = props.textAlign,
    baseline = props.baseline,
  })
  if height ~= nil then
    return ui.column({
      key = key .. "-box",
      height = height,
      align = props.wrapAlign or "center",
      justify = props.wrapJustify or "center",
    }, { node })
  end
  return node
end

local function matchesQuery(item, needle)
  if needle == "" then
    return true
  end
  local hay = item.haystack
  if type(hay) ~= "string" or hay == "" then
    hay = string.lower((item.name or "") .. " " .. (item.ext or ""))
  end
  if hay:find(needle, 1, true) ~= nil then
    return true
  end
  local escName = string.lower(shared.formatFilename(item.name or ""))
  return escName:find(needle, 1, true) ~= nil
end

function M.filterItems(items, query)
  local list = type(items) == "table" and items or {}
  local needle = string.lower(shared.trim(query or ""))
  if needle == "" then
    return list
  end
  local out = {}
  for _, item in ipairs(list) do
    if matchesQuery(item, needle) then
      table.insert(out, item)
    end
  end
  return out
end

local function makeCallback(ctx, prefix, fn)
  if type(ctx.cb) == "function" then
    return ctx.cb(prefix, fn)
  end
  return nil
end

local function makeRowCallback(ctx, prefix, identity, fn)
  if type(ctx.rowCb) == "function" then
    return ctx.rowCb(prefix, identity, fn)
  end
  return makeCallback(ctx, prefix, fn)
end

local function renderHeader(ctx)
  local clock = type(ctx.clock) == "table" and ctx.clock or {}
  local timeText = type(clock.timeText) == "string" and clock.timeText ~= "" and clock.timeText or "--:--"
  local dateText = type(clock.dateText) == "string" and clock.dateText or ""

  local clockChildren = {
    fixedLabel("header-clock-time", timeText, {
      fontSize = 13,
      fontWeight = "bold",
      color = "primary",
    }, 20),
  }
  if dateText ~= "" then
    table.insert(clockChildren, fixedLabel("header-clock-sep", "•", {
      fontSize = 11,
      color = "on_surface_variant",
    }, 20))
    table.insert(clockChildren, fixedLabel("header-clock-date", dateText, {
      fontSize = 11,
      color = "on_surface_variant",
    }, 20))
  end

  local left = {
    ui.row({ key = "header-brand", align = "center", gap = 8 }, {
      ui.glyph({ name = "folder", size = 18, color = "primary" }),
      fixedLabel("header-title", tr("panel.title"), {
        fontSize = 15,
        fontWeight = "bold",
        color = "on_surface",
      }, 22),
    }),
    ui.row({
      key = "header-clock",
      paddingH = 10,
      paddingV = 4,
      fill = "surface_container",
      radius = 6,
      gap = 6,
      align = "center",
    }, clockChildren),
  }

  local nav = {
    ui.button({
      glyph = "x",
      width = 28,
      height = 28,
      glyphSize = 14,
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("panel.close"),
      onClick = makeCallback(ctx, "closePanel", function()
        if ctx.onClose then ctx.onClose() end
      end),
    }),
  }

  return ui.row({
    key = "panel-header",
    align = "center",
    justify = "space_between",
    gap = 8,
  }, {
    ui.row({ key = "header-left", align = "center", gap = 10 }, left),
    ui.row({ key = "header-nav", align = "center", gap = 4 }, nav),
  })
end

local function fileRow(ctx, item)
  local id = tostring(item.path or item.name or "")
  local itemRoot = tostring(item.rootDir or "")
  local selectedMap = type(ctx.selectedFiles) == "table" and ctx.selectedFiles or {}
  local isSelected = selectedMap[id] == true
  local confirmingTrash = ctx.confirmTrashPath ~= nil
    and ctx.confirmTrashPath == id
    and (ctx.confirmTrashRoot == nil or ctx.confirmTrashRoot == itemRoot)
  local useTrash = ctx.useTrash ~= false
  local cacheKey = id
    .. "|" .. itemRoot
    .. "|" .. (item.isDir and "d" or "f")
    .. "|" .. tostring(item.size or 0)
    .. "|" .. tostring(item.mtime or 0)
    .. "|" .. (item.pinned and "p" or "-")
    .. "|" .. (isSelected and "s" or "-")
    .. "|" .. (useTrash and "t" or "x")
    .. "|" .. (confirmingTrash and "confirm" or "-")
  local cached = fileRowCache[cacheKey]
  if cached ~= nil then
    return cached
  end

  local metaText = item.isDir and tr("panel.folder_tag") or shared.formatBytes(item.size or 0)
  local actions = {
    ui.button({
      glyph = "pin",
      width = 28,
      height = 28,
      glyphSize = 14,
      variant = "ghost",
      controlSize = "sm",
      selected = item.pinned == true,
      tooltip = item.pinned and tr("panel.unpin") or tr("panel.pin"),
      onClick = makeRowCallback(ctx, "filePin", id, function()
        if ctx.onPinFile then ctx.onPinFile(item) end
      end),
    }),
    ui.button({
      glyph = "copy",
      width = 28,
      height = 28,
      glyphSize = 14,
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("panel.copy_file"),
      onClick = makeRowCallback(ctx, "fileCopy", id, function()
        if ctx.onCopyFile then ctx.onCopyFile(item) end
      end),
    }),
    ui.button({
      glyph = "external-link",
      text = tr("panel.open"),
      height = 28,
      glyphSize = 14,
      variant = "ghost",
      controlSize = "sm",
      onClick = makeRowCallback(ctx, "fileOpen", id, function()
        if ctx.onOpenFile then ctx.onOpenFile(item) end
      end),
    }),
  }

  local fullEscName = shared.formatFilename(item.name)
  local rowConfirmPrompt = tr(useTrash and "panel.confirm_trash_single_prompt" or "panel.confirm_delete_single_prompt", { name = fullEscName })

  if confirmingTrash then
    table.insert(actions, ui.button({
      glyph = "check",
      text = useTrash and tr("panel.confirm_trash") or tr("panel.confirm_delete"),
      height = 28,
      glyphSize = 14,
      controlSize = "sm",
      selected = true,
      tooltip = rowConfirmPrompt,
      onClick = makeRowCallback(ctx, "fileTrashYes", id, function()
        if ctx.onConfirmTrash then ctx.onConfirmTrash(item) end
      end),
    }))
    table.insert(actions, ui.button({
      glyph = "x",
      text = tr("panel.cancel"),
      height = 28,
      glyphSize = 14,
      variant = "ghost",
      controlSize = "sm",
      onClick = makeRowCallback(ctx, "fileTrashNo", id, function()
        if ctx.onCancelTrash then ctx.onCancelTrash() end
      end),
    }))
  else
    table.insert(actions, ui.button({
      glyph = "trash",
      width = 28,
      height = 28,
      glyphSize = 14,
      variant = "ghost",
      controlSize = "sm",
      tooltip = useTrash and tr("panel.trash") or tr("panel.delete"),
      onClick = makeRowCallback(ctx, "fileTrashReq", id, function()
        if ctx.onRequestTrash then ctx.onRequestTrash(item) end
      end),
    }))
  end

  local displayName = shared.truncateMiddleDisplay(fullEscName, 52)
  local node = ui.row({
    key = "file-row-" .. id,
    gap = 6,
    align = "center",
    paddingH = 8,
    paddingV = 5,
    fill = (isSelected or item.pinned) and "secondary_container" or "surface_container",
    border = isSelected and "primary" or nil,
    borderWidth = isSelected and 1 or 0,
    radius = 6,
  }, {
    ui.button({
      key = "file-check-" .. id,
      glyph = isSelected and "square-check" or "square",
      width = 26,
      height = 26,
      glyphSize = 15,
      variant = isSelected and "primary" or "ghost",
      controlSize = "sm",
      selected = isSelected,
      tooltip = isSelected and tr("panel.deselect_file") or tr("panel.select_file"),
      onClick = makeRowCallback(ctx, "fileCheck", id, function()
        if ctx.onToggleFileSelect then
          ctx.onToggleFileSelect(item)
        elseif ctx.onSelectFile then
          ctx.onSelectFile(item)
        end
      end),
    }),
    ui.button({
      key = "file-select-" .. id,
      glyph = item.isDir and "folder" or "file",
      text = displayName,
      height = 28,
      glyphSize = 15,
      fontSize = 13,
      variant = "ghost",
      controlSize = "sm",
      contentAlign = "start",
      tooltip = fullEscName,
      flexGrow = 1,
      onClick = makeRowCallback(ctx, "fileSelect", id, function()
        if ctx.onSelectFile then ctx.onSelectFile(item) end
      end),
    }),
    fixedLabel("file-meta-" .. id, metaText, {
      fontSize = 11,
      color = (isSelected or item.pinned) and "on_secondary_container" or "on_surface_variant",
      width = 62,
      maxLines = 1,
      textAlign = "end",
      wrapAlign = "stretch",
    }, 20),
    ui.row({ key = "file-actions-" .. id, gap = 3, align = "center" }, actions),
  })

  fileRowCache[cacheKey] = node
  return node
end

local function renderConfirmBanner(barKey, labelKey, actionsKey, promptText, actionButtons)
  local promptCtor = type(ui.fillLabel) == "function" and ui.fillLabel or ui.label
  return ui.column({
    key = barKey,
    gap = 6,
    align = "stretch",
    paddingH = 10,
    paddingV = 8,
    fill = "secondary_container",
    border = "error",
    borderWidth = 1,
    radius = 6,
  }, {
    promptCtor({
      key = labelKey,
      text = promptText,
      fontSize = 12,
      fontWeight = "bold",
      color = "error",
      maxLines = 2,
    }),
    ui.row({
      key = actionsKey,
      gap = 6,
      align = "center",
      justify = "end",
    }, actionButtons),
  })
end

local function appendTruncationNotice(ctx, sectionPrefix, rows, shown, total)
  local noticeChildren = {
    ui.label({
      text = tr("panel.showing_partial", { shown = shown, total = total }),
      fontSize = 11,
      color = "on_surface_variant",
    }),
  }
  if ctx.onLoadMore then
    table.insert(noticeChildren, ui.button({
      text = tr("panel.load_more"),
      variant = "ghost",
      controlSize = "sm",
      onClick = makeCallback(ctx, sectionPrefix .. "LoadMore", ctx.onLoadMore),
    }))
  end
  table.insert(rows, ui.row({
    key = sectionPrefix .. "-truncation-notice-" .. tostring(shown),
    align = "center",
    justify = "space_between",
    paddingH = 8,
    paddingV = 4,
  }, noticeChildren))
end

local function renderFilesSection(ctx, state, limit)
  local files = type(ctx.files) == "table" and ctx.files or {}
  local items = type(files.items) == "table" and files.items or {}
  local sortBy = ctx.sortBy or "name"
  local needle = string.lower(shared.trim(ctx.fileSearch or ""))

  local actionBar = ui.row({ key = "files-action-bar", gap = 6, align = "center", justify = "space_between" }, {
    ui.button({
      glyph = "plus",
      text = tr("panel.import"),
      height = 28,
      glyphSize = 14,
      variant = "primary",
      controlSize = "sm",
      onClick = makeCallback(ctx, "importFiles", function()
        if ctx.onImportFiles then ctx.onImportFiles() end
      end),
    }),
    ui.row({ key = "files-sort-refresh-group", gap = 6, align = "center" }, {
      ui.row({ key = "files-sort-group", gap = 3, align = "center" }, {
        fixedLabel("files-sort-lbl", tr("panel.sort_label"), {
          fontSize = 11,
          color = "on_surface_variant",
        }, 20),
        ui.button({
          text = tr("panel.sort_name"),
          height = 26,
          variant = "ghost",
          controlSize = "sm",
          selected = sortBy == "name",
          onClick = makeCallback(ctx, "sortName", function()
            if ctx.onSetSort then ctx.onSetSort("name") end
          end),
        }),
        ui.button({
          text = tr("panel.sort_date"),
          height = 26,
          variant = "ghost",
          controlSize = "sm",
          selected = sortBy == "mtime",
          onClick = makeCallback(ctx, "sortDate", function()
            if ctx.onSetSort then ctx.onSetSort("mtime") end
          end),
        }),
        ui.button({
          text = tr("panel.sort_size"),
          height = 26,
          variant = "ghost",
          controlSize = "sm",
          selected = sortBy == "size",
          onClick = makeCallback(ctx, "sortSize", function()
            if ctx.onSetSort then ctx.onSetSort("size") end
          end),
        }),
      }),
      ui.button({
        glyph = "refresh",
        width = 28,
        height = 28,
        glyphSize = 14,
        variant = "ghost",
        controlSize = "sm",
        enabled = not files.syncing,
        tooltip = tr("panel.refresh"),
        onClick = makeCallback(ctx, "refreshFiles", function()
          if ctx.onRefreshFiles then ctx.onRefreshFiles() end
        end),
      }),
    }),
  })

  local filterBar = ui.row({ key = "files-search-group", gap = 4, align = "center" }, {
    ui.input({
      key = "files-search-" .. tostring(ctx.fileSearchRev or 0),
      value = ctx.fileSearch or "",
      placeholder = tr("panel.search_files_placeholder"),
      controlSize = "sm",
      flexGrow = 1,
      focus = ctx.fileFocus == true,
      onChange = makeCallback(ctx, "fileSearch", function(val)
        if ctx.onFileSearchChange then ctx.onFileSearchChange(val) end
      end),
    }),
    ui.button({
      glyph = "x",
      width = 28,
      height = 28,
      glyphSize = 14,
      variant = "ghost",
      controlSize = "sm",
      enabled = (ctx.fileSearch or "") ~= "",
      tooltip = tr("panel.clear"),
      onClick = makeCallback(ctx, "clearFileSearch", function()
        if ctx.onClearFileSearch then ctx.onClearFileSearch() end
      end),
    }),
  })

  local filtered = {}
  local body
  if files.loading and #items == 0 then
    body = ui.column({ key = "files-loading", flexGrow = 1, align = "center", justify = "center", gap = 8 }, {
      ui.glyph({ name = "loader", size = 28, color = "primary" }),
      ui.label({ text = tr("panel.files_loading"), color = "on_surface_variant" }),
    })
  elseif type(files.error) == "string" and files.error ~= "" and #items == 0 then
    body = ui.column({ key = "files-error", flexGrow = 1, align = "center", justify = "center", gap = 8 }, {
      ui.glyph({ name = "alert-triangle", size = 28, color = "error" }),
      ui.label({ text = files.error, color = "error", textAlign = "center", maxWidth = 440 }),
    })
  else
    if filteredCache.result ~= nil
      and filteredCache.itemsRef == items
      and filteredCache.itemCount == #items
      and filteredCache.rootDir == files.rootDir
      and filteredCache.generation == files.generation
      and filteredCache.lastSyncedAt == files.lastSyncedAt
      and filteredCache.needle == needle
      and filteredCache.sortBy == sortBy
    then
      filtered = filteredCache.result
    else
      filtered = M.filterItems(items, needle)
      filteredCache = {
        itemsRef = items,
        itemCount = #items,
        rootDir = files.rootDir,
        generation = files.generation,
        lastSyncedAt = files.lastSyncedAt,
        needle = needle,
        sortBy = sortBy,
        result = filtered,
      }
    end
    if #filtered == 0 then
      if #items > 0 and needle ~= "" then
        local emptyChildren = {
          ui.glyph({ name = "search-off", size = 30, color = "on_surface_variant" }),
          ui.label({
            text = tr("panel.files_no_matches"),
            fontSize = 13,
            fontWeight = "bold",
            color = "on_surface",
            textAlign = "center",
          }),
        }
        if ctx.onClearFileSearch then
          table.insert(emptyChildren, ui.button({
            glyph = "x",
            text = tr("panel.clear"),
            height = 28,
            glyphSize = 14,
            variant = "ghost",
            controlSize = "sm",
            onClick = makeCallback(ctx, "clearEmptySearch", function()
              ctx.onClearFileSearch()
            end),
          }))
        end
        body = ui.column({ key = "files-no-matches", flexGrow = 1, align = "center", justify = "center", gap = 8, padding = 16 }, emptyChildren)
      else
        body = ui.column({ key = "files-empty", flexGrow = 1, align = "center", justify = "center", gap = 8, padding = 16 }, {
          ui.glyph({ name = "folder", size = 30, color = "on_surface_variant" }),
          ui.label({
            text = tr("panel.files_empty"),
            fontSize = 13,
            fontWeight = "bold",
            color = "on_surface",
            textAlign = "center",
          }),
          ui.label({
            text = tr("panel.files_empty_hint"),
            fontSize = 12,
            color = "on_surface_variant",
            maxWidth = 340,
            textAlign = "center",
          }),
        })
      end
    else
      local rows = {}
      local sectionShown = 0
      for _, item in ipairs(filtered) do
        if state.renderedRows >= limit then
          state.truncated = true
          break
        end
        state.renderedRows += 1
        sectionShown += 1
        table.insert(rows, fileRow(ctx, item))
      end
      if state.truncated and sectionShown < #filtered then
        appendTruncationNotice(ctx, "files", rows, sectionShown, #filtered)
      end
      body = ui.scroll({ flexGrow = 1, gap = 5 }, rows)
    end
  end

  local selectedMap = type(ctx.selectedFiles) == "table" and ctx.selectedFiles or {}
  local selectedCount = 0
  local confirmSingleItem = nil
  for _, item in ipairs(filtered) do
    local id = tostring(item.path or item.name or "")
    if selectedMap[id] == true then
      selectedCount += 1
    end
    if ctx.confirmTrashPath ~= nil
      and ctx.confirmTrashPath == id
      and (ctx.confirmTrashRoot == nil or ctx.confirmTrashRoot == tostring(item.rootDir or files.rootDir or ""))
    then
      confirmSingleItem = item
    end
  end

  local confirmGroup = type(ctx.confirmGroup) == "table" and ctx.confirmGroup or nil
  local confirmItems = (confirmGroup ~= nil and type(confirmGroup.items) == "table") and confirmGroup.items or {}
  local groupConfirmActive = confirmGroup ~= nil
    and #confirmItems > 0
    and confirmGroup.rootDir == files.rootDir
    and tonumber(confirmGroup.folderSeq) == tonumber(files.folderSeq)
  local useTrash = ctx.useTrash ~= false

  local sectionChildren = {
    actionBar,
    filterBar,
    ui.separator({ color = "outline_variant", thickness = 1, spacing = 0 }),
    body,
  }
  if groupConfirmActive then
    local previewNames, fullNames = shared.formatFilenameList(confirmItems, 2, 18)
    local promptText = tr(useTrash and "panel.confirm_trash_group_prompt" or "panel.confirm_delete_group_prompt", {
      count = #confirmItems,
      names = previewNames,
    })
    table.insert(sectionChildren, renderConfirmBanner(
      "files-group-confirm-bar",
      "group-delete-confirm-label",
      "group-confirm-actions",
      promptText,
      {
        ui.button({
          key = "cancel-group-delete-btn",
          glyph = "x",
          text = tr("panel.cancel"),
          height = 26,
          glyphSize = 14,
          variant = "ghost",
          controlSize = "sm",
          onClick = makeCallback(ctx, "cancelGroupTrash", function()
            if ctx.onCancelGroupTrash then ctx.onCancelGroupTrash() end
          end),
        }),
        ui.button({
          key = "confirm-group-delete-btn",
          glyph = "check",
          text = useTrash and tr("panel.confirm_trash") or tr("panel.confirm_delete"),
          height = 26,
          glyphSize = 14,
          controlSize = "sm",
          selected = true,
          tooltip = fullNames,
          onClick = makeCallback(ctx, "confirmGroupTrash", function()
            if ctx.onConfirmGroupTrash then ctx.onConfirmGroupTrash() end
          end),
        }),
      }
    ))
  elseif confirmSingleItem ~= nil then
    local shortSingleName = shared.formatFilenameShort(confirmSingleItem.name, 42)
    local fullSingleName = shared.formatFilename(confirmSingleItem.name)
    local promptText = tr(useTrash and "panel.confirm_trash_single_prompt" or "panel.confirm_delete_single_prompt", {
      name = shortSingleName,
    })
    table.insert(sectionChildren, renderConfirmBanner(
      "files-single-confirm-bar",
      "single-delete-confirm-label",
      "single-confirm-actions",
      promptText,
      {
        ui.button({
          key = "cancel-single-delete-btn",
          glyph = "x",
          text = tr("panel.cancel"),
          height = 26,
          glyphSize = 14,
          variant = "ghost",
          controlSize = "sm",
          tooltip = fullSingleName,
          onClick = makeCallback(ctx, "cancelSingleTrashBar", function()
            if ctx.onCancelTrash then ctx.onCancelTrash() end
          end),
        }),
      }
    ))
  elseif selectedCount > 0 then
    table.insert(sectionChildren, ui.row({
      key = "files-selection-bar",
      gap = 6,
      align = "center",
      justify = "space_between",
      paddingH = 10,
      paddingV = 6,
      fill = "surface_container",
      border = "primary",
      borderWidth = 1,
      radius = 6,
    }, {
      fixedLabel("selection-count-label", tr("panel.selection_count", { count = selectedCount }), {
        fontSize = 12,
        fontWeight = "bold",
        color = "primary",
        maxLines = 1,
      }, 20),
      ui.row({ key = "selection-actions", gap = 4, align = "center" }, {
        ui.button({
          key = "select-all-btn",
          text = tr("panel.picker_select_all"),
          height = 26,
          variant = "ghost",
          controlSize = "sm",
          onClick = makeCallback(ctx, "selectAllFiles", function()
            if ctx.onSelectAllFiles then ctx.onSelectAllFiles() end
          end),
        }),
        ui.button({
          key = "clear-selection-btn",
          text = tr("panel.clear"),
          height = 26,
          variant = "ghost",
          controlSize = "sm",
          onClick = makeCallback(ctx, "clearSelection", function()
            if ctx.onClearSelection then ctx.onClearSelection() end
          end),
        }),
        ui.button({
          key = "delete-selected-btn",
          glyph = "trash",
          text = tr("panel.delete_selected"),
          height = 26,
          glyphSize = 14,
          variant = "primary",
          selected = true,
          controlSize = "sm",
          onClick = makeCallback(ctx, "deleteSelected", function()
            if ctx.onRequestGroupTrash then ctx.onRequestGroupTrash() end
          end),
        }),
      }),
    }))
  end

  return ui.column({
    key = "section-files",
    flexGrow = 1,
    gap = 8,
    align = "stretch",
  }, sectionChildren)
end

local function pickerRow(ctx, entry, isSelected)
  local fullPath = tostring(entry.fullPath or "")
  local fullEscName = shared.formatFilename(entry.name)
  local displayName = shared.truncateMiddleDisplay(fullEscName, 52)
  if entry.isDir then
    return ui.row({
      key = "pick-dir-" .. fullPath,
      gap = 6,
      align = "center",
      paddingH = 6,
      paddingV = 3,
      fill = "surface_container",
      radius = 6,
    }, {
      ui.button({
        glyph = "folder",
        text = displayName,
        height = 28,
        glyphSize = 14,
        variant = "ghost",
        controlSize = "sm",
        contentAlign = "start",
        tooltip = fullEscName,
        flexGrow = 1,
        onClick = makeRowCallback(ctx, "pickDir", fullPath, function()
          if ctx.onPickerOpenDir then ctx.onPickerOpenDir(entry) end
        end),
      }),
      fixedLabel("pick-dir-tag-" .. fullPath, tr("panel.folder_tag"), {
        fontSize = 11,
        color = "on_surface_variant",
        width = 50,
        textAlign = "end",
      }, 20),
      ui.button({
        glyph = "chevron-right",
        width = 26,
        height = 26,
        glyphSize = 13,
        variant = "ghost",
        controlSize = "sm",
        tooltip = tr("panel.picker_open_dir"),
        onClick = makeRowCallback(ctx, "pickDirGo", fullPath, function()
          if ctx.onPickerOpenDir then ctx.onPickerOpenDir(entry) end
        end),
      }),
    })
  end

  local metaText = shared.formatBytes(entry.size or 0)
  return ui.row({
    key = "pick-file-" .. fullPath,
    gap = 6,
    align = "center",
    paddingH = 6,
    paddingV = 3,
    fill = isSelected and "secondary_container" or "surface_container",
    radius = 6,
  }, {
    ui.button({
      glyph = isSelected and "check" or "file",
      text = displayName,
      height = 28,
      glyphSize = 14,
      variant = isSelected and "primary" or "ghost",
      controlSize = "sm",
      selected = isSelected,
      contentAlign = "start",
      tooltip = fullEscName,
      flexGrow = 1,
      onClick = makeRowCallback(ctx, "pickToggle", fullPath, function()
        if ctx.onPickerToggleFile then ctx.onPickerToggleFile(entry) end
      end),
    }),
    fixedLabel("pick-file-meta-" .. fullPath, metaText, {
      fontSize = 11,
      color = isSelected and "on_secondary_container" or "on_surface_variant",
      width = 60,
      textAlign = "end",
    }, 20),
  })
end

function M.resolvePickerVisibleState(picker, pickerSearch, pickerSelected)
  local p = type(picker) == "table" and picker or {}
  local isBusy = p.loading == true or p.importing == true or (type(p.error) == "string" and p.error ~= "")
  local entries = type(p.entries) == "table" and p.entries or {}
  local curDir = type(p.currentDir) == "string" and p.currentDir or ""
  local showHidden = p.showHidden == true
  local selectedMap = type(pickerSelected) == "table" and pickerSelected or {}
  local needle = string.lower(shared.trim(pickerSearch or ""))

  local filtered = {}
  local visibleFiles = {}
  local eligibleSelected = {}
  local eligibleSet = {}

  for _, entry in ipairs(entries) do
    if type(entry) == "table" then
      local entryName = tostring(entry.name or "")
      local hiddenOk = showHidden or entryName:sub(1, 1) ~= "."
      local dirOk = curDir == "" or entry.dirPath == nil or entry.dirPath == curDir
      if hiddenOk and dirOk then
        local lowerName = entry.lowerName or string.lower(entryName)
        local lowerEsc = string.lower(shared.formatFilename(entryName))
        if needle == "" or lowerName:find(needle, 1, true) ~= nil or lowerEsc:find(needle, 1, true) ~= nil then
          table.insert(filtered, entry)
          if not entry.isDir then
            table.insert(visibleFiles, entry)
            if not isBusy and type(entry.fullPath) == "string" and entry.fullPath ~= "" then
              eligibleSet[entry.fullPath] = entry
              if selectedMap[entry.fullPath] == true then
                table.insert(eligibleSelected, entry)
              end
            end
          end
        end
      end
    end
  end

  return {
    isBusy = isBusy,
    filtered = filtered,
    visibleFiles = visibleFiles,
    eligibleSelected = eligibleSelected,
    eligibleSet = eligibleSet,
    selectedCount = #eligibleSelected,
  }
end

local function renderPickerSection(ctx, state, limit)
  local picker = type(ctx.picker) == "table" and ctx.picker or {}
  local currentDir = tostring(picker.currentDir or "")
  local homeDir = tostring(picker.homeDir or "")
  local entries = type(picker.entries) == "table" and picker.entries or {}
  local selectedMap = type(ctx.pickerSelected) == "table" and ctx.pickerSelected or {}
  local vis = M.resolvePickerVisibleState(picker, ctx.pickerSearch, selectedMap)
  local filtered = vis.filtered
  local visibleFiles = vis.visibleFiles
  local selectedCount = vis.selectedCount
  local isBusy = vis.isBusy

  local navBar = ui.row({ key = "picker-nav-bar", gap = 4, align = "center" }, {
    ui.button({
      glyph = "arrow-up",
      width = 28,
      height = 28,
      glyphSize = 14,
      variant = "ghost",
      controlSize = "sm",
      enabled = currentDir ~= "" and currentDir ~= "/",
      tooltip = tr("panel.picker_up"),
      onClick = makeCallback(ctx, "pickerUp", function()
        if ctx.onPickerUp then ctx.onPickerUp() end
      end),
    }),
    ui.button({
      glyph = "home",
      width = 28,
      height = 28,
      glyphSize = 14,
      variant = "ghost",
      controlSize = "sm",
      enabled = homeDir ~= "",
      tooltip = tr("panel.picker_home"),
      onClick = makeCallback(ctx, "pickerHome", function()
        if ctx.onPickerHome then ctx.onPickerHome() end
      end),
    }),
    ui.input({
      key = "picker-path-" .. tostring(ctx.pickerPathRev or 0),
      value = ctx.pickerPathDraft ~= nil and ctx.pickerPathDraft or currentDir,
      placeholder = tr("panel.picker_path_placeholder"),
      controlSize = "sm",
      flexGrow = 1,
      onChange = makeCallback(ctx, "pickerPathChange", function(val)
        if ctx.onPickerPathChange then ctx.onPickerPathChange(val) end
      end),
      onSubmit = makeCallback(ctx, "pickerPathSubmit", function(val)
        if ctx.onPickerApplyPath then ctx.onPickerApplyPath(val) end
      end),
    }),
    ui.button({
      text = tr("panel.picker_go"),
      height = 28,
      variant = "ghost",
      controlSize = "sm",
      onClick = makeCallback(ctx, "pickerGo", function()
        if ctx.onPickerApplyPath then ctx.onPickerApplyPath(ctx.pickerPathDraft) end
      end),
    }),
    ui.button({
      text = tr("panel.cancel"),
      height = 28,
      variant = "ghost",
      controlSize = "sm",
      onClick = makeCallback(ctx, "pickerCancel", function()
        if ctx.onPickerClose then ctx.onPickerClose() end
      end),
    }),
  })

  local actionChildren = {
    fixedLabel("picker-selection-count", tr("panel.picker_selected_count", { count = selectedCount }), {
      fontSize = 11,
      fontWeight = selectedCount > 0 and "bold" or "normal",
      color = selectedCount > 0 and "primary" or "on_surface_variant",
      width = 74,
    }, 20),
    ui.input({
      key = "picker-search-" .. tostring(ctx.pickerSearchRev or 0),
      value = ctx.pickerSearch or "",
      placeholder = tr("panel.picker_filter_placeholder"),
      controlSize = "sm",
      flexGrow = 1,
      onChange = makeCallback(ctx, "pickerSearch", function(val)
        if ctx.onPickerSearchChange then ctx.onPickerSearchChange(val) end
      end),
    }),
    ui.button({
      glyph = "eye",
      width = 28,
      height = 28,
      glyphSize = 14,
      variant = "ghost",
      controlSize = "sm",
      selected = picker.showHidden == true,
      tooltip = tr("panel.picker_hidden"),
      onClick = makeCallback(ctx, "pickerHidden", function()
        if ctx.onPickerToggleHidden then ctx.onPickerToggleHidden() end
      end),
    }),
    ui.button({
      text = tr("panel.picker_select_all"),
      height = 26,
      variant = "ghost",
      controlSize = "sm",
      enabled = (not isBusy) and #visibleFiles > 0,
      onClick = makeCallback(ctx, "pickerSelectAll", function()
        if ctx.onPickerSelectAll then ctx.onPickerSelectAll(visibleFiles) end
      end),
    }),
    ui.button({
      text = tr("panel.clear"),
      height = 26,
      variant = "ghost",
      controlSize = "sm",
      enabled = (picker.importing ~= true) and selectedCount > 0,
      onClick = makeCallback(ctx, "pickerClearSel", function()
        if ctx.onPickerClearSelection then ctx.onPickerClearSelection() end
      end),
    }),
    ui.button({
      glyph = "check",
      text = tr("panel.picker_confirm_import", { count = selectedCount }),
      height = 28,
      glyphSize = 14,
      variant = selectedCount > 0 and "primary" or "ghost",
      selected = selectedCount > 0,
      controlSize = "sm",
      enabled = (not isBusy) and selectedCount > 0,
      onClick = makeCallback(ctx, "pickerImportGo", function()
        if ctx.onPickerConfirmImport then ctx.onPickerConfirmImport() end
      end),
    }),
  }

  local actionsBar = ui.row({ key = "picker-actions-bar", gap = 5, align = "center" }, actionChildren)

  local body
  if picker.loading and #entries == 0 then
    body = ui.column({ key = "picker-loading", flexGrow = 1, align = "center", justify = "center", gap = 8 }, {
      ui.glyph({ name = "loader", size = 28, color = "primary" }),
      ui.label({ text = tr("panel.files_loading"), color = "on_surface_variant" }),
    })
  elseif type(picker.error) == "string" and picker.error ~= "" then
    body = ui.column({ key = "picker-error", flexGrow = 1, align = "center", justify = "center", gap = 8, padding = 16 }, {
      ui.glyph({ name = "alert-triangle", size = 28, color = "error" }),
      ui.label({ text = picker.error, color = "error", textAlign = "center", maxWidth = 440 }),
    })
  elseif #filtered == 0 then
    body = ui.column({ key = "picker-empty", flexGrow = 1, align = "center", justify = "center", gap = 8, padding = 16 }, {
      ui.glyph({ name = #entries > 0 and "search-off" or "folder", size = 28, color = "on_surface_variant" }),
      ui.label({
        text = #entries > 0 and tr("panel.picker_no_matches") or tr("panel.picker_empty"),
        color = "on_surface_variant",
        textAlign = "center",
      }),
    })
  else
    local rows = {}
    local shown = 0
    for _, entry in ipairs(filtered) do
      if state.renderedRows >= limit then
        state.truncated = true
        break
      end
      state.renderedRows += 1
      shown += 1
      local isSel = (not entry.isDir) and selectedMap[entry.fullPath] == true
      table.insert(rows, pickerRow(ctx, entry, isSel))
    end
    if state.truncated and shown < #filtered then
      appendTruncationNotice(ctx, "picker", rows, shown, #filtered)
    end
    body = ui.scroll({ key = "picker-scroll", flexGrow = 1, gap = 4 }, rows)
  end

  return ui.column({
    key = "section-picker",
    flexGrow = 1,
    gap = 8,
    align = "stretch",
  }, {
    navBar,
    actionsBar,
    ui.separator({ color = "outline_variant", thickness = 1, spacing = 0 }),
    body,
  })
end

local function renderStatusBar(ctx)
  local picker = type(ctx.picker) == "table" and ctx.picker or {}
  local files = type(ctx.files) == "table" and ctx.files or {}
  local items = picker.open == true and (type(picker.entries) == "table" and picker.entries or {}) or (type(files.items) == "table" and files.items or {})
  local summary = tr("panel.items_count", { count = #items })

  local statusText = tr("panel.status_ready")
  local isError = false
  local hasError = type(ctx.error) == "string" and ctx.error ~= ""
  local hasStatusTable = type(ctx.status) == "table" and type(ctx.status.text) == "string" and ctx.status.text ~= ""
  local statusTs = hasStatusTable and (tonumber(ctx.status.ts) or 0) or 0
  local errorTs = tonumber(ctx.errorTs) or 0
  if hasError and (not hasStatusTable or statusTs <= errorTs) then
    statusText = ctx.error
    isError = true
  elseif hasStatusTable then
    statusText = ctx.status.text
    isError = ctx.status.kind == "error"
  elseif type(ctx.status) == "string" and ctx.status ~= "" then
    statusText = ctx.status
  end
  statusText = shared.escapeDisplayText(statusText, false)

  return ui.row({
    key = "panel-status-bar",
    align = "center",
    justify = "space_between",
    gap = 12,
    paddingH = 12,
    paddingV = 6,
    fill = "surface_container",
    radius = 6,
  }, {
    ui.label({
      key = "status-summary",
      text = summary,
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 1,
      maxWidth = 220,
    }),
    ui.label({
      key = "status-message",
      text = statusText,
      fontSize = 11,
      color = isError and "error" or "on_surface_variant",
      maxLines = 1,
      maxWidth = 320,
    }),
  })
end

function M.buildPanel(ctx)
  ctx = type(ctx) == "table" and ctx or {}
  local limit = tonumber(ctx.renderLimit) or shared.RENDER_FIRST
  local renderState = { renderedRows = 0, truncated = false }
  local picker = type(ctx.picker) == "table" and ctx.picker or {}
  local body = picker.open == true
    and renderPickerSection(ctx, renderState, limit)
    or renderFilesSection(ctx, renderState, limit)

  local tree = ui.column({
    key = "onedesk-panel-single",
    flexGrow = 1,
    gap = 10,
    padding = 14,
    align = "stretch",
  }, {
    renderHeader(ctx),
    ui.separator({ color = "outline_variant", thickness = 1, spacing = 0 }),
    body,
    renderStatusBar(ctx),
  })

  return {
    tree = tree,
    truncated = renderState.truncated,
    renderedRows = renderState.renderedRows,
  }
end

return M
