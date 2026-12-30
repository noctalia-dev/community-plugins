-- Mocked service tests: no real processes, compositor or Herdr server are used.
local file = assert(io.open(arg[1] or "herdr/service.luau", "r"))
local source = file:read("a")
file:close()

local function fixture(options)
  options = options or {}
  local calls, opened, errors, watches, notifications = {}, {}, {}, {}, {}
  local loaded = false
  local windows = options.windows or { { pid = 100, id = 42 } }
  local parents = options.parents or { [102] = 101, [101] = 100 }
  local context = {
    string = { trim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end },
    state = { get = function(key)
      if key == "herdr.settings" and options.hideAgentless ~= nil then
        return { hide_agentless_panes = options.hideAgentless }
      end
      return false
    end, set = function() end,
      watch = function(key, callback) watches[key] = callback end },
    commandExists = function(command)
      -- Herdr app mode: hc is installed and herdr is not.
      if command == "hc" then return options.app == true end
      if command == "herdr" and options.app then return false end
      if command == "herdr-app" then return options.noApp ~= true end
      if command == "setsid" then return options.noSetsid ~= true end
      return command ~= "herdr" or loaded
    end,
    getenv = function(name)
      if name == "SWAYSOCK" then return options.sway and "/mock/sway.sock" or "" end
      if name == "UMBRIEL_SOCKET" then return options.umbriel and "/mock/umbriel.sock" or "" end
      return name == "NIRI_SOCKET"
        and ((options.hyprland or options.sway or options.umbriel) and "" or "/mock/niri.sock") or ""
    end,
    readFile = function(path)
      if path == "/proc/sys/kernel/hostname" then return options.hostname end
      local pid = tonumber(path:match("/proc/(%d+)/stat"))
      if parents[pid] then return pid .. " (mock) S " .. parents[pid] .. " 0 0" end
    end,
    json = { decode = options.decode or function(value)
      if value == "windows" then return options.windows or windows end
      if value == "picked" then return options.picked end
    end },
    getConfig = function(key)
      if key == "show_other_machines" then return options.showOtherMachines == true end
      return false
    end,
    setUpdateInterval = function() end,
    tr = options.tr or function(key) return key end,
    log = function() end,
    notifyError = function(_, message) table.insert(errors, message) end,
    notify = function(title, body)
      table.insert(notifications, { title = title, body = body, callCount = #calls })
    end,
    runInTerminal = function(command) table.insert(opened, command); return true end,
  }
  context.runAsync = function(argv, callback)
    local command = table.concat(argv, " ")
    table.insert(calls, command)
    if options.spawnFail == command then return false end
    if command == "niri msg --json windows" then
      callback({ exitCode = options.listExit or 0, timedOut = options.listTimeout, stdout = options.windowsRaw or "windows" })
    elseif command == "ps -C herdr -o pid=,args=" then
      callback({ exitCode = options.psExit or 0, stdout = options.processes or "102 /home/me/.local/bin/herdr\n" })
    elseif command == "niri msg --json pick-window" then
      if options.deferPick then
        options.resolvePick = callback
      else
        callback({ exitCode = options.pickExit or 0, timedOut = options.pickTimeout,
          stdout = options.pickRaw or (options.picked and "picked" or "null") })
      end
    elseif command:match("^niri msg action focus%-window") or command:match("^hyprctl dispatch ") then
      callback({ exitCode = options.focusExit or 0, stdout = "" })
    elseif command:match("^herdr .*agent focus ") or command:match("^herdr agent focus ") then
      if options.deferAgent then options.resolveAgent = callback
      else callback({ exitCode = options.agentExit or 0, stdout = "" }) end
    elseif command == "herdr session list --json" and options.sessionListRaw then
      callback({ exitCode = 0, stdout = options.sessionListRaw })
    elseif command:match(" api snapshot$") and options.snapshotRaw then
      callback({ exitCode = 0, stdout = options.snapshotRaw })
    elseif command == "hyprctl clients -j" then
      callback({ exitCode = 0, stdout = options.clientsRaw or "[]" })
    elseif command == "hc ls --json" then
      callback({ exitCode = options.hcExit or 0, stdout = options.terminalsRaw or "" })
    elseif command:match("^herdr%-app do pane%.focus ") then
      callback({ exitCode = options.appFocusExit or 0, stdout = "" })
    elseif command == "umbriel windows --json" then
      callback({ exitCode = options.listExit or 0, timedOut = options.listTimeout,
        stdout = options.umbrielRaw or "[]" })
    elseif command:match("^umbriel msg window%-focus ") then
      callback({ exitCode = options.focusExit or 0, stdout = "" })
    elseif command:match("^swaymsg ") then
      callback({ exitCode = options.focusExit or 0, stdout = "" })
    elseif command:find("sh -c setsid -f herdr-app", 1, true) == 1 then
      -- The plain launch, or the launch that retries pane.focus while the app starts.
      local retry = command:find("pane.focus", 1, true) ~= nil
      callback({ exitCode = retry and (options.retryExit or 0) or 0, stdout = "" })
    elseif command:match("^herdr session stop ") or command:match("^herdr session delete ") then
      if options.deferLifecycle then options.resolveLifecycle = callback
      else callback({ exitCode = options.lifecycleExit or 0, stdout = "" }) end
    else
      callback({ exitCode = 1, stdout = "" }) -- No polling fixture needed for action tests.
    end
    return true
  end
  local env = setmetatable({ noctalia = context }, { __index = _G })
  local exported = assert(load(source .. [[
return { detect = detectSessionWindows, focus = focusWindowOrOpen,
  focusAgent = focusAgent, parse = sessionFromArgs, state = state }
]], "service.luau", "t", env))()
  loaded = true
  exported.command = watches["herdr.command"]
  return exported, calls, opened, errors, notifications
end

local count = 0
local function test(name, fn)
  fn()
  count = count + 1
  print("ok " .. count .. " - " .. name)
end
local function includes(values, needle)
  for _, value in ipairs(values) do if value == needle then return true end end
  return false
end

local function readFixture(name)
  local fixtureFile = assert(io.open("herdr/tests/fixtures/" .. name, "r"))
  local value = fixtureFile:read("a")
  fixtureFile:close()
  return value
end

local function decodeJson(value)
  -- Parse JSON text instead of substituting a canned table at the host boundary.
  local quoted = "'" .. value:gsub("'", "'\\''") .. "'"
  local process = assert(io.popen("python3 herdr/tests/decode_json.py " .. quoted .. " 2>/dev/null", "r"))
  local literal = process:read("a")
  local ok = process:close()
  if not ok then return nil end
  return assert(load("return " .. literal, "decoded JSON", "t", {}))()
end

test("JSON window array and picker object reach the existing focus path", function()
  local svc, calls, opened, errors = fixture({
    windowsRaw = readFixture("niri-windows.json"),
    pickRaw = readFixture("niri-picked-window.json"), decode = decodeJson,
  })
  svc.focus("default")
  svc.focus("default")
  local picks = 0
  for _, command in ipairs(calls) do if command == "niri msg --json pick-window" then picks = picks + 1 end end
  assert(picks == 1 and includes(calls, "niri msg action focus-window --id 43"))
  assert(not includes(calls, "niri msg action focus-window --id 44")) -- null PID is not a client.
  assert(#opened == 0 and #errors == 0)
end)

test("malformed window JSON cannot open another terminal", function()
  for _, raw in ipairs({ "[", "null", "false" }) do
    local svc, _, opened, errors = fixture({ windowsRaw = raw, decode = decodeJson })
    svc.focus("default")
    assert(#opened == 0 and #errors == 1)
  end
end)

test("malformed picker JSON reports an error while JSON null cancels silently", function()
  for _, raw in ipairs({ "{", "null" }) do
    local svc, _, opened, errors = fixture({
      windowsRaw = readFixture("niri-windows.json"), pickRaw = raw, decode = decodeJson,
    })
    svc.focus("default")
    assert(#opened == 0)
    assert(#errors == (raw == "null" and 0 or 1))
    assert(svc.state.action.status == (raw == "null" and "cancelled" or "error"))
  end
end)

test("default session maps through shell ancestry, with Niri preferred over installed hyprctl", function()
  local svc, calls = fixture()
  svc.detect(function(windows, err)
    assert(not err and windows.default.id == "42")
    assert(windows.default.compositor == "niri")
  end)
  assert(not includes(calls, "hyprctl clients -j"))
end)

test("named attachment syntax and non-client exclusions", function()
  local svc = fixture()
  assert(svc.parse("herdr") == "default")
  assert(svc.parse("herdr attach") == "default")
  assert(svc.parse("herdr --session project") == "project")
  assert(svc.parse("herdr --session=project") == "project")
  assert(svc.parse("herdr session attach project") == "project")
  assert(svc.parse("herdr --handoff --session project") == "project")
  for _, command in ipairs({ "herdr server", "herdr api snapshot", "herdr agent focus p:q", "herdr --remote host", "herdr --session project status" }) do
    assert(svc.parse(command) == nil, command)
  end
end)

test("one Herdr-titled window among shared-PID terminals needs no picker", function()
  for _, title in ipairs({ "herdr", "HerdR", "Herdr: project", "herdr - project" }) do
    local svc, calls, opened, errors, notifications = fixture({ windows = {
      { pid = 100, id = 42, title = "shell" }, { pid = 100, id = 43, title = title },
    } })
    svc.focus("default")
    assert(includes(calls, "niri msg action focus-window --id 43"), title)
    assert(not includes(calls, "niri msg --json pick-window"))
    assert(#notifications == 0)
    assert(#opened == 0 and #errors == 0)
  end
end)

test("picker notification names the session and explains cancellation before selection", function()
  local translationFile = assert(io.open("herdr/translations/en.json", "r"))
  local english = assert(decodeJson(translationFile:read("a")))
  translationFile:close()
  for _, sessionName in ipairs({ "default", "project" }) do
    local options = {
      windows = { { pid = 100, id = 42 }, { pid = 100, id = 43 } }, deferPick = true,
      processes = "102 herdr --session " .. sessionName,
      tr = function(key, values)
        if key == "notify.pick_window" then return english.notify.pick_window end
        if key == "action.pick_window" then
          assert(values.session == sessionName)
          return (english.action.pick_window:gsub("{session}", values.session))
        end
        return key
      end,
    }
    local svc, calls, opened, errors, notifications = fixture(options)
    svc.focus(sessionName)
    assert(options.resolvePick and #notifications == 1)
    local notification = notifications[1]
    assert(notification.title == english.notify.pick_window)
    assert(notification.body:find('"' .. sessionName .. '"', 1, true))
    assert(notification.body:find("Esc", 1, true))
    assert(calls[notification.callCount + 1] == "niri msg --json pick-window")
    options.resolvePick({ exitCode = 0, stdout = "null" })
    assert(#notifications == 1 and #opened == 0 and #errors == 0)
  end
end)

test("default and Herdr-prefixed workspace titles take precedence over a generic title", function()
  for _, title in ipairs({ "test-host: project", "Herdr: test-host: project", "herdr - test-host: project" }) do
    local svc, calls = fixture({ hostname = "test-host\n", windows = {
      { pid = 100, id = 42, title = "herdr" }, { pid = 100, id = 43, title = title },
    } })
    svc.state.sessions = { { name = "default", projects = { "project" } } }
    svc.focus("default")
    assert(includes(calls, "niri msg action focus-window --id 43"), title)
    assert(not includes(calls, "niri msg --json pick-window"))
  end
end)

test("default titles distinguish two named sessions sharing a terminal process", function()
  local svc, calls = fixture({ hostname = "test-host", windows = {
    { pid = 100, id = 42, title = "test-host: alpha" },
    { pid = 100, id = 43, title = "test-host: beta" },
  }, processes = "102 herdr --session project\n202 herdr --session project2\n",
    parents = { [102] = 100, [202] = 100 } })
  svc.state.sessions = {
    { name = "project", projects = { "alpha" } }, { name = "project2", projects = { "beta" } },
  }
  svc.focus("project")
  svc.focus("project2")
  assert(includes(calls, "niri msg action focus-window --id 42"))
  assert(includes(calls, "niri msg action focus-window --id 43"))
  assert(not includes(calls, "niri msg --json pick-window"))
end)

test("Herdr session labels respect name boundaries, punctuation and case", function()
  for _, names in ipairs({ { "project", "project2" }, { "app.v2", "appXv2" }, { "Prod", "prod" } }) do
    local svc, calls = fixture({ windows = {
      { pid = 100, id = 42, title = "herdr [" .. names[1] .. "]" },
      { pid = 100, id = 43, title = "herdr [" .. names[2] .. "]" },
    }, processes = "102 herdr --session " .. names[1] .. "\n202 herdr --session " .. names[2] .. "\n",
      parents = { [102] = 100, [202] = 100 } })
    svc.focus(names[1])
    assert(includes(calls, "niri msg action focus-window --id 42"))
    assert(not includes(calls, "niri msg action focus-window --id 43"))
    svc.focus(names[2])
    assert(includes(calls, "niri msg action focus-window --id 43"))
    assert(not includes(calls, "niri msg --json pick-window"))
  end
end)

test("generic titles do not guess between sessions sharing one terminal process", function()
  local svc, calls = fixture({ windows = {
    { pid = 100, id = 42, title = "herdr" }, { pid = 100, id = 43, title = "shell" },
  }, processes = "102 herdr\n202 herdr --session project\n", parents = { [102] = 100, [202] = 100 },
    picked = { id = 43 } })
  svc.focus("project")
  assert(includes(calls, "niri msg --json pick-window"))
  assert(includes(calls, "niri msg action focus-window --id 43"))
  assert(not includes(calls, "niri msg action focus-window --id 42"))
end)

test("overlapping workspace labels stay ambiguous for shared-process sessions", function()
  local svc, calls = fixture({ hostname = "test-host", windows = {
    { pid = 100, id = 42, title = "test-host: common" }, { pid = 100, id = 43, title = "shell" },
  }, processes = "102 herdr\n202 herdr --session project\n", parents = { [102] = 100, [202] = 100 },
    picked = { id = 42 } })
  svc.state.sessions = {
    { name = "default", projects = { "common" } }, { name = "project", projects = { "common" } },
  }
  svc.focus("default")
  assert(includes(calls, "niri msg --json pick-window"))
end)

test("another session in a separate terminal process does not prevent title matching", function()
  local svc, calls = fixture({ windows = {
    { pid = 100, id = 42, title = "shell" }, { pid = 100, id = 43, title = "herdr" },
    { pid = 200, id = 44, title = "herdr" },
  }, processes = "102 herdr\n202 herdr --session project\n", parents = { [102] = 100, [202] = 200 } })
  svc.focus("default")
  assert(includes(calls, "niri msg action focus-window --id 43"))
  assert(not includes(calls, "niri msg --json pick-window"))
end)

test("matching titles outside the session's PID candidates are ignored", function()
  local svc, calls = fixture({ windows = {
    { pid = 100, id = 42, title = "shell" }, { pid = 100, id = 43, title = "shell" },
    { pid = 200, id = 44, title = "herdr" },
  }, picked = { id = 42 } })
  svc.focus("default")
  assert(includes(calls, "niri msg --json pick-window"))
  assert(not includes(calls, "niri msg action focus-window --id 44"))
end)

test("identical Herdr titles still use the picker", function()
  local svc, calls = fixture({ windows = {
    { pid = 100, id = 42, title = "herdr" }, { pid = 100, id = 43, title = "herdr" },
  }, picked = { id = 43 } })
  svc.focus("default")
  assert(includes(calls, "niri msg --json pick-window"))
  assert(includes(calls, "niri msg action focus-window --id 43"))
end)

test("mentions of Herdr in editor titles and paths do not select a window", function()
  for _, title in ipairs({ "vim /repo/herdr/service.luau", "herdr.md", "myherdr" }) do
    local svc, calls = fixture({ windows = {
      { pid = 100, id = 42, title = title }, { pid = 100, id = 43, title = "shell" },
    }, picked = { id = 43 } })
    svc.focus("default")
    assert(includes(calls, "niri msg --json pick-window"), title)
  end
end)

test("remembered user choices take precedence over a newly recognizable title", function()
  local options = { windows = {
    { pid = 100, id = 42, title = "shell" }, { pid = 100, id = 43, title = "shell" },
  }, picked = { id = 42 } }
  local svc, calls = fixture(options)
  svc.focus("default")
  options.windows[2].title = "herdr"
  svc.focus("default")
  assert(not includes(calls, "niri msg action focus-window --id 43"))
end)

test("automatic title matches are re-evaluated at every click", function()
  local options = { windows = {
    { pid = 100, id = 42, title = "shell" }, { pid = 100, id = 43, title = "herdr" },
  } }
  local svc, calls = fixture(options)
  svc.focus("default")
  options.windows[1].title, options.windows[2].title = "herdr", "shell"
  svc.focus("default")
  assert(includes(calls, "niri msg action focus-window --id 43"))
  assert(includes(calls, "niri msg action focus-window --id 42"))
  assert(not includes(calls, "niri msg --json pick-window"))
end)

test("title matching uses the decoded Niri JSON field", function()
  local svc, calls = fixture({ decode = decodeJson,
    windowsRaw = ' [{"id":42,"pid":100,"title":"shell"},{"id":43,"pid":100,"title":"Herdr"}] ',
  })
  svc.focus("default")
  assert(includes(calls, "niri msg action focus-window --id 43"))
  assert(not includes(calls, "niri msg --json pick-window"))
end)

test("command watcher allows stop/delete/refresh while serializing focus during a picker", function()
  for _, action in ipairs({ "stop_session", "delete_session" }) do
    local sessionName = action == "stop_session" and "default" or "stopped"
    local command = action == "stop_session" and "herdr session stop default --json"
      or "herdr session delete stopped --json"
    for _, outcome in ipairs({ "success", "error", "spawn failure" }) do
      local options = {
        windows = { { pid = 100, id = 42 }, { pid = 100, id = 43 } },
        picked = { id = 43 }, deferPick = true,
        lifecycleExit = outcome == "error" and 1 or 0,
        spawnFail = outcome == "spawn failure" and command or nil,
      }
      local svc, calls, opened = fixture(options)
      svc.state.sessions = { { name = "default", running = true }, { name = "stopped", running = false } }
      svc.command({ action = "focus_agent", session = "default", pane = "pane:1" })
      assert(options.resolvePick, "focus must reach the picker")
      svc.command({ action = action, session = sessionName })
      assert(includes(calls, command), action .. " was dropped during the picker")
      local before = #calls
      svc.command({ action = "focus_agent", session = "default", pane = "pane:2" })
      svc.command({ action = "open_session", session = "default" })
      assert(#calls == before, outcome .. " released another operation's focus lock")
      svc.command({ action = "refresh" })
      assert(#calls > before and includes(calls, "herdr session list --json"))
      options.resolvePick({ exitCode = 0, stdout = "picked" })
      svc.command({ action = "focus_agent", session = "default", pane = "pane:2" })
      assert(includes(calls, "herdr agent focus pane:2"), "picker completion must release the lock")
      assert(#opened == 0)
    end
  end
end)

test("a late lifecycle completion cannot release a newer focus operation", function()
  local options = {
    windows = { { pid = 100, id = 42 }, { pid = 100, id = 43 } },
    picked = { id = 43 }, deferPick = true, deferLifecycle = true, deferAgent = true,
  }
  local svc, calls = fixture(options)
  svc.state.sessions = { { name = "default", running = true } }
  svc.command({ action = "open_session", session = "default" })
  svc.command({ action = "stop_session", session = "default" })
  assert(options.resolvePick and options.resolveLifecycle)
  options.resolvePick({ exitCode = 0, stdout = "picked" })
  svc.command({ action = "focus_agent", session = "default", pane = "pane:1" })
  assert(options.resolveAgent)
  options.resolveLifecycle({ exitCode = 0, stdout = "" })
  local before = #calls
  svc.command({ action = "focus_agent", session = "default", pane = "pane:2" })
  assert(#calls == before)
  options.resolveAgent({ exitCode = 0, stdout = "" })
end)

test("invalid lifecycle requests do not release the picker lock", function()
  local options = { windows = { { pid = 100, id = 42 }, { pid = 100, id = 43 } }, deferPick = true }
  local svc, calls = fixture(options)
  svc.state.sessions = { { name = "default", running = true } }
  svc.command({ action = "open_session", session = "default" })
  svc.command({ action = "stop_session", session = "bad/name" })
  svc.command({ action = "delete_session", session = "missing" })
  local before = #calls
  svc.command({ action = "focus_agent", session = "default", pane = "pane:1" })
  assert(#calls == before)
  options.resolvePick({ exitCode = 0, stdout = "null" })
end)

test("incomplete window and process polls preserve the remembered choice", function()
  for _, incomplete in ipairs({ "windows", "processes" }) do
    local options = {
      windows = { { pid = 100, id = 42 }, { pid = 200, id = 43 } }, picked = { id = 43 },
      processes = "102 herdr\n202 herdr\n", parents = { [102] = 100, [202] = 200 },
    }
    local svc, calls = fixture(options)
    svc.focus("default")
    local originalWindows, originalProcesses = options.windows, options.processes
    if incomplete == "windows" then options.windows = { { pid = 100, id = 42 } }
    else options.processes = "102 herdr\n" end
    svc.detect(function(windows, err)
      assert(not err and windows.default.id == "42")
    end)
    options.windows, options.processes = originalWindows, originalProcesses
    svc.focus("default")
    local picks = 0
    for _, command in ipairs(calls) do if command == "niri msg --json pick-window" then picks = picks + 1 end end
    assert(picks == 1, incomplete .. " poll discarded the remembered choice")
    assert(includes(calls, "niri msg action focus-window --id 43"))
  end
end)

test("a click invalidates a genuinely missing remembered window", function()
  local options = { windows = { { pid = 100, id = 42 }, { pid = 100, id = 43 } }, picked = { id = 43 } }
  local svc, calls = fixture(options)
  svc.focus("default")
  options.windows = { { pid = 100, id = 42 } }
  svc.focus("default")
  assert(includes(calls, "niri msg action focus-window --id 42"))
  options.windows = { { pid = 100, id = 42 }, { pid = 100, id = 43 } }
  svc.focus("default")
  local picks = 0
  for _, command in ipairs(calls) do if command == "niri msg --json pick-window" then picks = picks + 1 end end
  assert(picks == 2, "click-time validation must forget the missing window")
end)

test("failed click-time discovery keeps the remembered choice for retry", function()
  local options = { windows = { { pid = 100, id = 42 }, { pid = 100, id = 43 } }, picked = { id = 43 } }
  local svc, calls, opened = fixture(options)
  svc.focus("default")
  options.listExit = 1
  svc.focus("default")
  options.listExit = 0
  svc.focus("default")
  local picks = 0
  for _, command in ipairs(calls) do if command == "niri msg --json pick-window" then picks = picks + 1 end end
  assert(picks == 1 and #opened == 0)
end)

test("agent click focuses pane then existing Niri window without opening a terminal", function()
  local svc, calls, opened = fixture()
  svc.focusAgent("default", "pane:1")
  assert(calls[1] == "herdr agent focus pane:1")
  assert(includes(calls, "niri msg action focus-window --id 42"))
  assert(#opened == 0)
end)

test("named session focuses its existing terminal", function()
  local svc, calls, opened = fixture({ processes = "102 herdr --session project" })
  svc.focusAgent("project", "pane:2")
  assert(calls[1] == "herdr --session project agent focus pane:2")
  assert(includes(calls, "niri msg action focus-window --id 42"))
  assert(#opened == 0)
end)

test("absent client opens requested named session", function()
  local svc, _, opened = fixture({ processes = "", psExit = 1 })
  svc.focus("project")
  assert(#opened == 1 and opened[1] == "herdr --session project")
end)

test("no windows opens default session", function()
  local svc, _, opened = fixture({ windows = {} })
  svc.focus("default")
  assert(#opened == 1 and opened[1] == "herdr")
end)

test("cancelled window selection stays quiet and permits a later retry", function()
  local svc, calls, opened, errors = fixture({ windows = { { pid = 100, id = 42 }, { pid = 100, id = 43 } } })
  svc.focus("default")
  assert(#opened == 0 and #errors == 0 and svc.state.action.status == "cancelled")
  assert(not includes(calls, "niri msg action focus-window --id 42"))
  svc.focus("default")
  local picks = 0
  for _, command in ipairs(calls) do if command == "niri msg --json pick-window" then picks = picks + 1 end end
  assert(picks == 2)
end)

test("shared PID prompts once and remembers the selected window", function()
  local svc, calls, opened, errors, notifications = fixture({ windows = { { pid = 100, id = 42 }, { pid = 100, id = 43 } }, picked = { id = 43 } })
  svc.focus("default")
  svc.focus("default")
  local picks = 0
  for _, command in ipairs(calls) do if command == "niri msg --json pick-window" then picks = picks + 1 end end
  assert(picks == 1 and includes(calls, "niri msg action focus-window --id 43"))
  assert(#notifications == 1 and notifications[1].title == "notify.pick_window")
  assert(#opened == 0 and #errors == 0)
end)

test("selecting an unrelated window never focuses it", function()
  local svc, calls, opened, errors = fixture({ windows = { { pid = 100, id = 42 }, { pid = 100, id = 43 } }, picked = { id = 99 } })
  svc.focus("default")
  assert(not includes(calls, "niri msg action focus-window --id 99"))
  assert(#opened == 0 and #errors == 0 and svc.state.action.status == "cancelled")
end)

test("real picker failures still report an error", function()
  for _, extra in ipairs({ { pickExit = 1 }, { pickTimeout = true }, { pickRaw = "garbled" }, { spawnFail = "niri msg --json pick-window" } }) do
    extra.windows = { { pid = 100, id = 42 }, { pid = 100, id = 43 } }
    local svc, _, opened, errors = fixture(extra)
    svc.focus("default")
    assert(#opened == 0 and errors[1] == "error.niri_picker_failed")
  end
end)

test("multiple attached clients retain a valid selection when process order changes", function()
  local options = { windows = { { pid = 100, id = 42 }, { pid = 200, id = 43 } }, picked = { id = 43 },
    processes = "102 herdr\n202 herdr\n", parents = { [102] = 100, [202] = 200 } }
  local svc, calls, opened, errors = fixture(options)
  svc.focus("default")
  options.processes = "202 herdr\n102 herdr\n"
  svc.focus("default")
  local picks, focuses = 0, 0
  for _, command in ipairs(calls) do
    if command == "niri msg --json pick-window" then picks = picks + 1 end
    if command == "niri msg action focus-window --id 43" then focuses = focuses + 1 end
  end
  assert(picks == 1 and focuses == 2 and #opened == 0 and #errors == 0)
end)

test("rapid clicks start only one picker and do not send another agent focus", function()
  local options = { windows = { { pid = 100, id = 42 }, { pid = 100, id = 43 } }, picked = { id = 43 }, deferPick = true }
  local svc, calls, opened, errors, notifications = fixture(options)
  svc.focusAgent("default", "pane:1")
  svc.focusAgent("default", "pane:2")
  svc.focus("default")
  local picks = 0
  for _, command in ipairs(calls) do if command == "niri msg --json pick-window" then picks = picks + 1 end end
  assert(picks == 1 and not includes(calls, "herdr agent focus pane:2"))
  assert(#notifications == 1 and notifications[1].title == "notify.pick_window")
  options.resolvePick({ exitCode = 0, stdout = "picked" })
  assert(includes(calls, "niri msg action focus-window --id 43"))
  assert(#opened == 0 and #errors == 0)
end)

test("focus is serialized even while the initial Herdr command is pending", function()
  local options = { deferAgent = true }
  local svc, calls, opened, errors = fixture(options)
  svc.focusAgent("default", "pane:1")
  svc.focusAgent("default", "pane:2")
  svc.focus("default")
  assert(#calls == 1)
  options.resolveAgent({ exitCode = 0, stdout = "" })
  assert(includes(calls, "niri msg action focus-window --id 42"))
  assert(#opened == 0 and #errors == 0)
end)

test("new candidates opened during selection are accepted after revalidation", function()
  local options = { windows = { { pid = 100, id = 42 }, { pid = 100, id = 43 } }, picked = { id = 44 }, deferPick = true }
  local svc, calls, opened, errors = fixture(options)
  svc.focus("default")
  table.insert(options.windows, { pid = 100, id = 44 })
  options.resolvePick({ exitCode = 0, stdout = "picked" })
  assert(includes(calls, "niri msg action focus-window --id 44"))
  assert(#opened == 0 and #errors == 0)
end)

test("closed selected window is rejected on revalidation without a new terminal", function()
  local options = { windows = { { pid = 100, id = 42 }, { pid = 100, id = 43 } }, picked = { id = 43 }, deferPick = true }
  local svc, calls, opened, errors = fixture(options)
  svc.focus("default")
  options.windows = { { pid = 100, id = 42 } }
  options.resolvePick({ exitCode = 0, stdout = "picked" })
  assert(not includes(calls, "niri msg action focus-window --id 43"))
  assert(#opened == 0 and #errors == 0)
end)

test("panel closes before publishing a focus command, but not for refresh", function()
  local events, callbacks = {}, nil
  local env = setmetatable({
    require = function() return { build = function(_, options) callbacks = options; return {} end } end,
    noctalia = { state = { get = function() return {} end, watch = function() end,
      set = function(key) if key == "herdr.command" then table.insert(events, "command") end end } },
    panel = { render = function() end, close = function() table.insert(events, "close") end },
  }, { __index = _G })
  assert(loadfile("herdr/panel.luau", "t", env))()
  callbacks.request("focus_agent", "default", "pane:1")
  assert(events[1] == "close" and events[2] == "command")
  events = {}
  callbacks.request("refresh")
  assert(#events == 1 and events[1] == "command")
end)

test("cancelled picker status renders silently while errors retain their message", function()
  local ui = setmetatable({}, { __index = function(_, kind)
    return function(props, children) return { props = props, children = children or {} } end
  end })
  local env = setmetatable({ ui = ui, noctalia = {
    tr = function(key) return key end,
    state = { get = function() return nil end },
  } }, { __index = _G })
  local view = assert(loadfile("herdr/panel_view.luau", "t", env))()
  local function contains(node, message)
    if node.props.text == message then return true end
    for _, child in ipairs(node.children) do if contains(child, message) then return true end end
    return false
  end
  for _, status in ipairs({ "cancelled", "error" }) do
    local message = "action.selection_cancelled"
    local tree = view.build({ available = true, sessions = {}, action = { status = status, message = message } })
    assert(contains(tree, message) == (status == "error"))
  end
end)

test("failed or timed-out window listing does not create duplicate terminals", function()
  for _, options in ipairs({ { listExit = 1 }, { listTimeout = true }, { spawnFail = "niri msg --json windows" } }) do
    local svc, _, opened, errors = fixture(options)
    svc.focus("default")
    assert(#opened == 0 and #errors == 1)
  end
end)

test("process-list errors do not create duplicate terminals", function()
  local svc, _, opened, errors = fixture({ psExit = 2 })
  svc.focus("default")
  assert(#opened == 0 and #errors == 1)
end)

test("failed focus reports an error without creating duplicate terminals", function()
  for _, options in ipairs({ { focusExit = 1 }, { spawnFail = "niri msg action focus-window --id 42" } }) do
    local svc, _, opened, errors = fixture(options)
    svc.focus("default")
    assert(#opened == 0 and errors[1] == "error.niri_focus_failed")
  end
end)

test("window ID zero is accepted and invalid window records are ignored", function()
  local svc, calls = fixture({ windows = { { id = "bad", pid = 100 }, { id = 0, pid = 100 }, { id = 10 } } })
  svc.focus("default")
  assert(includes(calls, "niri msg action focus-window --id 0"))
end)

test("Hyprland focus behavior remains available outside Niri", function()
  local svc, calls, opened = fixture({ hyprland = true })
  svc.state.sessions = { { name = "default", window = { address = "0x123", workspace = "2" } } }
  svc.focus("default")
  assert(includes(calls, 'hyprctl dispatch hl.dsp.focus({ window = "address:0x123" })'))
  assert(#opened == 0)
end)

test("Umbriel maps sessions through shell ancestry, preferred over installed hyprctl", function()
  local svc, calls = fixture({ umbriel = true, decode = decodeJson, umbrielRaw = [=[[
    {"id":"a1","pid":100,"title":"shell","app_id":"kitty","focused":true,"active":false},
    {"id":"a2","pid":100,"title":"herdr","app_id":"kitty","focused":false,"active":true},
    {"id":"a3","pid":100,"title":"other","app_id":"kitty"},
    {"id":"x9","pid":null,"app_id":"layer"}
  ]]=] })
  svc.detect(function(windows)
    assert(windows.default.compositor == "umbriel" and windows.default.id == "a2")
  end)
  assert(includes(calls, "umbriel windows --json"))
  assert(not includes(calls, "hyprctl clients -j") and not includes(calls, "niri msg --json windows"))
  assert(svc.state.hyprland_focus == false)
end)

test("Umbriel picks the remembered focus, then the first window, and skips bad records", function()
  local function detected(raw)
    local svc = fixture({ umbriel = true, decode = decodeJson, umbrielRaw = raw })
    local result
    svc.detect(function(windows) result = windows.default end)
    return result
  end
  assert(detected('[{"id":"b1","pid":100},{"id":"b2","pid":100,"focused":true}]').id == "b2")
  assert(detected('[{"id":"c1","pid":100},{"id":"c2","pid":100}]').id == "c1")
  assert(detected('{"ok":[{"id":"d1","pid":100}]}').id == "d1")
  assert(detected('[{"id":"e 1;rm","pid":100,"active":true},{"id":7,"pid":100},{"id":"e2","pid":100}]').id == "e2")
  assert(detected('[{"id":"-h","pid":100,"active":true},{"id":"e2","pid":100}]').id == "e2")
  assert(detected('[{"id":"f1","pid":0}]') == nil)
  assert(detected("[") == nil)
  assert(detected('{"err":"boom"}') == nil)
  assert(detected('{"ok":false}') == nil)
end)

local function umbrielDetect(options, sessions)
  options.umbriel, options.decode = true, decodeJson
  local svc = fixture(options)
  svc.state.sessions = sessions or {}
  local result
  svc.detect(function(windows) result = windows end)
  return result
end

test("Umbriel prefers a session-titled window over the active window of the same terminal", function()
  for _, title in ipairs({ "test-host: project", "Herdr: test-host: project", "herdr" }) do
    local windows = umbrielDetect({ hostname = "test-host\n", umbrielRaw = [=[[
      {"id":"w1","pid":100,"title":"shell","active":true,"focused":true},
      {"id":"w2","pid":100,"title":"]=] .. title .. [=["}
    ]]=] }, { { name = "default", projects = { "project" } } })
    assert(windows.default.id == "w2", title)
  end
end)

test("Umbriel breaks title ties and title misses by active, focused, then list order", function()
  local windows = umbrielDetect({ hostname = "test-host", umbrielRaw = [=[[
    {"id":"t1","pid":100,"title":"test-host: project"},
    {"id":"t2","pid":100,"title":"test-host: project","focused":true},
    {"id":"t3","pid":100,"title":"shell","active":true}
  ]]=] }, { { name = "default", projects = { "project" } } })
  assert(windows.default.id == "t2")
  windows = umbrielDetect({ hostname = "test-host", umbrielRaw = [=[[
    {"id":"u1","pid":100,"title":"vim"},
    {"id":"u2","pid":100,"title":"shell","active":true}
  ]]=] }, { { name = "default", projects = { "project" } } })
  assert(windows.default.id == "u2")
end)

test("Umbriel keeps two sessions sharing a terminal process on their own windows", function()
  local windows = umbrielDetect({ hostname = "test-host", umbrielRaw = [=[[
    {"id":"s1","pid":100,"title":"test-host: alpha","active":true},
    {"id":"s2","pid":100,"title":"test-host: beta"}
  ]]=], processes = "102 herdr --session project\n202 herdr --session project2\n",
    parents = { [102] = 100, [202] = 100 } }, {
    { name = "project", projects = { "alpha" } }, { name = "project2", projects = { "beta" } },
  })
  assert(windows.project.id == "s1" and windows.project2.id == "s2")
end)

test("Umbriel collects candidates from every terminal attached to a session", function()
  local windows = umbrielDetect({ hostname = "test-host", umbrielRaw = [=[[
    {"id":"p1","pid":100,"title":"shell","active":true},
    {"id":"p2","pid":200,"title":"test-host: project"}
  ]]=], processes = "102 herdr\n202 herdr\n", parents = { [102] = 100, [202] = 200 } },
    { { name = "default", projects = { "project" } } })
  assert(windows.default.ids.p1 and windows.default.ids.p2 and windows.default.id == "p2")
end)

test("Umbriel focuses the mapped window, or opens a terminal", function()
  local svc, calls, opened = fixture({ umbriel = true })
  svc.state.sessions = { { name = "default", window = { compositor = "umbriel", id = "a2" } } }
  svc.focus("default")
  assert(includes(calls, "umbriel msg window-focus a2") and #opened == 0)
  assert(svc.state.action.message == "action.focused")

  svc, calls, opened = fixture({ umbriel = true, focusExit = 1 })
  svc.state.sessions = { { name = "default", window = { compositor = "umbriel", id = "a2" } } }
  svc.focus("default")
  assert(includes(calls, "umbriel msg window-focus a2") and opened[1] == "herdr")

  svc, calls, opened = fixture({ umbriel = true })
  svc.state.sessions = { { name = "project", window = { compositor = "umbriel", id = "a2;rm" } },
    { name = "other" } }
  svc.focus("project")
  svc.focus("other")
  svc.state.sessions = { { name = "flag", window = { compositor = "umbriel", id = "--config" } } }
  svc.focus("flag")
  for _, command in ipairs(calls) do assert(not command:match("^umbriel msg"), command) end
  assert(opened[1] == "herdr --session project" and opened[2] == "herdr --session other")
end)

test("Umbriel agent click focuses the pane, then the session window", function()
  local svc, calls, opened = fixture({ umbriel = true })
  svc.state.sessions = { { name = "default", window = { compositor = "umbriel", id = "a2" } } }
  svc.focusAgent("default", "p:1")
  assert(includes(calls, "herdr agent focus p:1"))
  assert(includes(calls, "umbriel msg window-focus a2") and #opened == 0)
end)

test("Refresh keeps its identity through polling and ignores clicks while busy", function()
  local snapshot = { available = true, sessions = {}, refreshing = false }
  local watches, commands, tree = {}, {}, nil
  local ui = setmetatable({}, { __index = function(_, kind)
    return function(props, children) return { props = props, children = children or {} } end
  end })
  local env = setmetatable({ ui = ui, noctalia = {
    tr = function(key) return key end,
    state = {
      get = function(key) if key == "herdr.state" then return snapshot end end,
      watch = function(key, callback) watches[key] = callback end,
      set = function(key, value) if key == "herdr.command" then table.insert(commands, value) end end,
    },
  }, panel = { render = function(value) tree = value end, close = function() end } }, { __index = _G })
  local view = assert(loadfile("herdr/panel_view.luau", "t", env))()
  env.require = function() return view end
  assert(loadfile("herdr/panel.luau", "t", env))()
  local function refreshButton(node)
    if node.props.glyph == "refresh" then return node.props end
    for _, child in ipairs(node.children) do
      local found = refreshButton(child)
      if found then return found end
    end
  end
  for cycle = 1, 3 do
    snapshot.refreshing = true
    watches["herdr.state"](snapshot)
    local busy = assert(refreshButton(tree))
    assert(busy.enabled ~= false, "background polling must not disable the focused button")
    assert(busy.key == "refresh", "keep the same control identity across renders")
    busy.onClick()
    assert(#commands == cycle - 1, "clicks during polling must not queue another refresh")

    snapshot.refreshing = false
    watches["herdr.state"](snapshot)
    local ready = assert(refreshButton(tree))
    assert(ready.enabled ~= false and ready.key == busy.key)
    ready.onClick()
    assert(#commands == cycle and commands[cycle].action == "refresh")
  end
end)

local LAUNCH = "sh -c setsid -f herdr-app </dev/null >/dev/null 2>&1"
local function retried(calls, address)
  for _, command in ipairs(calls) do
    if command:find(LAUNCH .. " && ", 1, true) == 1 and command:sub(-#address - 4) == " sh " .. address then
      return true
    end
  end
  return false
end

local function appFixture(options)
  options.app = true
  options.decode = decodeJson
  options.terminalsRaw = options.terminalsRaw or readFixture("hc-ls.json")
  return fixture(options)
end

test("Herdr app terminals are listed by space, without session actions", function()
  local svc, calls = appFixture({ sway = true })
  assert(calls[1] == "hc ls --json")
  local session = svc.state.sessions[1]
  assert(#svc.state.sessions == 1 and session.name == "herdr-app" and session.app == true)
  assert(svc.state.agents == 3 and svc.state.blocked == 1 and svc.state.working == 1 and svc.state.idle == 1)
  assert(session.workspaces == #session.workspace_list and session.workspaces == 2) -- No shell-only space.
  local api, docs = session.workspace_list[1], session.workspace_list[2]
  assert(api.label == "api" and api.status == "blocked" and #api.children == 2) -- The shell is hidden.
  assert(api.children[1].pane == "t2" and api.children[1].title == "client" and api.children[1].tab == "client")
  assert(docs.label == "docs" and docs.children[1].title == "notes")
  svc.command({ action = "stop_session", session = "herdr-app" })
  svc.command({ action = "delete_session", session = "herdr-app" })
  for _, command in ipairs(calls) do assert(not command:match("^herdr "), command) end
end)

test("Herdr app agent click shows its pane, then raises the app window", function()
  local svc, calls, opened, errors = appFixture({ sway = true })
  svc.command({ action = "focus_agent", session = "herdr-app", pane = "t2" })
  assert(includes(calls, "herdr-app do pane.focus --terminal t2"))
  assert(includes(calls, 'swaymsg [app_id="herdr-app"] focus'))
  assert(not includes(calls, LAUNCH) and #opened == 0 and #errors == 0)

  svc, calls = appFixture({ windowsRaw = '[{"id":7,"pid":5,"app_id":"herdr-app"}]' })
  svc.command({ action = "focus_agent", session = "herdr-app", pane = "t2" })
  assert(includes(calls, "niri msg action focus-window --id 7"))
end)

test("Herdr app opens its window when there is none to raise", function()
  local svc, calls, opened = appFixture({ sway = true, focusExit = 2 })
  svc.command({ action = "open_session", session = "herdr-app" })
  assert(includes(calls, LAUNCH) and #opened == 0)
  -- Sway cannot tell a missing window from a refused raise.
  assert(svc.state.action.status == "success" and svc.state.action.message == "action.app_shown")

  svc, calls = appFixture({ windowsRaw = "[]" })
  svc.command({ action = "open_session", session = "herdr-app" })
  assert(includes(calls, LAUNCH) and svc.state.action.message == "action.opened")
end)

test("Herdr app rejects bad targets and reports a failed pane focus", function()
  local svc, calls, _, errors = appFixture({ sway = true, appFocusExit = 1, retryExit = 1 })
  svc.command({ action = "focus_agent", session = "herdr-app", pane = "t2; rm" })
  assert(svc.state.action.message == "error.invalid_target" and #errors == 0)
  svc.command({ action = "focus_agent", session = "herdr-app", pane = "t2" })
  assert(retried(calls, "t2"), "a failed focus opens the app and retries")
  assert(#errors == 1 and errors[1] == "error.app_focus_failed" and svc.state.action.status == "error")
  assert(not includes(calls, 'swaymsg [app_id="herdr-app"] focus'))
end)

test("Herdr app agent click opens a closed app window, then focuses the agent", function()
  local svc, calls, _, errors = appFixture({ sway = true, appFocusExit = 1 })
  svc.command({ action = "focus_agent", session = "herdr-app", pane = "t2" })
  assert(retried(calls, "t2") and #errors == 0)
  assert(includes(calls, 'swaymsg [app_id="herdr-app"] focus') and svc.state.action.message == "action.focused")
end)

test("Herdr app on Hyprland raises its window by address, or opens the app", function()
  local svc, calls = appFixture({ hyprland = true,
    clientsRaw = '[{"class":"kitty","address":"0x1"},{"class":"herdr-app","address":"0xab"}]' })
  svc.command({ action = "open_session", session = "herdr-app" })
  assert(includes(calls, 'hyprctl dispatch hl.dsp.focus({ window = "address:0xab" })'))
  assert(not includes(calls, LAUNCH) and svc.state.action.message == "action.focused")

  svc, calls = appFixture({ hyprland = true })
  svc.command({ action = "open_session", session = "herdr-app" })
  assert(includes(calls, LAUNCH) and svc.state.action.message == "action.opened")
end)

test("Herdr app on Umbriel raises its window by id, or opens the app", function()
  local svc, calls = appFixture({ umbriel = true,
    umbrielRaw = '[{"id":"k1","pid":5,"app_id":"kitty"},{"id":"h7","pid":6,"app_id":"herdr-app"}]' })
  svc.command({ action = "open_session", session = "herdr-app" })
  assert(includes(calls, "umbriel msg window-focus h7"))
  assert(not includes(calls, LAUNCH) and svc.state.action.message == "action.focused")
  assert(not includes(calls, "hyprctl clients -j"))

  svc, calls = appFixture({ umbriel = true })
  svc.command({ action = "open_session", session = "herdr-app" })
  assert(includes(calls, LAUNCH) and svc.state.action.message == "action.opened")

  -- A leading dash is never passed on as an id.
  svc, calls = appFixture({ umbriel = true, umbrielRaw = '[{"id":"-x","pid":6,"app_id":"herdr-app"}]' })
  svc.command({ action = "open_session", session = "herdr-app" })
  for _, command in ipairs(calls) do assert(not command:match("^umbriel msg"), command) end
  assert(includes(calls, LAUNCH))

  -- A failed query is not "no window": the app may already be open.
  svc, calls = appFixture({ umbriel = true, umbrielRaw = '{"err":"boom"}' })
  svc.command({ action = "open_session", session = "herdr-app" })
  assert(includes(calls, LAUNCH) and svc.state.action.message == "action.app_shown")
end)

test("Herdr app reports a missing setsid", function()
  local svc, calls, _, errors = appFixture({ windowsRaw = "[]", noSetsid = true })
  svc.command({ action = "open_session", session = "herdr-app" })
  assert(not includes(calls, LAUNCH) and errors[1] == "error.setsid_missing")
end)

test("Herdr app excludes unattached terminals and background child terminals", function()
  local svc = appFixture({ sway = true, hideAgentless = false, terminalsRaw = [[{"terminals": [
    {"address": "t5", "agent": "bash", "cwd": "/home/user", "name": "herdr-ui", "state": "live", "turn": 0},
    {"address": "t6", "agent": "bash", "cwd": "/home/user", "state": "live", "turn": 0, "where": ""},
    {"address": "t7", "agent": "claude-code", "cwd": "/home/user/project", "state": "live", "status": "done", "where": "project / Claude Code"},
    {"address": "t8g", "parent": "t7", "agent": "claude-code", "cwd": "/home/user/project", "state": "live", "status": "working", "where": "project / Claude Code"}
  ]}]] })
  local session = svc.state.sessions[1]
  assert(#session.workspace_list == 1 and session.workspace_list[1].label == "project")
  assert(#session.workspace_list[1].children == 1 and session.workspace_list[1].children[1].pane == "t7")
  assert(svc.state.agents == 1 and svc.state.done == 1 and svc.state.working == 0 and svc.state.unknown == 0)
end)

test("Herdr app treats plain shells without status as agentless panes", function()
  local raw = [[{"terminals": [
    {"address": "t7", "agent": "claude-code", "cwd": "/home/user/project", "state": "live", "status": "done", "where": "project / Claude Code"},
    {"address": "t9", "agent": "bash", "cwd": "/home/user/project", "state": "live", "turn": 0, "where": "project / shell"},
    {"address": "t10", "agent": "zsh", "cwd": "/home/user/notes", "state": "live", "turn": 0, "where": "notes / shell"}
  ]}]]
  local svc = appFixture({ sway = true, terminalsRaw = raw })
  assert(svc.state.agents == 1 and svc.state.done == 1 and svc.state.unknown == 0)
  local session = svc.state.sessions[1]
  assert(#session.workspace_list == 1 and #session.workspace_list[1].children == 1)

  local shown = appFixture({ sway = true, hideAgentless = false, terminalsRaw = raw })
  assert(shown.state.agents == 1 and shown.state.done == 1 and shown.state.unknown == 0)
  local shownSession = shown.state.sessions[1]
  assert(#shownSession.workspace_list == 2)
  assert(#shownSession.workspace_list[1].children == 2)
  assert(shownSession.workspace_list[1].children[2].status == "none")
  assert(shownSession.workspace_list[2].label == "notes" and shownSession.workspace_list[2].status == "none")
end)

test("Herdr app shows and focuses remote machines when show_other_machines is enabled", function()
  local raw = [[{"machines": [
    {"name": "box1", "state": "connected"},
    {"name": "box2", "state": "unreachable", "why": "ssh: No route to host"},
    {"name": "box3", "state": "needs_login"}
  ], "terminals": [
    {"address": "t7", "agent": "claude-code", "cwd": "/home/user/project", "state": "live", "status": "working", "where": "project / Claude"},
    {"address": "box1/t4", "agent": "claude-code", "cwd": "/home/user/repo", "state": "live", "status": "done", "where": "repo / Claude"},
    {"address": "box1/t9", "agent": "bash", "cwd": "/home/user/repo", "state": "live", "turn": 0, "where": "repo / 2"},
    {"address": "../t1", "agent": "claude-code", "cwd": "/bad", "state": "live", "status": "done", "where": "bad / x"},
    {"address": "-box/t1", "agent": "claude-code", "cwd": "/bad", "state": "live", "status": "done", "where": "bad / y"}
  ]}]]

  local hidden = appFixture({ sway = true, showOtherMachines = false, terminalsRaw = raw })
  assert(#hidden.state.sessions == 1 and hidden.state.agents == 1 and hidden.state.working == 1 and hidden.state.done == 0)

  local svc, calls, _, errors = appFixture({ sway = true, showOtherMachines = true, terminalsRaw = raw })
  assert(#svc.state.sessions == 4)
  assert(svc.state.agents == 2 and svc.state.working == 1 and svc.state.done == 1 and svc.state.unknown == 0)

  local localRow, box1, box2, box3 = svc.state.sessions[1], svc.state.sessions[2], svc.state.sessions[3], svc.state.sessions[4]
  assert(localRow.name == "herdr-app" and localRow.remote ~= true and localRow.agents == 1)
  assert(box1.name == "box1" and box1.remote == true and box1.app == true and box1.agents == 1 and box1.done == 1 and box1.stale == false)
  assert(#box1.workspace_list == 1 and #box1.workspace_list[1].children == 1 and box1.workspace_list[1].children[1].pane == "box1/t4")
  assert(box2.name == "box2" and box2.remote == true and box2.app == true and box2.stale == true and box2.error == "ssh: No route to host")
  assert(box3.name == "box3" and box3.remote == true and box3.app == true and box3.stale == true and box3.error == "error.machine_needs_login")

  svc.command({ action = "focus_agent", session = "box1", pane = "box1/t4" })
  assert(includes(calls, "herdr-app do pane.focus --terminal box1/t4"))
  assert(includes(calls, 'swaymsg [app_id="herdr-app"] focus') and #errors == 0)

  svc.command({ action = "focus_agent", session = "box1", pane = "box1/t4; rm" })
  assert(svc.state.action.message == "error.invalid_target")
end)

test("Herdr app stale row never reuses a TUI session named herdr-app", function()
  local options = { decode = decodeJson,
    sessionListRaw = '{"sessions": [{"name": "herdr-app", "running": true}]}',
    snapshotRaw = [[{"result": {"snapshot": {
      "workspaces": [{"workspace_id": "w1", "label": "old"}],
      "panes": [{"pane_id": "w1:p2", "workspace_id": "w1", "tab_id": "x"}],
      "agents": [{"pane_id": "w1:p2", "workspace_id": "w1", "agent_status": "idle", "agent": "claude"}]
    }}}]] }
  local svc = fixture(options)
  svc.command({ action = "refresh" })
  assert(svc.state.agents == 1, "the TUI session is listed first")
  options.app, options.hcExit = true, 1
  svc.command({ action = "refresh" })
  local session = svc.state.sessions[1]
  assert(session.app == true and session.stale == true and svc.state.agents == 0)
end)

test("Herdr app reports a missing herdr-app binary", function()
  local svc, calls, _, errors = appFixture({ sway = true, focusExit = 2, noApp = true })
  svc.command({ action = "open_session", session = "herdr-app" })
  assert(not includes(calls, LAUNCH) and errors[1] == "error.app_missing")
  svc.command({ action = "focus_agent", session = "herdr-app", pane = "t2" })
  assert(not includes(calls, "herdr-app do pane.focus --terminal t2") and errors[2] == "error.app_missing")
end)

test("open_session for an unknown session does not crash", function()
  local svc, calls = fixture({})
  svc.state.sessions = {}
  svc.command({ action = "open_session", session = "brandnew" })
  for _, command in ipairs(calls) do assert(not command:match("herdr%-app"), command) end

  svc, calls = appFixture({ sway = true })
  svc.state.sessions = {}
  svc.command({ action = "open_session", session = "herdr-app" })
  assert(includes(calls, 'swaymsg [app_id="herdr-app"] focus'))
end)

test("Herdr app failures keep the last list as stale", function()
  local options = { sway = true }
  local svc = appFixture(options)
  options.hcExit = 1
  svc.command({ action = "refresh" })
  local session = svc.state.sessions[1]
  assert(session.stale == true and session.app == true and svc.state.agents == 3)
end)

print(count .. " tests passed")
