local fileInfo = require("./file_info.luau")

export type IconResource = {
  hash: string,
  format: "zip" | "ico",
  fallback: IconResource?,
}

type Metadata = { appType: string?, icon: IconResource? }

local AppInfo = {}
-- Keep only decoded fields. A false entry means the file had no record for that AppID.
local cache: { [string]: { info: fileInfo.Snapshot, entries: { [number]: Metadata | false } } } = {}

local MAX_DEPTH = 64
local FILE_LIMIT = 4 * 1024 * 1024
local BLOCK_SIZE = 1024 * 1024
local MAX_STRING = 1024 * 1024

local function validHash(value)
  return #value == 40 and value:match("^[0-9a-fA-F]+$") ~= nil
end

-- Positions are one-based. Only the current block is retained for large files.
local function parse(length, requested, checkpoint, warn)
  local block, start = "", 1
  local function locate(position)
    if position < start or position >= start + #block then
      local index = math.floor((position - 1) / BLOCK_SIZE)
      block = coroutine.yield(index)
      start = index * BLOCK_SIZE + 1
    end
    return position - start + 1
  end

  local function uint32(position, limit)
    if position + 3 > limit then
      error("truncated uint32 at offset " .. position)
    end
    local at = locate(position)
    local a, b, c, d = block:byte(at, at + 3)
    if not d then
      local prefix = block:sub(at)
      local nextAt = locate(position + #prefix)
      a, b, c, d = (prefix .. block:sub(nextAt, nextAt + 3 - #prefix)):byte(1, 4)
    end
    return a + b * 256 + c * 65536 + d * 16777216
  end

  local function cstring(position, limit)
    local prefix = ""
    while position <= limit do
      local at = locate(position)
      local last = block:find("\0", at, true)
      local size = (last or (#block + 1)) - at
      if #prefix + size > MAX_STRING then
        error("appinfo string too long")
      end
      if position + size > limit then
        break
      end
      prefix = prefix .. block:sub(at, at + size - 1)
      position = position + size
      if last then
        return prefix, position + 1
      end
    end
    error("unterminated string at offset " .. position)
  end

  if length < 16 or uint32(1, length) ~= 0x07564429 then
    error("invalid or unsupported appinfo header")
  end
  local tableOffset = uint32(9, length) + 1
  if uint32(13, length) ~= 0 or tableOffset < 17 or tableOffset > length - 3 then
    error("invalid string table offset")
  end
  local count = uint32(tableOffset, length)
  if count > length - tableOffset - 3 then
    error("invalid string table size")
  end
  local strings = {}
  local tablePosition = tableOffset + 4
  for index = 0, count - 1 do
    checkpoint()
    local key
    key, tablePosition = cstring(tablePosition, length)
    if key == "common" or key == "type" or key == "linuxclienticon" or key == "clienticon" then
      strings[index] = key
    end
  end

  local function record(cursor, limit)
    local stack = {}
    local appType, linuxIcon, clientIcon
    while cursor <= limit do
      checkpoint()
      local at = locate(cursor)
      local kind = block:byte(at)
      cursor = cursor + 1
      if kind == 8 or kind == 11 then
        if #stack == 0 then
          if cursor ~= limit + 1 then
            error("unexpected trailing data")
          end
          local icon
          if clientIcon then
            icon = { hash = clientIcon, format = "ico" }
          end
          if linuxIcon then
            icon = { hash = linuxIcon, format = "zip", fallback = icon }
          end
          return { appType = appType, icon = icon }
        end
        stack[#stack] = nil
      else
        local index = uint32(cursor, limit)
        cursor = cursor + 4
        if index >= count then
          error("invalid key index")
        end
        local key = strings[index]
        if kind == 0 then
          if #stack >= MAX_DEPTH then
            error("appinfo nesting limit exceeded")
          end
          stack[#stack + 1] = #stack == 1 and key == "common"
        elseif kind == 1 then
          local value
          value, cursor = cstring(cursor, limit)
          if stack[#stack] then
            if key == "type" and value ~= "" then
              appType = value
            elseif key == "linuxclienticon" and validHash(value) then
              linuxIcon = value:lower()
            elseif key == "clienticon" and validHash(value) then
              clientIcon = value:lower()
            end
          end
        elseif kind == 2 or kind == 3 or kind == 4 or kind == 6 then
          cursor = cursor + 4
        elseif kind == 7 or kind == 10 then
          cursor = cursor + 8
        elseif kind == 5 or kind == 9 then
          cursor = cursor + 4 + uint32(cursor, limit) * (kind == 5 and 2 or 1)
        else
          error("unsupported value type " .. kind)
        end
      end
    end
    error("truncated or unterminated record")
  end

  local results = {}
  local position = 17
  while position < tableOffset do
    checkpoint()
    local appid = uint32(position, tableOffset - 1)
    if appid == 0 then
      return results
    end
    local size = uint32(position + 4, tableOffset - 1)
    local nextPosition = position + 8 + size
    if size < 60 or nextPosition > tableOffset then
      error("invalid record size for AppID " .. appid)
    end
    if requested[appid] then
      -- Recover only after verifying the next record boundary.
      local ok, entry = pcall(record, position + 68, nextPosition - 1)
      if ok then
        results[appid] = entry
      else
        warn("AppID " .. appid .. ": " .. tostring(entry), appid)
      end
    end
    position = nextPosition
  end
  error("missing appinfo record terminator")
end

function AppInfo.readAsync(
  path: string,
  requested: { [number]: boolean },
  warn: (string, number) -> (),
  done: ({ [number]: Metadata }?, string?) -> ()
)
  local info, err = noctalia.fileInfo(path)
  if not info then
    cache[path] = nil
    done(nil, err)
    return
  end
  local cached = cache[path]
  if not cached or not fileInfo.sameFile(cached.info, info) then
    cached = { info = info, entries = {} }
    cache[path] = cached
  end
  local missing, results = {}, {}
  for id in pairs(requested) do
    local entry = cached.entries[id]
    if entry == nil then
      missing[id] = true
    elseif entry then
      results[id] = entry
    end
  end
  if not next(missing) then
    done(results)
    return
  end
  local large = info.size > FILE_LIMIT
  if large and not noctalia.commandExists("dd") then
    done(nil, "dd is required for appinfo files over 4 MiB")
    return
  end
  local deadline, steps = 0, 0
  local function checkpoint()
    steps = steps + 1
    if steps % 512 == 0 and os.clock() >= deadline then
      coroutine.yield()
    end
  end
  local parser = coroutine.create(function()
    return parse(info.size, missing, checkpoint, function(message, id)
      -- Malformed records must be retried, not cached as absent.
      missing[id] = nil
      warn(message, id)
    end)
  end)
  local function advance(data)
    deadline = os.clock() + 0.006
    local ok, request = coroutine.resume(parser, data)
    if not ok then
      done(nil, tostring(request))
      return
    end
    if coroutine.status(parser) == "dead" then
      local after = noctalia.fileInfo(path)
      if not fileInfo.sameFile(info, after) then
        cache[path] = nil
        done(nil, "appinfo changed during scan")
      else
        for id in pairs(missing) do
          cached.entries[id] = request[id] or false
          results[id] = request[id]
        end
        done(results)
      end
      return
    end
    if request == nil then
      -- API 53 has no defer primitive. Yield only when approaching the callback budget.
      if
        not noctalia.readFileAsync("/dev/null", function(_, reason)
          if reason then
            done(nil, reason)
          else
            advance()
          end
        end)
      then
        done(nil, "could not queue parser continuation")
      end
    elseif not large then
      if
        not noctalia.readFileAsync(path, function(contents, reason)
          if not contents or #contents ~= info.size then
            done(nil, reason or "appinfo size changed")
          else
            advance(contents)
          end
        end)
      then
        done(nil, "could not queue read")
      end
    else
      -- runAsync captures at most 1 MiB of binary stdout per command.
      local command = { "dd", "if=" .. path, "bs=" .. BLOCK_SIZE, "skip=" .. request, "count=1" }
      if
        not noctalia.runAsync(command, function(result)
          local expected = math.min(BLOCK_SIZE, info.size - request * BLOCK_SIZE)
          if result.exitCode ~= 0 or result.stdoutTruncated or #result.stdout ~= expected then
            done(nil, "could not read appinfo block " .. request)
          else
            advance(result.stdout)
          end
        end)
      then
        done(nil, "could not queue block read")
      end
    end
  end
  advance()
end

return AppInfo
