--!nonstrict

local model = require("./lib/model.luau")

local IMAGE_LIMIT = 20
local IMAGE_PROBE_MS = 2000
local IMAGE_MIMES = { "image/png", "image/jpeg", "image/webp" }
local IMAGE_EXT = { ["image/png"] = "png", ["image/jpeg"] = "jpg", ["image/webp"] = "webp" }

local KEY_NAME = "personal/sesame-history-key"
local ENC_CMD = 'printf "%s\n" "$1" | openssl enc -aes-256-cbc -pbkdf2 -salt -pass stdin -in "$2" | base64 -w0 > "$3"; rc=$?; rm -f "$2"; [ $rc -eq 0 ] && chmod 600 "$3"; exit $rc'
local DEC_CMD = 'base64 -d "$2" > "$3" && printf "%s\n" "$1" | openssl enc -d -aes-256-cbc -pbkdf2 -pass stdin -in "$3"; rc=$?; rm -f "$3"; exit $rc'

local history = {}
local last_text, last_image_hash = nil, nil
local last_image_probe, image_probe_busy = 0, false
local last_focus_id, focus_busy, last_focus_poll = nil, false, 0
local limit, persist = 200, false
local data_dir, plain_path, enc_path, tmp_path, dec_path, image_dir
local history_key = nil
local load_state = "idle"
local save_busy, save_dirty = false, false

local function run(argv, done)
  local function finish(result)
    if done then done(result, result ~= nil and result.exitCode == 0) end
  end
  if not noctalia.runAsync(argv, finish) then finish(nil) end
end

local function drop_entry(index)
  local entry = table.remove(history, index)
  if entry ~= nil and entry.image ~= nil then noctalia.removeFile(entry.image.path) end
end

local function drop_last(predicate)
  for i = #history, 1, -1 do
    if predicate(history[i]) then
      drop_entry(i)
      return true
    end
  end
  return false
end

local function trim_to_limit()
  while #history > limit and drop_last(function(entry) return entry.pinned ~= true end) do end
  local images = 0
  for _, entry in ipairs(history) do
    if entry.image ~= nil then images = images + 1 end
  end
  while images > IMAGE_LIMIT and drop_last(function(entry) return entry.image ~= nil and entry.pinned ~= true end) do
    images = images - 1
  end
end

local function save(done)
  local function stop(message)
    if message then noctalia.log("sesame: " .. message) end
    if done then done(false) end
  end
  if load_state ~= "ready" or data_dir == nil or history_key == nil then return stop() end
  if save_busy then
    save_dirty = true
    return stop()
  end
  local rows = {}
  for _, entry in ipairs(history) do
    if entry.text ~= nil then
      rows[#rows + 1] = { text = entry.text, ts = entry.ts, pinned = entry.pinned == true or nil }
    end
  end
  local encoded = noctalia.json.encode(rows)
  if not encoded then return stop("could not encode history") end
  local ok, err = noctalia.writeFile(tmp_path, encoded)
  if not ok then return stop("could not save history: " .. tostring(err)) end
  save_busy = true
  run({ "sh", "-c", ENC_CMD, "sh", history_key, tmp_path, enc_path }, function(_, encrypted)
    save_busy = false
    if not encrypted then noctalia.log("sesame: could not encrypt history") end
    if done then done(encrypted) end
    if save_dirty then
      save_dirty = false
      save()
    end
  end)
end

local function publish()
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
  noctalia.state.set("history", copy)
end

local function merge_rows(decoded)
  if type(decoded) ~= "table" then return end
  local seen = {}
  for _, entry in ipairs(history) do
    if entry.text ~= nil then seen[entry.text] = true end
  end
  for _, entry in ipairs(decoded) do
    if type(entry) == "table" and type(entry.text) == "string" and entry.text ~= ""
      and #entry.text <= model.MAX_TEXT_BYTES and type(entry.ts) == "number"
      and not seen[entry.text] then
      history[#history + 1] = { text = entry.text, ts = entry.ts, pinned = entry.pinned == true or nil }
      seen[entry.text] = true
    end
  end
  trim_to_limit()
end

local function block(reason)
  load_state = "blocked"
  noctalia.log("sesame: " .. reason)
end

local function load_key(done)
  if history_key ~= nil then
    done(history_key)
    return
  end
  local function read_key(then_do)
    run({ "gopass", "show", "-o", KEY_NAME }, function(result, ok)
      local key = ok and ((result.stdout or ""):gsub("%s+$", "")) or ""
      then_do(key ~= "" and key or nil)
    end)
  end
  read_key(function(key)
    if key ~= nil then
      history_key = key
      done(key)
      return
    end
    run({ "gopass", "generate", "-n", KEY_NAME, "32" }, function(_, generated)
      if not generated then
        done(nil)
        return
      end
      read_key(function(retry)
        if retry ~= nil then history_key = retry end
        done(retry)
      end)
    end)
  end)
end

local function migrate()
  local raw = plain_path and noctalia.readFile(plain_path)
  merge_rows(raw and noctalia.json.decode(raw) or nil)
  load_state = "ready"
  publish()
  save(function(encrypted)
    if encrypted and plain_path then noctalia.removeFile(plain_path) end
  end)
end

local function start_persist()
  load_state = "loading"
  if tmp_path then noctalia.removeFile(tmp_path) end
  if dec_path then noctalia.removeFile(dec_path) end
  load_key(function(key)
    if key == nil then
      block("could not read or create " .. KEY_NAME .. "; history stays in memory")
      return
    end
    if enc_path == nil or not noctalia.fileExists(enc_path) then
      migrate()
      return
    end
    run({ "sh", "-c", DEC_CMD, "sh", key, enc_path, dec_path }, function(result, decrypted)
      if not decrypted then
        block("could not decrypt history.enc; leaving it untouched")
        return
      end
      local decoded = noctalia.json.decode(result.stdout or "")
      if type(decoded) ~= "table" then
        block("history.enc did not decode; leaving it untouched")
        return
      end
      merge_rows(decoded)
      load_state = "ready"
      publish()
    end)
  end)
end

local function clean_image_dir()
  local dir = noctalia.pluginDataDir()
  if not dir then return end
  image_dir = dir .. "/images"
  noctalia.mkdirAll(image_dir)
  for _, name in ipairs(noctalia.listDir(image_dir) or {}) do
    noctalia.removeFile(image_dir .. "/" .. name)
  end
end

local function apply_config()
  limit = math.max(1, math.floor(tonumber(noctalia.getConfig("history_limit")) or 200))
  local want_persist = noctalia.getConfig("persist_history") == true
  local dir = noctalia.pluginDataDir()
  local function path(name) return dir and (dir .. "/" .. name) or nil end
  data_dir = dir
  plain_path = path("history.json")
  enc_path = path("history.enc")
  tmp_path = path("history.tmp")
  dec_path = path("history.dec")
  if want_persist and not persist then
    persist = true
    if dir then
      start_persist()
    else
      noctalia.log("sesame: no plugin data directory; history stays in memory")
    end
  elseif persist and not want_persist then
    persist = false
    for _, path in ipairs({ enc_path, plain_path }) do
      if path and noctalia.fileExists(path) then noctalia.removeFile(path) end
    end
    load_state = "idle"
  end
  trim_to_limit()
  save()
end

local function suppressed(text)
  local digest = noctalia.state.get("secret_digest")
  return type(digest) == "number" and model.hash(text) == digest
end

local function find_entry(match)
  for i, entry in ipairs(history) do
    if match(entry) then return i end
  end
end

local function put_front(entry, index)
  local pinned = index ~= nil and history[index].pinned == true
  if index ~= nil then drop_entry(index) end
  entry.pinned = pinned or nil
  table.insert(history, 1, entry)
  trim_to_limit()
  publish()
  save()
end

local function push(text, now)
  if type(text) ~= "string" or text == "" or #text > model.MAX_TEXT_BYTES or text:match("^%s*$") then return end
  if text == last_text then return end
  last_text, last_image_hash = text, nil
  if suppressed(text) then return end
  put_front({ text = text, ts = now }, find_entry(function(entry) return entry.text == text end))
end

local function push_image(image, now)
  if last_image_hash == image.hash then return end
  last_image_hash, last_text = image.hash, nil
  put_front({ image = image, ts = now },
    find_entry(function(entry) return entry.image ~= nil and entry.image.hash == image.hash end))
end

local function image_type(types)
  local available = {}
  for line in (types or ""):gmatch("[^\r\n]+") do available[line:gsub("%s+", "")] = true end
  for _, mime in ipairs(IMAGE_MIMES) do
    if available[mime] then return mime end
  end
end

local function probe_image(now)
  if image_dir == nil or image_probe_busy or now - last_image_probe < IMAGE_PROBE_MS then return end
  image_probe_busy = true
  last_image_probe = now
  run({ "wl-paste", "--list-types" }, function(types, ok)
    if not ok then
      image_probe_busy = false
      return
    end
    local mime = image_type(types.stdout)
    local ext = mime and IMAGE_EXT[mime]
    if ext == nil then
      image_probe_busy = false
      return
    end
    local incoming = image_dir .. "/incoming-" .. tostring(now) .. "." .. ext
    local script = 'wl-paste --type "$2" > "$1" && sha256sum "$1" && file --brief "$1"'
    run({ "sh", "-c", script, "sh", incoming, mime }, function(result, copied)
      image_probe_busy = false
      if not copied then noctalia.removeFile(incoming) return end
      local hash = (result.stdout or ""):match("^(%x+)")
      if hash == nil then noctalia.removeFile(incoming) return end
      local final = image_dir .. "/" .. hash .. "." .. ext
      if noctalia.fileExists(final) then
        noctalia.removeFile(incoming)
      elseif not noctalia.renameFile(incoming, final) then
        noctalia.removeFile(incoming)
        return
      end
      local info = noctalia.fileInfo(final)
      local width, height = (result.stdout or ""):match("(%d+)%s*[xX]%s*(%d+)")
      push_image({
        hash = hash,
        path = final,
        ext = ext,
        size = info and info.size or 0,
        width = tonumber(width) or 0,
        height = tonumber(height) or 0,
      }, now)
    end)
  end)
end

local function clear_secret(now)
  local clear_at = noctalia.state.get("secret_clear_at")
  if type(clear_at) ~= "number" or clear_at == 0 or now < clear_at then return end
  local digest = noctalia.state.get("secret_digest")
  local current = noctalia.clipboardText()
  if digest ~= nil and current ~= nil and model.hash(current) == digest then
    noctalia.copyToClipboard("", "text/plain")
    run({ "wl-copy", "" }, function(_, ok)
      if not ok then noctalia.notifyError(noctalia.tr("notify.clear_failed"), noctalia.tr("notify.clear_failed_body")) end
    end)
    last_text = nil
  end
  noctalia.state.set("secret_clear_at", 0)
end

local function request_index(request)
  return find_entry(function(entry)
    return (request.text ~= nil and entry.text == request.text)
      or (request.image_hash ~= nil and entry.image ~= nil and entry.image.hash == request.image_hash)
  end)
end

local function watch_request(key, apply)
  noctalia.state.watch(key, function(request)
    if type(request) ~= "table" then return end
    local index = request_index(request)
    if index ~= nil then apply(index) end
    noctalia.state.set(key, nil)
    publish()
    save()
  end)
end

watch_request("history_delete", function(index) drop_entry(index) end)
watch_request("history_pin", function(index)
  if history[index].pinned == true then
    history[index].pinned = nil
  else
    history[index].pinned = true
  end
end)

function onConfigChanged()
  apply_config()
  publish()
end

function onExit(_signal, reason)
  if reason ~= "reload" then
    for _, entry in ipairs(history) do
      if entry.image ~= nil then noctalia.removeFile(entry.image.path) end
    end
    history = {}
  end
end

clean_image_dir()
apply_config()
noctalia.setUpdateInterval(1000)

local seed = noctalia.clipboardText()
if seed then push(seed, noctalia.nowMs()) end
publish()

function update()
  local now = noctalia.nowMs()
  clear_secret(now)
  if not focus_busy and now - last_focus_poll >= 1000 then
    focus_busy = true
    last_focus_poll = now
    run({ "niri", "msg", "--json", "focused-window" }, function(result, ok)
      focus_busy = false
      if not ok then return end
      local id = (result.stdout or ""):match('"id"%s*:%s*(%d+)')
      if id ~= nil and id ~= last_focus_id then
        last_focus_id = id
        noctalia.state.set("focus_window", tonumber(id))
      end
    end)
  end
  local text = noctalia.clipboardText()
  if text ~= nil and text ~= "" then
    push(text, now)
  else
    probe_image(now)
  end
end
