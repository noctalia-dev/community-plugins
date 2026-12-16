--!nonstrict

local model = require("./lib/model.luau")
local history_mod = require("./lib/history.luau")
local run = require("./lib/run.luau").run
local tempfiles = require("./lib/temp.luau")

local IMAGE_LIMIT = 20
local IMAGE_PROBE_MS = 2000
local IMAGE_MIMES = { "image/png", "image/jpeg", "image/webp" }
local IMAGE_EXT = { ["image/png"] = "png", ["image/jpeg"] = "jpg", ["image/webp"] = "webp" }
local SENSITIVE_TYPE = "x-kde-passwordManagerHint"

local KEY_NAME = "personal/sesame-history-key"
local ENC_CMD = 'key=$(gopass show -o "$1") || { rm -f "$2"; exit 1; }; [ -n "$key" ] || { rm -f "$2"; exit 1; }; printf "%s\n" "$key" | openssl enc -aes-256-cbc -pbkdf2 -md sha256 -salt -pass stdin -in "$2" -out "$3"; rc=$?; rm -f "$2"; if [ $rc -ne 0 ]; then rm -f "$3"; exit $rc; fi; base64 -w0 "$3" > "$4"; rc=$?; rm -f "$3"; if [ $rc -ne 0 ]; then rm -f "$4"; exit $rc; fi; chmod 600 "$4" || { rm -f "$4"; exit 1; }'
local DEC_CMD = 'key=$(gopass show -o "$1") || exit 1; [ -n "$key" ] || exit 1; base64 -d "$2" > "$3"; rc=$?; if [ $rc -ne 0 ]; then rm -f "$3"; exit $rc; fi; printf "%s\n" "$key" | openssl enc -d -aes-256-cbc -pbkdf2 -md sha256 -pass stdin -in "$3" 2>/dev/null; rc=$?; if [ $rc -ne 0 ]; then printf "%s\n" "$key" | openssl enc -d -aes-256-cbc -pbkdf2 -pass stdin -in "$3"; rc=$?; fi; rm -f "$3"; exit $rc'

local history = {}
local last_text, last_image_hash = nil, nil
local checking_text = nil
local last_image_probe, image_probe_busy = 0, false
local limit, persist = 200, false
local data_dir, plain_path, enc_path, tmp_path, dec_path, enc_bin_path, enc_tmp_path, image_dir
local key_ready = false
local load_state = "idle"
local save_busy, save_dirty = false, false
local persist_epoch = 0

local function remove_dropped(dropped)
  for _, entry in ipairs(dropped or {}) do
    if entry.image ~= nil then noctalia.removeFile(entry.image.path) end
  end
end

local function drop_entry(index)
  local entry = history_mod.drop(history, index)
  if entry ~= nil and entry.image ~= nil then noctalia.removeFile(entry.image.path) end
end

local function save(done)
  local function stop(message)
    if message then
      noctalia.log("sesame: " .. message)
      noctalia.state.set("history_error", message)
    end
    if done then done(false) end
  end
  if load_state ~= "ready" or data_dir == nil or not key_ready then return stop() end
  if save_busy then
    save_dirty = true
    return stop()
  end
  local encoded = noctalia.json.encode(history_mod.rows(history))
  if not encoded then return stop("could not encode history") end
  local ok, err = noctalia.writeFile(tmp_path, encoded)
  if not ok then return stop("could not save history: " .. tostring(err)) end
  save_busy = true
  local epoch = persist_epoch
  run({ "sh", "-c", ENC_CMD, "sh", KEY_NAME, tmp_path, enc_bin_path, enc_tmp_path }, function(_, encrypted)
    save_busy = false
    local good = encrypted and persist and load_state == "ready" and epoch == persist_epoch
    if good then
      good = enc_path ~= nil and noctalia.renameFile(enc_tmp_path, enc_path)
      if not good then
        noctalia.log("sesame: could not move encrypted history")
        noctalia.state.set("history_error", "could not move encrypted history")
      else
        noctalia.state.set("history_error", nil)
        if plain_path then noctalia.removeFile(plain_path) end
      end
    end
    if not good then
      if not encrypted then noctalia.log("sesame: could not encrypt history") end
      if noctalia.state.get("history_error") == nil then
        noctalia.state.set("history_error", encrypted and "history changed while saving" or "could not encrypt history")
      end
      for _, path in ipairs({ tmp_path, enc_bin_path, enc_tmp_path }) do
        if path then noctalia.removeFile(path) end
      end
    end
    if done then done(good) end
    if save_dirty then
      save_dirty = false
      save()
    end
  end)
end

local function publish()
  noctalia.state.set("history", history_mod.publish(history))
end

local function merge_rows(decoded)
  if type(decoded) ~= "table" then return end
  remove_dropped(history_mod.merge(history, decoded, limit, IMAGE_LIMIT))
end

local function block(reason)
  load_state = "blocked"
  noctalia.state.set("history_error", tostring(reason))
  noctalia.log("sesame: " .. reason)
end

local function load_key(done)
  if key_ready then
    done(true)
    return
  end
  local function read_key(then_do)
    run({ "gopass", "show", "-o", KEY_NAME }, function(result, ok)
      local key = ok and ((result.stdout or ""):gsub("%s+$", "")) or ""
      then_do(key ~= "")
    end)
  end
  read_key(function(ready)
    if ready then
      key_ready = true
      done(true)
      return
    end
    run({ "gopass", "generate", "-n", KEY_NAME, "32" }, function(_, generated)
      if not generated then
        done(false)
        return
      end
      read_key(function(retry)
        key_ready = retry
        done(retry)
      end)
    end)
  end)
end

local function merge_plaintext()
  if plain_path == nil or not noctalia.fileExists(plain_path) then return true end
  local raw = noctalia.readFile(plain_path)
  if raw == nil then
    block("could not read history.json; leaving it untouched")
    return false
  end
  local rows = noctalia.json.decode(raw)
  if not history_mod.valid_rows(rows) then
    block("history.json did not decode; leaving it untouched")
    return false
  end
  merge_rows(rows)
  return true
end

local function start_persist()
  load_state = "loading"
  noctalia.state.set("history_error", nil)
  local epoch = persist_epoch
  tempfiles.sweep(data_dir, tempfiles.SERVICE_PREFIXES)
  load_key(function(ready)
    if not persist or epoch ~= persist_epoch then return end
    if not ready then
      block("could not read or create " .. KEY_NAME .. "; history stays in memory")
      return
    end
    if not merge_plaintext() then return end
    if enc_path == nil or not noctalia.fileExists(enc_path) then
      load_state = "ready"
      noctalia.state.set("history_error", nil)
      publish()
      save()
      return
    end
    run({ "sh", "-c", DEC_CMD, "sh", KEY_NAME, enc_path, dec_path }, function(result, decrypted)
      if not persist or epoch ~= persist_epoch then return end
      if not decrypted then
        block("could not decrypt history.enc; leaving it untouched")
        return
      end
      local decoded = noctalia.json.decode(result.stdout or "")
      if not history_mod.valid_rows(decoded) then
        block("history.enc did not decode; leaving it untouched")
        return
      end
      merge_rows(decoded)
      load_state = "ready"
      noctalia.state.set("history_error", nil)
      publish()
      save()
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
  local want_persist = noctalia.getConfig("persist_history")
  if want_persist == nil then want_persist = true end
  local dir = noctalia.pluginDataDir()
  local function path(name) return dir and (dir .. "/" .. name) or nil end
  data_dir = dir
  plain_path = path("history.json")
  enc_path = path("history.enc")
  tmp_path = path("history.tmp")
  dec_path = path("history.dec")
  enc_bin_path = path("history.enc.bin")
  enc_tmp_path = path("history.enc.tmp")
  if want_persist and not persist then
    persist = true
    persist_epoch = persist_epoch + 1
    if dir then
      start_persist()
    else
      noctalia.log("sesame: no plugin data directory; history stays in memory")
      noctalia.state.set("history_error", "no plugin data directory; history stays in memory")
    end
  elseif want_persist == false then
    if persist then
      persist = false
      persist_epoch = persist_epoch + 1
    end
    for _, path in ipairs({ enc_path, plain_path, tmp_path, dec_path, enc_bin_path, enc_tmp_path }) do
      if path and noctalia.fileExists(path) then noctalia.removeFile(path) end
    end
    load_state = "idle"
    noctalia.state.set("history_error", nil)
  end
  remove_dropped(history_mod.trim(history, limit, IMAGE_LIMIT))
  save()
end

local function suppressed(text)
  local digest = noctalia.state.get("secret_digest")
  return type(digest) == "number" and model.hash(text) == digest
end

local function push(text, now)
  if not history_mod.accepts_text(text) or text == last_text then return end
  last_text, last_image_hash = text, nil
  if suppressed(text) then return end
  local entry, dropped = history_mod.push_text(history, text, now, limit, IMAGE_LIMIT)
  if entry == nil then return end
  remove_dropped(dropped)
  publish()
  save()
end

local function accept_text(text, now)
  if checking_text ~= nil or type(text) ~= "string" or text == "" or text == last_text then return end
  checking_text = text
  run({ "wl-paste", "--list-types" }, function(result, ok)
    checking_text = nil
    if not ok then
      last_text, last_image_hash = text, nil
      noctalia.log("sesame: could not inspect clipboard types; not recording")
      return
    end
    if noctalia.clipboardText() ~= text then return end
    if (result.stdout or ""):find(SENSITIVE_TYPE, 1, true) ~= nil then
      last_text, last_image_hash = text, nil
      return
    end
    if #text > history_mod.MAX_NEW_TEXT_BYTES or text:match("^%s*$") then
      last_text, last_image_hash = text, nil
      return
    end
    push(text, now)
  end)
end

local function push_image(image, now)
  if last_image_hash == image.hash then return end
  last_image_hash, last_text = image.hash, nil
  local entry, dropped = history_mod.push_image(history, image, now, limit, IMAGE_LIMIT)
  if entry == nil then return end
  remove_dropped(dropped)
  publish()
  save()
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
  return history_mod.index_of(history, function(entry)
    return (request.text ~= nil and entry.text == request.text)
      or (request.image_hash ~= nil and entry.image ~= nil and entry.image.hash == request.image_hash)
  end)
end

local function watch_request(key, apply)
  noctalia.state.watch(key, function(request)
    if type(request) ~= "table" then return end
    local index = request_index(request)
    if index ~= nil then apply(index, request) end
    noctalia.state.set(key, nil)
    publish()
    save()
  end)
end

watch_request("history_delete", function(index) drop_entry(index) end)
watch_request("history_pin", function(index, request)
  if type(request.pinned) ~= "boolean" then return end
  history_mod.pin(history, index, request.pinned)
end)

function onConfigChanged()
  apply_config()
  publish()
end

function onExit(_signal, reason)
  if save_dirty and not save_busy and load_state == "ready" then
    save()
  end
  if reason ~= "reload" then
    for _, entry in ipairs(history) do
      if entry.image ~= nil then noctalia.removeFile(entry.image.path) end
    end
    history = {}
  end
  tempfiles.remove(dec_path)
  if not save_busy then
    tempfiles.remove(tmp_path)
    tempfiles.remove(enc_bin_path)
    tempfiles.remove(enc_tmp_path)
  end
  if not persist then
    tempfiles.remove(enc_path)
    tempfiles.remove(plain_path)
  end
end

clean_image_dir()
apply_config()
noctalia.setUpdateInterval(1000)

local seed = noctalia.clipboardText()
if seed then accept_text(seed, noctalia.nowMs()) end
publish()

function update()
  local now = noctalia.nowMs()
  clear_secret(now)
  local text = noctalia.clipboardText()
  if text ~= nil and text ~= "" then
    accept_text(text, now)
  else
    probe_image(now)
  end
end
