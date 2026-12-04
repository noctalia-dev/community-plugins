--!nonstrict
local util = require("./util.luau")
local rotation = require("./rotation.luau")

local M = {}

-- New source kinds (Unsplash, Reddit, daily images) plug in here: an id scheme, a label,
-- and a candidates() that returns item refs from a local index or a fetched pool.
M.KINDS = { "folder", "wallhaven_search", "wallhaven_collection", "picks" }

function M.folderId(path)
  return "folder:" .. util.hash(path)
end

function M.newFolder(path, recursive)
  return { id = M.folderId(path), kind = "folder", path = path, recursive = recursive ~= false, enabled = true, weight = 50 }
end

local CATEGORY_NAMES = { "general", "anime", "people" }

-- A readable label for a saved search, so several can be told apart: "mountain · Toplist 1M",
-- "Latest · Anime · 21x9" or "Toplist 1M · #660000".
function M.describeSearch(search)
  search = search or {}
  local parts = {}
  local q = util.trim(tostring(search.query or ""))
  if q ~= "" then
    table.insert(parts, q)
  end
  local sort = util.tr("whsort." .. tostring(search.sorting or "toplist"))
  if (search.sorting or "toplist") == "toplist" and search.topRange then
    sort = sort .. " " .. tostring(search.topRange)
  end
  table.insert(parts, sort)
  local cats = tostring(search.categories or "111")
  if cats ~= "111" and #cats == 3 then
    local names = {}
    for i = 1, 3 do
      if string.sub(cats, i, i) == "1" then
        table.insert(names, util.tr("category." .. CATEGORY_NAMES[i]))
      end
    end
    table.insert(parts, table.concat(names, ", "))
  end
  if search.ratios and search.ratios ~= "" then
    table.insert(parts, search.ratios)
  end
  if search.colors and search.colors ~= "" then
    table.insert(parts, "#" .. search.colors)
  end
  return table.concat(parts, " · ")
end

function M.newSearch(search)
  local hasName = search.name ~= nil and search.name ~= "" and search.name ~= "Wallhaven"
  return {
    id = "search:" .. util.hash((search.name or "") .. "|" .. (search.query or "") .. "|" .. tostring(util.nowMs())),
    kind = "wallhaven_search", name = hasName and search.name or M.describeSearch(search), search = search,
    enabled = true, weight = 50,
  }
end

function M.newCollection(user, collectionId, label)
  return {
    id = "collection:" .. tostring(user) .. ":" .. tostring(collectionId), kind = "wallhaven_collection",
    user = user, collectionId = collectionId, name = label or tostring(collectionId), enabled = true, weight = 50,
  }
end

function M.newPicks()
  return { id = "picks", kind = "picks", name = "Picks", enabled = false, weight = 50 }
end

-- Keeps exactly one folder source per configured library folder (switches preserved) and a
-- single Picks source; other kinds are left alone.
function M.sync(sources, folders, recursive)
  local wanted = {}
  for _, f in ipairs(folders) do
    wanted[M.folderId(f)] = f
  end
  local out, have, hasPicks = {}, {}, false
  for _, s in ipairs(sources or {}) do
    if s.kind == "folder" then
      if wanted[s.id] and not have[s.id] then
        have[s.id] = true
        table.insert(out, s)
      end
    elseif s.kind == "picks" then
      if not hasPicks then
        hasPicks = true
        table.insert(out, s)
      end
    else
      table.insert(out, s)
    end
  end
  for _, f in ipairs(folders) do
    local id = M.folderId(f)
    if not have[id] then
      table.insert(out, M.newFolder(f, recursive))
    end
  end
  if not hasPicks then
    table.insert(out, M.newPicks())
  end
  return out
end

function M.find(sources, id)
  for i, s in ipairs(sources) do
    if s.id == id then
      return s, i
    end
  end
  return nil
end

function M.label(src)
  if src.kind == "folder" then
    return util.basename(src.path)
  end
  return src.name or src.id
end

function M.itemFromLocal(it)
  return {
    id = it.path, kind = "local", path = it.path, width = it.width, height = it.height,
    gif = it.gif == true, color = it.color, thumb = it.thumb, size = it.size, mtime = it.mtime,
  }
end

local function inFolder(path, folder, recursive)
  if recursive then
    return util.startsWith(path, folder .. "/")
  end
  return util.dirname(path) == folder
end

-- ctx: library (items), never (set), includeGifs, purity (rotation purity setting),
-- pools (source id -> list of wallhaven item refs), picks (list of item refs).
-- Folder candidates are the library items themselves, not copies: their size arrives
-- later (with the thumbnail), and a stale copy without it scored a portrait image like a
-- landscape one. M.refFor turns one into an item ref when it is picked. step(cost) lets a
-- job yield (see util.newJobs).
function M.candidates(src, ctx, step)
  step = step or function() end
  local out = {}
  if src.kind == "folder" then
    local prefix = src.path .. "/"
    for j, it in ipairs(ctx.libraryItems or {}) do
      if j % 32 == 0 then
        step(32 * 10)
      end
      local inside
      if src.recursive then
        inside = string.sub(it.path, 1, #prefix) == prefix
      else
        inside = inFolder(it.path, src.path, false)
      end
      if inside and not (ctx.never and ctx.never[it.path]) and (ctx.includeGifs ~= false or not it.gif) then
        table.insert(out, it)
      end
    end
  elseif src.kind == "picks" then
    for _, ref in ipairs(ctx.picks or {}) do
      local kindOk = ctx.picksKind == nil or (ctx.picksKind == "wallhaven") == (ref.kind == "wallhaven")
      if kindOk and not (ctx.never and ctx.never[ref.id]) and (ctx.includeGifs ~= false or not ref.gif)
        and rotation.purityAllowed(ctx.purity, ref.purity) then
        table.insert(out, ref)
      end
    end
  else
    for _, ref in ipairs((ctx.pools or {})[src.id] or {}) do
      if not (ctx.never and ctx.never[ref.id]) and (ctx.includeGifs ~= false or not ref.gif)
        and rotation.purityAllowed(ctx.purity, ref.purity) then
        table.insert(out, ref)
      end
    end
  end
  return out
end

-- Candidates are item refs, except folder candidates, which are library items.
function M.refFor(candidate)
  if candidate.kind == nil and candidate.id == nil then
    return M.itemFromLocal(candidate)
  end
  return candidate
end

function M.needsNetwork(src)
  return src.kind == "wallhaven_search" or src.kind == "wallhaven_collection"
end

return M
