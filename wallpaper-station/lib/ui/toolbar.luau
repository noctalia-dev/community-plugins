--!nonstrict
local theme = require("./theme.luau")
local util = require("../util.luau")
local libraryLib = require("../library.luau")
local wallhavenLib = require("../wallhaven.luau")
local uiTree = require("./tree.luau")

local M = {}

local tr = util.tr

-- opts.enabled = false with opts.tooltip: dimmed, and a click says why (see tree.blocked).
function M.chip(label, active, onClick, opts)
  opts = opts or {}
  local props = {
    key = opts.key, text = label, glyph = opts.glyph, controlSize = "sm",
    variant = active and "primary" or "outline", selected = active, enabled = opts.enabled ~= false,
    tooltip = opts.tooltip, onClick = onClick,
  }
  if opts.enabled == false and opts.tooltip then
    uiTree.blocked(props, opts.tooltip, label)
    -- An "on" chip that must stay on (the last purity or category) keeps its full on style:
    -- dimmed, SFW read as off (round 20, G1). The click still says why.
    if active then
      props.opacity = nil
    end
  end
  return ui.button(props)
end

-- screen: "browse" | "rotation" | "status"; onScreen(name) switches screens.
-- middle: nodes placed between the tab chips and Rotation/Status (the search field on the
-- browse screen), so tabs and search share one header row like Noctalia's own panels.
M.HEADER_H = 38

-- onScreen(screen, tab): tab is the browse tab for screen "browse". opts.unsaved: staged
-- settings count, marked on the Settings chip.
function M.tabs(model, screen, onScreen, middle, opts)
  opts = opts or {}
  local row = {}
  local tabs = { "local", "wallhaven", "favorites", "picks", "history" }
  -- Hidden only shows up once something is hidden (or while it is open).
  if (model.status().hiddenCount or 0) > 0 or model.query.tab == "hidden" then
    table.insert(tabs, "hidden")
  end
  for _, tab in ipairs(tabs) do
    -- Hidden is a glyph only: the header also holds the search field, which needs the room.
    local tip = (tab == "picks" and tr("tab.picks_tip")) or (tab == "hidden" and tr("tab.hidden")) or nil
    table.insert(row, M.chip(tab ~= "hidden" and tr("tab." .. tab) or nil, screen == "browse" and model.query.tab == tab, function()
      onScreen("browse", tab)
    end, { key = "tab-" .. tab, glyph = tab == "hidden" and "eye-off" or nil, tooltip = tip }))
  end
  if middle and #middle > 0 then
    for _, node in ipairs(middle) do
      table.insert(row, node)
    end
  else
    table.insert(row, ui.spacer({ flexGrow = 1 }))
  end
  table.insert(row, M.chip(tr("tab.rotation"), screen == "rotation", function()
    onScreen("rotation")
  end, { key = "tab-rotation", glyph = "refresh" }))
  -- Status is a glyph only (the footer's Details also opens it), for the same reason.
  table.insert(row, M.chip(nil, screen == "status", function()
    onScreen("status")
  end, { key = "tab-status", glyph = "info-circle", tooltip = tr("tab.status") }))
  local unsaved = opts.unsaved or 0
  table.insert(row, M.chip(unsaved > 0 and (tr("tab.settings") .. " •") or tr("tab.settings"), screen == "settings", function()
    onScreen("settings")
  end, { key = "tab-settings", glyph = "settings", tooltip = unsaved > 0 and util.trn("settings_ui.unsaved", unsaved, { count = unsaved }) or nil }))
  -- A fixed height: the row holds the search field on browse screens and only chips under a
  -- dialog, and a height that follows its content moved the footer (report 11, S10).
  return ui.row({ gap = 6, align = "center", height = M.HEADER_H }, row)
end

-- `focus` gives the field keyboard focus once when the input is created (keyed by focusKey).
function M.search(model, opts)
  opts = opts or {}
  local remote = model.query.tab == "wallhaven"
  return ui.input({
    -- The tab is in the key: the field is uncontrolled, so a new key shows that tab's text.
    key = "search-" .. model.query.tab .. "-" .. (opts.focusKey or "0") .. "-" .. (model.fieldGen or 0),
    value = model.query.text,
    placeholder = remote and tr("search.wallhaven") or tr("search.local"),
    controlSize = "sm",
    focus = opts.focus == true,
    flexGrow = 1,
    onChange = function(text)
      if opts.onTyping then
        opts.onTyping(text)
      end
      if remote then
        model.setDraft(text)
      else
        model.setText(text)
      end
    end,
    onSubmit = function(text)
      model.setText(text)
      if opts.onSubmit then
        opts.onSubmit(text)
      end
    end,
  })
end

local function select(key, labels, index, onChange, width)
  return ui.select({
    key = key, options = labels, selectedIndex = math.max(0, index - 1), controlSize = "sm", width = width,
    onChange = function(i)
      onChange((tonumber(i) or 0) + 1)
    end,
  })
end

function M.localFilters(model)
  local q = model.query
  local row = {}
  for _, t in ipairs({ { "", "filter.all" }, { "still", "filter.still" }, { "gif", "filter.gif" } }) do
    table.insert(row, M.chip(tr(t[2]), q.type == t[1], function()
      model.set("type", t[1])
    end, { key = "type-" .. t[1] }))
  end
  local orient = { "", "landscape", "portrait", "square" }
  local orientLabels = {}
  for _, o in ipairs(orient) do
    table.insert(orientLabels, tr("filter.orientation." .. (o == "" and "any" or o)))
  end
  table.insert(row, select("orientation", orientLabels, util.indexOf(orient, q.orientation) or 1, function(i)
    model.set("orientation", orient[i])
  end, 130))
  local sorts = { "name", "date", "random", "recent", "color" }
  local sortLabels = {}
  for _, s in ipairs(sorts) do
    table.insert(sortLabels, tr("sort." .. s))
  end
  table.insert(row, select("sort", sortLabels, util.indexOf(sorts, q.sort) or 1, function(i)
    model.set("sort", sorts[i])
  end, 130))
  if noctalia.getConfig("include_gifs") == false then
    table.insert(row, M.chip(tr("filter.show_gifs"), q.showGifs == true, function()
      model.set("showGifs", not q.showGifs)
    end, { key = "show-gifs" }))
  end
  if q.hue ~= nil then
    table.insert(row, M.chip(tr("filter.clear_color"), true, function()
      model.set("hue", nil)
    end, { key = "clear-hue", glyph = "x" }))
  end
  return ui.row({ gap = 6, align = "center" }, row)
end

function M.wallhavenFilters(model, onSaveSearch)
  local wh = model.query.wh
  local nsfw = model.feature("nsfw")
  -- Wallhaven needs at least one purity and one category: the last one on stays on, and
  -- says why instead of silently searching something else.
  local pOn = { sfw = wh.sfw ~= false, sketchy = wh.sketchy == true, nsfw = wh.nsfw == true and nsfw.ok }
  local pCount = (pOn.sfw and 1 or 0) + (pOn.sketchy and 1 or 0) + (pOn.nsfw and 1 or 0)
  local function lastOn(on, count)
    return on and count <= 1
  end
  local row = {
    M.chip("SFW", pOn.sfw, function()
      model.setWh("sfw", not pOn.sfw)
    end, { key = "p-sfw", enabled = not lastOn(pOn.sfw, pCount), tooltip = lastOn(pOn.sfw, pCount) and tr("filter.keep_one_purity") or nil }),
    M.chip(tr("purity.sketchy"), pOn.sketchy, function()
      model.setWh("sketchy", not pOn.sketchy)
    end, { key = "p-sketchy", enabled = not lastOn(pOn.sketchy, pCount), tooltip = lastOn(pOn.sketchy, pCount) and tr("filter.keep_one_purity") or nil }),
    M.chip("NSFW", pOn.nsfw, function()
      model.setWh("nsfw", not wh.nsfw)
    end, { key = "p-nsfw", enabled = nsfw.ok and not lastOn(pOn.nsfw, pCount),
      tooltip = (not nsfw.ok) and tr(nsfw.reason or "reason.no_key") or (lastOn(pOn.nsfw, pCount) and tr("filter.keep_one_purity") or nil) }),
    ui.separator({ orientation = "vertical", spacing = 4 }),
  }
  local cats = wh.categories or "111"
  local _, catCount = string.gsub(cats, "1", "")
  for i, name in ipairs({ "general", "anime", "people" }) do
    local on = string.sub(cats, i, i) == "1"
    local last = on and catCount <= 1
    table.insert(row, M.chip(tr("category." .. name), on, function()
      local bits = {}
      for k = 1, 3 do
        bits[k] = string.sub(cats, k, k)
      end
      bits[i] = on and "0" or "1"
      local v = table.concat(bits)
      if v ~= "000" then
        model.setWh("categories", v)
      end
    end, { key = "c-" .. name, enabled = not last, tooltip = last and tr("filter.keep_one_category") or nil }))
  end
  local sorts = { "toplist", "date_added", "relevance", "random", "views", "favorites" }
  local labels = {}
  for _, s in ipairs(sorts) do
    table.insert(labels, tr("whsort." .. s))
  end
  table.insert(row, select("whsort", labels, util.indexOf(sorts, wh.sorting) or 1, function(i)
    model.setWh("sorting", sorts[i])
  end, 120))
  if wh.sorting == "toplist" then
    local ranges = { "1d", "3d", "1w", "1M", "3M", "6M", "1y" }
    table.insert(row, select("range", ranges, util.indexOf(ranges, wh.topRange) or 4, function(i)
      model.setWh("topRange", ranges[i])
    end, 80))
  end
  -- The row has room for one clear chip next to the full labels; each extra one takes
  -- the text off Save this search, then shortens Fit my monitors (live check, 0.26.0).
  local extras = (wh.colors and 1 or 0) + (wh.like and 1 or 0)
  table.insert(row, M.chip(tr(extras >= 2 and "filter.fit_short" or "filter.fit_monitors"), wh.ratios == "auto", function()
    model.setWh("ratios", wh.ratios == "auto" and "" or "auto")
  end, { key = "ratio-auto", tooltip = tr("filter.fit_monitors_tip") }))
  if wh.colors then
    table.insert(row, M.chip(tr("filter.clear_color"), true, function()
      model.setWh("colors", nil)
    end, { key = "clear-color", glyph = "x" }))
  end
  if wh.like then
    table.insert(row, M.chip(tr("filter.similar"), true, function()
      model.setWh("like", nil)
    end, { key = "clear-like", glyph = "x" }))
  end
  table.insert(row, ui.spacer({ flexGrow = 1 }))
  if onSaveSearch then
    local label, tooltip = tr("action.save_search"), nil
    if extras >= 1 then
      label, tooltip = nil, label
    end
    table.insert(row, M.chip(label, false, onSaveSearch, { key = "save-search", glyph = "device-floppy", tooltip = tooltip }))
  end
  return ui.row({ gap = 6, align = "center" }, row)
end

-- Hue strip for the color ribbon. Local tabs filter by hue bucket, Wallhaven by palette color.
function M.ribbon(model)
  local row = {}
  local remote = model.query.tab == "wallhaven"
  for bucket = 0, libraryLib.HUE_BUCKETS do
    local color = libraryLib.bucketColor(bucket)
    local whColor = remote and wallhavenLib.nearestColor(color) or nil
    local active = (not remote and model.query.hue == bucket) or (remote and whColor ~= nil and model.query.wh.colors == whColor)
    table.insert(row, ui.box({
      key = "hue-" .. bucket, height = 10, flexGrow = 1, radius = 3, fill = color,
      border = active and theme.colors.text or nil, borderWidth = active and 2 or 0,
      tooltip = tr("ribbon.tooltip"),
      onClick = function()
        if remote then
          if active then
            model.filterHue(nil)
          else
            model.filterHue(whColor)
          end
        else
          if active then
            model.filterHue(nil)
          else
            model.filterHue(bucket)
          end
        end
      end,
    }))
  end
  return ui.row({ gap = 2, height = 10 }, row)
end

-- True when sources exist but every one is off.
function M.nothingOn(model)
  local list = model.data.rotation_sources or {}
  for _, src in ipairs(list) do
    if src.enabled then
      return false
    end
  end
  return #list > 0
end

function M.statusLine(model, onFix, onDismiss)
  local st = model.status()
  local parts = {}
  local text
  if st.enabled == nil then
    text = tr("status.starting")
  elseif not st.enabled then
    text = tr("status.rotation_off")
  elseif st.paused then
    text = tr("status.paused")
  elseif st.waiting then
    text = tr("status.waiting." .. st.waiting)
  elseif M.nothingOn(model) then
    text = tr("status.nothing_on")
  elseif st.nextChangeMs then
    local secs = math.max(0, (st.nextChangeMs - util.nowMs()) / 1000)
    text = tr("status.next_in", { time = util.formatCountdown(secs) })
  end
  table.insert(parts, ui.glyph({ name = st.paused and "player-pause" or "refresh", size = 13, color = theme.colors.muted }))
  table.insert(parts, ui.label({ text = tr("preset." .. tostring(st.preset or "local")), fontSize = theme.font.small, color = theme.accent(), fontWeight = "bold" }))
  table.insert(parts, ui.label({ text = text or "", fontSize = theme.font.small, color = theme.colors.muted }))
  if st.dryRun then
    table.insert(parts, ui.label({ text = tr("status.dry_run"), fontSize = theme.font.small, color = theme.colors.error }))
  end
  if st.scanning then
    table.insert(parts, ui.label({ text = tr("status.scanning"), fontSize = theme.font.small, color = theme.colors.muted }))
  end
  table.insert(parts, ui.spacer({ flexGrow = 1 }))
  local err = st.error or st.scanError or (st.awww and st.awww.lastError)
  if err then
    table.insert(parts, ui.glyph({ name = "alert-triangle", size = 13, color = theme.colors.error }))
    table.insert(parts, ui.label({ text = tostring(err), fontSize = theme.font.small, color = theme.colors.error, maxLines = 1, maxWidth = 360 }))
    if onFix then
      table.insert(parts, ui.button({ key = "b-toolbar-1", text = tr("action.details"), controlSize = "sm", variant = "ghost", onClick = onFix }))
    end
    table.insert(parts, ui.button({ key = "dismiss-error", glyph = "x", controlSize = "sm", variant = "ghost", tooltip = tr("action.dismiss"),
      onClick = onDismiss or function()
        model.send("dismiss-error", {})
      end }))
  end
  return ui.row({ gap = 6, align = "center", height = 24 }, parts)
end

return M
