--!nonstrict
-- Pure clipboard rules: MIME parsing, list-types outcome, shell-safe paste
-- commands, size and text limits. No host access, no requires.
local M = {}

local IMAGE_RANK = { png = 1, jpeg = 2, jpg = 2, webp = 3, gif = 4 }
local IMAGE_EXT = { png = "png", jpeg = "jpg", jpg = "jpg", webp = "webp", gif = "gif" }

local function trim(s)
  local r = s:gsub("^%s+", "")
  r = r:gsub("%s+$", "")
  return r
end

-- "Text/Plain; charset=UTF-8" -> { type, subtype, params, raw }; nil without a "/".
function M.parseMediaType(line)
  local raw = trim(line)
  local head, rest = raw:match("^([^;]*)(.*)$")
  local mtype, subtype = trim(head):lower():match("^([^/%s]+)/([^/%s]+)$")
  if mtype == nil then
    return nil
  end
  local params = {}
  for key, value in rest:gmatch(";%s*([^=;%s]+)%s*=%s*([^;]*)") do
    local v = trim(value):gsub('^"(.*)"$', "%1")
    params[key:lower()] = v:lower()
  end
  return { type = mtype, subtype = subtype, params = params, raw = raw }
end

local function textRank(media)
  local charset = media.params.charset
  if charset == "utf-8" or charset == "utf8" then
    return 1
  elseif charset == nil then
    return 2
  end
  return 3
end

local function better(current, rank)
  return current == nil or rank < current.rank
end

-- Picks the best text offer, else the best image offer, from list-types output.
local function choose(stdout)
  local text, image
  for line in stdout:gmatch("[^\r\n]+") do
    local media = M.parseMediaType(line)
    if media ~= nil and media.type == "text" and media.subtype == "plain" then
      local rank = textRank(media)
      if better(text, rank) then
        text = { rank = rank, mime = media.raw }
      end
    elseif media ~= nil and media.type == "image" and IMAGE_RANK[media.subtype] ~= nil then
      local rank = IMAGE_RANK[media.subtype]
      if better(image, rank) then
        image = { rank = rank, mime = media.raw, ext = IMAGE_EXT[media.subtype] }
      end
    end
  end
  if text ~= nil then
    return { outcome = "text", mime = text.mime }
  elseif image ~= nil then
    return { outcome = "image", mime = image.mime, ext = image.ext }
  end
  return { outcome = "nothing" }
end

-- Outcome of `wl-paste --list-types`. listResult is the host CommandResult
-- with ok = false when the process could not start (nil counts the same).
function M.decide(hasWlPaste, listResult)
  if not hasWlPaste then
    return { outcome = "fallback" }
  end
  if listResult == nil or listResult.ok == false or listResult.timedOut then
    return { outcome = "failed" }
  end
  if listResult.exitCode ~= 0 then
    if (listResult.stderr or ""):find("Nothing is copied", 1, true) then
      return { outcome = "empty" }
    end
    return { outcome = "failed" }
  end
  local stdout = listResult.stdout or ""
  if trim(stdout) == "" then
    return { outcome = "empty" }
  end
  return choose(stdout)
end

function M.shellQuote(s)
  local escaped = s:gsub("'", "'\\''")
  return "'" .. escaped .. "'"
end

-- The only sh -c strings built from runtime values (a path, a mime type);
-- selection.luau runs one constant string. --no-newline stops wl-paste
-- from adding a newline of its own; the selection is stored verbatim. exec
-- keeps the host's process-group kill pointed at wl-paste itself.
function M.pasteToFileCmd(kind, mime, path)
  local flags = kind == "text" and "--no-newline " or ""
  return "exec wl-paste " .. flags .. "--type " .. M.shellQuote(mime) .. " > " .. M.shellQuote(path)
end

-- Re-copy of a stored image: wl-copy reads the file on stdin and serves the
-- selection. The host kills the command's process group on timeout, so a
-- timeout means the copy failed.
function M.copyFromFileCmd(mime, path)
  return "exec wl-copy --type " .. M.shellQuote(mime) .. " < " .. M.shellQuote(path)
end

-- sha256sum prints "<64 hex>  <file>".
function M.parseSha256(stdout)
  if type(stdout) ~= "string" then
    return nil
  end
  local digest = stdout:match("^(%x+)%s")
  if digest == nil or #digest ~= 64 then
    return nil
  end
  return digest:lower()
end

local MIB = 1048576
M.MAX_TEXT_BYTES = MIB
M.DEFAULT_IMAGE_MB = 10

function M.exceedsLimit(size, limitBytes)
  return size > limitBytes
end

-- Rounded up to one decimal so a size just over a limit never prints as equal.
function M.formatMb(bytes)
  local tenths = math.ceil(bytes / MIB * 10)
  if tenths % 10 == 0 then
    return string.format("%d", tenths // 10)
  end
  return string.format("%.1f", tenths / 10)
end

-- The max_image_mb setting in bytes; anything but an integer 1..100 means 10.
function M.imageLimitBytes(setting)
  local mb = M.DEFAULT_IMAGE_MB
  if type(setting) == "number" and setting == math.floor(setting) and setting >= 1 and setting <= 100 then
    mb = setting
  end
  return mb * MIB
end

-- The one rule of what can be pinned as a text. The size comes first, so no
-- scan runs over more than the limit. The anchored `^%s*` walks a blank text in
-- one match; `%S` would start a match, and call the host's interrupt hook, at
-- every byte (146 ms for 1 MiB).
function M.acceptText(s)
  if s == nil then
    return "empty"
  end
  if #s > M.MAX_TEXT_BYTES then
    return "too_large"
  end
  local _, blank = s:find("^%s*")
  if blank == #s then
    return "empty"
  end
  if utf8.len(s) == nil then
    return "not_utf8"
  end
  return "ok"
end

return M
