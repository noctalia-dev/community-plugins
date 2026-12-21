--!nonstrict
-- Shared declarative ui.* renderer for Widget Maker (overlay, desktop widget, and panel preview).

local Tokens = require("./tokens.luau")

local M = {}

local function num(v, fallback)
  local n = tonumber(v)
  if n == nil then
    return fallback
  end
  return n
end

local function str(v, fallback)
  if type(v) == "string" then
    return v
  end
  return fallback or ""
end

local GENERIC_FONTS = {
  ["sans-serif"] = true,
  ["serif"] = true,
  ["monospace"] = true,
  ["system-ui"] = true,
}

local function resolveFontFamily(raw, customFontFamily, installedFonts)
  if type(raw) == "string" and raw ~= "" then
    if raw == "custom" then
      if type(customFontFamily) == "string" and customFontFamily ~= "" then
        return customFontFamily
      end
      return nil
    end
    if type(installedFonts) == "table" and not GENERIC_FONTS[raw] and not installedFonts[raw] then
      return nil
    end
    return raw
  end
  return nil
end

local function renderLeaf(el, ctx, opts, keyPrefix)
  if type(el) ~= "table" or el.hidden == true then
    return nil
  end

  local scale = num(opts.scale, 1)
  local customFontFamily = opts.customFontFamily
  local installedFonts = opts.installedFonts
  local kind = el.type or "text"
  local nodeKey = keyPrefix .. "-" .. str(el.id, kind)
  local opacity = el.opacity ~= nil and math.max(0, math.min(1, num(el.opacity, 1))) or nil
  local tx = el.offsetX ~= nil and math.floor(num(el.offsetX, 0) * scale) or nil
  local ty = el.offsetY ~= nil and math.floor(num(el.offsetY, 0) * scale) or nil

  if kind == "text" then
    local text = Tokens.resolve(str(el.text, ""), ctx)
    if text == "" and opts.showEmptyText ~= true then
      return nil
    end
    local minFont = opts.preview == true and 4 or 6
    local fontSize = math.max(minFont, math.floor(num(el.fontSize, 14) * scale + 0.5))
    local props = {
      key = nodeKey,
      text = text,
      fontSize = fontSize,
      fontWeight = str(el.fontWeight, "normal"),
      color = str(el.color, "on_surface"),
      textAlign = str(el.textAlign, opts.defaultAlign or "start"),
    }
    local family = resolveFontFamily(el.fontFamily, customFontFamily, installedFonts)
    if family then
      props.fontFamily = family
    end
    if el.shadow == true then
      props.shadow = true
    end
    if opacity ~= nil then props.opacity = opacity end
    if tx ~= nil and tx ~= 0 then props.translateX = tx end
    if ty ~= nil and ty ~= 0 then props.translateY = ty end
    if el.maxLines ~= nil then props.maxLines = math.max(1, math.floor(num(el.maxLines, 1))) end
    if el.maxWidth ~= nil and num(el.maxWidth, 0) > 0 then
      props.maxWidth = math.floor(num(el.maxWidth, 0) * scale)
    elseif opts.preview == true and opts.width then
      props.maxWidth = math.max(48, math.floor(opts.width * 0.44))
      if props.maxLines == nil then
        props.maxLines = 1
      end
    end
    return ui.label(props)
  end

  if kind == "icon" then
    local name = str(el.icon, "sparkles")
    if name == "" then name = "sparkles" end
    local props = {
      key = nodeKey,
      name = name,
      size = math.max(8, math.floor(num(el.size, 20) * scale + 0.5)),
      color = str(el.color, "on_surface"),
    }
    if opacity ~= nil then props.opacity = opacity end
    if tx ~= nil and tx ~= 0 then props.translateX = tx end
    if ty ~= nil and ty ~= 0 then props.translateY = ty end
    return ui.glyph(props)
  end

  if kind == "image" then
    local path = Tokens.resolve(str(el.imagePath or el.path, ""), ctx)
    if path == "" then
      local placeholderProps = {
        key = nodeKey,
        width = math.max(16, math.floor(num(el.width, 64) * scale)),
        height = math.max(16, math.floor(num(el.height, 64) * scale)),
        radius = math.floor(num(el.radius, 6) * scale),
        fill = "surface_container",
        border = "on_surface/0.2",
        borderWidth = 1,
        align = "center",
        justify = "center",
      }
      if tx ~= nil and tx ~= 0 then placeholderProps.translateX = tx end
      if ty ~= nil and ty ~= 0 then placeholderProps.translateY = ty end
      return ui.column(placeholderProps, {
        ui.glyph({ name = "photo", size = math.max(12, math.floor(18 * scale)), color = "on_surface_variant" }),
      })
    end
    local props = {
      key = nodeKey,
      path = path,
      width = math.max(8, math.floor(num(el.width, 96) * scale)),
      height = math.max(8, math.floor(num(el.height, 96) * scale)),
      fit = str(el.fit, "contain"),
      radius = math.max(0, math.floor(num(el.radius, 0) * scale)),
    }
    if opacity ~= nil then props.opacity = opacity end
    if tx ~= nil and tx ~= 0 then props.translateX = tx end
    if ty ~= nil and ty ~= 0 then props.translateY = ty end
    return ui.image(props)
  end

  if kind == "rule" then
    local props = {
      key = nodeKey,
      width = math.max(1, math.floor(num(el.width, 48) * scale + 0.5)),
      height = math.max(1, math.floor(num(el.height, 2) * scale + 0.5)),
      fill = str(el.fill or el.color, "on_surface"),
      radius = math.max(0, math.floor(num(el.radius, 0) * scale)),
    }
    if opacity ~= nil then props.opacity = opacity end
    if tx ~= nil and tx ~= 0 then props.translateX = tx end
    if ty ~= nil and ty ~= 0 then props.translateY = ty end
    return ui.box(props)
  end

  if kind == "badge" then
    local kids = {}
    if type(el.icon) == "string" and el.icon ~= "" then
      table.insert(kids, ui.glyph({
        name = el.icon,
        size = math.max(10, math.floor(num(el.fontSize, 12) * scale)),
        color = str(el.color, "on_surface"),
      }))
    end
    local txt = Tokens.resolve(str(el.text, ""), ctx)
    if txt ~= "" then
      local lprops = {
        text = txt,
        fontSize = math.max(8, math.floor(num(el.fontSize, 11) * scale)),
        fontWeight = str(el.fontWeight, "bold"),
        color = str(el.color, "on_surface"),
      }
      local family = resolveFontFamily(el.fontFamily, customFontFamily, installedFonts)
      if family then lprops.fontFamily = family end
      table.insert(kids, ui.label(lprops))
    end
    local pad = math.max(2, math.floor(num(el.padding, 6) * scale))
    local bprops = {
      key = nodeKey,
      fill = str(el.fill, "surface_container/0.85"),
      radius = math.max(0, math.floor(num(el.radius, 6) * scale)),
      padding = pad,
      border = str(el.borderColor or el.border, "on_surface/0.2"),
      borderWidth = math.max(0, math.floor(num(el.borderWidth, 1))),
      gap = math.max(2, math.floor(6 * scale)),
      align = "center",
    }
    if opacity ~= nil then bprops.opacity = opacity end
    if tx ~= nil and tx ~= 0 then bprops.translateX = tx end
    if ty ~= nil and ty ~= 0 then bprops.translateY = ty end
    return ui.row(bprops, kids)
  end

  if kind == "progress" then
    local barW = math.max(40, math.floor(num(el.width, 200) * scale))
    local barH = math.max(2, math.floor(num(el.height, 4) * scale))
    local ratio = Tokens.ratio(str(el.barToken, "cpu_pct"), ctx)
    local labelText = Tokens.resolve(str(el.label, "STAT"), ctx)
    local valText = Tokens.resolve(str(el.valueText, "{{" .. str(el.barToken, "cpu_pct") .. "}}%"), ctx)
    local color = str(el.color, "on_surface")
    local fontSize = math.max(7, math.floor(num(el.fontSize, 10) * scale))
    local family = resolveFontFamily(el.fontFamily, customFontFamily, installedFonts)

    local lblProps = {
      text = labelText,
      fontSize = fontSize,
      fontWeight = "medium",
      color = "on_surface_variant",
      shadow = el.shadow == true,
    }
    local valProps = {
      text = valText,
      fontSize = fontSize,
      fontWeight = "bold",
      color = color,
      shadow = el.shadow == true,
    }
    if family then
      lblProps.fontFamily = family
      valProps.fontFamily = family
    end

    local pprops = {
      key = nodeKey,
      width = barW,
      gap = math.max(2, math.floor(4 * scale)),
    }
    if opacity ~= nil then pprops.opacity = opacity end
    if tx ~= nil and tx ~= 0 then pprops.translateX = tx end
    if ty ~= nil and ty ~= 0 then pprops.translateY = ty end
    return ui.column(pprops, {
      ui.row({ width = barW, align = "center" }, {
        ui.label(lblProps),
        ui.spacer({ flexGrow = 1 }),
        ui.label(valProps),
      }),
      ui.progress({
        width = barW,
        height = barH,
        progress = ratio,
        fill = str(el.fill, "primary"),
        track = str(el.track, "on_surface/0.2"),
        radius = math.max(0, math.floor(num(el.radius, 0) * scale)),
      }),
    })
  end

  if kind == "spacer" then
    return ui.box({
      key = nodeKey,
      width = math.max(0, math.floor(num(el.width, 0) * scale)),
      height = math.max(4, math.floor(num(el.height, 12) * scale)),
      fill = "#00000000",
    })
  end

  if kind == "row" and type(el.items) == "table" then
    local rowKids = {}
    for idx, child in ipairs(el.items) do
      local node = renderLeaf(child, ctx, opts, nodeKey .. "-" .. idx)
      if node ~= nil then
        table.insert(rowKids, node)
      end
    end
    if #rowKids == 0 then
      return nil
    end
    local rprops = {
      key = nodeKey,
      gap = math.max(0, math.floor(num(el.gap, 8) * scale)),
      align = str(el.align, "center"),
    }
    if opacity ~= nil then rprops.opacity = opacity end
    if tx ~= nil and tx ~= 0 then rprops.translateX = tx end
    if ty ~= nil and ty ~= 0 then rprops.translateY = ty end
    return ui.row(rprops, rowKids)
  end

  return nil
end

local function buildCornerL(len, weight, color, rightSide, bottomSide, key)
  local hBar = ui.box({
    key = key .. "-h",
    width = len,
    height = weight,
    fill = color,
  })
  local vBar = ui.box({
    key = key .. "-v",
    width = weight,
    height = math.max(1, len - weight),
    fill = color,
  })
  local align = rightSide and "end" or "start"
  if bottomSide then
    return ui.column({ key = key, align = align, gap = 0 }, { vBar, hBar })
  end
  return ui.column({ key = key, align = align, gap = 0 }, { hBar, vBar })
end

local function zoneBucket(elements)
  local buckets = {
    ["top-left"] = {},
    ["top-center"] = {},
    ["top-right"] = {},
    ["center-left"] = {},
    ["center"] = {},
    ["center-right"] = {},
    ["bottom-left"] = {},
    ["bottom-center"] = {},
    ["bottom-right"] = {},
  }
  if type(elements) ~= "table" then
    return buckets
  end
  for idx, el in ipairs(elements) do
    local z = (type(el) == "table" and buckets[el.zone] ~= nil) and el.zone or "top-left"
    table.insert(buckets[z], { el = el, index = idx })
  end
  return buckets
end

local function buildZoneColumn(zoneId, list, align, ctx, opts, keyPrefix)
  local children = {}
  local scale = num(opts.scale, 1)
  local childOpts = {}
  for k, v in pairs(opts) do childOpts[k] = v end
  childOpts.defaultAlign = align

  local isEditor = opts.editor == true
  local selectedIdx = tonumber(opts.selectedIndex)

  for i, entry in ipairs(list) do
    local el = entry.el
    local origIdx = entry.index
    local node = renderLeaf(el, ctx, childOpts, keyPrefix .. "-" .. i)
    if node ~= nil then
      if isEditor then
        local isSel = (selectedIdx ~= nil and origIdx == selectedIdx)
        node = ui.row({
          key = keyPrefix .. "-sel-" .. origIdx,
          padding = 2,
          radius = 4,
          border = isSel and "primary" or "#00000000",
          borderWidth = isSel and 1 or 0,
          fill = isSel and "primary/0.14" or "#00000000",
          align = "center",
          onClick = function()
            if type(opts.onSelectElement) == "function" then
              opts.onSelectElement(origIdx)
            end
          end,
        }, { node })
      end
      table.insert(children, node)
    end
  end

  if #children == 0 then
    if isEditor and opts.showGrid ~= false then
      return ui.row({
        key = keyPrefix .. "-drop",
        paddingH = 6,
        paddingV = 3,
        radius = 4,
        border = "on_surface/0.16",
        borderWidth = 1,
        fill = "surface/0.18",
        align = "center",
        onClick = function()
          if type(opts.onMoveToZone) == "function" then
            opts.onMoveToZone(zoneId)
          end
        end,
      }, {
        ui.label({ text = "+", fontSize = 9, color = "on_surface_variant" }),
      })
    end
    return ui.box({ key = keyPrefix .. "-empty", width = 1, height = 1, fill = "#00000000" })
  end

  local colProps = {
    key = keyPrefix,
    align = align,
    gap = math.max(2, math.floor(num(opts.elementGap, 6) * scale)),
  }
  if isEditor and opts.showGrid ~= false then
    colProps.padding = 2
    colProps.radius = 4
    colProps.border = "on_surface/0.10"
    colProps.borderWidth = 1
  end
  return ui.column(colProps, children)
end

-- Render a preset as a full-screen 3x3 overlay (with optional 4-corner Swiss marks).
function M.renderOverlay(preset, ctx, opts)
  preset = type(preset) == "table" and preset or {}
  opts = type(opts) == "table" and opts or {}

  local scale = num(opts.scale, 1)
  local margin = math.max(0, math.floor(num(preset.margin, 56) * scale))
  local buckets = zoneBucket(preset.elements)

  local rowGap = opts.preview == true and 4 or 12
  local grid = ui.column({
    key = "wm-grid",
    flexGrow = 1,
    padding = margin,
    gap = 0,
  }, {
    -- Top row
    ui.row({ key = "wm-row-top", align = "start", gap = rowGap }, {
      buildZoneColumn("top-left", buckets["top-left"], "start", ctx, opts, "tl"),
      ui.spacer({ flexGrow = 1 }),
      buildZoneColumn("top-center", buckets["top-center"], "center", ctx, opts, "tc"),
      ui.spacer({ flexGrow = 1 }),
      buildZoneColumn("top-right", buckets["top-right"], "end", ctx, opts, "tr"),
    }),
    ui.spacer({ flexGrow = 1 }),
    -- Middle row
    ui.row({ key = "wm-row-mid", align = "center", gap = rowGap }, {
      buildZoneColumn("center-left", buckets["center-left"], "start", ctx, opts, "cl"),
      ui.spacer({ flexGrow = 1 }),
      buildZoneColumn("center", buckets["center"], "center", ctx, opts, "cc"),
      ui.spacer({ flexGrow = 1 }),
      buildZoneColumn("center-right", buckets["center-right"], "end", ctx, opts, "cr"),
    }),
    ui.spacer({ flexGrow = 1 }),
    -- Bottom row
    ui.row({ key = "wm-row-bot", align = "end", gap = rowGap }, {
      buildZoneColumn("bottom-left", buckets["bottom-left"], "start", ctx, opts, "bl"),
      ui.spacer({ flexGrow = 1 }),
      buildZoneColumn("bottom-center", buckets["bottom-center"], "center", ctx, opts, "bc"),
      ui.spacer({ flexGrow = 1 }),
      buildZoneColumn("bottom-right", buckets["bottom-right"], "end", ctx, opts, "br"),
    }),
  })

  local corners = type(preset.corners) == "table" and preset.corners or {}
  local outerChildren = {}

  if corners.enabled == true then
    local len = math.max(8, math.floor(num(corners.len, 28) * scale + 0.5))
    local weight = math.max(1, math.floor(num(corners.weight, 1) * scale + 0.5))
    local inset = math.max(0, math.floor(num(corners.inset, 16) * scale))
    local cColor = str(corners.color, "on_surface/0.45")

    outerChildren = {
      ui.row({ key = "wm-corners-top", align = "start", padding = 0 }, {
        buildCornerL(len, weight, cColor, false, false, "ctl"),
        ui.spacer({ flexGrow = 1 }),
        buildCornerL(len, weight, cColor, true, false, "ctr"),
      }),
      grid,
      ui.row({ key = "wm-corners-bot", align = "end", padding = 0 }, {
        buildCornerL(len, weight, cColor, false, true, "cbl"),
        ui.spacer({ flexGrow = 1 }),
        buildCornerL(len, weight, cColor, true, true, "cbr"),
      }),
    }

    local rootProps = {
      key = "wm-overlay-root",
      flexGrow = 1,
      padding = inset,
      fill = str(preset.bgTint, "#00000000"),
      gap = 0,
    }
    if opts.width then rootProps.width = opts.width end
    if opts.height then rootProps.height = opts.height end
    if opts.preview == true then rootProps.clip = true end
    if num(preset.borderWidth, 0) > 0 then
      rootProps.border = str(preset.borderColor, "on_surface/0.25")
      rootProps.borderWidth = math.floor(num(preset.borderWidth, 1))
    end
    return ui.column(rootProps, outerChildren)
  end

  local rootProps = {
    key = "wm-overlay-root",
    flexGrow = 1,
    fill = str(preset.bgTint, "#00000000"),
    gap = 0,
  }
  if opts.width then rootProps.width = opts.width end
  if opts.height then rootProps.height = opts.height end
  if opts.preview == true then rootProps.clip = true end
  if num(preset.borderWidth, 0) > 0 then
    rootProps.border = str(preset.borderColor, "on_surface/0.25")
    rootProps.borderWidth = math.floor(num(preset.borderWidth, 1))
  end
  return ui.column(rootProps, { grid })
end

-- Render a preset tightly stacked for Noctalia's [[desktop_widget]] tile.
function M.renderCompact(preset, ctx, opts)
  preset = type(preset) == "table" and preset or {}
  opts = type(opts) == "table" and opts or {}

  local children = {}
  local scale = num(opts.scale, 1)
  if type(preset.elements) == "table" then
    for i, el in ipairs(preset.elements) do
      local node = renderLeaf(el, ctx, opts, "dw-" .. i)
      if node ~= nil then
        table.insert(children, node)
      end
    end
  end

  if opts.showBackground == true then
    return ui.column({
      key = "wm-dw-box",
      fill = str(opts.backgroundColor, "surface_container/0.86"),
      radius = math.max(0, math.floor(num(opts.cornerRadius, 12))),
      padding = math.max(0, math.floor(num(opts.padding, 16))),
      border = "on_surface/0.18",
      borderWidth = 1,
      align = "start",
      gap = math.max(3, math.floor(6 * scale)),
    }, children)
  end

  return ui.column({
    key = "wm-dw-box",
    fill = "#00000000",
    padding = math.max(0, math.floor(num(opts.padding, 8))),
    align = "start",
    gap = math.max(3, math.floor(6 * scale)),
  }, children)
end

return M
