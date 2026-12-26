--!nonstrict
-- Widget Maker Studio panel: Presets, Element Builder, All Noctalia Icons & Fonts, and Live Data Tokens.

local Presets = require("./lib/presets.luau")
local Tokens = require("./lib/tokens.luau")
local Renderer = require("./lib/renderer.luau")
local Icons = require("./lib/icons.luau")

local activeTab = "presets"
local presetFilter = "all"
local builderMode = "modify"
local selectedElementIdx = 1
local draftPreset = nil
local draftDirty = false
local liveDesktopPreview = false
local showEditorGrid = true
local nudgeStep = 4
local previewPresetId = nil
local optimisticActiveId = nil
local optimisticOverlayEnabled = nil
local iconQuery = ""
local iconCategory = "All"
local iconPage = 1
local tokenCategory = "All"
local fontPathInput = ""
local fontList = nil
local installedFontSet = {}
local fontListFromSystem = false
local fontListLoading = false
local statusMsg = ""
local cmdSeq = 0
local suppressWatchRender = false
local render = function() end

local QUICK_FONTS = {
  "IBM Plex Sans",
  "IBM Plex Mono",
  "Inter",
  "JetBrains Mono",
  "Space Grotesk",
  "Geist",
  "Roboto",
  "sans-serif",
  "monospace",
  "serif",
  "custom",
}

local TOKEN_CATEGORIES = { "All", "Time & Date", "Display", "System Stats", "Host & Session", "Media" }

local function nextSeq()
  local serviceSeq = tonumber(noctalia.state.get("wm.lastCmdSeq")) or 0
  if cmdSeq < serviceSeq then
    cmdSeq = serviceSeq
  end
  local queue = noctalia.state.get("wm.commandQueue")
  if type(queue) == "table" then
    for _, item in ipairs(queue) do
      local qSeq = type(item) == "table" and tonumber(item.seq) or 0
      if qSeq and cmdSeq < qSeq then
        cmdSeq = qSeq
      end
    end
  end
  cmdSeq = cmdSeq + 1
  return cmdSeq
end

local function sendCmd(payload)
  local handledSeq = tonumber(noctalia.state.get("wm.lastCmdSeq")) or 0
  local prevQueue = noctalia.state.get("wm.commandQueue")
  local nextQueue = {}
  if type(prevQueue) == "table" then
    for _, item in ipairs(prevQueue) do
      if type(item) == "table" and (tonumber(item.seq) or 0) > handledSeq then
        table.insert(nextQueue, item)
      end
    end
  end
  payload.seq = nextSeq()
  table.insert(nextQueue, payload)
  suppressWatchRender = true
  local ok1, err1 = pcall(function() noctalia.state.set("wm.commandQueue", nextQueue) end)
  local ok2, err2 = pcall(function() noctalia.state.set("wm.command", payload) end)
  suppressWatchRender = false
  if not ok1 then error(err1) end
  if not ok2 then error(err2) end
end

local function getState()
  local customPresets = noctalia.state.get("wm.customPresets") or {}
  local serverActiveId = noctalia.state.get("wm.activePreset") or "swiss-lab"
  if optimisticActiveId ~= nil and serverActiveId == optimisticActiveId then
    optimisticActiveId = nil
  end
  local activeId = optimisticActiveId or serverActiveId

  local serverOverlayEnabled = noctalia.state.get("wm.overlayEnabled") ~= false
  if optimisticOverlayEnabled ~= nil and serverOverlayEnabled == optimisticOverlayEnabled then
    optimisticOverlayEnabled = nil
  end
  local overlayEnabled = serverOverlayEnabled
  if optimisticOverlayEnabled ~= nil then
    overlayEnabled = optimisticOverlayEnabled
  end

  local dwEnabled = noctalia.state.get("wm.desktopWidgetsEnabled")
  if dwEnabled == nil then dwEnabled = true end
  local respectDw = noctalia.state.get("wm.respectDesktopWidgets")
  if respectDw == nil then respectDw = true end
  local snapshot = noctalia.state.get("wm.snapshot") or {}
  local opts = noctalia.state.get("wm.opts") or {}
  local customFontFamily = noctalia.state.get("wm.customFontFamily") or ""
  local fontError = noctalia.state.get("wm.fontError") or ""
  return customPresets, activeId, overlayEnabled, snapshot, opts, customFontFamily, fontError, dwEnabled, respectDw
end

local function ensureDraft(activeId, customPresets)
  if draftPreset ~= nil and not draftDirty and draftPreset.builtin ~= true then
    if Presets.findPreset(draftPreset.id, customPresets) == nil then
      draftPreset = nil
    end
  end
  if draftPreset == nil then
    local found = Presets.findPreset(activeId, customPresets) or Presets.getBuiltinById("swiss-lab")
    draftPreset = Presets.deepCopy(found)
    draftDirty = false
    selectedElementIdx = 1
  end
  return draftPreset
end

local function loadDraftById(id, customPresets)
  local found = Presets.findPreset(id, customPresets)
  if found then
    draftPreset = Presets.deepCopy(found)
    draftDirty = false
    selectedElementIdx = 1
  end
end

local function makeBlankPreset()
  return {
    id = "custom-" .. tostring(os.time()),
    name = "My Custom Widget",
    description = "Created with Widget Maker",
    builtin = false,
    margin = 48,
    bgTint = "#00000000",
    corners = { enabled = true, len = 24, weight = 1, inset = 16, color = "on_surface/0.4" },
    elements = {
      {
        id = "el-1",
        type = "text",
        zone = "bottom-right",
        text = "{{time_hm}}",
        fontFamily = "",
        fontSize = 72,
        fontWeight = "thin",
        color = "on_surface",
        textAlign = "end",
        shadow = true,
      },
    },
  }
end

local function orderedPresets(customPresets)
  local list = {}
  if type(customPresets) == "table" then
    for _, p in ipairs(customPresets) do
      if type(p) == "table" and p.id then
        table.insert(list, p)
      end
    end
  end
  for _, p in ipairs(Presets.BUILTIN) do
    table.insert(list, Presets.deepCopy(p))
  end
  return list
end

local function ensureSystemFonts()
  if fontList ~= nil or fontListLoading then return end
  if type(noctalia.commandExists) ~= "function"
    or type(noctalia.runAsync) ~= "function"
    or not noctalia.commandExists("fc-list") then
    fontList = QUICK_FONTS
    installedFontSet = {}
    fontListFromSystem = false
    return
  end
  fontListLoading = true
  noctalia.runAsync("fc-list : family", function(res)
    fontListLoading = false
    local seen = {}
    local list = {}
    if res and res.exitCode == 0 and type(res.stdout) == "string" then
      for line in res.stdout:gmatch("[^\r\n]+") do
        local first = line:match("^([^,]+)")
        if first then
          local clean = first:gsub("^%s+", ""):gsub("%s+$", "")
          if clean ~= "" and not seen[clean] then
            seen[clean] = true
            table.insert(list, clean)
          end
        end
      end
      table.sort(list)
    end
    if #list == 0 then
      fontList = QUICK_FONTS
      installedFontSet = {}
      fontListFromSystem = false
    else
      fontList = list
      installedFontSet = seen
      fontListFromSystem = true
    end
    render()
  end)
end

local function buildFontChoices(currentFont, customFontFamily)
  local labels = {}
  local values = {}
  local seen = {}
  local function add(value, label)
    if seen[value] then return end
    seen[value] = true
    table.insert(values, value)
    table.insert(labels, label)
  end

  add("", "Default (theme font)")

  if type(customFontFamily) == "string" and customFontFamily ~= "" then
    add("custom", customFontFamily .. " (Custom file)")
  end

  for _, g in ipairs({ "sans-serif", "monospace", "serif" }) do
    add(g, g)
  end

  local source = (fontList ~= nil and #fontList > 0) and fontList or QUICK_FONTS
  for _, fam in ipairs(source) do
    if fam ~= "" and fam ~= "custom" then
      add(fam, fam)
    end
  end

  local cur = type(currentFont) == "string" and currentFont or ""
  if cur ~= "" and not seen[cur] then
    if cur == "custom" then
      add("custom", "custom (no file loaded)")
    elseif fontListFromSystem then
      add(cur, cur .. " (not installed)")
    else
      add(cur, cur)
    end
  end

  local selectedIndex = 0
  for i, v in ipairs(values) do
    if v == cur then
      selectedIndex = i - 1
      break
    end
  end

  return labels, values, selectedIndex
end

local function syncDraftPreview()
  if liveDesktopPreview and draftPreset ~= nil then
    noctalia.state.set("wm.draftPreview", Presets.deepCopy(draftPreset))
  else
    noctalia.state.set("wm.draftPreview", false)
  end
end

local function applyFontToSelected(fam, sel, customFontFamily)
  if not (sel and (sel.type == "text" or sel.type == "badge" or sel.type == "progress")) then
    statusMsg = "Select a text, badge, or progress element first"
    render()
    return
  end
  local nextFont = type(fam) == "string" and fam or ""
  sel.fontFamily = nextFont
  draftDirty = true
  syncDraftPreview()
  if nextFont == "" then
    statusMsg = "Reset font to theme default"
  elseif nextFont == "custom" and type(customFontFamily) == "string" and customFontFamily ~= "" then
    statusMsg = "Applied custom font (" .. customFontFamily .. ")"
  else
    statusMsg = "Set font to " .. nextFont
  end
  render()
end

local function saveDraftAndApply()
  if draftPreset == nil then return end
  if draftPreset.builtin == true then
    draftPreset.id = "custom-" .. tostring(os.time())
    draftPreset.name = (draftPreset.name or "Custom") .. " (Custom)"
    draftPreset.builtin = false
  end
  if type(draftPreset.id) ~= "string" or draftPreset.id == "" then
    draftPreset.id = "custom-" .. tostring(os.time())
  end
  optimisticActiveId = draftPreset.id
  previewPresetId = draftPreset.id
  builderMode = "modify"
  liveDesktopPreview = false
  noctalia.state.set("wm.draftPreview", false)
  sendCmd({ action = "savePreset", preset = draftPreset, activate = true })
  draftDirty = false
  statusMsg = "Saved & applied: " .. (draftPreset.name or draftPreset.id)
  render()
end

local function addElement(kind)
  if draftPreset == nil then return end
  draftPreset.elements = draftPreset.elements or {}
  local id = kind .. "-" .. tostring(#draftPreset.elements + 1)
  local el = {
    id = id,
    type = kind,
    zone = "top-left",
  }
  if kind == "text" then
    el.text = "Hello {{host_upper}}"
    el.fontFamily = ""
    el.fontSize = 18
    el.fontWeight = "medium"
    el.color = "on_surface"
    el.shadow = true
  elseif kind == "icon" then
    el.icon = "sparkles"
    el.size = 28
    el.color = "primary"
  elseif kind == "image" then
    el.imagePath = ""
    el.width = 96
    el.height = 96
    el.fit = "contain"
    el.radius = 8
  elseif kind == "rule" then
    el.width = 64
    el.height = 2
    el.fill = "primary"
  elseif kind == "badge" then
    el.icon = "cpu"
    el.text = "CPU {{cpu_pct}}%"
    el.fontFamily = ""
    el.fontSize = 11
    el.fontWeight = "bold"
    el.color = "on_surface"
    el.fill = "surface_container/0.85"
    el.borderColor = "on_surface/0.25"
    el.borderWidth = 1
    el.radius = 6
    el.padding = 6
  elseif kind == "progress" then
    el.label = "CPU"
    el.valueText = "{{cpu_pct}}%"
    el.barToken = "cpu_pct"
    el.width = 200
    el.height = 4
    el.fill = "primary"
    el.track = "on_surface/0.2"
    el.color = "on_surface"
  elseif kind == "spacer" then
    el.width = 1
    el.height = 12
  end
  table.insert(draftPreset.elements, el)
  selectedElementIdx = #draftPreset.elements
  draftDirty = true
  statusMsg = "Added " .. kind .. " element"
  render()
end

local function makeZoneSelectIndex(zone)
  for i, z in ipairs(Presets.ZONES) do
    if z == zone then return i - 1 end
  end
  return 0
end

local function makeWeightSelectIndex(weight)
  for i, w in ipairs(Presets.WEIGHTS) do
    if w == weight then return i - 1 end
  end
  return 3
end

local function renderHeader(overlayEnabled, activeId, dwEnabled, respectDw)
  local dwHidden = respectDw and not dwEnabled
  local subText = "Active: " .. activeId
  if draftDirty then
    subText = subText .. "  •  unsaved edits"
  end
  if dwHidden then
    subText = subText .. "  •  hidden by Desktop Widgets toggle"
  end
  return ui.row({ key = "wm-header", align = "center", gap = 10, padding = 12 }, {
    ui.glyph({ name = "artboard", size = 20, color = "primary" }),
    ui.column({ flexGrow = 1, minWidth = 0, gap = 1 }, {
      ui.label({ text = "Widget Maker Studio", fontSize = 16, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
      ui.label({
        text = subText,
        fontSize = 10,
        color = (draftDirty or dwHidden) and "primary" or "on_surface_variant",
        maxLines = 1,
      }),
    }),
    ui.label({ text = "Overlay", fontSize = 11, color = "on_surface_variant" }),
    ui.toggle({
      key = "wm-overlay-toggle",
      checked = overlayEnabled,
      onChange = function(val)
        local enabled = (val == true or val == "true")
        optimisticOverlayEnabled = enabled
        sendCmd({ action = "setOverlayEnabled", enabled = enabled })
        statusMsg = enabled and "Desktop overlay enabled" or "Desktop overlay hidden"
        render()
      end,
    }),
    ui.button({
      key = "wm-save-apply",
      text = "Save & Apply",
      glyph = "device-floppy",
      variant = "primary",
      onClick = saveDraftAndApply,
    }),
  })
end

local function renderTabs()
  local tabs = {
    { id = "presets", label = "Presets", glyph = "layout-grid" },
    { id = "builder", label = "Builder", glyph = "adjustments" },
    { id = "icons", label = "Icons & Fonts", glyph = "sparkles" },
    { id = "tokens", label = "Data Tokens", glyph = "database" },
  }
  local btns = {}
  for _, t in ipairs(tabs) do
    local isActive = (activeTab == t.id)
    table.insert(btns, ui.button({
      key = "tab-" .. t.id,
      text = t.label,
      glyph = t.glyph,
      variant = isActive and "primary" or "ghost",
      controlSize = "sm",
      onClick = function()
        activeTab = t.id
        if t.id == "icons" then
          ensureSystemFonts()
        elseif t.id == "builder" then
          ensureSystemFonts()
          local customPresets, activeId = getState()
          if builderMode == "modify" and not draftDirty then
            loadDraftById(activeId, customPresets)
          end
        end
        render()
      end,
    }))
  end
  return ui.row({ key = "wm-tabs", gap = 6, paddingH = 12, paddingV = 6 }, btns)
end

local function renderPresetsTab(activeId, customPresets, ctx, customFontFamily)
  local all = orderedPresets(customPresets)
  local customCount = 0
  local builtinCount = 0
  for _, p in ipairs(all) do
    if p.builtin == true then
      builtinCount = builtinCount + 1
    else
      customCount = customCount + 1
    end
  end
  local filtered = {}
  for _, p in ipairs(all) do
    local isBuiltin = (p.builtin == true)
    if presetFilter == "all"
      or (presetFilter == "custom" and not isBuiltin)
      or (presetFilter == "builtin" and isBuiltin) then
      table.insert(filtered, p)
    end
  end

  local selectedPreviewId = previewPresetId or activeId
  local previewPreset = Presets.findPreset(selectedPreviewId, customPresets)
    or Presets.findPreset(activeId, customPresets)
    or Presets.getBuiltinById("swiss-lab")
  local isPreviewDifferent = (previewPreset.id ~= activeId)

  local previewBox = ui.column({
    key = "wm-preview-frame-" .. tostring(previewPreset.id or "default"),
    width = 384,
    height = 216,
    clip = true,
    fill = "surface_container",
    border = isPreviewDifferent and "primary" or "on_surface/0.2",
    borderWidth = 1,
    radius = 8,
  }, {
    Renderer.renderOverlay(previewPreset, ctx, {
      scale = 0.21,
      width = 382,
      height = 214,
      preview = true,
      customFontFamily = customFontFamily,
      installedFonts = fontListFromSystem and installedFontSet or nil,
      elementGap = 3,
    }),
  })

  local cards = {}
  for i, p in ipairs(filtered) do
    local isActive = (p.id == activeId)
    local isPreviewed = (p.id == previewPreset.id)
    local isBuiltin = (p.builtin == true)
    local actions = {
      ui.button({
        key = "use-" .. p.id,
        text = isActive and "Active" or "Use",
        glyph = isActive and "check" or "player-play",
        variant = isActive and "primary" or "outline",
        controlSize = "sm",
        onClick = function()
          optimisticActiveId = p.id
          previewPresetId = p.id
          sendCmd({ action = "setPreset", id = p.id })
          loadDraftById(p.id, customPresets)
          statusMsg = "Activated preset: " .. (p.name or p.id)
          render()
        end,
      }),
      ui.button({
        key = "edit-" .. p.id,
        text = "Edit",
        glyph = "edit",
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          loadDraftById(p.id, customPresets)
          builderMode = "modify"
          previewPresetId = p.id
          activeTab = "builder"
          statusMsg = "Editing: " .. (p.name or p.id)
          render()
        end,
      }),
    }
    if not isBuiltin then
      table.insert(actions, ui.button({
        key = "del-" .. p.id,
        glyph = "trash",
        variant = "ghost",
        controlSize = "sm",
        tooltip = "Delete custom preset",
        onClick = function()
          if optimisticActiveId == p.id then optimisticActiveId = nil end
          if previewPresetId == p.id then previewPresetId = nil end
          if draftPreset and draftPreset.id == p.id then
            draftPreset = nil
            draftDirty = false
            selectedElementIdx = 1
          end
          sendCmd({ action = "deletePreset", id = p.id })
          statusMsg = "Deleted preset: " .. (p.name or p.id)
          render()
        end,
      }))
    end

    local cardBorder = "on_surface/0.12"
    if isActive then
      cardBorder = "primary"
    elseif isPreviewed then
      cardBorder = "secondary"
    end

    table.insert(cards, ui.column({
      key = "preset-card-" .. i,
      fill = (isActive or isPreviewed) and "surface_container_high" or "surface_container",
      border = cardBorder,
      borderWidth = 1,
      radius = 8,
      padding = 10,
    }, {
      ui.row({ align = "center", gap = 10 }, {
        ui.row({
          key = "preset-select-" .. p.id,
          flexGrow = 1,
          minWidth = 0,
          align = "center",
          onClick = function()
            previewPresetId = p.id
            statusMsg = "Previewing: " .. (p.name or p.id)
            render()
          end,
        }, {
          ui.column({ flexGrow = 1, minWidth = 0, gap = 2 }, {
            ui.row({ gap = 6, align = "center" }, (function()
              local badgeKids = {
                ui.label({ text = p.name or p.id, fontSize = 13, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
                ui.label({
                  text = isBuiltin and "· BUILT-IN" or "· CUSTOM",
                  fontSize = 9,
                  fontWeight = "bold",
                  color = isBuiltin and "on_surface_variant" or "primary",
                }),
              }
              if isPreviewed and not isActive then
                table.insert(badgeKids, ui.label({
                  text = "· PREVIEW",
                  fontSize = 9,
                  fontWeight = "bold",
                  color = "secondary",
                }))
              end
              return badgeKids
            end)()),
            ui.label({
              text = p.description or "",
              fontSize = 10,
              color = "on_surface_variant",
              maxLines = 2,
            }),
          }),
        }),
        ui.row({ gap = 6 }, actions),
      }),
    }))
  end

  local previewDesc = "Scaled preview of \"" .. (previewPreset.name or activeId) .. "\" using your live monitor specs, clock, and telemetry tokens."
  if isPreviewDifferent then
    previewDesc = "Previewing \"" .. (previewPreset.name or previewPreset.id) .. "\" (not active yet — click Use to apply to display)."
  end

  local filterRow = ui.row({ key = "wm-presets-filter", gap = 6, align = "center" }, {
    ui.button({
      key = "pfilter-all",
      text = "All (" .. tostring(#all) .. ")",
      variant = presetFilter == "all" and "primary" or "ghost",
      controlSize = "sm",
      onClick = function() presetFilter = "all"; render() end,
    }),
    ui.button({
      key = "pfilter-custom",
      text = "Custom (" .. tostring(customCount) .. ")",
      variant = presetFilter == "custom" and "primary" or "ghost",
      controlSize = "sm",
      onClick = function() presetFilter = "custom"; render() end,
    }),
    ui.button({
      key = "pfilter-builtin",
      text = "Built-in (" .. tostring(builtinCount) .. ")",
      variant = presetFilter == "builtin" and "primary" or "ghost",
      controlSize = "sm",
      onClick = function() presetFilter = "builtin"; render() end,
    }),
  })

  if #cards == 0 then
    table.insert(cards, ui.label({
      text = presetFilter == "custom"
        and "No custom presets yet. Click \"New Blank\" or \"Duplicate\" to create one."
        or "No presets match this filter.",
      fontSize = 11,
      color = "on_surface_variant",
    }))
  end

  return ui.column({ key = "wm-presets-tab", flexGrow = 1, minHeight = 0, minWidth = 0, clip = true, padding = 12, gap = 10 }, {
    ui.row({ gap = 12, align = "center" }, {
      previewBox,
      ui.column({ flexGrow = 1, minWidth = 0, gap = 8 }, {
        ui.label({
          text = isPreviewDifferent and "Preset Preview" or "Live Overlay Preview",
          fontSize = 13,
          fontWeight = "bold",
          color = "on_surface",
        }),
        ui.label({
          text = previewDesc,
          fontSize = 11,
          color = isPreviewDifferent and "primary" or "on_surface_variant",
          maxLines = 3,
        }),
        ui.row({ gap = 8 }, {
          ui.button({
            key = "wm-new-preset",
            text = "New Blank",
            glyph = "plus",
            tooltip = "New Blank Preset",
            variant = "secondary",
            controlSize = "sm",
            onClick = function()
              draftPreset = makeBlankPreset()
              builderMode = "new"
              selectedElementIdx = 1
              draftDirty = true
              activeTab = "builder"
              render()
            end,
          }),
          ui.button({
            key = "wm-dup-preset",
            text = "Duplicate",
            glyph = "copy",
            tooltip = "Duplicate Preview",
            variant = "outline",
            controlSize = "sm",
            onClick = function()
              local copy = Presets.deepCopy(previewPreset)
              copy.id = "custom-" .. tostring(os.time())
              copy.name = (copy.name or "Preset") .. " Copy"
              copy.builtin = false
              draftPreset = copy
              builderMode = "modify"
              selectedElementIdx = 1
              draftDirty = true
              activeTab = "builder"
              render()
            end,
          }),
        }),
      }),
    }),
    ui.separator({}),
    filterRow,
    ui.scroll({ key = "wm-presets-scroll", flexGrow = 1 }, {
      ui.column({ gap = 8 }, cards),
    }),
  })
end

local function renderBuilderTab(customPresets, activeId, ctx, customFontFamily)
  ensureSystemFonts()
  local preset = ensureDraft(activeId, customPresets)
  local elements = preset.elements or {}
  if selectedElementIdx > #elements then selectedElementIdx = math.max(1, #elements) end
  local sel = elements[selectedElementIdx]
  preset.corners = preset.corners or { enabled = false, len = 28, weight = 1, inset = 16, color = "on_surface/0.45" }

  local function markChanged()
    draftDirty = true
    syncDraftPreview()
    render()
  end

  local function moveSelectedToZone(zoneId)
    if sel then
      sel.zone = zoneId
      statusMsg = "Moved #" .. selectedElementIdx .. " (" .. (sel.type or "el") .. ") to " .. zoneId
      markChanged()
    end
  end

  local function nudgeSelected(dx, dy)
    if not sel then return end
    sel.offsetX = math.floor((tonumber(sel.offsetX) or 0) + dx)
    sel.offsetY = math.floor((tonumber(sel.offsetY) or 0) + dy)
    statusMsg = string.format("Element #%d offset: (%d, %d)", selectedElementIdx, sel.offsetX, sel.offsetY)
    markChanged()
  end

  -- Interactive scaled 16:9 canvas preview (click elements to select, click '+' in empty zones to move)
  local canvasBox = ui.column({
    key = "wm-editor-canvas-frame",
    width = 448,
    height = 252,
    clip = true,
    fill = "surface",
    border = liveDesktopPreview and "primary" or "on_surface/0.22",
    borderWidth = liveDesktopPreview and 2 or 1,
    radius = 8,
  }, {
    Renderer.renderOverlay(preset, ctx, {
      scale = 0.23,
      width = 444,
      height = 248,
      preview = true,
      editor = true,
      showGrid = showEditorGrid,
      selectedIndex = selectedElementIdx,
      customFontFamily = customFontFamily,
      installedFonts = fontListFromSystem and installedFontSet or nil,
      elementGap = 3,
      onSelectElement = function(idx)
        selectedElementIdx = idx
        statusMsg = "Selected element #" .. idx .. " (" .. ((elements[idx] and elements[idx].type) or "el") .. ")"
        render()
      end,
      onMoveToZone = moveSelectedToZone,
    }),
  })

  -- 3x3 Anchor Zone Picker
  local zoneGridDefs = {
    { { id = "top-left", lbl = "TL" }, { id = "top-center", lbl = "TC" }, { id = "top-right", lbl = "TR" } },
    { { id = "center-left", lbl = "CL" }, { id = "center", lbl = "CC" }, { id = "center-right", lbl = "CR" } },
    { { id = "bottom-left", lbl = "BL" }, { id = "bottom-center", lbl = "BC" }, { id = "bottom-right", lbl = "BR" } },
  }
  local zoneRows = {}
  for rIdx, rowDef in ipairs(zoneGridDefs) do
    local zBtns = {}
    for _, cell in ipairs(rowDef) do
      local isCurZone = (sel ~= nil and (sel.zone or "top-left") == cell.id)
      table.insert(zBtns, ui.button({
        key = "zpad-" .. cell.id,
        text = cell.lbl,
        variant = isCurZone and "primary" or "outline",
        controlSize = "sm",
        tooltip = "Snap to " .. cell.id,
        onClick = function() moveSelectedToZone(cell.id) end,
      }))
    end
    table.insert(zoneRows, ui.row({ key = "zpad-row-" .. rIdx, gap = 4 }, zBtns))
  end

  local stepBtns = {}
  for _, st in ipairs({ 1, 4, 16, 32 }) do
    table.insert(stepBtns, ui.button({
      key = "nstep-" .. st,
      text = tostring(st),
      variant = (nudgeStep == st) and "secondary" or "ghost",
      controlSize = "sm",
      onClick = function() nudgeStep = st; render() end,
    }))
  end

  local selElKey = sel and (tostring(selectedElementIdx) .. "-" .. tostring(sel.id or sel.type or "el")) or "none"

  local positionPad = ui.column({
    key = "wm-editor-pos-pad",
    flexGrow = 1,
    minWidth = 0,
    clip = true,
    fill = "surface_container",
    border = "on_surface/0.12",
    borderWidth = 1,
    radius = 8,
    padding = 8,
    gap = 6,
  }, {
    ui.row({ align = "center", gap = 6 }, {
      ui.label({
        text = sel and ("Selected: #" .. selectedElementIdx .. " " .. (sel.type or "el")) or "No element selected",
        fontSize = 11,
        fontWeight = "bold",
        color = "on_surface",
        maxLines = 1,
        flexGrow = 1,
      }),
      sel and ui.button({
        key = "pad-dup-el",
        glyph = "copy",
        variant = "ghost",
        controlSize = "sm",
        tooltip = "Duplicate element",
        onClick = function()
          local copy = Presets.deepCopy(sel)
          copy.id = (copy.type or "el") .. "-" .. tostring(#elements + 1)
          copy.offsetX = (tonumber(copy.offsetX) or 0) + 12
          copy.offsetY = (tonumber(copy.offsetY) or 0) + 12
          table.insert(elements, copy)
          selectedElementIdx = #elements
          statusMsg = "Duplicated element #" .. selectedElementIdx
          markChanged()
        end,
      }) or ui.box({ width = 1, height = 1, fill = "#00000000" }),
    }),
    ui.row({ gap = 12, align = "start" }, {
      ui.column({ gap = 4 }, {
        ui.label({ text = "Anchor Zone", fontSize = 10, color = "on_surface_variant" }),
        ui.column({ gap = 3 }, zoneRows),
      }),
      ui.column({ gap = 4, align = "center" }, {
        ui.row({ align = "center", gap = 2 }, {
          ui.label({ text = "Step:", fontSize = 10, color = "on_surface_variant" }),
          ui.row({ gap = 2 }, stepBtns),
        }),
        ui.column({ align = "center", gap = 3 }, {
          ui.button({
            key = "nudge-up",
            glyph = "arrow-up",
            variant = "outline",
            controlSize = "sm",
            tooltip = "Move up " .. nudgeStep .. "px",
            onClick = function() nudgeSelected(0, -nudgeStep) end,
          }),
          ui.row({ gap = 4, align = "center" }, {
            ui.button({
              key = "nudge-left",
              glyph = "arrow-left",
              variant = "outline",
              controlSize = "sm",
              tooltip = "Move left " .. nudgeStep .. "px",
              onClick = function() nudgeSelected(-nudgeStep, 0) end,
            }),
            ui.button({
              key = "nudge-reset",
              text = "0,0",
              variant = "ghost",
              controlSize = "sm",
              tooltip = "Reset X/Y offset to 0",
              onClick = function()
                if sel then
                  sel.offsetX = 0
                  sel.offsetY = 0
                  statusMsg = "Reset offset to (0, 0)"
                  markChanged()
                end
              end,
            }),
            ui.button({
              key = "nudge-right",
              glyph = "arrow-right",
              variant = "outline",
              controlSize = "sm",
              tooltip = "Move right " .. nudgeStep .. "px",
              onClick = function() nudgeSelected(nudgeStep, 0) end,
            }),
          }),
          ui.button({
            key = "nudge-down",
            glyph = "arrow-down",
            variant = "outline",
            controlSize = "sm",
            tooltip = "Move down " .. nudgeStep .. "px",
            onClick = function() nudgeSelected(0, nudgeStep) end,
          }),
        }),
      }),
    }),
    ui.separator({}),
    ui.row({ gap = 4, align = "center" }, {
      ui.label({ text = "X", fontSize = 10, color = "on_surface_variant" }),
      ui.input({
        key = "pad-ox-" .. selElKey .. "-" .. tostring(sel and sel.offsetX or 0),
        value = tostring(sel and (sel.offsetX or 0) or 0),
        flexGrow = 1,
        onSubmit = function(v)
          if sel then
            sel.offsetX = tonumber(v) or 0
            markChanged()
          end
        end,
      }),
      ui.label({ text = "Y", fontSize = 10, color = "on_surface_variant" }),
      ui.input({
        key = "pad-oy-" .. selElKey .. "-" .. tostring(sel and sel.offsetY or 0),
        value = tostring(sel and (sel.offsetY or 0) or 0),
        flexGrow = 1,
        onSubmit = function(v)
          if sel then
            sel.offsetY = tonumber(v) or 0
            markChanged()
          end
        end,
      }),
      ui.label({ text = "Opacity", fontSize = 10, color = "on_surface_variant" }),
      ui.input({
        key = "pad-op-" .. selElKey,
        value = tostring(sel and (sel.opacity ~= nil and sel.opacity or 1) or 1),
        placeholder = "0-1",
        flexGrow = 1,
        onSubmit = function(v)
          if sel then
            local n = tonumber(v)
            if n ~= nil then
              sel.opacity = math.max(0, math.min(1, n))
              markChanged()
            end
          end
        end,
      }),
    }),
  })

  local listRows = {}
  for i, el in ipairs(elements) do
    local isSel = (i == selectedElementIdx)
    local summary = el.text or el.icon or el.imagePath or el.barToken or el.type
    if #summary > 20 then summary = summary:sub(1, 20) .. "…" end
    local elTitle = el.type .. " · " .. (el.zone or "top-left") .. (summary ~= el.type and (" — " .. summary) or "")
    table.insert(listRows, ui.column({
      key = "el-row-" .. i,
      fill = isSel and "surface_container_high" or "surface_container",
      border = isSel and "primary" or "on_surface/0.1",
      borderWidth = 1,
      radius = 6,
      padding = 4,
      clip = true,
    }, {
      ui.row({ align = "center", gap = 2 }, {
        ui.button({
          key = "el-sel-" .. i,
          text = elTitle,
          variant = isSel and "secondary" or "ghost",
          controlSize = "sm",
          flexGrow = 1,
          onClick = function() selectedElementIdx = i; render() end,
        }),
        ui.button({
          key = "el-eye-" .. i,
          glyph = el.hidden and "eye-off" or "eye",
          variant = "ghost",
          controlSize = "sm",
          tooltip = "Toggle visibility",
          onClick = function()
            el.hidden = not el.hidden
            markChanged()
          end,
        }),
        ui.button({
          key = "el-up-" .. i,
          glyph = "arrow-up",
          variant = "ghost",
          controlSize = "sm",
          onClick = function()
            if i > 1 then
              elements[i], elements[i - 1] = elements[i - 1], elements[i]
              selectedElementIdx = i - 1
              markChanged()
            end
          end,
        }),
        ui.button({
          key = "el-dn-" .. i,
          glyph = "arrow-down",
          variant = "ghost",
          controlSize = "sm",
          onClick = function()
            if i < #elements then
              elements[i], elements[i + 1] = elements[i + 1], elements[i]
              selectedElementIdx = i + 1
              markChanged()
            end
          end,
        }),
        ui.button({
          key = "el-rm-" .. i,
          glyph = "trash",
          variant = "ghost",
          controlSize = "sm",
          onClick = function()
            table.remove(elements, i)
            selectedElementIdx = math.max(1, math.min(selectedElementIdx, #elements))
            markChanged()
          end,
        }),
      }),
    }))
  end

  local inspectorRows = {}
  if sel then
    local elKey = tostring(selectedElementIdx) .. "-" .. tostring(sel.id or sel.type or "el")
    table.insert(inspectorRows, ui.label({
      text = "Edit Element #" .. selectedElementIdx .. " (" .. (sel.type or "text") .. ")",
      fontSize = 13, fontWeight = "bold", color = "on_surface",
    }))
    table.insert(inspectorRows, ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = "Zone", width = 76, fontSize = 11, color = "on_surface_variant" }),
      ui.select({
        key = "el-zone-" .. elKey,
        options = Presets.ZONES,
        selectedIndex = makeZoneSelectIndex(sel.zone),
        onChange = function(idx)
          local n = tonumber(idx)
          if n then
            sel.zone = Presets.ZONES[math.floor(n) + 1] or "top-left"
            markChanged()
          end
        end,
      }),
    }))

    if sel.type == "text" or sel.type == "badge" then
      table.insert(inspectorRows, ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = "Text", width = 76, fontSize = 11, color = "on_surface_variant" }),
        ui.input({
          key = "el-text-" .. elKey,
          value = sel.text or "",
          placeholder = "Supports {{tokens}}",
          flexGrow = 1,
          onChange = function(v) sel.text = v or ""; draftDirty = true; syncDraftPreview() end,
        }),
      }))
      local fontLabels, fontValues, fontSelIdx = buildFontChoices(sel.fontFamily, customFontFamily)
      table.insert(inspectorRows, ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = "Font", width = 76, fontSize = 11, color = "on_surface_variant" }),
        ui.select({
          key = "el-font-" .. elKey,
          options = fontLabels,
          selectedIndex = fontSelIdx,
          placeholder = fontListLoading and "Loading fonts..." or "Select font",
          flexGrow = 1,
          onChange = function(idx)
            local n = tonumber(idx)
            if n then
              local fam = fontValues[math.floor(n) + 1]
              if fam ~= nil then
                applyFontToSelected(fam, sel, customFontFamily)
              end
            end
          end,
        }),
        ui.button({
          key = "el-font-file-" .. elKey,
          text = "File",
          glyph = "upload",
          variant = "outline",
          controlSize = "sm",
          tooltip = "Load a custom .ttf or .otf font file",
          onClick = function()
            activeTab = "icons"
            ensureSystemFonts()
            render()
          end,
        }),
      }))
      table.insert(inspectorRows, ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = "Size", width = 76, fontSize = 11, color = "on_surface_variant" }),
        ui.input({
          key = "el-fsize-" .. elKey,
          value = tostring(sel.fontSize or 14),
          width = 72,
          onChange = function(v) sel.fontSize = tonumber(v) or sel.fontSize; draftDirty = true; syncDraftPreview() end,
        }),
        ui.select({
          key = "el-weight-" .. elKey,
          options = Presets.WEIGHTS,
          selectedIndex = makeWeightSelectIndex(sel.fontWeight),
          onChange = function(idx)
            local n = tonumber(idx)
            if n then
              sel.fontWeight = Presets.WEIGHTS[math.floor(n) + 1] or "normal"
              markChanged()
            end
          end,
        }),
      }))
    end

    if sel.type == "icon" or sel.type == "badge" then
      table.insert(inspectorRows, ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = "Icon", width = 76, fontSize = 11, color = "on_surface_variant" }),
        ui.input({
          key = "el-icon-" .. elKey,
          value = sel.icon or "",
          placeholder = "Tabler icon name",
          flexGrow = 1,
          onChange = function(v) sel.icon = v or ""; draftDirty = true end,
        }),
        ui.button({
          key = "el-icon-browse",
          text = "Browse",
          glyph = "search",
          onClick = function()
            activeTab = "icons"
            ensureSystemFonts()
            render()
          end,
        }),
      }))
    end

    if sel.type == "image" then
      table.insert(inspectorRows, ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = "Image Path", width = 76, fontSize = 11, color = "on_surface_variant" }),
        ui.input({
          key = "el-img-" .. elKey,
          value = sel.imagePath or "",
          placeholder = "/path/to/image.png",
          flexGrow = 1,
          onChange = function(v) sel.imagePath = v or ""; draftDirty = true end,
        }),
      }))
    end

    if sel.type == "progress" then
      table.insert(inspectorRows, ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = "Label", width = 76, fontSize = 11, color = "on_surface_variant" }),
        ui.input({
          key = "el-plbl-" .. elKey,
          value = sel.label or "CPU",
          flexGrow = 1,
          onChange = function(v) sel.label = v or ""; draftDirty = true end,
        }),
      }))
      table.insert(inspectorRows, ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = "Token", width = 76, fontSize = 11, color = "on_surface_variant" }),
        ui.input({
          key = "el-ptok-" .. elKey,
          value = sel.barToken or "cpu_pct",
          placeholder = "cpu_pct, ram_pct, gpu_pct, disk_pct",
          flexGrow = 1,
          onChange = function(v) sel.barToken = v or "cpu_pct"; draftDirty = true end,
        }),
      }))
      table.insert(inspectorRows, ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = "Value", width = 76, fontSize = 11, color = "on_surface_variant" }),
        ui.input({
          key = "el-pval-" .. elKey,
          value = sel.valueText or "{{cpu_pct}}%",
          flexGrow = 1,
          onChange = function(v) sel.valueText = v or ""; draftDirty = true end,
        }),
      }))
      local pFontLabels, pFontValues, pFontSelIdx = buildFontChoices(sel.fontFamily, customFontFamily)
      table.insert(inspectorRows, ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = "Font", width = 76, fontSize = 11, color = "on_surface_variant" }),
        ui.select({
          key = "el-font-" .. elKey,
          options = pFontLabels,
          selectedIndex = pFontSelIdx,
          placeholder = fontListLoading and "Loading fonts..." or "Select font",
          flexGrow = 1,
          onChange = function(idx)
            local n = tonumber(idx)
            if n then
              local fam = pFontValues[math.floor(n) + 1]
              if fam ~= nil then
                applyFontToSelected(fam, sel, customFontFamily)
              end
            end
          end,
        }),
        ui.button({
          key = "el-font-file-" .. elKey,
          text = "File",
          glyph = "upload",
          variant = "outline",
          controlSize = "sm",
          tooltip = "Load a custom .ttf or .otf font file",
          onClick = function()
            activeTab = "icons"
            ensureSystemFonts()
            render()
          end,
        }),
      }))
    end

    table.insert(inspectorRows, ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = "Color", width = 76, fontSize = 11, color = "on_surface_variant" }),
      ui.input({
        key = "el-color-" .. elKey,
        value = sel.color or sel.fill or "on_surface",
        placeholder = "primary, on_surface, #ffffff",
        flexGrow = 1,
        onChange = function(v)
          if sel.type == "rule" then
            sel.fill = v or "on_surface"
          else
            sel.color = v or "on_surface"
          end
          draftDirty = true
        end,
      }),
    }))

    if sel.type == "image" or sel.type == "rule" or sel.type == "progress" or sel.type == "spacer" then
      table.insert(inspectorRows, ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = "Width", width = 76, fontSize = 11, color = "on_surface_variant" }),
        ui.input({
          key = "el-w-" .. elKey,
          value = tostring(sel.width or 96),
          width = 72,
          onChange = function(v) sel.width = tonumber(v) or sel.width; draftDirty = true end,
        }),
        ui.label({ text = "Height", fontSize = 11, color = "on_surface_variant" }),
        ui.input({
          key = "el-h-" .. elKey,
          value = tostring(sel.height or 4),
          width = 72,
          onChange = function(v) sel.height = tonumber(v) or sel.height; draftDirty = true end,
        }),
      }))
    end

    if sel.type == "text" then
      table.insert(inspectorRows, ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = "Shadow", width = 76, fontSize = 11, color = "on_surface_variant" }),
        ui.toggle({
          key = "el-shadow-" .. elKey,
          checked = sel.shadow == true,
          onChange = function(v) sel.shadow = (v == true or v == "true"); markChanged() end,
        }),
      }))
    end
  else
    table.insert(inspectorRows, ui.label({ text = "Add an element to start building.", color = "on_surface_variant" }))
  end

  local allChoices = orderedPresets(customPresets)
  local presetLabels = {}
  local presetIds = {}
  local selectedPresetIdx = 0
  for i, p in ipairs(allChoices) do
    local tag = (p.builtin == true) and " [Built-in]" or " [Custom]"
    table.insert(presetLabels, (p.name or p.id) .. tag)
    table.insert(presetIds, p.id)
    if preset.id == p.id then
      selectedPresetIdx = i - 1
    end
  end

  local modeRow = ui.row({ key = "wm-builder-mode-row", gap = 6, align = "center" }, {
    ui.button({
      key = "bmode-modify",
      text = "Modify Preset",
      glyph = "edit",
      variant = builderMode == "modify" and "primary" or "outline",
      controlSize = "sm",
      onClick = function()
        builderMode = "modify"
        loadDraftById(activeId, customPresets)
        statusMsg = "Modifying active preset: " .. (draftPreset and draftPreset.name or activeId)
        syncDraftPreview()
        render()
      end,
    }),
    ui.button({
      key = "bmode-new",
      text = "Build New",
      glyph = "plus",
      variant = builderMode == "new" and "primary" or "outline",
      controlSize = "sm",
      onClick = function()
        builderMode = "new"
        draftPreset = makeBlankPreset()
        selectedElementIdx = 1
        draftDirty = true
        statusMsg = "Started a new blank preset"
        syncDraftPreview()
        render()
      end,
    }),
    builderMode == "modify" and ui.select({
      key = "wm-builder-preset-select",
      options = presetLabels,
      selectedIndex = selectedPresetIdx,
      flexGrow = 1,
      onChange = function(idx)
        local targetId = presetIds[(tonumber(idx) or 0) + 1]
        if targetId then
          loadDraftById(targetId, customPresets)
          previewPresetId = targetId
          statusMsg = "Loaded preset into Builder: " .. (draftPreset and draftPreset.name or targetId)
          syncDraftPreview()
          render()
        end
      end,
    }) or ui.label({
      text = "Creating a new custom preset (click Save & Apply when ready)",
      fontSize = 11,
      color = "on_surface_variant",
      flexGrow = 1,
      maxLines = 1,
    }),
  })

  return ui.column({ key = "wm-builder-tab", flexGrow = 1, minHeight = 0, minWidth = 0, clip = true, padding = 10, gap = 6 }, {
    modeRow,
    ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = "Name", fontSize = 11, color = "on_surface_variant" }),
      ui.input({
        key = "preset-name",
        value = preset.name or "",
        flexGrow = 1,
        onChange = function(v) preset.name = v or ""; draftDirty = true; syncDraftPreview() end,
      }),
      ui.label({ text = "Corners", fontSize = 11, color = "on_surface_variant" }),
      ui.toggle({
        key = "preset-corners",
        checked = preset.corners.enabled == true,
        onChange = function(v) preset.corners.enabled = (v == true or v == "true"); markChanged() end,
      }),
      ui.label({ text = "Margin", fontSize = 11, color = "on_surface_variant" }),
      ui.input({
        key = "preset-margin",
        value = tostring(preset.margin or 56),
        width = 56,
        onChange = function(v) preset.margin = tonumber(v) or 56; draftDirty = true; syncDraftPreview() end,
      }),
      ui.button({
        key = "wm-toggle-grid",
        text = showEditorGrid and "Grid On" or "Grid Off",
        glyph = "grid-dots",
        variant = showEditorGrid and "secondary" or "ghost",
        controlSize = "sm",
        onClick = function()
          showEditorGrid = not showEditorGrid
          render()
        end,
      }),
      ui.button({
        key = "wm-live-desktop",
        text = liveDesktopPreview and "Live on Desktop" or "Preview on Desktop",
        glyph = liveDesktopPreview and "eye" or "device-desktop",
        variant = liveDesktopPreview and "primary" or "outline",
        controlSize = "sm",
        tooltip = "Show draft live on your actual monitor without saving yet",
        onClick = function()
          liveDesktopPreview = not liveDesktopPreview
          syncDraftPreview()
          statusMsg = liveDesktopPreview and "Live editing on desktop monitor (unsaved draft)" or "Desktop preview stopped"
          render()
        end,
      }),
    }),
    ui.row({ gap = 6, align = "center" }, {
      ui.label({ text = "Add:", fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
      ui.button({ key = "add-text", text = "Text", glyph = "typography", controlSize = "sm", onClick = function() addElement("text"); syncDraftPreview() end }),
      ui.button({ key = "add-icon", text = "Icon", glyph = "sparkles", controlSize = "sm", onClick = function() addElement("icon"); syncDraftPreview() end }),
      ui.button({ key = "add-image", text = "Image", glyph = "photo", controlSize = "sm", onClick = function() addElement("image"); syncDraftPreview() end }),
      ui.button({ key = "add-rule", text = "Rule", glyph = "minus", controlSize = "sm", onClick = function() addElement("rule"); syncDraftPreview() end }),
      ui.button({ key = "add-badge", text = "Badge", glyph = "tag", controlSize = "sm", onClick = function() addElement("badge"); syncDraftPreview() end }),
      ui.button({ key = "add-progress", text = "Bar", glyph = "chart-bar", controlSize = "sm", onClick = function() addElement("progress"); syncDraftPreview() end }),
      ui.button({ key = "add-spacer", text = "Gap", glyph = "spacing-vertical", controlSize = "sm", onClick = function() addElement("spacer"); syncDraftPreview() end }),
    }),
    ui.row({ gap = 10, align = "start", minWidth = 0, clip = true }, {
      canvasBox,
      positionPad,
    }),
    ui.separator({}),
    ui.row({ flexGrow = 1, minHeight = 0, minWidth = 0, gap = 10, align = "stretch", clip = true }, {
      ui.column({
        width = 280,
        minHeight = 0,
        clip = true,
        fill = "surface_container",
        border = "on_surface/0.12",
        borderWidth = 1,
        radius = 8,
        padding = 6,
      }, {
        ui.scroll({ key = "wm-builder-list-scroll", flexGrow = 1 }, {
          ui.column({ gap = 6 }, listRows),
        }),
      }),
      ui.column({
        flexGrow = 1,
        minWidth = 0,
        minHeight = 0,
        clip = true,
        fill = "surface_container",
        border = "on_surface/0.12",
        borderWidth = 1,
        radius = 8,
        padding = 10,
      }, {
        ui.scroll({ key = "wm-builder-inspector-scroll", flexGrow = 1 }, {
          ui.column({ gap = 8 }, inspectorRows),
        }),
      }),
    }),
  })
end

local function renderIconsTab(customPresets, activeId, customFontFamily, fontError)
  local res = Icons.searchAsync(iconQuery, iconCategory, iconPage, 42, function()
    if activeTab == "icons" then
      render()
    end
  end)
  local cats = res.categories
  local source = res.source
  local catalogTotal = res.catalogTotal
  local preset = ensureDraft(activeId, customPresets)
  local sel = (preset.elements or {})[selectedElementIdx]

  local rows = {}
  local perRow = 7
  for i = 1, #res.items, perRow do
    local rowKids = {}
    for j = i, math.min(#res.items, i + perRow - 1) do
      local item = res.items[j]
      table.insert(rowKids, ui.button({
        key = "ic-" .. item.name,
        glyph = item.name,
        tooltip = item.name .. " (" .. item.category .. ")",
        onClick = function()
          if type(noctalia.copyToClipboard) == "function" then
            pcall(function() noctalia.copyToClipboard(item.name) end)
          end
          if sel and (sel.type == "icon" or sel.type == "badge") then
            sel.icon = item.name
            draftDirty = true
            statusMsg = "Set icon to '" .. item.name .. "' (copied)"
          else
            preset.elements = preset.elements or {}
            table.insert(preset.elements, {
              id = "icon-" .. tostring(#preset.elements + 1),
              type = "icon",
              zone = "top-left",
              icon = item.name,
              size = 28,
              color = "primary",
            })
            selectedElementIdx = #preset.elements
            draftDirty = true
            statusMsg = "Added icon '" .. item.name .. "' (copied)"
          end
          render()
        end,
      }))
    end
    table.insert(rows, ui.row({ gap = 6 }, rowKids))
  end

  if #rows == 0 then
    table.insert(rows, ui.label({
      text = "No icons match your search filter.",
      fontSize = 11,
      color = "on_surface_variant",
    }))
  end

  local catIdx = 0
  for i, c in ipairs(cats) do
    if c == iconCategory then catIdx = i - 1; break end
  end

  local quickChoices = {}
  local quickSeen = {}
  local function addQuick(fam)
    if #quickChoices >= 6 or quickSeen[fam] or fam == "" or fam == "custom" then return end
    quickSeen[fam] = true
    table.insert(quickChoices, fam)
  end
  if fontListFromSystem and type(fontList) == "table" then
    local installed = {}
    for _, fam in ipairs(fontList) do installed[fam] = true end
    for _, fam in ipairs(QUICK_FONTS) do
      if installed[fam] then addQuick(fam) end
    end
    for _, fam in ipairs({ "sans-serif", "monospace", "serif" }) do
      addQuick(fam)
    end
  else
    for _, fam in ipairs(QUICK_FONTS) do
      addQuick(fam)
    end
  end

  local quickFontRows = {}
  local quickPerRow = 3
  for i = 1, #quickChoices, quickPerRow do
    local rowKids = {}
    for j = i, math.min(#quickChoices, i + quickPerRow - 1) do
      local fam = quickChoices[j]
      table.insert(rowKids, ui.button({
        key = "qfont-" .. fam,
        text = fam,
        controlSize = "sm",
        onClick = function()
          applyFontToSelected(fam, sel, customFontFamily)
        end,
      }))
    end
    table.insert(quickFontRows, ui.row({ gap = 6 }, rowKids))
  end

  return ui.column({ key = "wm-icons-tab", flexGrow = 1, minHeight = 0, minWidth = 0, clip = true, padding = 12, gap = 10 }, {
    ui.row({ gap = 8, align = "center" }, {
      ui.input({
        key = "wm-icon-search",
        value = iconQuery,
        placeholder = "Search all " .. tostring(catalogTotal) .. " Noctalia icons...",
        flexGrow = 1,
        onChange = function(v)
          iconQuery = v or ""
          iconPage = 1
          render()
        end,
      }),
      ui.select({
        key = "wm-icon-cat",
        options = cats,
        selectedIndex = catIdx,
        onChange = function(idx)
          local n = tonumber(idx)
          if n then
            iconCategory = cats[math.floor(n) + 1] or "All"
            iconPage = 1
            render()
          end
        end,
      }),
      ui.label({
        text = string.format("Page %d/%d (%d)", res.page, res.totalPages, res.total),
        fontSize = 11, color = "on_surface_variant",
      }),
      ui.button({
        key = "wm-icon-prev",
        glyph = "chevron-left",
        onClick = function() if iconPage > 1 then iconPage = iconPage - 1; render() end end,
      }),
      ui.button({
        key = "wm-icon-next",
        glyph = "chevron-right",
        onClick = function() if iconPage < res.totalPages then iconPage = iconPage + 1; render() end end,
      }),
    }),
    ui.label({
      text = "Click an icon to assign it to the selected element (or add a new icon element) and copy its name. Source: " .. source .. (res.loading and " (loading...)" or ""),
      fontSize = 10, color = "on_surface_variant", maxLines = 2,
    }),
    ui.scroll({ key = "wm-icons-scroll", flexGrow = 1 }, {
      ui.column({ gap = 6 }, rows),
    }),
    ui.separator({}),
    ui.label({ text = "Fonts (System Fonts, Quick Picks & Custom Font File)", fontSize = 12, fontWeight = "bold", color = "on_surface" }),
    ui.column({ gap = 4, minWidth = 0, clip = true }, quickFontRows),
    ui.row({ gap = 8, align = "center" }, (function()
      local fontLabels, fontValues, fontSelIdx = buildFontChoices(sel and sel.fontFamily or "", customFontFamily)
      return {
        ui.label({ text = "System:", fontSize = 11, color = "on_surface_variant" }),
        ui.select({
          key = "wm-system-font-select",
          options = fontLabels,
          selectedIndex = fontSelIdx,
          placeholder = fontListLoading and "Loading system fonts..." or "Choose installed font",
          flexGrow = 1,
          onChange = function(idx)
            local n = tonumber(idx)
            if n then
              local fam = fontValues[math.floor(n) + 1]
              if fam ~= nil then
                applyFontToSelected(fam, sel, customFontFamily)
              end
            end
          end,
        }),
      }
    end)()),
    ui.row({ gap = 8, align = "center" }, (function()
      local fontRow = {
        ui.input({
          key = "wm-custom-font-path",
          value = fontPathInput,
          placeholder = "/path/to/MyFont.ttf or .otf",
          flexGrow = 1,
          onChange = function(v) fontPathInput = v or "" end,
        }),
        ui.button({
          key = "wm-load-font",
          text = "Load Font",
          glyph = "typography",
          onClick = function()
            sendCmd({ action = "loadFont", path = fontPathInput })
            statusMsg = "Loading custom font..."
            render()
          end,
        }),
        ui.label({
          text = fontError ~= "" and fontError
            or (customFontFamily ~= "" and ("Loaded: " .. customFontFamily) or "No custom font loaded"),
          fontSize = 10,
          color = fontError ~= "" and "error" or "on_surface_variant",
          flexGrow = 1,
          minWidth = 0,
          maxLines = 1,
        }),
      }
      if customFontFamily ~= "" then
        table.insert(fontRow, ui.button({
          key = "wm-apply-custom-font",
          text = "Apply",
          onClick = function()
            applyFontToSelected("custom", sel, customFontFamily)
          end,
        }))
      end
      return fontRow
    end)()),
  })
end

local function renderTokensTab(customPresets, activeId, ctx)
  local preset = ensureDraft(activeId, customPresets)
  local sel = (preset.elements or {})[selectedElementIdx]

  local catIdx = 0
  for i, c in ipairs(TOKEN_CATEGORIES) do
    if c == tokenCategory then catIdx = i - 1; break end
  end

  local rows = {}
  for _, t in ipairs(Tokens.CATALOG) do
    if tokenCategory == "All" or t.category == tokenCategory then
      local val = ctx.values[t.key] or ""
      local tokenStr = "{{" .. t.key .. "}}"
      table.insert(rows, ui.column({
        key = "tok-" .. t.key,
        fill = "surface_container",
        radius = 6,
        padding = 6,
      }, {
        ui.row({ align = "center", gap = 8 }, {
          ui.label({ text = tokenStr, width = 148, fontFamily = "IBM Plex Mono", fontSize = 11, fontWeight = "bold", color = "primary", maxLines = 1 }),
          ui.label({ text = tostring(val), width = 150, fontFamily = "IBM Plex Mono", fontSize = 11, color = "on_surface", maxLines = 1 }),
          ui.label({ text = t.desc, flexGrow = 1, minWidth = 0, fontSize = 10, color = "on_surface_variant", maxLines = 2 }),
          ui.button({
            key = "tok-ins-" .. t.key,
            text = "Insert",
            glyph = "plus",
            onClick = function()
              if type(noctalia.copyToClipboard) == "function" then
                pcall(function() noctalia.copyToClipboard(tokenStr) end)
              end
              if sel and (sel.type == "text" or sel.type == "badge") then
                sel.text = (sel.text or "") .. tokenStr
                draftDirty = true
                statusMsg = "Inserted " .. tokenStr .. " into element #" .. selectedElementIdx
              else
                statusMsg = "Copied " .. tokenStr .. " to clipboard"
              end
              render()
            end,
          }),
        }),
      }))
    end
  end

  return ui.column({ key = "wm-tokens-tab", flexGrow = 1, minHeight = 0, minWidth = 0, clip = true, padding = 12, gap = 8 }, {
    ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = "Category:", fontSize = 11, color = "on_surface_variant" }),
      ui.select({
        key = "wm-tok-cat",
        options = TOKEN_CATEGORIES,
        selectedIndex = catIdx,
        onChange = function(idx)
          local n = tonumber(idx)
          if n then
            tokenCategory = TOKEN_CATEGORIES[math.floor(n) + 1] or "All"
            render()
          end
        end,
      }),
      ui.label({
        text = "Click Insert to append a live token to the selected element & copy it.",
        fontSize = 10,
        color = "on_surface_variant",
        flexGrow = 1,
        minWidth = 0,
        textAlign = "end",
        maxLines = 1,
      }),
    }),
    ui.scroll({ key = "wm-tokens-scroll", flexGrow = 1 }, {
      ui.column({ gap = 4 }, rows),
    }),
  })
end

render = function()
  local customPresets, activeId, overlayEnabled, snapshot, opts, customFontFamily, fontError, dwEnabled, respectDw = getState()
  local ctx = Tokens.buildContext(snapshot, snapshot.focusedOutput or "", opts)

  local body
  if activeTab == "presets" then
    body = renderPresetsTab(activeId, customPresets, ctx, customFontFamily)
  elseif activeTab == "builder" then
    body = renderBuilderTab(customPresets, activeId, ctx, customFontFamily)
  elseif activeTab == "icons" then
    body = renderIconsTab(customPresets, activeId, customFontFamily, fontError)
  else
    body = renderTokensTab(customPresets, activeId, ctx)
  end

  local footer = ui.row({ key = "wm-footer", paddingH = 12, paddingV = 6, align = "center", gap = 8 }, {
    ui.label({ text = statusMsg ~= "" and statusMsg or ("Ready — " .. activeId .. " active."), fontSize = 10, color = "on_surface_variant", flexGrow = 1, maxLines = 1 }),
    ui.label({ text = (ctx.values.monitor_name or "") .. " · " .. (ctx.values.monitor_resolution or ""), fontFamily = "IBM Plex Mono", fontSize = 10, color = "on_surface_variant", maxLines = 1 }),
  })

  panel.render(ui.column({
    key = "wm-studio-root",
    flexGrow = 1,
    minHeight = 0,
    minWidth = 0,
    clip = true,
    fill = "surface",
    gap = 0,
  }, {
    renderHeader(overlayEnabled, activeId, dwEnabled, respectDw),
    ui.separator({}),
    renderTabs(),
    ui.separator({}),
    body,
    ui.separator({}),
    footer,
  }))
end

function onOpen()
  ensureSystemFonts()
  local customPresets, activeId = getState()
  if builderMode == "modify" and not draftDirty then
    loadDraftById(activeId, customPresets)
  end
  render()
end

function onClose()
  if liveDesktopPreview then
    liveDesktopPreview = false
    noctalia.state.set("wm.draftPreview", false)
  end
end

function update()
  noctalia.setUpdateInterval(1000)
  render()
end

if noctalia.state and type(noctalia.state.watch) == "function" then
  local watchedKeys = {
    "wm.activePreset",
    "wm.customPresets",
    "wm.overlayEnabled",
    "wm.overlayVisible",
    "wm.desktopWidgetsEnabled",
    "wm.respectDesktopWidgets",
    "wm.customFontFamily",
    "wm.fontError",
    "wm.snapshot",
    "wm.opts",
  }
  for _, k in ipairs(watchedKeys) do
    noctalia.state.watch(k, function()
      if suppressWatchRender then return end
      render()
    end)
  end
end
