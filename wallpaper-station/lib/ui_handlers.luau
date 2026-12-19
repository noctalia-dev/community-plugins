--!nonstrict
local util = require("./util.luau")
local ipc = require("./ipc.luau")
local sources = require("./sources.luau")
local viewsLib = require("./views.luau")
local wallhaven = require("./wallhaven.luau")
local modelLib = require("./ui/model.luau")
local configWrite = require("./config_write.luau")

local M = {}

M.PANEL_ID = "ashmitw/wallpaper-station:grid"
M.MAX_PICKS = 500
-- After a settings write, how long the host gets to rebuild the panel before it is opened.
M.REOPEN_MS = 250
M.QUERY_FIELDS = { "tab", "text", "type", "orientation", "folder", "hue", "sort", "seed", "showGifs" }
M.WH_FIELDS = { "sfw", "sketchy", "nsfw", "categories", "sorting", "topRange", "atleast", "ratios", "colors", "like" }

local function pickFields(src, fields)
  local out = {}
  if type(src) ~= "table" then
    return out
  end
  for _, f in ipairs(fields) do
    local v = src[f]
    if type(v) == "string" or type(v) == "number" or type(v) == "boolean" then
      out[f] = v
    end
  end
  return out
end

function M.sanitizeQuery(q)
  local out = pickFields(q, M.QUERY_FIELDS)
  out.wh = pickFields(type(q) == "table" and q.wh or nil, M.WH_FIELDS)
  if type(q) == "table" and type(q.texts) == "table" then
    out.texts = {}
    for _, tab in ipairs(modelLib.TABS) do
      local t = q.texts[tab]
      if type(t) == "string" then
        out.texts[tab] = string.sub(t, 1, 200)
      end
    end
  end
  return out
end

-- A saved search from the browser's current Wallhaven state.
function M.searchFromState(name, text, wh)
  wh = type(wh) == "table" and wh or {}
  return {
    -- Without a name, sources.newSearch describes the search instead.
    name = util.trim(tostring(name or "")) ~= "" and util.trim(tostring(name)) or nil,
    query = tostring(text or ""),
    categories = wallhaven.validCategories(wh.categories),
    sorting = util.contains(wallhaven.SORTINGS, wh.sorting) and wh.sorting or "toplist",
    topRange = util.contains(wallhaven.TOP_RANGES, wh.topRange) and wh.topRange or "1M",
    atleast = type(wh.atleast) == "string" and string.match(wh.atleast, "^%d+x%d+$") and wh.atleast or nil,
    ratios = type(wh.ratios) == "string" and string.match(wh.ratios, "^[%dx,]+$") and wh.ratios or nil,
    colors = type(wh.colors) == "string" and string.match(wh.colors, "^%x%x%x%x%x%x$") and wh.colors or nil,
  }
end

-- gio's reason for a failed trash, without the file name: its last stderr line reads
-- "gio: file:///path: Reason".
function M.trashReason(res)
  local err = res ~= nil and tostring(res.stderr or "") or ""
  local last = ""
  for line in string.gmatch(err, "[^\n]+") do
    if util.trim(line) ~= "" then
      last = line
    end
  end
  local reason = string.match(last, "^gio: .-: (.+)$") or string.match(last, "^gio: (.+)$") or last
  reason = util.trim(reason)
  if reason == "" or string.find(reason, "/", 1, true) then
    return nil
  end
  if #reason > 120 then
    reason = string.sub(reason, 1, 117) .. "..."
  end
  return reason
end

function M.extend(core, h)
  local data = core.state.data
  local station = core.station
  local cfg = core.cfg
  local views = viewsLib.new(core)
  core.views = views
  core.openState = { grid = false, deck = false, gallery = false, strip = false }

  local function save()
    core.state.markDirty()
    core.markDirty()
  end

  local function refFrom(args)
    return viewsLib.refFromCard(args.card)
  end

  function core.sourceCounts()
    return station.candidateCounts()
  end

  core.afterPublish = function()
    noctalia.state.set("ui", { query = data.ui.query, firstRunDone = data.ui.firstRunDone == true })
  end

  core.onLibraryChanged = function()
    views.republishAll()
  end

  h.query = function(args, parsed)
    views.query(args, parsed.sender)
  end
  h.details = function(args, parsed)
    views.details(args.id, parsed.sender)
  end
  -- What each open layout shows, for `open <layout> <tab>` toggling.
  core.uiView = {}
  local function layoutOf(sender)
    return string.match(tostring(sender or ""), "^([%w_]+)")
  end
  h["ui-state"] = function(args, parsed)
    data.ui.query = M.sanitizeQuery(args.query)
    local layout = layoutOf(parsed and parsed.sender)
    if layout and core.openState[layout] ~= nil then
      core.uiView[layout] = data.ui.query.tab
    end
    core.state.markDirty()
  end
  h["apply-item"] = function(args)
    local ref = refFrom(args)
    if ref then
      local out = args.output
      if out ~= nil and not util.isValidConnector(out) then
        out = nil
      end
      station.applyItem(ref, out)
    end
  end
  h["favorite-item"] = function(args)
    local ref = refFrom(args)
    if ref == nil then
      return
    end
    if data.favorites[ref.id] then
      data.favorites[ref.id] = nil
      if data.favoriteRefs then
        data.favoriteRefs[ref.id] = nil
      end
    else
      data.favorites[ref.id] = true
      if ref.kind == "wallhaven" then
        data.favoriteRefs = data.favoriteRefs or {}
        data.favoriteRefs[ref.id] = ref
      end
    end
    views.invalidate()
    views.republishAll()
    save()
  end
  h["pick-item"] = function(args)
    local ref = refFrom(args)
    if ref == nil then
      return
    end
    for i, p in ipairs(data.picks) do
      if p.id == ref.id then
        table.remove(data.picks, i)
        views.republishAll()
        save()
        return
      end
    end
    if #data.picks >= M.MAX_PICKS then
      table.remove(data.picks, 1)
    end
    table.insert(data.picks, ref)
    views.republishAll()
    -- "Add to rotation" should do that: the first pick turns the Picks source on. Later
    -- picks leave it alone, so switching it off sticks.
    local src = sources.find(data.rotation.sources, "picks")
    if #data.picks == 1 and src ~= nil and not src.enabled then
      station.updateSource("picks", { enabled = true })
    end
    station.refill()
    save()
  end
  h["keep-item"] = function(args)
    local ref = refFrom(args)
    if ref == nil then
      return
    end
    if ref.kind == "wallhaven" and not (ref.path and noctalia.fileExists(ref.path)) then
      core.remote.fetchItem(ref, function(path)
        if path then
          ref.path = path
          core.keep(ref)
        end
      end, true)
    else
      core.keep(ref)
    end
  end
  h["open-url"] = function(args)
    -- core.openUrl only opens wallhaven.cc addresses.
    if type(args.url) == "string" then
      core.openUrl(args.url)
    end
  end
  -- "Never show" hides an item everywhere; the Hidden tab and `unhide` bring it back. The
  -- ref is kept so the Hidden tab can show Wallhaven items and files outside the library.
  function core.setHidden(ref, hidden)
    if ref == nil or type(ref.id) ~= "string" then
      return false
    end
    data.neverRefs = data.neverRefs or {}
    if hidden then
      data.never[ref.id] = true
      data.neverRefs[ref.id] = util.copy(ref)
    else
      if not data.never[ref.id] then
        return false
      end
      data.never[ref.id] = nil
      data.neverRefs[ref.id] = nil
    end
    views.invalidate()
    views.republishAll()
    core.markDirty()
    save()
    return true
  end
  function core.unhideAll()
    data.never = {}
    data.neverRefs = {}
    views.invalidate()
    views.republishAll()
    core.markDirty()
    save()
  end
  -- Several pictures at once (the grid's selection). args: action, and either cards (the
  -- selected cards) or all = true with the query and except = { id = true }, which covers
  -- items the grid has not loaded. Answers in state key bulk_result.
  core.bulkSeq = 0
  local function bulkDone(action, count, skipped, err, reason)
    core.bulkSeq = core.bulkSeq + 1
    noctalia.state.set("bulk_result", { seq = core.bulkSeq, action = action, count = count, skipped = skipped or 0, error = err, reason = reason, at = noctalia.nowMs() })
  end
  local function runBulk(action, refs)
    local count, skipped = 0, 0
    local picksBefore = #data.picks
    local pickIndex = {}
    for i, p in ipairs(data.picks) do
      pickIndex[p.id] = i
    end
    local trashPaths = {}
    local downloads = {}
    for _, ref in ipairs(refs) do
      local id = ref.id
      if action == "favorite-add" and not data.favorites[id] then
        data.favorites[id] = true
        if ref.kind == "wallhaven" then
          data.favoriteRefs = data.favoriteRefs or {}
          data.favoriteRefs[id] = ref
        end
        count = count + 1
      elseif action == "favorite-remove" and data.favorites[id] then
        data.favorites[id] = nil
        if data.favoriteRefs then
          data.favoriteRefs[id] = nil
        end
        count = count + 1
      elseif action == "pick-add" and pickIndex[id] == nil then
        if #data.picks >= M.MAX_PICKS then
          skipped = skipped + 1
        else
          table.insert(data.picks, ref)
          pickIndex[id] = #data.picks
          count = count + 1
        end
      elseif action == "pick-remove" and pickIndex[id] ~= nil then
        pickIndex[id] = false
        count = count + 1
      elseif action == "hide" and not data.never[id] then
        data.neverRefs = data.neverRefs or {}
        data.never[id] = true
        data.neverRefs[id] = util.copy(ref)
        count = count + 1
      elseif action == "unhide" and data.never[id] then
        data.never[id] = nil
        if data.neverRefs then
          data.neverRefs[id] = nil
        end
        count = count + 1
      elseif action == "trash" and ref.kind == "local" and type(ref.path) == "string" and util.isAbsolute(ref.path) then
        table.insert(trashPaths, ref.path)
      elseif action == "download" and ref.kind == "wallhaven" then
        table.insert(downloads, ref)
        count = count + 1
      end
    end
    if action == "pick-remove" then
      local kept = {}
      for _, p in ipairs(data.picks) do
        if pickIndex[p.id] ~= false then
          table.insert(kept, p)
        end
      end
      data.picks = kept
    end
    if action == "download" and #downloads > 0 then
      -- One by one without a notification each; one line and one notification at the end.
      local saved, failed, left = 0, 0, #downloads
      local function finish(ok)
        if ok then
          saved = saved + 1
        else
          failed = failed + 1
        end
        left = left - 1
        if left == 0 then
          bulkDone("download-done", saved, failed, failed > 0 and "download_failed" or nil)
          if saved > 0 then
            noctalia.notify(util.trn("notify.bulk_saved_title", saved, { count = saved }), util.tr("notify.bulk_saved_body"))
          end
        end
      end
      for _, ref in ipairs(downloads) do
        local item = util.copy(ref)
        if item.path and noctalia.fileExists(item.path) then
          core.keep(item, finish, { quiet = true })
        else
          core.remote.fetchItem(item, function(path)
            if path then
              item.path = path
              core.keep(item, finish, { quiet = true })
            else
              finish(false)
            end
          end, true)
        end
      end
    end
    if action == "trash" then
      if #trashPaths == 0 then
        bulkDone(action, 0, 0)
        return
      end
      local argv = { "gio", "trash", "--" }
      for _, p in ipairs(trashPaths) do
        table.insert(argv, p)
      end
      util.run(argv, function(res)
        local ok = res ~= nil and res.exitCode == 0
        if not ok then
          util.log("wallpaper-station: gio trash failed (exit " .. tostring(res and res.exitCode) .. "): "
            .. tostring(res and string.sub(tostring(res.stderr or ""), 1, 300) or "did not start"))
        end
        -- gio stops at nothing on a failure, so check each file: the ones that are gone are
        -- cleaned up even when another one failed.
        local gone, moved = {}, 0
        for _, p in ipairs(trashPaths) do
          if not noctalia.fileExists(p) then
            gone[p] = true
            moved = moved + 1
            data.favorites[p] = nil
            data.never[p] = nil
          end
        end
        if moved > 0 then
          local kept = {}
          for _, p in ipairs(data.picks) do
            if not gone[p.id] then
              table.insert(kept, p)
            end
          end
          data.picks = kept
          views.invalidate()
          save()
          core.rescan()
        end
        local failed = #trashPaths - moved
        bulkDone(action, moved, failed, failed > 0 and "trash_failed" or nil, failed > 0 and M.trashReason(res) or nil)
      end, 30000)
      return
    end
    if action == "pick-add" and picksBefore == 0 and #data.picks > 0 then
      local src = sources.find(data.rotation.sources, "picks")
      if src ~= nil and not src.enabled then
        station.updateSource("picks", { enabled = true })
      end
    end
    views.invalidate()
    views.republishAll()
    if action == "pick-add" or action == "pick-remove" or action == "hide" or action == "unhide" then
      station.refill()
    end
    core.markDirty()
    save()
    bulkDone(action, count, skipped)
  end
  M.BULK_ACTIONS = { "favorite-add", "favorite-remove", "pick-add", "pick-remove", "hide", "unhide", "trash", "download" }
  -- Downloads go out one by one from the queue; more than this at once is refused.
  M.BULK_DOWNLOAD_MAX = 100
  h.bulk = function(args, parsed)
    local action = args.action
    if not util.contains(M.BULK_ACTIONS, action) then
      return
    end
    if action == "trash" and not (core.features.trash and core.features.trash.ok) then
      bulkDone(action, 0, 0, "no_gio")
      return
    end
    local function finish(refs)
      if action == "download" and #refs > M.BULK_DOWNLOAD_MAX then
        bulkDone(action, 0, #refs, "too_many")
        return
      end
      runBulk(action, refs)
    end
    if args.all == true then
      local query = M.sanitizeQuery(args.query)
      local except = type(args.except) == "table" and args.except or {}
      core.jobs.start("bulk", function()
        local refs = {}
        for _, ref in ipairs(views.collect(query, parsed and parsed.sender or "grid")) do
          if not except[ref.id] then
            table.insert(refs, ref)
          end
        end
        finish(refs)
      end, function(ok)
        if not ok then
          bulkDone(action, 0, 0, "failed")
        end
      end)
      return
    end
    local refs = {}
    for _, card in ipairs(type(args.cards) == "table" and args.cards or {}) do
      local ref = viewsLib.refFromCard(card)
      if ref then
        table.insert(refs, ref)
      end
    end
    finish(refs)
  end

  h["never-item"] = function(args)
    core.setHidden(refFrom(args), true)
  end
  h["unhide-item"] = function(args)
    core.setHidden(refFrom(args), false)
  end
  h["reveal-item"] = function(args)
    local ref = refFrom(args)
    if ref and ref.path and noctalia.fileExists(ref.path) then
      noctalia.revealPath(ref.path)
    elseif ref then
      core.notifyError(util.tr("action.reveal"), util.tr("notify.file_missing", { name = util.displayName(ref.path or ref.id) }))
    end
  end
  h["open-source-item"] = function(args)
    core.openSource(refFrom(args))
  end
  h["crop-item"] = function(args)
    local ref = refFrom(args)
    if ref and core.startCrop then
      core.startCrop(ref, args.output)
    end
  end
  -- A saved search is a rotation source: that is where it is used, shown and removed. The
  -- same search twice is not added again.
  local SEARCH_FIELDS = { "query", "categories", "sorting", "topRange", "atleast", "ratios", "colors" }
  local function addSearch(search)
    for _, src in ipairs(data.rotation.sources) do
      if src.kind == "wallhaven_search" and type(src.search) == "table" then
        local same = true
        for _, f in ipairs(SEARCH_FIELDS) do
          if (src.search[f] or "") ~= (search[f] or "") then
            same = false
          end
        end
        if same then
          noctalia.notify(util.tr("notify.search_exists_title"), src.name or sources.describeSearch(search))
          return false
        end
      end
    end
    local src = sources.newSearch(search)
    station.addSource(src)
    noctalia.notify(util.tr("notify.search_added_title"), src.name)
    -- Its first results now, not at the next minute's maintenance.
    if src.enabled ~= false then
      core.remote.fillSource(src)
    end
    core.markDirty()
    return true
  end
  h["save-search"] = function(args)
    local search = M.searchFromState(args.name, args.query, args.wh)
    search.name = search.name or sources.describeSearch(search)
    addSearch(search)
    save()
  end
  h["source-add"] = function(args)
    if args.kind == "folder" then
      local path = util.expand(util.trim(tostring(args.path or "")))
      local info = util.isAbsolute(path) and noctalia.fileInfo(path) or nil
      if info == nil or not info.isDir then
        core.notifyError(util.tr("notify.folder_invalid"), tostring(args.path))
        return
      end
      data.extraFolders = data.extraFolders or {}
      if not util.contains(data.extraFolders, path) then
        table.insert(data.extraFolders, path)
      end
      station.syncSources()
      core.rescan()
    elseif args.kind == "search" then
      addSearch(M.searchFromState(args.name, args.query, args.wh))
    elseif args.kind == "collection" then
      local user = cfg("wallhaven_username")
      if not util.isValidId(user) then
        core.notifyError(util.tr("notify.need_username"), util.tr("notify.need_username_body"))
        return
      end
      if tonumber(args.id) then
        local src = sources.newCollection(user, tonumber(args.id), tostring(args.label or args.id))
        if sources.find(data.rotation.sources, src.id) then
          noctalia.notify(util.tr("notify.collection_exists_title"), src.name)
        else
          station.addSource(src)
          noctalia.notify(util.tr("notify.collection_added_title"), src.name)
        end
      end
    end
    save()
  end
  h["source-update"] = function(args)
    if type(args.id) == "string" then
      station.updateSource(args.id, { enabled = args.enabled, weight = args.weight, recursive = args.recursive })
    end
  end
  h["source-remove"] = function(args)
    if type(args.id) == "string" then
      local src = sources.find(data.rotation.sources, args.id)
      if src and src.kind == "folder" and data.extraFolders and util.removeValue(data.extraFolders, src.path) then
        station.syncSources()
        -- Its images leave the library (Local tab) too.
        core.rescan()
      end
      station.removeSource(args.id)
      core.remote.dropPool(args.id)
    end
  end
  h["skip-queued"] = function(args)
    if type(args.slot) == "string" and type(args.id) == "string" then
      station.skipQueued(args.slot, args.id)
      station.publishQueue()
    end
  end
  h.collections = function()
    core.client.collections(function(list, err)
      noctalia.state.set("collections", { list = list or {}, error = err })
    end)
  end
  -- The footer's error stays until a later success clears it; this lets the user clear it.
  -- Shows every monitor its name for a moment (the identify layer, one instance per output).
  M.IDENTIFY_MS = 2500
  h.identify = function()
    local list = {}
    for _, o in ipairs(core.outputsList()) do
      local desc = ((o.model or "") ~= "" and (o.model .. " · ") or "") .. o.name .. " · " .. o.width .. "x" .. o.height
      list[o.name] = { label = o.label or o.name, detail = desc }
    end
    core.identifySeq = (core.identifySeq or 0) + 1
    local seq = core.identifySeq
    noctalia.state.set("identify", { seq = seq, outputs = list })
    noctalia.layer.show("identify")
    core.timers.after(M.IDENTIFY_MS, function()
      if core.identifySeq == seq then
        noctalia.layer.hide("identify")
      end
    end, "identify")
  end
  h["fix-conflict"] = function()
    core.fixConflict()
  end
  h["dismiss-error"] = function()
    station.lastError = nil
    core.library.scanError = nil
    core.renderer.lastError = nil
    core.markDirty()
  end
  h["first-run-done"] = function()
    data.ui.firstRunDone = true
    save()
  end
  h["cache-refresh"] = function()
    core.cache.refresh()
  end
  h["open-cache"] = function()
    if core.cacheDir() then
      noctalia.openPath(core.cacheDir())
    end
  end
  -- The host closes plugin panels on any plugin settings change, possibly without onClose,
  -- and togglePanel is the only panel call. The open grid reports in every second
  -- (`ui-alive`), so a grid that stopped reporting counts as closed and `open` never
  -- toggles an open panel shut by mistake.
  core.uiAlive = {}
  M.ALIVE_MS = 3500
  local function gridIsOpen()
    if not core.openState.grid then
      return false
    end
    local seen = core.uiAlive.grid
    if seen ~= nil and noctalia.nowMs() - seen > M.ALIVE_MS then
      core.openState.grid = false
      return false
    end
    return true
  end
  core.gridIsOpen = gridIsOpen
  local function alive(args)
    if core.openState[args.layout] ~= nil then
      core.openState[args.layout] = true
      core.uiAlive[args.layout] = noctalia.nowMs()
      if type(args.view) == "string" then
        core.uiView[args.layout] = args.view
      end
    end
  end
  h["ui-opened"] = alive
  h["ui-alive"] = alive
  h["ui-closed"] = function(args)
    if core.openState[args.layout] ~= nil then
      core.openState[args.layout] = false
      core.uiView[args.layout] = nil
    end
  end

  local function closeLayout(layout)
    core.uiView[layout] = nil
    if layout == "grid" then
      if gridIsOpen() then
        noctalia.togglePanel(M.PANEL_ID)
        core.openState.grid = false
      end
    elseif core.openState[layout] then
      noctalia.layer.hide(layout)
      core.openState[layout] = false
    end
  end

  -- `open` toggles: asking for the layout that is already open closes it, which is what a
  -- keybind wants and the only keyboard way out of a layer. With a tab it closes only when
  -- that tab is already showing, otherwise it switches to it.
  h.open = function(args)
    local layout = args.layout or cfg("default_layout") or "grid"
    if not util.contains(ipc.LAYOUTS, layout) then
      layout = "grid"
    end
    -- The Rotation, Status and Settings screens only exist in the grid.
    if args.tab == "rotation" or args.tab == "status" or args.tab == "settings" then
      layout = "grid"
    end
    local isOpen = layout == "grid" and gridIsOpen() or (layout ~= "grid" and core.openState[layout])
    local showing = core.uiView[layout] or (data.ui.query and data.ui.query.tab) or "local"
    if isOpen and (args.tab == nil or args.tab == showing) then
      closeLayout(layout)
      return
    end
    for _, other in ipairs(ipc.LAYOUTS) do
      if other ~= layout then
        closeLayout(other)
      end
    end
    if args.tab then
      data.ui.query = data.ui.query or {}
      -- The same per-tab text swap as a click on the tab, so the new tab gets its own text.
      if util.contains(modelLib.TABS, args.tab) then
        modelLib.switchTab(data.ui.query, args.tab)
        core.state.markDirty()
      end
      core.afterPublish()
    end
    if args.tab then
      core.uiView[layout] = args.tab
    end
    core.openSeq = (core.openSeq or 0) + 1
    noctalia.state.set("open_request", { layout = layout, tab = args.tab, seq = core.openSeq, at = noctalia.nowMs() })
    if layout == "grid" then
      if not gridIsOpen() then
        noctalia.togglePanel(M.PANEL_ID)
        core.openState.grid = true
        core.uiAlive.grid = nil
      end
    else
      if layout == "strip" then
        local edge = cfg("strip_position") == "top" and "top" or "bottom"
        noctalia.layer.configure("strip", { anchors = { edge, "left", "right" } })
      end
      noctalia.layer.show(layout)
      core.openState[layout] = true
    end
  end
  h.close = function()
    for _, layout in ipairs(ipc.LAYOUTS) do
      closeLayout(layout)
    end
  end

  -- Settings from the panel: one config-set for every staged value. Noctalia then rebuilds
  -- the panel (closing it); the core reopens it where the user was. args: values = { key =
  -- value }, reopen = { screen, tab, search, reveal } (opens nothing when absent).
  core.settingsSeq = 0
  local function publishSave(result)
    core.settingsSeq = core.settingsSeq + 1
    result.seq = core.settingsSeq
    result.at = noctalia.nowMs()
    noctalia.state.set("settings_save", result)
  end
  local function reopen(where)
    if type(where) ~= "table" then
      return
    end
    -- The old panel is gone; asking for the grid opens the new one.
    core.openState.grid = false
    core.openSeq = (core.openSeq or 0) + 1
    local tab = "settings"
    if where.screen == "rotation" or where.screen == "status" then
      tab = where.screen
    elseif where.screen == "browse" and util.contains(modelLib.TABS, where.browseTab) then
      tab = where.browseTab
    end
    noctalia.state.set("open_request", {
      layout = "grid", tab = tab, seq = core.openSeq, at = noctalia.nowMs(),
      settings = { tab = where.tab, search = where.search, reveal = where.reveal },
    })
    -- Give the host a moment to register the new panel before toggling it; markDirty makes
    -- the core tick fast enough to keep that moment short.
    core.markDirty()
    -- Only called after a write that changed the plugin's settings, which always makes
    -- Noctalia rebuild (and so close) the panel: toggle without asking whether it is open, as
    -- a late report from the old panel could say it still is.
    core.timers.after(M.REOPEN_MS, function()
      noctalia.togglePanel(M.PANEL_ID)
      core.openState.grid = true
      core.uiAlive.grid = nil
    end, "settings-reopen")
  end
  -- Noctalia's error can quote the value written, so a key being saved must not reach the
  -- message either: with a key in the write, only a generic reason is shown.
  local function safeMessage(msg, checked)
    if checked.api_key ~= nil then
      return util.tr("settings_ui.refused_generic")
    end
    return util.redact(tostring(msg or ""), cfg("api_key"))
  end
  function core.saveSettings(args)
    local values = type(args.values) == "table" and args.values or {}
    local delta, checked, refused = configWrite.delta(values, cfg)
    if #refused > 0 then
      publishSave({ ok = false, error = "invalid", refused = refused })
      return
    end
    if delta == nil then
      -- Nothing differs from what is in effect: no write, so the panel stays open.
      publishSave({ ok = true, unchanged = true })
      return
    end
    local function writePlugin(onFail)
      configWrite.write(util.run, configWrite.PATH, delta, function(ok, msg)
        if ok then
          publishSave({ ok = true, keys = util.keys(checked) })
          reopen(args.reopen)
        else
          util.log("wallpaper-station: saving settings failed")
          if onFail then
            onFail()
          end
          publishSave({ ok = false, error = msg == "no_cli" and "no_cli" or "refused", message = safeMessage(msg, checked) })
        end
      end)
    end
    -- Turning rotation on also turns Noctalia's own rotation off, in the same step: two
    -- rotations would fight over the wallpaper. If that fails, ours stays off; if ours then
    -- fails, Noctalia's is turned back on, so one of them always rotates.
    if checked.rotation_enabled == true and noctalia.getSetting("wallpaper.automation.enabled") == true then
      configWrite.write(util.run, "wallpaper.automation.enabled", "false", function(ok, msg)
        if not ok then
          util.log("wallpaper-station: turning off Noctalia's rotation failed")
          publishSave({ ok = false, error = msg == "no_cli" and "no_cli" or "automation" })
          return
        end
        core.conflictFixedAt = noctalia.nowMs()
        core.markDirty()
        writePlugin(function()
          core.conflictFixedAt = nil
          configWrite.write(util.run, "wallpaper.automation.enabled", "true", function() end)
        end)
      end)
    else
      writePlugin()
    end
  end
  h["settings-save"] = function(args)
    core.saveSettings(args)
  end
  -- Undo of the automatic switch-off: Noctalia's rotation back on, ours off.
  h["conflict-undo"] = function(args)
    core.conflictFixedAt = nil
    configWrite.write(util.run, "wallpaper.automation.enabled", "true", function()
      core.saveSettings({ values = { rotation_enabled = false }, reopen = args.reopen })
    end)
    core.markDirty()
  end
  h["conflict-dismiss"] = function()
    core.conflictFixedAt = nil
    core.markDirty()
  end
end

return M
