--!nonstrict
-- Export of NoteCards to .txt files: file names, content and the writer.
-- No requires: the host table (`nc`) arrives as an argument.
--
-- The host offers no exclusive create: writeFile opens with O_TRUNC
-- (noctalia-v5 v5.7.0, luau_host.cpp:1391-1410) and renameFile is
-- std::filesystem::rename (1484-1506), which replaces an existing target on
-- POSIX. The writer therefore rechecks fileExists just before each rename,
-- which narrows the race with another program but cannot close it.
local M = {}

M.MAX_BASE_BYTES = 100
local MAX_ATTEMPTS = 1000

-- Cuts at `max` bytes without splitting a UTF-8 character.
local function cutUtf8(s, max)
  if #s <= max then
    return s
  end
  local cut = max
  while cut > 0 do
    local byte = s:byte(cut + 1)
    if byte < 0x80 or byte >= 0xC0 then
      break
    end
    cut -= 1
  end
  return s:sub(1, cut)
end

local function clean(text)
  -- line breaks and tabs are spacing; every other control byte is hostile
  local out = text:gsub("[\t\n\r\v\f]", " ")
  out = out:gsub('[/\\:*?"<>|%c]', "_")
  out = out:gsub("%s+", " ")
  out = out:gsub("^[%.%s]+", "")
  return out
end

local function trimEnd(s)
  return (s:gsub("%s+$", ""))
end

-- A safe file base name (no extension) from a card title. Replaces
-- / \ : * ? " < > | and control characters, collapses whitespace, trims,
-- strips leading dots, caps at MAX_BASE_BYTES bytes on a UTF-8 boundary, and
-- falls back (cleaned the same way, "note" when still empty) when nothing is left.
function M.fileBase(title, fallback)
  local base = trimEnd(cutUtf8(clean(title), M.MAX_BASE_BYTES))
  if base ~= "" then
    return base
  end
  base = trimEnd(cutUtf8(clean(fallback or ""), M.MAX_BASE_BYTES))
  if base ~= "" then
    return base
  end
  return "note"
end

-- base.txt, base-2.txt, base-3.txt ... : the first name that is neither in
-- `taken` (the names of the current batch) nor on disk (`exists(name)`).
-- `memo` (optional, one per batch: { next = {} }) remembers where each base's
-- search got to. A name passed over was taken or on disk, so a later search
-- for the same base starts there instead of at 1, which keeps a batch of
-- equal titles linear in the cards plus the files already on disk.
function M.uniqueName(base, taken, exists, memo)
  local n = memo and memo.next[base] or 1
  local name = n == 1 and base .. ".txt" or base .. "-" .. n .. ".txt"
  while taken[name] or exists(name) do
    n += 1
    name = base .. "-" .. n .. ".txt"
  end
  if memo then
    memo.next[base] = n
  end
  return name
end

-- The file content: title, a blank line, body.
function M.exportText(title, body)
  return title .. "\n\n" .. body
end

local function writeOne(nc, dir, item, taken, memo)
  local function exists(name)
    return nc.fileExists(dir .. "/" .. name)
  end
  local base = M.fileBase(item.title, item.fallback)
  local name = M.uniqueName(base, taken, exists, memo)
  local tmp = dir .. "/." .. name .. ".tmp"
  local ok, err = nc.writeFile(tmp, M.exportText(item.title, item.body))
  if not ok then
    nc.removeFile(tmp)
    return nil, err
  end
  -- recheck right before the rename: a file that appeared meanwhile moves us on
  for _ = 1, MAX_ATTEMPTS do
    if not exists(name) then
      break
    end
    taken[name] = true
    name = M.uniqueName(base, taken, exists, memo)
  end
  ok, err = nc.renameFile(tmp, dir .. "/" .. name)
  if not ok then
    nc.removeFile(tmp)
    return nil, err
  end
  taken[name] = true
  return name
end

local Batch = {}
Batch.__index = Batch

-- A batch written in slices. Creates `dir` if needed. `taken`, the name memo
-- and the position in `items` live in the batch, so the names stay unique and
-- the search stays linear across slices. Returns the batch, or (nil, err) when
-- the folder cannot be created.
-- items: { { title, body, fallback }, ... }
function M.begin(nc, dir, items)
  local ok, err = nc.mkdirAll(dir)
  if not ok then
    return nil, tostring(err)
  end
  return setmetatable({
    nc = nc,
    dir = dir,
    items = items,
    index = 0,
    names = {},
    failed = 0,
    taken = {},
    memo = { next = {} },
  }, Batch)
end

-- Writes up to `limit` more items, each to its own .txt; one failed file never
-- stops the others. Returns true once every item has been handled.
function Batch:step(limit)
  local last = math.min(self.index + limit, #self.items)
  while self.index < last do
    self.index += 1
    local name = writeOne(self.nc, self.dir, self.items[self.index], self.taken, self.memo)
    if name == nil then
      self.failed += 1
    else
      table.insert(self.names, name)
    end
  end
  return self.index >= #self.items
end

-- The whole batch in one call. Returns ({ names, failed }) or (nil, err) when
-- the folder cannot be created.
function M.writeAll(nc, dir, items)
  local batch, err = M.begin(nc, dir, items)
  if batch == nil then
    return nil, err
  end
  batch:step(#items)
  return { names = batch.names, failed = batch.failed }
end

return M
