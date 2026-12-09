--!nonstrict
local theme = require("./theme.luau")
local util = require("../util.luau")
local uiTree = require("./tree.luau")
local nav = require("./nav.luau")

local M = {}
local tr = util.tr

local TOOLS = { "awww", "awww-daemon", "ffmpeg", "ffprobe", "python3", "find", "hyprctl", "gio" }
local CACHE_CATS = { "thumbs", "wallhaven", "gif-scaled", "crops-tmp", "convert-tmp" }

local function section(title, children)
  local list = { ui.label({ text = title, fontSize = theme.font.title, fontWeight = "bold" }) }
  for _, c in ipairs(children) do
    table.insert(list, c)
  end
  return ui.column({ gap = 6, padding = 12, radius = theme.radius(12), fill = theme.colors.panel, align = "stretch" }, list)
end

-- One key column for the whole page, sized for the longest key ("Wallhaven images and
-- thumbnails"): every card's values start at the same x (report 17, Y1). Rows with an icon
-- give the icon its slot out of that width, so their values line up too.
M.KEY_W = 250
M.ICON_W = 14
M.GAP = 8
local CACHE_KEY_W = M.KEY_W

-- The icon slot and the narrower key cell of an icon row.
local function iconKey(glyph, props)
  return ui.column({ width = M.ICON_W, align = "center" }, { glyph }),
    uiTree.cell(M.KEY_W - M.ICON_W - M.GAP, props)
end
M.iconKey = iconKey

local function kv(k, v, color)
  return ui.row({ gap = M.GAP }, {
    uiTree.cell(M.KEY_W, { text = k, fontSize = theme.font.body, color = theme.colors.muted }),
    ui.label({ text = v, flexGrow = 1, fontSize = theme.font.body, color = color or theme.colors.text, maxLines = 3 }),
  })
end

function M.render(model, view)
  local st = model.status()
  local deps = model.data.deps or {}
  local found = deps.found or {}
  local hints = deps.hints or {}

  local depRows = {}
  for _, tool in ipairs(TOOLS) do
    local ok = found[tool] == true
    local icon, key = iconKey(ui.glyph({ name = ok and "circle-check" or "circle-x", size = 14, color = ok and theme.accent() or theme.colors.error }),
      { text = tool, fontSize = theme.font.small })
    table.insert(depRows, ui.row({ gap = M.GAP, align = "center" }, {
      icon,
      key,
      ui.label({ text = ok and tr("status.found") or (hints[tool] and tr("status.install", { cmd = hints[tool] }) or tr("status.missing")),
        flexGrow = 1, fontSize = theme.font.small, color = ok and theme.colors.muted or theme.colors.error }),
    }))
  end
  -- Same columns as the tool rows above: an empty icon slot, the key, the value.
  table.insert(depRows, ui.row({ gap = M.GAP, align = "center" }, {
    ui.column({ width = M.ICON_W }, {}),
    uiTree.cell(M.KEY_W - M.ICON_W - M.GAP, { text = tr("status.compositor"), fontSize = theme.font.small }),
    ui.label({ text = tostring(deps.compositor or "?") .. (st.compositorSubscribed and "" or ("  ·  " .. tr("status.no_events"))),
      flexGrow = 1, fontSize = theme.font.small, color = theme.colors.muted }),
  }))

  local rendRows = {
    kv(tr("status.renderer_setting"), tr("settings.renderer.options." .. tostring(st.rendererSetting or "hybrid"))),
    kv(tr("status.renderer_used"), tr("settings.renderer.options." .. tostring(st.renderer or "noctalia"))),
  }
  -- One row per monitor in screen order: its name, who draws it, and make, model and
  -- connector for people who want them.
  for _, o in ipairs(model.outputs()) do
    local by = (st.drawnBy or {})[o.name] or "?"
    local desc = (o.model and o.model ~= "") and (o.model .. " · ") or ""
    table.insert(rendRows, kv(o.label or o.name, by .. "  ·  " .. desc .. o.name .. " · " .. o.width .. "x" .. o.height))
  end
  table.insert(rendRows, ui.row({ gap = 6 }, {
    ui.button({ key = "identify", text = tr("action.identify"), glyph = "device-desktop", controlSize = "sm", variant = "outline",
      tooltip = tr("action.identify_tip"), onClick = function()
        model.send("identify", {})
      end }),
    ui.button({ key = "rename-monitors", text = tr("action.rename_monitors"), glyph = "pencil", controlSize = "sm", variant = "outline",
      tooltip = tr("action.rename_monitors_tip"), onClick = function()
        nav.openSettings(nil, "monitor_names")
      end }),
  }))
  local awww = st.awww or {}
  -- "down" is the normal state while no GIF is shown (Hybrid stops awww then).
  local daemon = awww.daemon == "down" and tr("status.awww_idle") or tostring(awww.daemon or "unknown")
  local frozenNames = {}
  for _, n in ipairs(awww.frozen or {}) do
    table.insert(frozenNames, model.outputLabel(n))
  end
  local frozen = #frozenNames > 0 and ("  ·  " .. tr("status.gif_frozen", { outputs = table.concat(frozenNames, ", ") })) or ""
  table.insert(rendRows, kv(tr("status.awww_daemon"), "wallpaper-station · " .. daemon .. frozen))
  if st.gifRamMb then
    table.insert(rendRows, kv(tr("status.ram_estimate"), string.format("%d MB", st.gifRamMb), st.gifRamWarn and theme.colors.error or nil))
  end
  if awww.lastError then
    table.insert(rendRows, kv(tr("status.last_error"), tostring(awww.lastError), theme.colors.error))
  end

  local usage = model.data.cache_usage or {}
  local totals = usage.totals or {}
  -- One key column for the whole card, wide enough for the category names, so every value
  -- starts at the same x (report 11, S8).
  local function cacheKv(k, v)
    return ui.row({ gap = M.GAP, align = "center" }, {
      uiTree.cell(CACHE_KEY_W, { text = k, fontSize = theme.font.body, color = theme.colors.muted }),
      ui.label({ text = v, flexGrow = 1, fontSize = theme.font.body, maxLines = 1 }),
    })
  end
  local cacheRows = { cacheKv(tr("status.cache_total"), util.humanBytes(usage.total or 0) .. " / " .. tostring(noctalia.getConfig("cache_max_mb")) .. " MB") }
  -- Cleared pictures Noctalia may still reload: on disk until it restarts (cache.luau).
  if (totals.retired or 0) > 0 then
    table.insert(cacheRows, cacheKv(tr("cache.retired"), util.humanBytes(totals.retired)))
  end
  -- Files outside the known folders, so the rows add up to the total.
  if (totals.other or 0) > 0 then
    table.insert(cacheRows, cacheKv(tr("cache.other"), util.humanBytes(totals.other)))
  end
  for _, cat in ipairs(CACHE_CATS) do
    -- Name, size, then the outlined Clear right beside them (Confirm and Cancel while armed).
    local buttons = {
      ui.button({ key = "clear-" .. cat, text = view.confirmClear == cat and tr("action.confirm") or tr("action.clear"), glyph = "trash", controlSize = "sm",
        variant = view.confirmClear == cat and "destructive" or "outline",
        onClick = function()
          if view.confirmClear == cat then
            view.confirmClear = nil
            model.send("clear-cache", { category = cat })
          else
            view.confirmClear = cat
          end
          if view.rerender then
            view.rerender()
          end
        end }),
    }
    if view.confirmClear == cat then
      table.insert(buttons, ui.button({ key = "clear-no-" .. cat, text = tr("action.cancel"), controlSize = "sm", variant = "ghost",
        onClick = function()
          view.confirmClear = nil
          if view.rerender then
            view.rerender()
          end
        end }))
    end
    table.insert(cacheRows, ui.row({ key = "cache-" .. cat, gap = M.GAP, align = "center" }, {
      uiTree.cell(CACHE_KEY_W, { text = tr("cache." .. cat), fontSize = theme.font.body, color = theme.colors.muted }),
      uiTree.cell(90, { text = util.humanBytes(totals[cat] or 0), fontSize = theme.font.body }),
      ui.row({ gap = 6 }, buttons),
    }))
  end
  table.insert(cacheRows, ui.row({ gap = 6 }, {
    ui.button({ key = "b-status_view-1", text = tr("action.save_cached"), glyph = "download", controlSize = "sm", variant = "outline", onClick = function()
      model.send("save-cached", {})
    end }),
    ui.button({ key = "b-status_view-2", text = tr("action.open_cache"), glyph = "folder", controlSize = "sm", variant = "outline", onClick = function()
      model.send("open-cache", {})
    end }),
    ui.button({ key = "b-status_view-3", text = tr("action.rescan"), glyph = "refresh", controlSize = "sm", variant = "outline", onClick = function()
      model.send("rescan", {})
    end }),
  }))

  local wh = st.wallhaven or {}
  local whRows = {
    kv(tr("status.wallhaven_reach"), wh.blocked and tr("error." .. wh.blocked) or (wh.reachable == false and tr("error.network") or (wh.reachable and tr("status.ok") or tr("status.unknown")))),
    kv(tr("status.api_key"), wh.keyRejected and tr("status.key_rejected") or (wh.hasKey and tr("status.key_set") or tr("status.key_none"))),
  }

  local otherRows = {
    kv(tr("status.library"), util.trn("status.library_count", st.libraryCount or 0) .. (st.scanning and ("  ·  " .. tr("status.scanning")) or "")),
    kv(tr("status.conflict"), st.conflict and tr("notify.conflict_howto") or tr("status.no_conflict"), st.conflict and theme.colors.error or nil),
  }
  -- The way back to anything hidden with Never show.
  if (st.hiddenCount or 0) > 0 then
    table.insert(otherRows, ui.row({ gap = M.GAP, align = "center" }, {
      uiTree.cell(M.KEY_W, { text = tr("status.hidden_key"), fontSize = theme.font.body, color = theme.colors.muted }),
      ui.label({ text = tostring(st.hiddenCount), fontSize = theme.font.body, flexGrow = 1 }),
      ui.button({ key = "show-hidden", text = tr("tab.hidden"), glyph = "eye-off", controlSize = "sm", variant = "outline", onClick = function()
        if view.showHidden then
          view.showHidden()
        end
      end }),
    }))
  end
  if st.error then
    table.insert(otherRows, kv(tr("status.last_error"), tostring(st.error), theme.colors.error))
  end
  if st.scanError then
    table.insert(otherRows, kv(tr("status.scan_error"), tostring(st.scanError), theme.colors.error))
  end

  local selfRows = {
    ui.row({ gap = 6 }, {
      ui.button({ key = "b-status_view-4", text = tr("action.selftest"), glyph = "stethoscope", controlSize = "sm", variant = "primary", onClick = function()
        model.send("selftest", {})
      end }),
      ui.button(uiTree.blocked({ key = "b-status_view-5", text = tr("action.convert"), glyph = "movie", controlSize = "sm", variant = "outline",
        onClick = function()
          if view.openConverter then
            view.openConverter()
          end
        end }, (not model.feature("converter").ok) and tr(model.feature("converter").reason or "") or nil)),
    }),
  }
  local report = st.selftest
  if type(report) == "table" and type(report.checks) == "table" then
    local age = report.at and math.floor((util.nowMs() - report.at) / 60000) or nil
    -- No-break spaces keep each count with its word: the bold label lost the space in
    -- "1 warning" on screen (report 11, S7).
    local summary = string.gsub(report.summary or "", "(%d) ", "%1\u{00A0}")
    local ageText = nil
    if age then
      ageText = age < 1 and tr("status.selftest_just_now") or tr("status.selftest_age", { minutes = age })
    end
    table.insert(selfRows, ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = summary, fontSize = theme.font.small, fontWeight = "bold" }),
      ageText and ui.label({ text = ageText, fontSize = theme.font.small, color = theme.colors.muted }) or nil,
    }))
    for _, c in ipairs(report.checks) do
      local icon, key = iconKey(ui.glyph({ name = c.ok and "circle-check" or (c.warn and "alert-triangle" or "circle-x"), size = 13,
        color = c.ok and theme.accent() or theme.colors.error }), { text = c.name, fontSize = theme.font.small })
      table.insert(selfRows, ui.row({ gap = M.GAP }, {
        icon,
        key,
        ui.label({ text = c.detail or "", flexGrow = 1, fontSize = theme.font.small, color = theme.colors.muted, maxLines = 2 }),
      }))
    end
  end

  -- Clipped so scrolled content never shows between the header and the first card.
  return ui.column({ key = "status-screen", flexGrow = 1, clip = true }, {
    ui.scroll({ key = "status-scroll", flexGrow = 1, gap = 12 }, {
      section(tr("status.self_test"), selfRows),
      section(tr("status.dependencies"), depRows),
      section(tr("status.renderer"), rendRows),
      section(tr("status.cache"), cacheRows),
      section("Wallhaven", whRows),
      section(tr("status.general"), otherRows),
    }),
  })
end

return M
