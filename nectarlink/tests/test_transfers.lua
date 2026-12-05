-- Actual service, two same-named devices. All clipboard data, files and transports are fixtures.
dofile("tests/test_runtime.lua")
local a, b = string.rep("y", 52), string.rep("b", 51) .. "o"
local first = { id = a, name = "Phone", online = true }
local second = { id = b, name = "Phone", online = true }
local devices = { api = 2, devicesReady = true, devices = { first, second } }
local text, paths = "  fixture-PRIVATE\nsecond line  ", { "/a b/кириллица", "/fixture-PRIVATE\n#;?.txt" }
local token, intent, sequence = string.rep("a", 64), "", 0
local watcher, snapshot, picker, encodedSize
local jobs, launches, notices = {}, {}, {}
local function noPayload(v)
  if type(v) == "table" then
    for _, child in pairs(v) do noPayload(child) end
  elseif type(v) == "string" then
    assert(not v:find("PRIVATE", 1, true) and not v:find(token, 1, true))
  end
end
noctalia = {
  getConfig = function() end,
  readFile = function() return { port = 12345, token = token } end,
  pluginDir = function() return "/plugin with spaces" end,
  json = {
    decode = function(v) return v end,
    encode = function(v)
      if encodedSize and v.device and v.text then return string.rep("x", encodedSize) end
      return v
    end,
  },
  state = {
    watch = function(key, cb) assert(key == "nl.command") watcher = cb end,
    set = function(key, value) assert(key == "nl.snapshot") noPayload(value) snapshot = value end,
    get = function(key) assert(key == "nl.transferIntent") return intent end,
  },
  runAsync = function(argv, callback, timeout)
    noPayload(argv)
    launches[#launches + 1] = argv
    if callback then
      assert(argv[1] == "python3" and argv[3] == "/plugin with spaces/pick_files.py" and timeout == 60000)
      assert(#argv == 4 and argv[4]:find("Phone", 1, true))
      picker = callback
    end
    return true
  end,
  http = function(req, cb)
    local path = assert(req.url:match("^http://127%.0%.0%.1:12345(/.*)$"))
    assert(req.follow_redirects == false and req.headers[1] == "Authorization: Bearer " .. token)
    assert(req.method == "GET" or (req.method == "POST" and path == "/v1/send"))
    jobs[#jobs + 1] = { path = path, cb = cb, body = req.body }
    return true
  end,
  setUpdateInterval = function() end,
  notifyError = function(_, message) noPayload(message) notices[#notices + 1] = message end,
}
noctalia.notify = noctalia.notifyError
dofile("service.luau")
local function take(path)
  for i, job in ipairs(jobs) do
    if job.path == path then return table.remove(jobs, i) end
  end
  error("missing " .. path)
end
local function respond(path, data, status)
  local job = take(path)
  job.cb({ ok = not status or status == 200, status = status or 200, body = data })
  return job.body
end
local function noSends()
  for _, job in ipairs(jobs) do assert(job.path ~= "/v1/send") end
end
local function begin(action, device)
  sequence = sequence + 1
  intent = string.format("%032x", sequence)
  local cmd = { action = action == "clipboard" and action or "files_after_close", device = device or b,
    value = { action = action, request_id = intent, addressed = true, epoch = snapshot.cacheEpoch or 0 } }
  watcher(cmd)
  return cmd
end
local function clip()
  respond("/v1/clipboard", { ok = true, text = text, history = { { preview = "old-PRIVATE" } } })
end

watcher({ action = "refresh" })
respond("/v1/devices", devices)
local cmd = begin("clipboard")
watcher(cmd)
assert(snapshot.transferBusy)
clip()
respond("/v1/devices", { api = 2, devices = { second, first } })
local sent = respond("/v1/send", { ok = true })
assert(sent.device == b and sent.text == text and not sent.history and not sent.paths)
assert(not snapshot.transferBusy and notices[#notices]:find("accepted", 1, true))
watcher(cmd)
noSends()
for _, job in ipairs(jobs) do assert(job.path ~= "/v1/clipboard") end

for _, current in ipairs({ "", " \r\n " }) do
  begin("clipboard")
  respond("/v1/clipboard", { ok = true, text = current, history = { { preview = text } } })
  assert(not snapshot.transferBusy and notices[#notices]:find("No shareable text", 1, true))
  noSends()
end
begin("clipboard")
intent = "" -- Panel changed A→B→A without waiting for a service watch.
clip()
assert(not snapshot.transferBusy)
begin("clipboard")
clip()
respond("/v1/devices", { api = 2, devices = { first } })
assert(not snapshot.transferBusy)
begin("clipboard")
clip()
respond("/v1/devices", { devices = { first, second } }) -- Level 2 disappeared mid-action.
assert(not snapshot.transferBusy and #launches == 0)
begin("clipboard")
clip()
intent = ""
respond("/v1/devices", devices)
noSends()

begin("files")
assert(launches[1][4]:find(b:sub(1, 8), 1, true))
local before = #notices
picker({ exitCode = 10 })
assert(not snapshot.transferBusy and #notices == before)
begin("files")
picker({ exitCode = 0, stdout = paths })
respond("/v1/devices", devices)
sent = respond("/v1/send", { ok = true })
assert(sent.device == b and sent.paths[1] == paths[1] and sent.paths[2] == paths[2] and not sent.text)
for _, result in ipairs({
  { exitCode = 0, stdoutTruncated = true, stdout = paths },
  { exitCode = 11 }, { exitCode = 0, stdout = { "/first", "relative" } }, { timedOut = true },
}) do
  begin("files")
  picker(result)
  assert(not snapshot.transferBusy and not snapshot.filePickerUnavailable)
  noSends()
end
begin("files")
picker({ exitCode = 1 })
assert(snapshot.filePickerUnavailable and not snapshot.transferBusy)
local count = #launches
begin("open")
assert(#launches == count + 1 and #launches[#launches] == 1 and launches[#launches][1] == "nectarlink-desktop")
watcher({ action = "refresh" })
respond("/v1/devices", devices)
assert(not snapshot.filePickerUnavailable)

begin("files")
watcher({ action = "refresh" })
second.online = false
respond("/v1/devices", devices)
watcher({ action = "refresh" })
second.online = true
respond("/v1/devices", devices)
picker({ exitCode = 0, stdout = paths })
assert(not snapshot.transferBusy, "a reconnection must not revive an old file dialog")
noSends()
begin("files")
token = string.rep("c", 64)
watcher({ action = "refresh" })
respond("/v1/devices", devices)
assert(snapshot.transferBusy, "the old picker still owns its slot after a credential change")
picker({ exitCode = 0, stdout = paths })
assert(not snapshot.transferBusy)
noSends()

begin("clipboard")
clip()
encodedSize = 256 * 1024 + 1
respond("/v1/devices", devices)
assert(not snapshot.transferBusy and notices[#notices]:find("size limit", 1, true))
encodedSize = nil
noSends()
begin("clipboard")
clip()
respond("/v1/devices", devices)
local late = take("/v1/send")
for _ = 1, 18 do update() end
assert(not snapshot.transferBusy and notices[#notices]:find("No confirmation", 1, true))
before = #notices
late.cb({ ok = true, status = 200, body = { ok = true } })
assert(#notices == before)
noSends()
print("PASS: addressed text/files, full IDs, selection/offline/credential races, picker fallback and no retries")
