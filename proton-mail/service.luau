--!nonstrict
-- Proton Mail — reads the inbox snapshot written by proton-mail-web and
-- executes actions through its CLI (--compose, --mark-read, --open-message).

local PLUGIN_ID = "modernbyte/proton-mail"
local STATE_KEY = "proton-mail:snapshot"
local COMMAND_KEY = "proton-mail:command"
local DATA_HOME = noctalia.getenv("XDG_DATA_HOME")

if type(DATA_HOME) ~= "string" or DATA_HOME == "" then
  DATA_HOME = noctalia.expandPath("~/.local/share")
end

local SNAPSHOT_PATH = DATA_HOME .. "/dev.modernbyte.protonmail/inbox.json"

local RUNTIME_DIR = noctalia.getenv("XDG_RUNTIME_DIR")
if type(RUNTIME_DIR) ~= "string" or RUNTIME_DIR == "" then
  RUNTIME_DIR = "/tmp/proton-mail-" .. tostring(noctalia.getenv("USER") or "user")
end
local SOCKET_PATH = RUNTIME_DIR .. "/proton-mail/service.sock"

local STALE_AFTER_MS = 180000
local MAX_MESSAGES = 50

local last_signature = "__init__"
local last_command_seq = nil
local last_published_key = nil
local last_error_log = ""

local state = {
  status = "missing",
  connected = false,
  unreadCount = 0,
  totalCount = 0,
  updatedAt = 0,
  error = "",
  messages = {},
}

local function trim(value)
  return noctalia.string.trim(tostring(value or ""))
end

local function now_ms()
  return noctalia.nowMs()
end

local function signature()
  local info = noctalia.fileInfo(SNAPSHOT_PATH)
  if type(info) ~= "table" then
    return nil
  end
  return tostring(info.mtime or "") .. ":" .. tostring(info.size or "")
end

local function decode_file(path)
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or raw == "" then
    return nil
  end
  local ok, decoded = pcall(noctalia.json.decode, raw)
  if ok and type(decoded) == "table" then
    return decoded
  end
  return nil
end

local function normalized_messages(source)
  local messages = {}
  if type(source) ~= "table" then
    return messages
  end
  for _, message in ipairs(source) do
    if #messages >= MAX_MESSAGES then
      break
    end
    if type(message) == "table" then
      local id = trim(message.id)
      if id ~= "" then
        local conversation_id = trim(message.conversationId)
        table.insert(messages, {
          id = id,
          conversationId = conversation_id ~= "" and conversation_id or id,
          sender = trim(message.sender),
          senderEmail = trim(message.senderEmail),
          subject = trim(message.subject),
          unread = message.unread == true,
          time = tonumber(message.time) or 0,
        })
      end
    end
  end
  return messages
end

local function apply_missing()
  state.connected = false
  state.unreadCount = 0
  state.totalCount = 0
  state.messages = {}
  state.error = ""
end

local function apply_snapshot(snapshot)
  if type(snapshot) ~= "table" or tonumber(snapshot.schemaVersion) ~= 1 then
    apply_missing()
    state.status = "missing"
    return false
  end
  state.connected = snapshot.connected == true
  state.unreadCount = math.max(0, math.floor(tonumber(snapshot.unreadCount) or 0))
  state.totalCount = math.max(0, math.floor(tonumber(snapshot.totalCount) or 0))
  state.updatedAt = math.max(0, math.floor(tonumber(snapshot.updatedAt) or 0))
  state.error = trim(snapshot.error)
  state.messages = normalized_messages(snapshot.messages)
  return true
end

local function runtime_available()
  return noctalia.fileExists(SOCKET_PATH)
end

local function compute_status()
  if state.error == "auth" then
    return "auth_required"
  end
  if not state.connected then
    if not runtime_available() then
      return "service_unavailable"
    end
    return "offline"
  end
  local age = now_ms() - state.updatedAt
  if state.updatedAt > 0 and age <= STALE_AFTER_MS then
    return "online"
  end
  return "stale"
end

local function publish_key()
  return table.concat({
    tostring(state.status),
    tostring(state.connected),
    tostring(state.unreadCount),
    tostring(state.totalCount),
    tostring(state.updatedAt),
    tostring(state.error),
    tostring(#state.messages),
    tostring(last_signature or ""),
  }, "|")
end

local function publish()
  local out = {
    status = state.status,
    connected = state.connected,
    unreadCount = state.unreadCount,
    totalCount = state.totalCount,
    updatedAt = state.updatedAt,
    error = state.error,
    messages = state.messages,
  }
  noctalia.state.set(STATE_KEY, out)
end

local function refresh()
  local sig = signature()
  if sig ~= last_signature then
    last_signature = sig
    if sig == nil then
      apply_missing()
      state.status = runtime_available() and "missing" or "service_unavailable"
    else
      local snapshot = decode_file(SNAPSHOT_PATH)
      if apply_snapshot(snapshot) then
        state.status = compute_status()
      else
        state.status = "missing"
      end
    end
  else
    state.status = compute_status()
  end

  local key = publish_key()
  if key ~= last_published_key then
    last_published_key = key
    publish()
    last_error_log = ""
  end

  if state.error ~= "" and state.error ~= last_error_log then
    last_error_log = state.error
    noctalia.log("Proton Mail: " .. state.error)
  end
end

local function binary_command()
  local configured = trim(noctalia.getConfig("binary"))
  return configured ~= "" and configured or "proton-mail-web"
end

local function binary_available(binary)
  if string.find(binary, "/", 1, true) then
    return noctalia.fileExists(binary)
  end
  return noctalia.commandExists(binary)
end

local function run_cli(args)
  local binary = binary_command()
  if not binary_available(binary) then
    noctalia.notifyError(
      noctalia.tr("notify.launch_failed"),
      noctalia.tr("notify.binary_missing", { binary = binary })
    )
    return false
  end

  local argv = { binary }
  -- setsid -f detaches the GUI application from the plugin service: if Proton
  -- Mail is not running yet, the command will not wait for it to close. Redirect
  -- stdio to /dev/null: after setsid exits, Noctalia closes the pipe and the
  -- child GUI would crash when writing to stderr.
  if noctalia.commandExists("setsid") and noctalia.commandExists("sh") then
    argv = { "setsid", "-f", "sh", "-c", 'exec "$@" </dev/null >/dev/null 2>&1', "sh", binary }
  elseif noctalia.commandExists("setsid") then
    argv = { "setsid", "-f", binary }
  end
  for _, arg in ipairs(args) do
    table.insert(argv, arg)
  end

  local started = noctalia.runAsync(argv, function(result)
    if result.exitCode ~= 0 and not result.timedOut then
      local detail = trim(result.stderr)
      noctalia.notifyError(
        noctalia.tr("notify.command_failed"),
        detail ~= "" and detail or noctalia.tr("notify.command_failed_body")
      )
    end
  end)
  if not started then
    noctalia.notifyError(noctalia.tr("notify.launch_failed"))
    return false
  end
  return true
end

local function handle_command(command)
  if type(command) ~= "table" then
    return
  end
  local seq = tostring(command.seq or "")
  if seq ~= "" and seq == last_command_seq then
    return
  end
  if seq ~= "" then
    last_command_seq = seq
  end

  local op = tostring(command.op or "")
  if op == "compose" then
    run_cli({ "--compose" })
  elseif op == "mark-read" then
    local id = trim(command.id)
    if id == "" then
      id = "__grouped__"
    end
    run_cli({ "--mark-read", id })
  elseif op == "mark-all-read" then
    run_cli({ "--mark-read", "__grouped__" })
  elseif op == "open-message" then
    local id = trim(command.id)
    if id ~= "" then
      local args = { "--open-message", id }
      local conversation_id = trim(command.conversationId)
      if conversation_id ~= "" and conversation_id ~= id then
        table.insert(args, "--conversation-id")
        table.insert(args, conversation_id)
      end
      run_cli(args)
    end
  elseif op == "refresh" then
    run_cli({ "--refresh-inbox" })
  elseif op == "open-app" then
    run_cli({ "--open" })
  end
end

-- Do not repeat a command left in state from the previous service start.
local initial_command = noctalia.state.get(COMMAND_KEY)
if type(initial_command) == "table" then
  local initial_seq = tostring(initial_command.seq or "")
  if initial_seq ~= "" then
    last_command_seq = initial_seq
  end
end

noctalia.state.watch(COMMAND_KEY, handle_command)

function update()
  noctalia.setUpdateInterval(1500)
  refresh()
end

function onIpc(event, payload)
  if event == "refresh" then
    run_cli({ "--refresh-inbox" })
  elseif event == "compose" then
    run_cli({ "--compose" })
  elseif event == "cmd" and payload then
    local ok, command = pcall(noctalia.json.decode, payload)
    if ok and type(command) == "table" then
      command.seq = command.seq or (tostring(os.time()) .. "-ipc")
      handle_command(command)
    end
  end
end

refresh()
