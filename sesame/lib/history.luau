--!nonstrict

local model = require("./model.luau")

local M = {}
M.MAX_TEXT_BYTES = model.MAX_TEXT_BYTES
M.MAX_NEW_TEXT_BYTES = 16384

function M.index_of(history, match)
  for i, entry in ipairs(history) do
    if match(entry) then return i end
  end
end

function M.drop(history, index)
  return table.remove(history, index)
end

function M.trim(history, limit, image_limit, protect_first)
  local dropped = {}
  local function drop_last(predicate)
    for i = #history, 1, -1 do
      if not (protect_first == true and i == 1) and predicate(history[i]) then
        dropped[#dropped + 1] = table.remove(history, i)
        return true
      end
    end
    return false
  end
  while #history > limit and drop_last(function(entry) return entry.pinned ~= true end) do end
  local images = 0
  for _, entry in ipairs(history) do
    if entry.image ~= nil then images = images + 1 end
  end
  while images > image_limit and drop_last(function(entry) return entry.image ~= nil and entry.pinned ~= true end) do
    images = images - 1
  end
  return dropped
end

local function valid_row(row)
  return type(row) == "table"
    and type(row.text) == "string" and row.text ~= ""
    and #row.text <= M.MAX_TEXT_BYTES
    and type(row.ts) == "number"
end

function M.valid_rows(rows)
  if type(rows) ~= "table" then return false end
  if next(rows) ~= nil and rows[1] == nil then return false end
  for _, entry in ipairs(rows) do
    if not valid_row(entry) then return false end
  end
  return true
end

function M.accepts_text(text)
  return type(text) == "string" and text ~= ""
    and #text <= M.MAX_NEW_TEXT_BYTES
    and text:match("^%s*$") == nil
end

function M.merge(history, rows, limit, image_limit)
  if type(rows) ~= "table" then return {} end
  local seen = {}
  for _, entry in ipairs(history) do
    if entry.text ~= nil then seen[entry.text] = true end
  end
  for _, row in ipairs(rows) do
    if valid_row(row) and row.text:match("^%s*$") == nil and not seen[row.text] then
      history[#history + 1] = { text = row.text, ts = row.ts, pinned = row.pinned == true or nil }
      seen[row.text] = true
    end
  end
  return M.trim(history, limit, image_limit)
end

function M.push_text(history, text, ts, limit, image_limit)
  if not M.accepts_text(text) then return nil end
  local index = M.index_of(history, function(entry) return entry.text == text end)
  local pinned = index ~= nil and history[index].pinned == true
  if index ~= nil then table.remove(history, index) end
  local entry = { text = text, ts = ts, pinned = pinned or nil }
  table.insert(history, 1, entry)
  return entry, M.trim(history, limit, image_limit, true)
end

function M.push_image(history, image, ts, limit, image_limit)
  if type(image) ~= "table" or type(image.hash) ~= "string" then return nil end
  local index = M.index_of(history, function(entry) return entry.image ~= nil and entry.image.hash == image.hash end)
  local pinned = index ~= nil and history[index].pinned == true
  if index ~= nil then table.remove(history, index) end
  local entry = { image = image, ts = ts, pinned = pinned or nil }
  table.insert(history, 1, entry)
  return entry, M.trim(history, limit, image_limit, true)
end

function M.pin(history, index, pinned)
  if history[index] == nil then return end
  history[index].pinned = pinned == true or nil
end

function M.publish(history)
  local copy = {}
  for i, entry in ipairs(history) do
    if entry.image ~= nil then
      local image = entry.image
      copy[i] = {
        ts = entry.ts,
        image = { hash = image.hash, path = image.path, size = image.size, ext = image.ext, width = image.width, height = image.height },
      }
    else
      copy[i] = { text = entry.text, ts = entry.ts }
    end
    if entry.pinned == true then copy[i].pinned = true end
  end
  return copy
end

function M.rows(history)
  local rows = {}
  for _, entry in ipairs(history) do
    if entry.text ~= nil then
      rows[#rows + 1] = { text = entry.text, ts = entry.ts, pinned = entry.pinned == true or nil }
    end
  end
  return rows
end

return M
