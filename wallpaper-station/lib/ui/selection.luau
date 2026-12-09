--!nonstrict
-- The grid's multi-selection, separate from the focused card. Either a set of cards, or
-- "all of this view except these", which covers items not loaded yet; the core resolves
-- that when an action runs.
local util = require("../util.luau")

local M = {}

function M.new()
  return { ids = {}, all = false, except = {}, anchor = nil }
end

function M.count(sel, total)
  if sel.all then
    return math.max(0, (total or 0) - util.count(sel.except))
  end
  return util.count(sel.ids)
end

function M.active(sel, total)
  return M.count(sel, total) > 0
end

function M.has(sel, card)
  if card == nil or card.id == nil then
    return false
  end
  if sel.all then
    return not sel.except[card.id]
  end
  return sel.ids[card.id] ~= nil
end

local function put(sel, card, on)
  if sel.all then
    sel.except[card.id] = (not on) and true or nil
  else
    sel.ids[card.id] = on and card or nil
  end
end

function M.toggle(sel, card, index)
  if card == nil or card.id == nil then
    return
  end
  put(sel, card, not M.has(sel, card))
  sel.anchor = index
end

-- Adds every loaded card from index a to b; cardAt(i) gives the card or nil.
function M.addRange(sel, cardAt, a, b)
  if a == nil or b == nil then
    return
  end
  for i = math.min(a, b), math.max(a, b) do
    local c = cardAt(i)
    if c and c.id then
      put(sel, c, true)
    end
  end
end

-- Select all; when everything is already selected, clear instead.
function M.toggleAll(sel)
  if sel.all and next(sel.except) == nil then
    M.clear(sel)
    return
  end
  sel.all = true
  sel.except = {}
  sel.ids = {}
end

function M.clear(sel)
  sel.ids = {}
  sel.all = false
  sel.except = {}
  sel.anchor = nil
end

-- The selected cards the grid knows (all of them, unless "select all" is on).
function M.knownCards(sel, cards, total)
  local out = {}
  if sel.all then
    for i = 1, total or 0 do
      local c = cards[i]
      if c and not sel.except[c.id] then
        table.insert(out, c)
      end
    end
  else
    -- The newest copy of each card: a stored card keeps the favorite and pick marks it had
    -- when it was selected.
    local fresh = {}
    for i = 1, total or 0 do
      local c = cards[i]
      if c and sel.ids[c.id] then
        fresh[c.id] = c
      end
    end
    for id, c in pairs(sel.ids) do
      if fresh[id] then
        sel.ids[id] = fresh[id]
      end
      table.insert(out, fresh[id] or c)
    end
    table.sort(out, function(a, b)
      return tostring(a.id) < tostring(b.id)
    end)
  end
  return out
end

-- The command for the core.
function M.payload(sel, query, action)
  if sel.all then
    return { action = action, all = true, query = util.deepCopy(query), except = util.copy(sel.except) }
  end
  local cards = {}
  for _, c in pairs(sel.ids) do
    table.insert(cards, c)
  end
  return { action = action, cards = cards }
end

-- Which bulk actions apply. In "select all" mode not every state is known, so both the
-- add and the remove form are offered.
function M.actions(sel, cards, total, tab, features)
  local known = M.knownCards(sel, cards, total)
  local anyFav, anyNotFav, anyPick, anyNotPick, anyLocal, anyRemote = false, false, false, false, false, false
  for _, c in ipairs(known) do
    anyFav = anyFav or c.fav == true
    anyNotFav = anyNotFav or c.fav ~= true
    anyPick = anyPick or c.pick == true
    anyNotPick = anyNotPick or c.pick ~= true
    anyLocal = anyLocal or c.kind == "local"
    anyRemote = anyRemote or (c.kind == "wallhaven" and c.savedPath == nil)
  end
  -- With every card of the view loaded, their states are known; otherwise offer both forms.
  local allLoaded = true
  for i = 1, total or 0 do
    allLoaded = allLoaded and cards[i] ~= nil
  end
  if sel.all and not allLoaded then
    anyFav, anyNotFav, anyPick, anyNotPick = true, true, true, true
    anyLocal = anyLocal or tab ~= "wallhaven"
    anyRemote = anyRemote or tab == "wallhaven"
  end
  local list = {}
  local function add(id, glyph, extra)
    local a = { id = id, glyph = glyph }
    for k, v in pairs(extra or {}) do
      a[k] = v
    end
    table.insert(list, a)
  end
  if anyNotFav then
    add("favorite-add", "heart")
  end
  if anyFav then
    add("favorite-remove", "heart-off")
  end
  if anyNotPick then
    add("pick-add", "pin")
  end
  if anyPick then
    add("pick-remove", "pinned-off")
  end
  if tab == "hidden" then
    add("unhide", "eye")
  else
    add("hide", "eye-off")
  end
  if anyRemote then
    add("download", "download")
  end
  if anyLocal then
    local trash = features and features.trash or { ok = false }
    local reason = nil
    if trash.ok ~= true then
      reason = "reason.no_gio"
    end
    add("trash", "trash", { enabled = trash.ok == true, reason = reason, danger = true })
  end
  return list
end

return M
