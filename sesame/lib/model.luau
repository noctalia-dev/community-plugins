--!nonstrict

local M = {}
local PREVIEW_CHARS = 120
M.MAX_TEXT_BYTES = 65536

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
  local line = trim((text:gsub("[%z\1-\31\127]+", " "):gsub("%s+", " ")))
  local limit = maxChars or PREVIEW_CHARS
  return cut(line, limit) .. (#line > limit and "..." or "")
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

function M.parse_entry(stdout)
  local text = (type(stdout) == "string" and stdout or ""):gsub("\r\n", "\n")
  local password, body, plain = "", "", false
  local start = text:find("^%-%-%-\n") and 5
  if start then
    body = text:sub(start)
  else
    start = text:find("\n%-%-%-\n", 1, false)
    if start then
      password = text:sub(1, start - 1)
      body = text:sub(start + 5)
    else
      local tail = text:find("\n%-%-%-$", 1, false)
      if tail then
        password = text:sub(1, tail - 1)
      else
        plain = true
        password = text:match("^([^\n]*)") or ""
      end
    end
  end
  password = password:gsub("\n+$", "")

  local fields, index = {}, {}
  for line in body:gmatch("[^\n]+") do
    line = line:gsub("\r$", "")
    if line:match("^%s*$") == nil and line:match("^%s*#") == nil then
      local key, value = line:match("^([^:\n]-):(.*)$")
      key = key ~= nil and trim(key) or nil
      if key ~= nil and key ~= "" then
        value = unquote(value)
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
  end
  return { password = password, fields = fields, plain = plain }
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
  local text = (type(raw) == "string" and raw or ""):gsub("\r\n", "\n")
  local line = key .. ": " .. yaml_scalar(value)
  local has_body = text:match("\n%-%-%-\n") ~= nil or text:match("^%-%-%-\n") ~= nil
  text = text:gsub("\n+$", "")
  if has_body then return text .. "\n" .. line .. "\n" end
  return text .. "\n---\n" .. line .. "\n"
end

local function split_lines(text)
  local lines = {}
  for line in text:gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
  if text:sub(-1) ~= "\n" then lines[#lines + 1] = text:match("([^\n]*)$") end
  return lines
end

local function body_of(text)
  local start
  if text:match("^%-%-%-\n") then
    start = 5
  else
    local separator = text:find("\n%-%-%-\n", 1, false)
    if separator then start = separator + 5 end
  end
  if start == nil then return nil, nil end
  return text:sub(1, start - 1), text:sub(start)
end

local function join_body(lines, body)
  local text = table.concat(lines, "\n")
  if #lines > 0 and body:sub(-1) == "\n" then text = text .. "\n" end
  return text
end

local function find_last_field(lines, key)
  local wanted = key:lower()
  for i = #lines, 1, -1 do
    local found = lines[i]:match("^%s*([%w_%.%-]+)%s*:%s*")
    if found ~= nil and found:lower() == wanted then return i, lines[i]:match("^(%s*)") or "" end
  end
end

function M.set_field(raw, old_key, key, value)
  local text = (type(raw) == "string" and raw or ""):gsub("\r\n", "\n")
  local head, body = body_of(text)
  if head == nil or type(old_key) ~= "string" then return M.append_field(text, key, value) end
  local lines = split_lines(body)
  local at, indent = find_last_field(lines, old_key)
  if at == nil then return M.append_field(text, key, value) end
  lines[at] = indent .. key .. ": " .. yaml_scalar(value)
  return head .. join_body(lines, body)
end

function M.delete_field(raw, key)
  local text = (type(raw) == "string" and raw or ""):gsub("\r\n", "\n")
  if type(key) ~= "string" then return text end
  local head, body = body_of(text)
  if head == nil then return text end
  local lines = split_lines(body)
  local at = find_last_field(lines, key)
  if at == nil then return text end
  table.remove(lines, at)
  return head .. join_body(lines, body)
end

function M.set_password(raw, password)
  local text = (type(raw) == "string" and raw or ""):gsub("\r\n", "\n")
  local value = tostring(password or "")
  if text:match("^%-%-%-\n") then return value .. "\n" .. text end
  local separator = text:find("\n%-%-%-\n", 1, false)
  if separator then return value .. text:sub(separator) end
  local tail = text:find("\n%-%-%-$", 1, false)
  if tail then return value .. text:sub(tail) end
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
  return {
    id = "clip:" .. tostring(ts) .. ":" .. tostring(M.hash(text)),
    source = "clip",
    kind = "text",
    title = M.preview(text),
    subtitle = "",
    ts = ts,
    payload = { text = text },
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
  local count = 1
  for _ in text:gmatch("\n") do count = count + 1 end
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
    if item.payload then consider(item, item.payload.text) end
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
