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
  return hay:find(needle, 1, true) ~= nil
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
  local confirmingTrash = ctx.confirmTrashPath ~= nil and ctx.confirmTrashPath == id
  local useTrash = ctx.useTrash ~= false
  local cacheKey = id
    .. "|" .. (item.isDir and "d" or "f")
    .. "|" .. tostring(item.size or 0)
    .. "|" .. tostring(item.mtime or 0)
    .. "|" .. (item.pinned and "p" or "-")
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

  if confirmingTrash then
    table.insert(actions, ui.button({
      glyph = "check",
      text = useTrash and tr("panel.confirm_trash") or tr("panel.confirm_delete"),
      height = 28,
      glyphSize = 14,
      controlSize = "sm",
      selected = true,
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

  local node = ui.row({
    key = "file-row-" .. id,
    gap = 8,
    align = "center",
    paddingH = 10,
    paddingV = 6,
    fill = item.pinned and "secondary_container" or "surface_container",
    radius = 6,
  }, {
    ui.glyph({
      name = item.isDir and "folder" or "file",
      size = 16,
      color = item.pinned and "primary" or "on_surface_variant",
    }),
    ui.column({ key = "file-info-" .. id, flexGrow = 1 }, {
      fixedLabel("file-name-" .. id, tostring(item.name or ""), {
        fontSize = 13,
        fontWeight = item.pinned and "bold" or "medium",
        color = item.pinned and "on_secondary_container" or "on_surface",
        maxLines = 1,
        wrapAlign = "stretch",
      }, 20),
    }),
    fixedLabel("file-meta-" .. id, metaText, {
      fontSize = 11,
      color = item.pinned and "on_secondary_container" or "on_surface_variant",
      width = 62,
      maxLines = 1,
      textAlign = "right",
      wrapAlign = "stretch",
    }, 20),
    ui.row({ key = "file-actions-" .. id, gap = 3, align = "center" }, actions),
  })

  fileRowCache[cacheKey] = node
  return node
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

  local pathBar = ui.row({ key = "files-path-bar", gap = 4, align = "center" }, {
    ui.input({
      key = "desk-path-" .. tostring(ctx.pathInputRev or 0),
      value = ctx.pathDraft ~= nil and ctx.pathDraft or (files.rootDir or ""),
      placeholder = tr("panel.files_path_placeholder"),
      controlSize = "sm",
      flexGrow = 1,
      onChange = makeCallback(ctx, "pathChange", function(val)
        if ctx.onPathChange then ctx.onPathChange(val) end
      end),
      onSubmit = makeCallback(ctx, "pathSubmit", function(val)
        if ctx.onApplyPath then ctx.onApplyPath(val) end
      end),
    }),
    ui.button({
      text = tr("panel.apply"),
      height = 28,
      variant = "ghost",
      controlSize = "sm",
      onClick = makeCallback(ctx, "pathApply", function()
        if ctx.onApplyPath then
          ctx.onApplyPath(ctx.pathDraft ~= nil and ctx.pathDraft or (files.rootDir or ""))
        end
      end),
    }),
    ui.button({
      glyph = "folder",
      text = tr("panel.browse"),
      height = 28,
      glyphSize = 14,
      variant = "ghost",
      controlSize = "sm",
      onClick = makeCallback(ctx, "browseFolder", function()
        if ctx.onBrowseFolder then ctx.onBrowseFolder() end
      end),
    }),
    ui.button({
      glyph = "plus",
      text = tr("panel.import"),
      height = 28,
      glyphSize = 14,
      controlSize = "sm",
      onClick = makeCallback(ctx, "importFiles", function()
        if ctx.onImportFiles then ctx.onImportFiles() end
      end),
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
  })

  local filterBar = ui.row({ key = "files-filter-bar", gap = 6, align = "center" }, {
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
    ui.row({ key = "files-search-group", gap = 4, align = "center", flexGrow = 1 }, {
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
    }),
  })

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
    local filtered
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
      filtered = {}
      for _, item in ipairs(items) do
        if matchesQuery(item, needle) then
          table.insert(filtered, item)
        end
      end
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

  return ui.column({
    key = "section-files",
    flexGrow = 1,
    gap = 8,
    align = "stretch",
  }, {
    pathBar,
    filterBar,
    ui.separator({ color = "outline_variant", thickness = 1, spacing = 0 }),
    body,
  })
end

local function renderStatusBar(ctx)
  local files = type(ctx.files) == "table" and ctx.files or {}
  local items = type(files.items) == "table" and files.items or {}
  local folder = tostring(files.rootDir or "")
  local summary = tr("panel.folder_summary", { folder = folder, count = #items })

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
      key = "status-folder",
      text = summary,
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 1,
      maxWidth = 310,
    }),
    ui.label({
      key = "status-message",
      text = statusText,
      fontSize = 11,
      color = isError and "error" or "on_surface_variant",
      maxLines = 1,
      maxWidth = 230,
    }),
  })
end

function M.buildPanel(ctx)
  ctx = type(ctx) == "table" and ctx or {}
  local limit = tonumber(ctx.renderLimit) or shared.RENDER_FIRST
  local renderState = { renderedRows = 0, truncated = false }
  local body = renderFilesSection(ctx, renderState, limit)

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
