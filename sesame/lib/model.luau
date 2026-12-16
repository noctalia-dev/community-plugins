--!nonstrict

local M = {}
local PREVIEW_CHARS = 120
local SEARCH_BYTES = 512
M.MAX_TEXT_BYTES = 65536
local field_ranges

local function trim(text) return (text:gsub("^%s+", ""):gsub("%s+$", "")) end

function M.hash(text)
  local h = 5381
  for i = 1, #text do h = (h * 33 + string.byte(text, i)) % 4294967296 end
  return h
end

local function cut(text, max)
  if max == nil or #text <= max then return text end
  if utf8 and utf8.offset then
    local boundary = utf8.offset(text, max + 1)
    if boundary then return text:sub(1, boundary - 1) end
  end
  return text:sub(1, max)
end

function M.preview(text, maxChars)
  if type(text) ~= "string" then return "" end
  local limit = maxChars or PREVIEW_CHARS
  local sample = text:sub(1, math.max(limit * 8, 1024))
  local line = trim((sample:gsub("[%z\1-\31\127]+", " "):gsub("%s+", " ")))
  local more = #text > #sample or #line > limit
  return cut(line, limit) .. (more and "..." or "")
end

function M.parse_list(stdout)
  local names = {}
  if type(stdout) ~= "string" then return names end
  for line in stdout:gmatch("[^\r\n]+") do
    local name = trim(line)
    if name ~= "" and name:sub(1, 1) ~= "#" then names[#names + 1] = name end
  end
  return names
end

local function unquote(value)
  value = trim(value)
  if #value >= 2 then
    local first = value:sub(1, 1)
    if (first == '"' or first == "'") and value:sub(-1) == first then
      value = value:sub(2, -2)
      if first == '"' then value = value:gsub('\\"', '"'):gsub("\\\\", "\\") end
    end
  end
  return value
end

local function yaml_scalar(value)
  local text = tostring(value or "")
  local quote = text == "" or text:find('[%s:#%[%]%{%},&%*!|>"\']') ~= nil or text:find("[\128-\255]") ~= nil
  if quote then return '"' .. text:gsub("\\", "\\\\"):gsub('"', '\\"') .. '"' end
  return text
end

function M.split_entry(raw)
  local text = (type(raw) == "string" and raw or ""):gsub("\r\n", "\n")
  local split = { raw = text, password = "", body = "", plain = false, marker = "plain", head = text }
  if text == "" then
    split.plain = true
    return split
  end
  if text == "---" then
    split.password, split.marker, split.plain, split.head = "---", "bare", true, "---"
    return split
  end
  if text:match("^%-%-%-\n") then
    split.body, split.marker, split.head = text:sub(5), "leading", "---\n"
    return split
  end
  local separator = text:find("\n%-%-%-\n", 1, false)
  if separator then
    split.password = text:sub(1, separator - 1):gsub("\n+$", "")
    split.body = text:sub(separator + 5)
    split.marker, split.head = "separator", text:sub(1, separator + 4)
    return split
  end
  local trailing = text:find("\n%-%-%-$", 1, false)
  if trailing then
    split.password = text:sub(1, trailing - 1):gsub("\n+$", "")
    split.marker, split.head = "trailing", text:sub(1, trailing + 3)
    return split
  end
  split.plain = true
  local newline = text:find("\n", 1, true)
  if newline then
    split.password = text:sub(1, newline - 1)
    split.body = text:sub(newline + 1)
    split.head = text:sub(1, newline)
  else
    split.password = text
    split.head = text
  end
  return split
end

function M.parse_entry(stdout)
  local split = M.split_entry(stdout)
  local body = split.plain and "" or split.body
  local fields, index = {}, {}
  local _, ranges = field_ranges(body)
  for _, range in ipairs(ranges) do
    local key = trim(range.key)
    if key ~= "" then
      local value = unquote(range.value)
      local lower = key:lower()
      local position = index[lower]
      if position ~= nil then
        fields[position].key = key
        fields[position].value = value
      else
        fields[#fields + 1] = { key = key, value = value }
        index[lower] = #fields
      end
    end
  end
  return { password = split.password, fields = fields, plain = split.plain }
end

function M.field_by_key(fields, key)
  if type(key) ~= "string" then return nil end
  local wanted = key:lower()
  for _, field in ipairs(fields or {}) do
    if field.key:lower() == wanted then return field.value end
  end
end

local function yaml_lines(fields)
  local lines = {}
  for _, field in ipairs(fields or {}) do
    if type(field.key) == "string" and field.key ~= "" then
      lines[#lines + 1] = field.key .. ": " .. yaml_scalar(field.value)
    end
  end
  return lines
end

function M.build_entry(password, fields)
  local lines = yaml_lines(fields)
  if #lines == 0 then return password or "" end
  return (password or "") .. "\n---\n" .. table.concat(lines, "\n") .. "\n"
end

function M.append_field(raw, key, value)
  local split = M.split_entry(raw)
  local line = key .. ": " .. yaml_scalar(value)
  if split.raw == "" then return "---\n" .. line .. "\n" end
  if split.marker ~= "plain" then
    return split.raw .. (split.raw:sub(-1) == "\n" and "" or "\n") .. line .. "\n"
  end
  if split.head:sub(-1) ~= "\n" then return split.head .. "\n---\n" .. line .. "\n" end
  local body = split.body
  local tail = (body == "" or body:sub(-1) == "\n") and "" or "\n"
  return split.head .. "---\n" .. body .. tail .. line .. "\n"
end

local function split_lines(text)
  local lines = {}
  for line in text:gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
  if text:sub(-1) ~= "\n" then lines[#lines + 1] = text:match("([^\n]*)$") end
  return lines
end

local function join_body(lines, body)
  local text = table.concat(lines, "\n")
  if #lines > 0 and body:sub(-1) == "\n" then text = text .. "\n" end
  return text
end

local function field_line(line)
  if line:match("^%s*#") then return nil end
  local indent, raw_key = line:match("^(%s*)([^:%s][^:]*):")
  if raw_key == nil then return nil end
  local key = trim(raw_key)
  if key == "" then return nil end
  return key, indent
end

local function leading_space(line)
  return line:match("^(%s*)") or ""
end

local function is_block_scalar(value)
  return value ~= nil and value:match("^%s*[|>][%-+]?%s*$") ~= nil
end

local function continuation_end(lines, at, indent)
  local last = at
  local i = at + 1
  while i <= #lines do
    local line = lines[i]
    if line:match("^%s*$") then
      last = i
    elseif #leading_space(line) > #indent then
      last = i
    else
      break
    end
    i = i + 1
  end
  return last
end

field_ranges = function(body)
  local lines = split_lines(body)
  local ranges = {}
  local i = 1
  while i <= #lines do
    local line = lines[i]
    local key, indent = field_line(line)
    if key ~= nil then
      local value = line:match("^%s*[^:%s][^:]*:(.*)$") or ""
      local stop = i
      if is_block_scalar(value) then stop = continuation_end(lines, i, indent) end
      ranges[#ranges + 1] = { key = key, value = value, indent = indent, first = i, last = stop }
      i = stop + 1
    else
      i = i + 1
    end
  end
  return lines, ranges
end

function M.field_in_entry(raw, key, ignore)
  if type(key) ~= "string" then return false end
  local split = M.split_entry(raw)
  local wanted = key:lower()
  local skip = type(ignore) == "string" and ignore:lower() or nil
  local _, ranges = field_ranges(split.body)
  for _, range in ipairs(ranges) do
    local name = range.key:lower()
    if name == wanted and (skip == nil or name ~= skip) then return true end
  end
  return false
end

local function last_range(ranges, key)
  local wanted = key:lower()
  for i = #ranges, 1, -1 do
    if ranges[i].key:lower() == wanted then return ranges[i] end
  end
end

function M.set_field(raw, old_key, key, value)
  local split = M.split_entry(raw)
  if split.plain or type(old_key) ~= "string" then return nil, "missing" end
  local lines, ranges = field_ranges(split.body)
  local range = last_range(ranges, old_key)
  if range == nil then return nil, "missing" end
  for i = range.last, range.first + 1, -1 do table.remove(lines, i) end
  lines[range.first] = range.indent .. key .. ": " .. yaml_scalar(value)
  return split.head .. join_body(lines, split.body)
end

function M.delete_field(raw, key)
  local split = M.split_entry(raw)
  if split.plain or type(key) ~= "string" then return nil, "missing" end
  local lines, ranges = field_ranges(split.body)
  local wanted = key:lower()
  local removed = false
  for i = #ranges, 1, -1 do
    local range = ranges[i]
    if range.key:lower() == wanted then
      for j = range.last, range.first, -1 do table.remove(lines, j) end
      removed = true
    end
  end
  if not removed then return nil, "missing" end
  return split.head .. join_body(lines, split.body)
end

function M.set_password(raw, password)
  local split = M.split_entry(raw)
  local value = tostring(password or "")
  if split.marker == "leading" then return value .. "\n" .. split.raw end
  if split.marker == "bare" then return value .. "\n---" end
  local newline = split.raw:find("\n", 1, true)
  if newline then return value .. split.raw:sub(newline) end
  return value
end

local function folder_of(name)
  return name:match("^(.*)/[^/]+$") or ""
end

function M.secret_item(name, fields)
  local username = fields ~= nil and M.field_by_key(fields, "username") or nil
  return {
    id = "secret:" .. name,
    source = "secret",
    kind = "secret",
    title = name,
    subtitle = folder_of(name),
    username = username,
    search = username ~= nil and (name .. " " .. username) or name,
    payload = { name = name },
  }
end

function M.text_item(text, ts)
  local body = type(text) == "string" and text or ""
  local sample = body:sub(1, 1024)
  return {
    id = "clip:" .. tostring(ts) .. ":" .. tostring(#body) .. ":" .. tostring(M.hash(sample)),
    source = "clip",
    kind = "text",
    title = M.preview(body),
    subtitle = "",
    ts = ts,
    payload = { text = body },
  }
end

function M.image_item(image, ts)
  return {
    id = "img:" .. tostring(image.hash),
    source = "clip",
    kind = "image",
    title = "",
    subtitle = "",
    keywords = "image picture screenshot 图片 截图",
    ts = ts,
    image = image,
    payload = { image = image },
  }
end

function M.age(ts, now)
  if type(ts) ~= "number" then return nil end
  local seconds = math.max(0, math.floor((now - ts) / 1000))
  if seconds < 60 then return { key = "now", count = 0 } end
  if seconds < 3600 then return { key = "minutes", count = math.floor(seconds / 60) } end
  local hours = math.floor(seconds / 3600)
  if hours < 48 then return { key = "hours", count = hours } end
  return { key = "days", count = math.floor(hours / 24) }
end

function M.truncate(text, maxChars)
  if type(text) ~= "string" then return "" end
  return cut(text, maxChars)
end

function M.size_label(bytes)
  local value = tonumber(bytes) or 0
  if value < 1024 then return tostring(math.floor(value)) .. " B" end
  if value < 1024 * 1024 then return string.format("%.1f KB", value / 1024) end
  return string.format("%.1f MB", value / (1024 * 1024))
end

function M.line_count(text)
  if type(text) ~= "string" or text == "" then return 0 end
  local sample = text:sub(1, 8192)
  local count = 1
  for _ in sample:gmatch("\n") do count = count + 1 end
  return count
end

local function better(a, b)
  local ap, bp = a.pinned == true, b.pinned == true
  if ap ~= bp then return ap end
  local ats, bts = a.ts or 0, b.ts or 0
  if ats ~= bts then return ats > bts end
  if a.title ~= b.title then return a.title < b.title end
  return a.id < b.id
end

function M.sort_pinned(items)
  local out = {}
  for i, item in ipairs(items or {}) do out[i] = item end
  table.sort(out, better)
  return out
end

function M.filter(items, query, score, limit)
  local max = limit or 100
  local text = trim(query or "")
  local out = {}
  if text == "" then
    for i = 1, math.min(#(items or {}), max) do out[i] = items[i] end
    return out
  end

  local best = {}
  local function consider(item, haystack)
    if type(haystack) ~= "string" or haystack == "" then return end
    local value = score(text, haystack)
    if value == nil then return end
    local current = best[item.id]
    if current == nil or value > current.score then best[item.id] = { item = item, score = value } end
  end
  for _, item in ipairs(items or {}) do
    consider(item, item.title)
    consider(item, item.subtitle)
    consider(item, item.search)
    consider(item, item.keywords)
    if item.payload and type(item.payload.text) == "string" then
      consider(item, item.payload.text:sub(1, SEARCH_BYTES))
    end
  end

  local ranked = {}
  for _, entry in pairs(best) do ranked[#ranked + 1] = entry end
  table.sort(ranked, function(a, b)
    local ap, bp = a.item.pinned == true, b.item.pinned == true
    if ap ~= bp then return ap end
    if a.score ~= b.score then return a.score > b.score end
    return better(a.item, b.item)
  end)
  for i = 1, math.min(#ranked, max) do out[i] = ranked[i].item end
  return out
end

return M
