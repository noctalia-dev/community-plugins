--!nonstrict
-- Configuration, preview and regeneration panel for Dux Icons.

local shared = require("./shared.luau")

local ICON_SIZE = 34

local activeTab = "style"
local cfg = shared.loadConfig()
local appliedCfg = shared.cloneConfig(cfg)
local previews = { exists = false, folders = {}, files = {}, apps = {} }
local themeState = nil
local building = false
local statusText = ""
local statusTone = "on_surface_variant"
local showCommand = false
local confirmReset = false
local requestSeq = 0
local inputRev = 0

local render

local function tr(key, subst)
  if subst ~= nil then
    return noctalia.tr(key, subst)
  end
  return noctalia.tr(key)
end

local function setStatus(text, tone)
  statusText = text
  statusTone = tone or "on_surface_variant"
end

local function isDirty()
  return not shared.configsEqual(cfg, appliedCfg)
end

local function persistDraft()
  confirmReset = false
  local ok, err = shared.saveConfig(cfg)
  if not ok then
    setStatus(tostring(err or tr("status.save_failed")), "error")
  end
end

local function refreshPreviews()
  previews = shared.collectPreviews(shared.resolveOutDir(cfg))
end

local function refreshThemeState()
  local themeId = shared.themeFolderName(shared.resolveOutDir(cfg))
  shared.detectActiveTheme(themeId, function(info)
    themeState = info
    render()
  end)
end

local function triggerRebuild(reason)
  if building then
    return
  end
  confirmReset = false
  local ok, err = shared.saveConfig(cfg)
  if not ok then
    setStatus(tostring(err or tr("status.save_failed")), "error")
    render()
    return
  end

  building = true
  setStatus(tr("status.building"), "primary")
  render()

  -- Prefer the background service so manual and palette-triggered builds stay serialized.
  if noctalia.state.get("service_alive") == true then
    requestSeq = requestSeq + 1
    noctalia.state.set("build_request", {
      seq = requestSeq,
      reason = reason or "manual",
      atMs = noctalia.nowMs(),
    })
    return
  end

  shared.runBuild(cfg, function(result)
    building = false
    if result.ok then
      appliedCfg = shared.cloneConfig(cfg)
      setStatus(tr("status.rebuilt", { ms = tostring(result.durationMs) }), "primary")
      refreshPreviews()
      refreshThemeState()
    else
      setStatus(tostring(result.error or tr("status.build_failed")), "error")
    end
    render()
  end)
end

local function onActivateTheme()
  if building then
    return
  end
  local themeId = shared.themeFolderName(shared.resolveOutDir(cfg))
  setStatus(tr("status.activating", { theme = themeId }), "primary")
  render()

  shared.activateSystemTheme(themeId, function(res)
    if res.ok then
      setStatus(tr("status.activated", {
        theme = themeId,
        targets = table.concat(res.updated, ", "),
      }), "primary")
    else
      setStatus(table.concat(res.errors, ", "), "error")
    end
    refreshThemeState()
  end)
end

local function onCopyCommand()
  local cmd = shared.formatCommand(shared.buildArgv(cfg))
  if noctalia.copyToClipboard(cmd, "text/plain") then
    setStatus(tr("status.command_copied"), "primary")
    render()
  end
end

local function onResetClick()
  if not confirmReset then
    confirmReset = true
    setStatus(tr("status.confirm_reset"), "error")
    render()
    return
  end
  confirmReset = false
  cfg = shared.defaultConfig()
  inputRev = inputRev + 1
  persistDraft()
  setStatus(tr("status.reset_done"), "on_surface_variant")
  refreshPreviews()
  refreshThemeState()
  render()
end

-- ── UI building blocks ───────────────────────────────────────────────────────

local function card(children, extra)
  local props = {
    padding = 12,
    gap = 10,
    radius = 12,
    fill = "surface_container",
    border = "outline_variant",
    borderWidth = 1,
    align = "stretch",
  }
  if type(extra) == "table" then
    for k, v in pairs(extra) do
      props[k] = v
    end
  end
  return ui.column(props, children)
end

local function sectionHeading(titleKey, descKey)
  local items = {
    ui.label({
      text = tr(titleKey),
      fontSize = 13,
      fontWeight = "semibold",
      color = "on_surface",
    }),
  }
  if descKey then
    table.insert(items, ui.label({
      text = tr(descKey),
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 3,
    }))
  end
  return ui.column({ gap = 2, align = "stretch" }, items)
end

local function toggleRow(key, labelKey, descKey, checked, onToggle)
  return ui.row({ key = "row_" .. key, gap = 12, align = "center" }, {
    ui.column({ flexGrow = 1, gap = 2, align = "stretch" }, {
      ui.label({
        text = tr(labelKey),
        fontSize = 13,
        fontWeight = "medium",
        color = "on_surface",
      }),
      ui.label({
        text = tr(descKey),
        fontSize = 11,
        color = "on_surface_variant",
        maxLines = 3,
      }),
    }),
    ui.toggle({
      key = "toggle_" .. key,
      checked = checked,
      enabled = not building,
      onChange = function(val)
        onToggle(val == "true")
      end,
    }),
  })
end

local function optionButtons(keyPrefix, items, currentValue, labelPrefix, onPick)
  local buttons = {}
  for _, value in ipairs(items) do
    local selected = (value == currentValue)
    table.insert(buttons, ui.button({
      key = keyPrefix .. "_" .. value,
      text = tr(labelPrefix .. "." .. value),
      variant = selected and "primary" or "outline",
      controlSize = "sm",
      enabled = not building,
      onClick = function()
        onPick(value)
      end,
    }))
  end
  return ui.row({ gap = 6, align = "center" }, buttons)
end

local function swatchButton(key, hex, onPicked)
  return ui.row({ key = "swatch_" .. key, gap = 8, align = "center" }, {
    ui.box({
      width = 24,
      height = 24,
      radius = 6,
      fill = hex,
      border = "outline_variant",
      borderWidth = 1,
    }),
    ui.label({
      text = hex,
      fontSize = 12,
      fontWeight = "medium",
      color = "on_surface",
      width = 70,
    }),
    ui.button({
      key = "pick_" .. key,
      text = tr("action.pick_color"),
      variant = "outline",
      controlSize = "sm",
      enabled = not building,
      onClick = function()
        noctalia.openColorPicker(hex, function(picked)
          if picked and shared.isValidHex(picked) then
            onPicked(string.lower(picked))
          end
        end)
      end,
    }),
  })
end

local function buildPreviewCard()
  local colors = shared.resolveColors(cfg)
  local swatches = ui.row({ gap = 6, align = "center" }, {
    ui.box({
      width = 16,
      height = 16,
      radius = 4,
      fill = colors.tile,
      border = "outline_variant",
      borderWidth = 1,
      tooltip = tr("preview.tile_tooltip", { hex = colors.tile }),
    }),
    ui.box({
      width = 16,
      height = 16,
      radius = 4,
      fill = colors.glyph,
      border = "outline_variant",
      borderWidth = 1,
      tooltip = tr("preview.glyph_tooltip", { hex = colors.glyph }),
    }),
    ui.label({
      text = colors.tile .. " / " .. colors.glyph,
      fontSize = 11,
      color = "on_surface_variant",
    }),
  })

  local headerRow = ui.row({ gap = 8, align = "center", justify = "space_between" }, {
    ui.label({
      text = tr("preview.heading"),
      fontSize = 12,
      fontWeight = "semibold",
      color = "on_surface",
    }),
    swatches,
  })

  local bodyNode
  if not previews.exists then
    bodyNode = ui.label({
      text = tr("preview.empty"),
      fontSize = 12,
      color = "on_surface_variant",
      maxLines = 2,
    })
  else
    local iconNodes = {}
    local function appendGroup(group)
      for _, item in ipairs(group) do
        if #iconNodes >= 12 then
          break
        end
        table.insert(iconNodes, ui.image({
          key = "img_" .. item.path,
          path = item.path,
          width = ICON_SIZE,
          height = ICON_SIZE,
          fit = "contain",
          tooltip = item.label,
        }))
      end
    end
    appendGroup(previews.folders)
    appendGroup(previews.files)
    appendGroup(previews.apps)

    if #iconNodes == 0 then
      bodyNode = ui.label({
        text = tr("preview.no_icons"),
        fontSize = 12,
        color = "on_surface_variant",
      })
    else
      bodyNode = ui.row({ gap = 10, align = "center" }, iconNodes)
    end
  end

  local children = { headerRow, bodyNode }

  if themeState ~= nil and not themeState.allMatch then
    local activeLabel = themeState.gsettings or themeState.gtk3 or tr("theme.none")
    table.insert(children, ui.separator({}))
    table.insert(children, ui.row({ gap = 10, align = "center" }, {
      ui.column({ flexGrow = 1, gap = 2, align = "stretch" }, {
        ui.label({
          text = tr("theme.inactive_title", {
            current = activeLabel,
            target = themeState.expected,
          }),
          fontSize = 12,
          fontWeight = "medium",
          color = "on_surface",
        }),
        ui.label({
          text = tr("theme.activate_note"),
          fontSize = 11,
          color = "on_surface_variant",
          maxLines = 2,
        }),
      }),
      ui.button({
        key = "btn_activate_theme",
        text = tr("action.activate_theme"),
        glyph = "check",
        variant = "secondary",
        controlSize = "sm",
        enabled = not building and previews.exists,
        onClick = onActivateTheme,
      }),
    }))
  end

  return card(children, { padding = 10, gap = 8 })
end

-- ── Tab views ────────────────────────────────────────────────────────────────

local function buildStyleTab()
  local shapeRow1 = {}
  local shapeRow2 = {}
  for idx, shape in ipairs(shared.SHAPES) do
    local selected = (cfg.shape == shape)
    local btn = ui.button({
      key = "shape_" .. shape,
      text = tr("shape." .. shape),
      variant = selected and "primary" or "outline",
      controlSize = "sm",
      enabled = not building,
      onClick = function()
        cfg.shape = shape
        persistDraft()
        render()
      end,
    })
    if idx <= 4 then
      table.insert(shapeRow1, btn)
    else
      table.insert(shapeRow2, btn)
    end
  end

  return ui.column({ key = "tab_style", gap = 10, align = "stretch" }, {
    card({
      sectionHeading("style.shape_label", "style.shape_desc"),
      ui.row({ gap = 6, align = "center" }, shapeRow1),
      ui.row({ gap = 6, align = "center" }, shapeRow2),
    }),

    card({
      sectionHeading("style.app_style_label", "app_style_desc." .. cfg.appStyle),
      optionButtons("app_style", shared.APP_STYLES, cfg.appStyle, "app_style", function(val)
        cfg.appStyle = val
        persistDraft()
        render()
      end),
    }),

    card({
      sectionHeading("style.files_style_label", "files_style_desc." .. cfg.filesStyle),
      optionButtons("files_style", shared.FILES_STYLES, cfg.filesStyle, "files_style", function(val)
        cfg.filesStyle = val
        persistDraft()
        render()
      end),
    }),

    card({
      sectionHeading("style.finishes_label", "style.finishes_desc"),
      toggleRow("gradient", "opt.gradient_label", "opt.gradient_desc", cfg.gradient, function(v)
        cfg.gradient = v
        persistDraft()
        render()
      end),
      ui.separator({}),
      toggleRow("highlight", "opt.highlight_label", "opt.highlight_desc", cfg.highlight, function(v)
        cfg.highlight = v
        persistDraft()
        render()
      end),
      ui.separator({}),
      toggleRow("shadow", "opt.shadow_label", "opt.shadow_desc", cfg.shadow, function(v)
        cfg.shadow = v
        persistDraft()
        render()
      end),
      ui.separator({}),
      ui.column({ gap = 6, align = "stretch" }, {
        ui.row({ gap = 8, align = "center", justify = "space_between" }, {
          ui.label({
            text = tr("opt.finish_strength_label"),
            fontSize = 13,
            fontWeight = "medium",
            color = "on_surface",
          }),
          ui.label({
            text = tostring(cfg.finishStrength) .. "%",
            fontSize = 12,
            fontWeight = "semibold",
            color = "primary",
          }),
        }),
        ui.label({
          text = tr("opt.finish_strength_desc"),
          fontSize = 11,
          color = "on_surface_variant",
          maxLines = 2,
        }),
        ui.slider({
          key = "slider_finish_strength",
          min = 0,
          max = 100,
          step = 5,
          value = cfg.finishStrength,
          enabled = not building,
          onChange = function(val)
            cfg.finishStrength = shared.clampInt(val, 0, 100, 50)
            render()
          end,
          onDragEnd = function()
            persistDraft()
            render()
          end,
        }),
      }),
    }),
  })
end

local function buildColorsTab()
  local colors = shared.resolveColors(cfg)
  local sourceCardChildren = {
    sectionHeading("colors.source_label", "colors.source_desc"),
    optionButtons("color_source", shared.COLOR_SOURCES, cfg.colorSource, "color_source", function(val)
      cfg.colorSource = val
      persistDraft()
      render()
    end),
  }

  if cfg.colorSource == "noctalia" then
    local tileOptions = {}
    for _, role in ipairs(shared.TILE_ROLES) do
      table.insert(tileOptions, tr("role." .. role))
    end
    local glyphOptions = {}
    for _, role in ipairs(shared.GLYPH_ROLES) do
      table.insert(glyphOptions, tr("role." .. role))
    end

    table.insert(sourceCardChildren, ui.separator({}))
    table.insert(sourceCardChildren, ui.row({ gap = 12, align = "center" }, {
      ui.column({ flexGrow = 1, gap = 2, align = "stretch" }, {
        ui.label({ text = tr("colors.tile_role_label"), fontSize = 13, fontWeight = "medium", color = "on_surface" }),
        ui.label({ text = tr("colors.tile_role_desc"), fontSize = 11, color = "on_surface_variant" }),
      }),
      ui.box({
        width = 22,
        height = 22,
        radius = 6,
        fill = colors.tile,
        border = "outline_variant",
        borderWidth = 1,
      }),
      ui.select({
        key = "select_tile_role",
        options = tileOptions,
        selectedIndex = shared.indexOf(shared.TILE_ROLES, cfg.tileRole) - 1,
        width = 190,
        controlSize = "sm",
        enabled = not building,
        onChange = function(index)
          local picked = shared.TILE_ROLES[(tonumber(index) or 0) + 1]
          if picked then
            cfg.tileRole = picked
            persistDraft()
            render()
          end
        end,
      }),
    }))

    table.insert(sourceCardChildren, ui.row({ gap = 12, align = "center" }, {
      ui.column({ flexGrow = 1, gap = 2, align = "stretch" }, {
        ui.label({ text = tr("colors.glyph_role_label"), fontSize = 13, fontWeight = "medium", color = "on_surface" }),
        ui.label({ text = tr("colors.glyph_role_desc"), fontSize = 11, color = "on_surface_variant" }),
      }),
      ui.box({
        width = 22,
        height = 22,
        radius = 6,
        fill = colors.glyph,
        border = "outline_variant",
        borderWidth = 1,
      }),
      ui.select({
        key = "select_glyph_role",
        options = glyphOptions,
        selectedIndex = shared.indexOf(shared.GLYPH_ROLES, cfg.glyphRole) - 1,
        width = 190,
        controlSize = "sm",
        enabled = not building,
        onChange = function(index)
          local picked = shared.GLYPH_ROLES[(tonumber(index) or 0) + 1]
          if picked then
            cfg.glyphRole = picked
            persistDraft()
            render()
          end
        end,
      }),
    }))
  else
    table.insert(sourceCardChildren, ui.separator({}))
    table.insert(sourceCardChildren, ui.row({ gap = 12, align = "center", justify = "space_between" }, {
      ui.column({ flexGrow = 1, gap = 2, align = "stretch" }, {
        ui.label({ text = tr("colors.custom_tile_label"), fontSize = 13, fontWeight = "medium", color = "on_surface" }),
        ui.label({ text = tr("colors.custom_tile_desc"), fontSize = 11, color = "on_surface_variant" }),
      }),
      swatchButton("tile", cfg.customTile, function(hex)
        cfg.customTile = hex
        persistDraft()
        render()
      end),
    }))
    table.insert(sourceCardChildren, ui.row({ gap = 12, align = "center", justify = "space_between" }, {
      ui.column({ flexGrow = 1, gap = 2, align = "stretch" }, {
        ui.label({ text = tr("colors.custom_glyph_label"), fontSize = 13, fontWeight = "medium", color = "on_surface" }),
        ui.label({ text = tr("colors.custom_glyph_desc"), fontSize = 11, color = "on_surface_variant" }),
      }),
      swatchButton("glyph", cfg.customGlyph, function(hex)
        cfg.customGlyph = hex
        persistDraft()
        render()
      end),
    }))
  end

  local backChildren = {
    toggleRow("custom_back", "colors.back_label", "colors.back_desc", cfg.useCustomBack, function(v)
      cfg.useCustomBack = v
      persistDraft()
      render()
    end),
  }
  if cfg.useCustomBack then
    table.insert(backChildren, ui.row({ gap = 12, align = "center", justify = "space_between" }, {
      ui.label({ text = tr("colors.back_color_label"), fontSize = 12, color = "on_surface_variant" }),
      swatchButton("back", cfg.customBack, function(hex)
        cfg.customBack = hex
        persistDraft()
        render()
      end),
    }))
  end

  local tileModeChildren = {
    sectionHeading("colors.tile_mode_label", "tile_color_desc." .. cfg.tileColor),
    optionButtons("tile_color", shared.TILE_COLORS, cfg.tileColor, "tile_color", function(val)
      cfg.tileColor = val
      persistDraft()
      render()
    end),
  }

  if cfg.tileColor ~= "theme" then
    if cfg.appStyle ~= "color" and cfg.appStyle ~= "tinted" then
      table.insert(tileModeChildren, ui.label({
        text = tr("colors.tile_mode_inactive_note", { style = tr("app_style." .. cfg.appStyle) }),
        fontSize = 11,
        color = "error",
        maxLines = 2,
      }))
    end

    table.insert(tileModeChildren, ui.separator({}))
    table.insert(tileModeChildren, ui.row({ gap = 12, align = "center", justify = "space_between" }, {
      ui.column({ flexGrow = 1, gap = 2, align = "stretch" }, {
        ui.label({ text = tr("colors.logo_source_label"), fontSize = 13, fontWeight = "medium", color = "on_surface" }),
        ui.label({ text = tr("logo_source_desc." .. cfg.logoSource), fontSize = 11, color = "on_surface_variant", maxLines = 2 }),
      }),
      optionButtons("logo_source", shared.LOGO_SOURCES, cfg.logoSource, "logo_source", function(val)
        cfg.logoSource = val
        persistDraft()
        render()
      end),
    }))

    if cfg.tileColor == "app" then
      table.insert(tileModeChildren, ui.separator({}))
      table.insert(tileModeChildren, ui.row({ gap = 12, align = "center", justify = "space_between" }, {
        ui.column({ flexGrow = 1, gap = 2, align = "stretch" }, {
          ui.label({ text = tr("colors.tile_style_label"), fontSize = 13, fontWeight = "medium", color = "on_surface" }),
          ui.label({ text = tr("tile_style_desc." .. cfg.tileStyle), fontSize = 11, color = "on_surface_variant", maxLines = 2 }),
        }),
        optionButtons("tile_style", shared.TILE_STYLES, cfg.tileStyle, "tile_style", function(val)
          cfg.tileStyle = val
          persistDraft()
          render()
        end),
      }))
    end

    if cfg.tileColor == "app" or cfg.tileColor == "ring" then
      table.insert(tileModeChildren, ui.separator({}))
      table.insert(tileModeChildren, toggleRow("use_tile_tone", "colors.tile_tone_label", "colors.tile_tone_desc", cfg.useTileTone, function(v)
        cfg.useTileTone = v
        persistDraft()
        render()
      end))
      if cfg.useTileTone then
        table.insert(tileModeChildren, ui.row({ gap = 10, align = "center" }, {
          ui.slider({
            key = "slider_tile_tone",
            flexGrow = 1,
            min = 0,
            max = 100,
            step = 2,
            value = cfg.tileTone,
            enabled = not building,
            onChange = function(val)
              cfg.tileTone = shared.clampInt(val, 0, 100, 30)
              render()
            end,
            onDragEnd = function()
              persistDraft()
              render()
            end,
          }),
          ui.label({
            text = "T " .. tostring(cfg.tileTone),
            fontSize = 12,
            fontWeight = "semibold",
            color = "primary",
            width = 42,
            textAlign = "end",
          }),
        }))
      end
    end
  end

  return ui.column({ key = "tab_colors", gap = 10, align = "stretch" }, {
    card(tileModeChildren),
    card(sourceCardChildren),
    card(backChildren),
    card({
      sectionHeading("colors.tiles_file_label", "colors.tiles_file_desc"),
      ui.input({
        key = "input_tiles_file_" .. tostring(inputRev),
        value = cfg.tilesFile,
        placeholder = tr("colors.tiles_file_placeholder"),
        controlSize = "sm",
        enabled = not building,
        onChange = function(val)
          cfg.tilesFile = shared.trim(val)
          persistDraft()
          render()
        end,
      }),
    }),
  })
end

local function buildAdvancedTab()
  local ownToneChildren = {
    sectionHeading("adv.dux_apps_label", "adv.dux_apps_desc"),
    ui.row({ gap = 12, align = "center", justify = "space_between" }, {
      ui.label({ text = tr("opt.own_tile_label"), fontSize = 13, fontWeight = "medium", color = "on_surface" }),
      optionButtons("own_tile", shared.OWN_TILES, cfg.ownTile, "own_tile", function(val)
        cfg.ownTile = val
        persistDraft()
        render()
      end),
    }),
    ui.separator({}),
    toggleRow("use_own_tone", "opt.own_tone_label", "opt.own_tone_desc", cfg.useOwnTone, function(v)
      cfg.useOwnTone = v
      persistDraft()
      render()
    end),
  }
  if cfg.useOwnTone then
    table.insert(ownToneChildren, ui.row({ gap = 10, align = "center" }, {
      ui.slider({
        key = "slider_own_tone",
        flexGrow = 1,
        min = 0,
        max = 100,
        step = 2,
        value = cfg.ownTone,
        enabled = not building,
        onChange = function(val)
          cfg.ownTone = shared.clampInt(val, 0, 100, 80)
          render()
        end,
        onDragEnd = function()
          persistDraft()
          render()
        end,
      }),
      ui.label({
        text = "L " .. tostring(cfg.ownTone),
        fontSize = 12,
        fontWeight = "semibold",
        color = "primary",
        width = 42,
        textAlign = "end",
      }),
    }))
  end

  return ui.column({ key = "tab_advanced", gap = 10, align = "stretch" }, {
    card({
      sectionHeading("adv.rendering_label", "adv.rendering_desc"),
      toggleRow("auto_cutout", "opt.auto_cutout_label", "opt.auto_cutout_desc", cfg.autoCutout, function(v)
        cfg.autoCutout = v
        persistDraft()
        render()
      end),
      ui.separator({}),
      toggleRow("initials", "opt.initials_label", "opt.initials_desc", cfg.initials, function(v)
        cfg.initials = v
        persistDraft()
        render()
      end),
      ui.separator({}),
      toggleRow("optical_size", "opt.optical_size_label", "opt.optical_size_desc", cfg.opticalSize, function(v)
        cfg.opticalSize = v
        persistDraft()
        render()
      end),
      ui.separator({}),
      toggleRow("plate_bleed", "opt.plate_bleed_label", "opt.plate_bleed_desc", cfg.plateBleed, function(v)
        cfg.plateBleed = v
        persistDraft()
        render()
      end),
      ui.separator({}),
      toggleRow("small_sizes", "opt.small_sizes_label", "opt.small_sizes_desc", cfg.smallSizes, function(v)
        cfg.smallSizes = v
        persistDraft()
        render()
      end),
      ui.separator({}),
      toggleRow("symbolic", "opt.symbolic_label", "opt.symbolic_desc", cfg.symbolic, function(v)
        cfg.symbolic = v
        persistDraft()
        render()
      end),
      ui.separator({}),
      toggleRow("folder_colors", "opt.folder_colors_label", "opt.folder_colors_desc", cfg.folderColors, function(v)
        cfg.folderColors = v
        persistDraft()
        render()
      end),
    }),

    card(ownToneChildren),

    card({
      sectionHeading("adv.fallback_label", "adv.fallback_desc"),
      ui.column({ gap = 6, align = "stretch" }, {
        ui.row({ gap = 8, align = "center", justify = "space_between" }, {
          ui.label({
            text = tr("opt.min_raster_label"),
            fontSize = 13,
            fontWeight = "medium",
            color = "on_surface",
          }),
          ui.label({
            text = cfg.minRaster == 0 and tr("opt.off") or (tostring(cfg.minRaster) .. " px"),
            fontSize = 12,
            fontWeight = "semibold",
            color = "primary",
          }),
        }),
        ui.label({
          text = tr("opt.min_raster_desc"),
          fontSize = 11,
          color = "on_surface_variant",
          maxLines = 2,
        }),
        ui.slider({
          key = "slider_min_raster",
          min = 0,
          max = 256,
          step = 16,
          value = cfg.minRaster,
          enabled = not building,
          onChange = function(val)
            cfg.minRaster = shared.clampInt(val, 0, 256, 0)
            render()
          end,
          onDragEnd = function()
            persistDraft()
            render()
          end,
        }),
      }),
      ui.separator({}),
      ui.column({ gap = 4, align = "stretch" }, {
        ui.label({ text = tr("opt.inherits_label"), fontSize = 13, fontWeight = "medium", color = "on_surface" }),
        ui.label({ text = tr("opt.inherits_desc"), fontSize = 11, color = "on_surface_variant", maxLines = 2 }),
        ui.input({
          key = "input_inherits_" .. tostring(inputRev),
          value = cfg.inherits,
          placeholder = tr("opt.inherits_placeholder"),
          controlSize = "sm",
          enabled = not building,
          onChange = function(val)
            cfg.inherits = shared.trim(val)
            persistDraft()
            render()
          end,
        }),
      }),
    }),

    card({
      sectionHeading("adv.output_label", "adv.output_desc"),
      ui.column({ gap = 4, align = "stretch" }, {
        ui.label({ text = tr("opt.theme_name_label"), fontSize = 13, fontWeight = "medium", color = "on_surface" }),
        ui.input({
          key = "input_theme_name_" .. tostring(inputRev),
          value = cfg.themeName,
          placeholder = "Dux Icons",
          controlSize = "sm",
          enabled = not building,
          onChange = function(val)
            cfg.themeName = shared.trim(val)
            persistDraft()
            render()
          end,
        }),
      }),
      ui.column({ gap = 4, align = "stretch" }, {
        ui.label({ text = tr("opt.out_dir_label"), fontSize = 13, fontWeight = "medium", color = "on_surface" }),
        ui.input({
          key = "input_out_dir_" .. tostring(inputRev),
          value = cfg.outDir,
          placeholder = shared.defaultOutDir(),
          controlSize = "sm",
          enabled = not building,
          onChange = function(val)
            cfg.outDir = shared.trim(val)
            persistDraft()
            refreshPreviews()
            refreshThemeState()
            render()
          end,
        }),
      }),
    }),
  })
end

-- ── Root render ──────────────────────────────────────────────────────────────

function render()
  local dirty = isDirty()
  local cmdText = shared.formatCommand(shared.buildArgv(cfg))

  local header = ui.row({ gap = 10, align = "center" }, {
    ui.glyph({ name = "palette", size = 20, color = "primary" }),
    ui.column({ flexGrow = 1, gap = 1, align = "stretch" }, {
      ui.label({
        text = tr("title"),
        fontSize = 16,
        fontWeight = "semibold",
        color = "on_surface",
      }),
      ui.label({
        text = tr("subtitle"),
        fontSize = 11,
        color = "on_surface_variant",
      }),
    }),
    ui.row({ gap = 6, align = "center" }, {
      ui.label({
        text = tr("auto_sync.short"),
        fontSize = 12,
        color = "on_surface_variant",
      }),
      ui.toggle({
        key = "toggle_auto_sync",
        checked = cfg.autoSync,
        enabled = not building,
        onChange = function(val)
          cfg.autoSync = (val == "true")
          persistDraft()
          render()
        end,
      }),
    }),
    ui.button({
      key = "btn_plugin_settings",
      glyph = "settings",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("action.plugin_settings"),
      onClick = function()
        noctalia.openSettings()
      end,
    }),
  })

  local tabsRow = ui.row({ gap = 6, align = "center" }, {
    ui.button({
      key = "tab_btn_style",
      text = tr("tab.style"),
      glyph = "sparkles",
      variant = activeTab == "style" and "primary" or "ghost",
      controlSize = "sm",
      onClick = function()
        activeTab = "style"
        render()
      end,
    }),
    ui.button({
      key = "tab_btn_colors",
      text = tr("tab.colors"),
      glyph = "color-swatch",
      variant = activeTab == "colors" and "primary" or "ghost",
      controlSize = "sm",
      onClick = function()
        activeTab = "colors"
        render()
      end,
    }),
    ui.button({
      key = "tab_btn_advanced",
      text = tr("tab.advanced"),
      glyph = "adjustments",
      variant = activeTab == "advanced" and "primary" or "ghost",
      controlSize = "sm",
      onClick = function()
        activeTab = "advanced"
        render()
      end,
    }),
    ui.spacer({ flexGrow = 1 }),
    ui.button({
      key = "btn_toggle_cmd",
      text = showCommand and tr("action.hide_command") or tr("action.show_command"),
      glyph = "terminal-2",
      variant = showCommand and "secondary" or "ghost",
      controlSize = "sm",
      onClick = function()
        showCommand = not showCommand
        render()
      end,
    }),
  })

  local tabContent
  if activeTab == "style" then
    tabContent = buildStyleTab()
  elseif activeTab == "colors" then
    tabContent = buildColorsTab()
  else
    tabContent = buildAdvancedTab()
  end

  local footerItems = {}
  if showCommand then
    table.insert(footerItems, card({
      ui.row({ gap = 8, align = "center", justify = "space_between" }, {
        ui.label({
          text = tr("command.heading"),
          fontSize = 11,
          fontWeight = "semibold",
          color = "on_surface_variant",
        }),
        ui.button({
          key = "btn_copy_cmd",
          text = tr("action.copy"),
          glyph = "copy",
          variant = "ghost",
          controlSize = "sm",
          onClick = onCopyCommand,
        }),
      }),
      ui.label({
        text = cmdText,
        fontSize = 11,
        color = "on_surface",
        maxLines = 4,
      }),
    }, { padding = 8, gap = 4 }))
  end

  local effectiveStatus = statusText
  local effectiveTone = statusTone
  if effectiveStatus == "" and dirty then
    effectiveStatus = tr("status.pending_changes")
    effectiveTone = "primary"
  end

  if effectiveStatus ~= "" then
    table.insert(footerItems, ui.label({
      text = effectiveStatus,
      fontSize = 12,
      color = effectiveTone,
      maxLines = 2,
    }))
  end

  table.insert(footerItems, ui.row({ gap = 8, align = "center" }, {
    ui.button({
      key = "btn_reset",
      text = confirmReset and tr("action.confirm_reset") or tr("action.reset"),
      glyph = "restore",
      variant = confirmReset and "destructive" or "outline",
      controlSize = "md",
      enabled = not building,
      onClick = onResetClick,
    }),
    ui.spacer({ flexGrow = 1 }),
    ui.button({
      key = "btn_regenerate",
      text = building and tr("action.regenerating") or (dirty and tr("action.apply_regenerate") or tr("action.regenerate")),
      glyph = "refresh",
      variant = "primary",
      controlSize = "md",
      enabled = not building,
      onClick = function()
        triggerRebuild("manual")
      end,
    }),
  }))

  panel.render(ui.column({ padding = 14, gap = 10, align = "stretch", flexGrow = 1 }, {
    header,
    buildPreviewCard(),
    tabsRow,
    ui.scroll({ key = "scroll_" .. activeTab, flexGrow = 1, gap = 10, align = "stretch" }, {
      tabContent,
    }),
    ui.separator({}),
    ui.column({ gap = 8, align = "stretch" }, footerItems),
  }))
end

-- ── Lifecycle and shared state sync ──────────────────────────────────────────

noctalia.state.watch("build_status", function(st)
  if type(st) ~= "table" then
    return
  end
  if st.building then
    building = true
    setStatus(tr("status.building"), "primary")
    render()
    return
  end

  building = false
  if st.ok then
    appliedCfg = shared.cloneConfig(cfg)
    setStatus(tr("status.rebuilt", { ms = tostring(st.durationMs or 0) }), "primary")
    refreshPreviews()
    refreshThemeState()
  elseif st.error then
    setStatus(tostring(st.error), "error")
  end
  render()
end)

function onOpen(_context)
  cfg = shared.loadConfig()
  appliedCfg = shared.cloneConfig(cfg)
  confirmReset = false
  inputRev = inputRev + 1

  local st = noctalia.state.get("build_status")
  if type(st) == "table" and st.building then
    building = true
    setStatus(tr("status.building"), "primary")
  end

  refreshPreviews()
  refreshThemeState()
  render()
end

function onClose()
  confirmReset = false
end
