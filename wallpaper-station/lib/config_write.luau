--!nonstrict
-- Writes plugin settings through Noctalia's documented `config-set` IPC. Plugins have no
-- API for this. Noctalia parses `path=value` as one TOML document and deep-merges it, so one
-- inline table writes every staged setting in a single commit and a single reload.
local manifest = require("./manifest.luau")

local M = {}

M.PLUGIN_ID = "ashmitw/wallpaper-station"
M.PATH = 'plugin_settings."' .. M.PLUGIN_ID .. '"'

function M.tomlString(s)
  s = tostring(s)
  s = string.gsub(s, "\\", "\\\\")
  s = string.gsub(s, '"', '\\"')
  s = string.gsub(s, "[%c]", function(c)
    local b = string.byte(c)
    if c == "\n" then
      return "\\n"
    elseif c == "\t" then
      return "\\t"
    elseif c == "\r" then
      return "\\r"
    end
    return string.format("\\u%04X", b)
  end)
  return '"' .. s .. '"'
end

local function isInt(n)
  return type(n) == "number" and n == math.floor(n) and n > -2 ^ 53 and n < 2 ^ 53
end

-- The value checked against the setting's type and range, or nil and an error key.
function M.check(spec, value)
  if spec == nil then
    return nil, "settings.error.unknown"
  end
  local t = spec.type
  if t == "bool" then
    if type(value) ~= "boolean" then
      return nil, "settings.error.type"
    end
    return value
  elseif t == "int" or t == "double" then
    local n = tonumber(value)
    if n == nil or n ~= n then
      return nil, "settings.error.number"
    end
    if t == "int" and not isInt(n) then
      return nil, "settings.error.whole"
    end
    if (spec.min ~= nil and n < spec.min) or (spec.max ~= nil and n > spec.max) then
      return nil, "settings.error.range"
    end
    return n
  elseif t == "select" then
    for _, o in ipairs(spec.options or {}) do
      if o.value == value then
        return value
      end
    end
    return nil, "settings.error.option"
  elseif t == "string_list" then
    if type(value) ~= "table" then
      return nil, "settings.error.type"
    end
    local out = {}
    for _, v in ipairs(value) do
      if type(v) ~= "string" then
        return nil, "settings.error.type"
      end
      table.insert(out, v)
    end
    return out
  elseif t == "string" or t == "folder" or t == "file" then
    if type(value) ~= "string" then
      return nil, "settings.error.type"
    end
    return value
  end
  return nil, "settings.error.type"
end

function M.encode(spec, value)
  local t = spec.type
  if t == "bool" then
    return value and "true" or "false"
  elseif t == "int" then
    return string.format("%d", value)
  elseif t == "double" then
    local s = string.format("%.6g", value)
    if not string.find(s, "[%.eEn]") then
      s = s .. ".0"
    end
    return s
  elseif t == "string_list" then
    local parts = {}
    for _, v in ipairs(value) do
      table.insert(parts, M.tomlString(v))
    end
    return "[" .. table.concat(parts, ", ") .. "]"
  end
  return M.tomlString(value)
end

local function same(a, b)
  if type(a) == "number" and type(b) == "number" then
    return math.abs(a - b) < 1e-9
  end
  if type(a) == "table" and type(b) == "table" then
    if #a ~= #b then
      return false
    end
    for i = 1, #a do
      if a[i] ~= b[i] then
        return false
      end
    end
    return true
  end
  return a == b
end
M.same = same

-- values: { key = value }. current(key) gives the value in effect. Returns the TOML inline
-- table of the keys that change (nil when none), the checked values, and a list of
-- { key, error } for values that were refused.
-- Secret settings (the API key) are never written here: config-set takes the value as a
-- command-line argument, which other local processes can read while it runs. They are
-- entered in Noctalia's own settings page instead.
function M.delta(values, current)
  local specs = manifest.byKey()
  local keys = {}
  for k in pairs(values or {}) do
    if not (specs[k] and specs[k].secret) then
      table.insert(keys, k)
    end
  end
  table.sort(keys)
  local parts, checked, refused = {}, {}, {}
  for _, k in ipairs(keys) do
    local spec = specs[k]
    local v, err = M.check(spec, values[k])
    if err then
      table.insert(refused, { key = k, error = err })
    elseif not same(v, current(k)) then
      checked[k] = v
      table.insert(parts, k .. " = " .. M.encode(spec, v))
    end
  end
  if #parts == 0 then
    return nil, checked, refused
  end
  return "{ " .. table.concat(parts, ", ") .. " }", checked, refused
end

-- Runs config-set; done(ok, message). `message` is Noctalia's error text on failure and is
-- never logged here: it can quote the value, and the value can hold the API key.
function M.write(run, path, value, done)
  run({ "noctalia", "msg", "config-set", path, value }, function(res)
    if res == nil then
      done(false, "no_cli")
      return
    end
    local out = tostring(res.stdout or "")
    if res.exitCode == 0 and not string.match(out, "^%s*error") then
      done(true, nil)
      return
    end
    local msg = string.match(out, "^%s*error:%s*(.-)%s*$") or string.match(tostring(res.stderr or ""), "([^\n]+)") or ""
    done(false, msg ~= "" and msg or "failed")
  end, 10000)
end

return M
