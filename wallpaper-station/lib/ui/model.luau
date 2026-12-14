--!nonstrict
local ipc = require("../ipc.luau")
local util = require("../util.luau")

local M = {}

M.KEYS = { "status", "current", "deps", "queue", "history", "cache_usage", "rotation_sources", "saved_searches",
  "convert_jobs", "collections", "ui", "open_request", "selftest", "convert_request", "convert_probe", "crop", "settings_save", "bulk_result" }

M.TABS = { "local", "wallhaven", "favorites", "picks", "history", "hidden" }
-- Tab and Shift+Tab cycle through these; Hidden is reached from its chip or the Status screen.
M.CYCLE_TABS = { "local", "wallhaven", "favorites", "picks", "history" }
M.SORTS = { "name", "date", "random", "recent", "color" }
M.WH_SORTS = { "toplist", "date_added", "relevance", "random", "views", "favorites" }

local function defaultQuery()
  local purity = noctalia.getConfig("browse_purity_default")
  return {
    tab = "local", text = "", type = "", orientation = "", folder = "", hue = nil, sort = "name",
    seed = util.randomToken(6), showGifs = false,
    wh = {
      sfw = true, sketchy = purity == "sfw_sketchy" or purity == "all", nsfw = purity == "all",
      categories = noctalia.getConfig("categories_default"), sorting = noctalia.getConfig("sorting_default"),
      topRange = noctalia.getConfig("toplist_range_default"), atleast = "auto", ratios = "auto",
    },
  }
end

-- Each tab keeps its own search text: Local text must not filter Wallhaven results or
-- empty the Favorites tab. Shared with the core, which switches tabs for `open <tab>`.
function M.switchTab(query, tab)
  if query.tab == tab then
    return false
  end
  query.texts = type(query.texts) == "table" and query.texts or {}
  query.texts[query.tab or "local"] = query.text or ""
  query.tab = tab
  query.text = query.texts[tab] or ""
  return true
end

-- sender: unique per UI instance ("grid", "deck:DP-6"); onChange(key) runs after any update.
-- opts.ownText: the layers. Their field starts empty (the browse keys only work in an empty
-- field) and their text is never saved over the grid's.
function M.new(sender, onChange, opts)
  opts = opts or {}
  -- UI entries log through the same debug switch as the core.
  util.configureLog(noctalia.getConfig("debug_logging"), nil)
  local self = {
    sender = sender,
    channel = ipc.newChannel(sender),
    data = {},
    query = defaultQuery(),
    cards = {},
    total = 0,
    reqId = 1,
    window = { offset = 0, limit = 40 },
    loading = false,
    error = nil,
    empty = nil,
    details = {},
  }

  self.send = self.channel.send

  -- Unconfirmed commands are re-sent from any event the entry gets (and from tick()).
  function self.tick()
    self.channel.retry()
  end

  local function changed(key)
    self.channel.retry()
    if onChange then
      onChange(key)
    end
  end

  -- A cache Clear is about to delete image files: drop every card (their paths go with it)
  -- and ask again; the new ones point at the new names. onChange("cache_epoch") lets the
  -- entry render right away, also when closed.
  noctalia.state.watch("cache_epoch", function()
    self.cards = {}
    self.details = {}
    self.refresh()
    changed("cache_epoch")
  end)

  -- Acknowledgements update nothing on screen, so they do not render.
  noctalia.state.watch("cmd_ack", function(v)
    if type(v) == "table" then
      self.channel.acked(v[sender])
    end
  end)

  for _, k in ipairs(M.KEYS) do
    self.data[k] = noctalia.state.get(k)
  end

  local saved = self.data.ui
  if type(saved) == "table" and type(saved.query) == "table" then
    for k, v in pairs(saved.query) do
      if k ~= "wh" then
        self.query[k] = v
      end
    end
    if type(saved.query.wh) == "table" then
      for k, v in pairs(saved.query.wh) do
        self.query.wh[k] = v
      end
    end
  end

  if opts.ownText then
    self.query.text = ""
    self.query.texts = {}
  end

  for _, k in ipairs(M.KEYS) do
    noctalia.state.watch(k, function(v)
      self.data[k] = v
      changed(k)
    end)
  end

  noctalia.state.watch("result:" .. sender, function(r)
    if type(r) ~= "table" or r.reqId ~= self.reqId then
      return
    end
    self.total = r.total or 0
    self.loading = r.loading == true
    self.error = r.error
    self.empty = r.empty
    self.colorsKnown, self.colorsTotal = r.colorsKnown, r.colorsTotal
    self.hasMore = r.hasMore
    self.scanning = r.scanning
    if self.stale then
      self.stale = false
      self.cards = {}
    end
    for i, card in ipairs(r.items or {}) do
      self.cards[r.offset + i] = card
    end
    changed("result")
  end)

  noctalia.state.watch("details:" .. sender, function(d)
    if type(d) == "table" and d.id then
      -- The core answers with the bare Wallhaven id; cards are keyed "wallhaven:<id>".
      self.details["wallhaven:" .. d.id] = d
      changed("details")
    end
  end)

  function self.request(offset, limit, force)
    offset = math.max(0, math.floor(offset))
    limit = math.max(1, math.floor(limit))
    local w = self.window
    if not force and w.offset == offset and w.limit == limit then
      return
    end
    self.window = { offset = offset, limit = limit }
    local args = util.deepCopy(self.query)
    args.reqId = self.reqId
    args.offset = offset
    args.limit = limit
    self.send("query", args)
  end

  function self.refresh()
    self.request(self.window.offset, self.window.limit, true)
  end

  function self.persist()
    local q = self.query
    -- The per-tab copy of the current tab's text follows the field, or a cleared field
    -- would come back with the old text (report 9, Q3).
    q.texts = type(q.texts) == "table" and q.texts or {}
    q.texts[q.tab or "local"] = q.text or ""
    if opts.ownText then
      -- The grid's texts, moved to the layer's tab the same way a tab click would.
      local saved = type(self.data.ui) == "table" and type(self.data.ui.query) == "table" and self.data.ui.query or {}
      local base = { tab = saved.tab or "local", text = saved.text or "", texts = util.copy(saved.texts or {}) }
      M.switchTab(base, self.query.tab)
      q = util.copy(self.query)
      q.text = base.text
      q.texts = base.texts
    end
    self.send("ui-state", { query = q })
  end

  -- Any change to what is being browsed drops cached cards and starts at the top. A text
  -- change keeps the old cards on screen until the new result replaces them: in a large
  -- library a search takes a moment, and a blank grid on every keystroke reads as broken.
  function self.reset(keepCards)
    self.reqId = self.reqId + 1
    if keepCards and self.total > 0 then
      self.stale = true
    else
      self.stale = false
      self.cards = {}
      self.total = 0
    end
    self.loading = true
    self.persist()
    self.request(0, self.window.limit, true)
    changed("reset")
  end

  function self.setTab(tab)
    if not util.contains(M.TABS, tab) or not M.switchTab(self.query, tab) then
      return
    end
    self.draftText = nil
    self.reset()
  end

  -- Wallhaven searches run on submit, not per keystroke; the field's current text is kept
  -- here so Return, the Search button and Save this search use what was typed.
  function self.setDraft(text)
    self.draftText = text
  end

  function self.searchText()
    return self.draftText or self.query.text or ""
  end

  function self.submitSearch()
    self.setText(self.searchText())
  end

  function self.cycleTab(dir)
    local i = util.indexOf(M.CYCLE_TABS, self.query.tab) or 1
    local n = #M.CYCLE_TABS
    self.setTab(M.CYCLE_TABS[((i - 1 + dir) % n) + 1])
  end

  function self.setText(text)
    self.draftText = nil
    if text == self.query.text then
      return
    end
    self.query.text = text
    self.query.wh.like = nil
    self.reset(true)
  end

  function self.set(key, value)
    if self.query[key] == value then
      return
    end
    self.query[key] = value
    if key == "sort" and value == "random" then
      self.query.seed = util.randomToken(6)
    end
    -- A new order of the same items: the old order stays on screen until it arrives.
    self.reset(key == "sort")
  end

  function self.setWh(key, value)
    if self.query.wh[key] == value then
      return
    end
    self.query.wh[key] = value
    self.reset()
  end

  -- What the no-results empty state's "Clear filters" resets: the search text and every
  -- narrowing filter of the current tab, not sort order or purity.
  function self.hasFilters(opts)
    local q = self.query
    if (q.text or "") ~= "" and not (opts and opts.ignoreText) then
      return true
    end
    if q.tab == "wallhaven" then
      return q.wh.colors ~= nil or q.wh.like ~= nil
    end
    return (q.type or "") ~= "" or (q.orientation or "") ~= "" or (q.folder or "") ~= "" or q.hue ~= nil
  end

  -- fieldGen is part of the search fields' keys: the fields are uncontrolled, so only a new
  -- field shows the emptied text.
  self.fieldGen = 0
  function self.clearFilters()
    local q = self.query
    q.text = ""
    self.draftText = nil
    self.fieldGen = self.fieldGen + 1
    q.wh.colors, q.wh.like = nil, nil
    if q.tab ~= "wallhaven" then
      q.type, q.orientation, q.folder, q.hue = "", "", "", nil
    end
    self.reset()
  end

  function self.cardAt(i)
    return self.cards[i]
  end

  function self.findSimilar(card)
    if card == nil or card.kind ~= "wallhaven" then
      return
    end
    M.switchTab(self.query, "wallhaven")
    self.query.text = ""
    self.draftText = nil
    self.query.wh.like = card.whId
    self.reset()
  end

  -- Wallhaven's bot check answers `like:` searches with 403; the website still has them.
  function self.similarUrl()
    local id = self.query.tab == "wallhaven" and self.query.wh and self.query.wh.like
    if util.isValidId(id) then
      return "https://wallhaven.cc/search?q=like:" .. id
    end
    return nil
  end

  function self.filterHue(hue)
    if self.query.tab == "wallhaven" then
      self.setWh("colors", hue)
    else
      self.set("hue", hue)
    end
  end

  local function act(verb, card, extra)
    if card == nil then
      return
    end
    local args = { card = card }
    for k, v in pairs(extra or {}) do
      args[k] = v
    end
    self.send(verb, args)
  end

  function self.apply(card, output)
    act("apply-item", card, { output = output })
  end
  function self.favorite(card)
    if card then
      card.fav = not card.fav
    end
    act("favorite-item", card)
  end
  function self.pick(card)
    if card then
      card.pick = not card.pick
    end
    act("pick-item", card)
  end
  function self.keep(card)
    act("keep-item", card)
  end
  -- Takes a card out of the loaded list at once; the refreshed result from the core follows
  -- (report 11, S12: the card stayed about 2.4 s after x).
  local function dropCard(card)
    if card == nil or card.id == nil then
      return
    end
    for i = 1, self.total do
      local c = self.cards[i]
      if c ~= nil and c.id == card.id then
        for j = i, self.total - 1 do
          self.cards[j] = self.cards[j + 1]
        end
        self.cards[self.total] = nil
        self.total = self.total - 1
        changed("result")
        return
      end
    end
  end
  function self.never(card)
    act("never-item", card)
    if self.query.tab ~= "hidden" then
      dropCard(card)
    end
  end
  function self.unhide(card)
    act("unhide-item", card)
    if self.query.tab == "hidden" then
      dropCard(card)
    end
  end
  function self.reveal(card)
    act("reveal-item", card)
  end
  function self.openSource(card)
    act("open-source-item", card)
  end
  function self.crop(card, output)
    act("crop-item", card, { output = output })
  end
  function self.loadDetails(card)
    if card and card.kind == "wallhaven" and self.details[card.id] == nil then
      self.details[card.id] = { pending = true }
      self.send("details", { id = card.whId })
    end
  end

  function self.status()
    return self.data.status or {}
  end

  function self.feature(name)
    local deps = self.data.deps
    if type(deps) ~= "table" or type(deps.features) ~= "table" then
      return { ok = false }
    end
    return deps.features[name] or { ok = false }
  end

  function self.outputs()
    return self.status().outputs or {}
  end

  -- The name people see for a connector (Left, Right, Monitor 3 or the Monitor names
  -- setting); the connector itself when unknown.
  function self.outputLabel(name)
    for _, o in ipairs(self.outputs()) do
      if o.name == name then
        return o.label or name
      end
    end
    return name
  end

  function self.multiMonitor()
    return #self.outputs() > 1
  end

  return self
end

return M
