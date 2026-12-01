--!nonstrict
-- KWallet Secrets -- supervises the KWallet-backed NetworkManager secret agent.
--
-- The real work happens in scripts/kwallet-nm-agent.py, a long-lived process on
-- the system bus. This service only starts it, keeps it alive, restarts it when
-- the plugin settings change, and publishes a small status blob.

local SCRIPT = "/scripts/kwallet-nm-agent.py" -- resolved against the plugin dir
local STATE_KEY = "kwallet_secrets.status"    -- published status channel
local JOURNAL_TAG = "noctalia-kwallet-secrets" -- systemd-cat tag for helper logs
-- Without systemd (dinit, OpenRC, runit...) the helper logs to a private file here
-- instead; the previous run's log is kept alongside as agent.log.1.
local LOG_DIR = "${XDG_STATE_HOME:-$HOME/.local/state}/noctalia-kwallet-secrets"
local CHECK_MS = 30000                        -- supervision interval
local RUN_TIMEOUT_MS = 5000                   -- timeout for the supervision shell

local IDENTIFIER = "io.github.grassyloki.kwalletSecrets" -- NM agent identifier

-- The helper takes an abstract unix socket as a single-instance lock, and that
-- lock is what "is it running?" asks about. Matching on the socket instead of a
-- command line keeps the check honest across argument changes, and a shell can
-- never be mistaken for the agent.
local LOCK = "@noctalia-kwallet-nm-agent-"

-- For stopping it there is no socket to signal, so this does match a command
-- line. Writing the pattern as `agent[.]py` means the shell running pkill --
-- whose own command line carries the brackets, not a literal dot -- cannot
-- match itself.
local KILL_PATTERN = "kwallet-nm-agent[.]py"

-- The helper is launched with an explicit interpreter, never through its
-- `#!/usr/bin/env python3` shebang: the first python3 on PATH is often a
-- Homebrew, pyenv, conda or asdf build without the D-Bus bindings, and the
-- helper would die on `import dbus` every check without the plugin noticing.
-- An interpreter counts as usable only if it can import exactly what the helper
-- imports. With the python_path setting empty, these are tried in order.
local PYTHON_CANDIDATES = { "python3", "/usr/bin/python3" }
local PYTHON_PROBE = "import dbus, dbus.mainloop.glib, dbus.service; from gi.repository import GLib"

local status = {
  running = false,
  available = false,
  error = "",
  python = "",                                -- interpreter the helper runs under
  checkedAt = 0,
}

local starting = false
local notifiedError = "" -- last interpreter error surfaced, so it is shown once

local function shellQuote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function pluginDir()
  if type(noctalia.pluginDir) == "function" then
    return noctalia.pluginDir()
  end
  return noctalia.pluginDir
end

local function boolConfig(key, fallback)
  local v = noctalia.getConfig(key)
  if type(v) == "boolean" then
    return v
  end
  return fallback
end

local function stringConfig(key, fallback)
  local v = noctalia.getConfig(key)
  if type(v) == "string" and noctalia.string.trim(v) ~= "" then
    return noctalia.string.trim(v)
  end
  return fallback
end

local function configuredPython()
  local path = stringConfig("python_path", "")
  if path ~= "" and type(noctalia.expandPath) == "function" then
    path = noctalia.expandPath(path)
  end
  return path
end

-- Build the helper command line from the plugin settings.
local function agentCommand(python)
  local parts = {
    shellQuote(python),
    shellQuote(pluginDir() .. SCRIPT),
    "--identifier " .. shellQuote(IDENTIFIER),
    "--folder " .. shellQuote(stringConfig("folder_name", "Network Management")),
    "--app-id " .. shellQuote(stringConfig("app_id", "Noctalia KWallet Secrets")),
  }
  local wallet = stringConfig("wallet_name", "")
  if wallet ~= "" then
    table.insert(parts, "--wallet " .. shellQuote(wallet))
  end
  if boolConfig("handle_8021x", false) then
    table.insert(parts, "--with-8021x")
  end
  if boolConfig("handle_vpn", true) then
    table.insert(parts, "--with-vpn")
  end
  if not boolConfig("unlock_prompt", true) then
    table.insert(parts, "--no-unlock-prompt")
  end
  if boolConfig("debug_logging", false) then
    table.insert(parts, "--debug")
  end
  return table.concat(parts, " ")
end

local function publish()
  status.checkedAt = os.time()
  noctalia.state.set(STATE_KEY, status)
end

local function isRunning(callback)
  noctalia.runAsync(
    string.format("grep -q '%s'\"$(id -u)\"'$' /proc/net/unix && echo yes || echo no", LOCK),
    function(res)
      callback(noctalia.string.trim(res.stdout or "") == "yes")
    end,
    RUN_TIMEOUT_MS
  )
end

local function stopAgent(callback)
  noctalia.runAsync(
    string.format("pkill -u \"$(id -u)\" -f '%s' >/dev/null 2>&1; exit 0", KILL_PATTERN),
    function()
      status.running = false
      if callback then callback() end
    end,
    RUN_TIMEOUT_MS
  )
end

-- Find the interpreter to run the helper under: the configured python_path if
-- set (no fallback -- the user picked it), else the first of PYTHON_CANDIDATES
-- that passes PYTHON_PROBE. Calls back with its absolute path, or nil and an
-- error message for status.error.
local function resolvePython(callback)
  local configured = configuredPython()
  local candidates = PYTHON_CANDIDATES
  if configured ~= "" then
    candidates = { configured }
  end
  local quoted = {}
  for i, c in ipairs(candidates) do
    quoted[i] = shellQuote(c)
  end
  local cmd = string.format(
    "for p in %s; do " ..
    "a=$(command -v \"$p\") && \"$a\" -c %s >/dev/null 2>&1 && { printf '%%s\\n' \"$a\"; exit 0; }; " ..
    "done; exit 1",
    table.concat(quoted, " "), shellQuote(PYTHON_PROBE)
  )
  noctalia.runAsync(cmd, function(res)
    local found = noctalia.string.trim(res.stdout or "")
    if res.exitCode == 0 and found ~= "" then
      callback(found, nil)
    elseif configured ~= "" then
      callback(nil, noctalia.tr("errors.python_path_unusable", { path = configured }))
    else
      callback(nil, noctalia.tr("errors.python_unusable", { tried = table.concat(candidates, ", ") }))
    end
  end, RUN_TIMEOUT_MS)
end

-- Surface an interpreter problem once per distinct message: update() keeps
-- retrying every CHECK_MS, so the fix (installing the bindings, or setting
-- python_path) is picked up without a restart, but it must not notify each time.
local function setPythonError(err)
  status.error = err
  if err ~= "" and err ~= notifiedError then
    noctalia.notifyError(noctalia.tr("title"), err)
    noctalia.log("cannot start helper: " .. err)
  end
  notifiedError = err
end

-- setsid detaches the helper from the shell noctalia spawns, so it outlives it.
-- Where the journal is running, systemd-cat routes its stdout/stderr there under
-- JOURNAL_TAG. Elsewhere -- no systemd-cat, or no journald socket to talk to --
-- it writes to LOG_DIR/agent.log, created private (umask 077).
local function launch(python)
  -- Backgrounding makes the launch shell exit 0 whatever happens, so its status
  -- cannot tell us anything: a helper that dies at once would still look like
  -- success. Wait for the helper's own lock to appear instead, the same signal
  -- isRunning uses, and report what we actually observed. Up to 2s, inside
  -- RUN_TIMEOUT_MS.
  local agent = agentCommand(python)
  local cmd = string.format(
    "if command -v systemd-cat >/dev/null 2>&1 && [ -S /run/systemd/journal/stdout ]; then " ..
    "(setsid systemd-cat -t %s %s </dev/null >/dev/null 2>&1 &) ; " ..
    "else " ..
    "umask 077; d=\"%s\"; mkdir -p \"$d\" && " ..
    "{ [ ! -f \"$d/agent.log\" ] || mv -f \"$d/agent.log\" \"$d/agent.log.1\"; } && " ..
    "(setsid %s </dev/null >>\"$d/agent.log\" 2>&1 &) ; " ..
    "fi; " ..
    "for _ in 1 2 3 4 5 6 7 8 9 10; do " ..
    "grep -q '%s'\"$(id -u)\"'$' /proc/net/unix && { echo yes; exit 0; }; " ..
    "sleep 0.2; done; echo no",
    JOURNAL_TAG, agent, LOG_DIR, agent, LOCK
  )
  noctalia.runAsync(cmd, function(res)
    starting = false
    status.running = noctalia.string.trim(res.stdout or "") == "yes"
    if not status.running then
      noctalia.log("helper did not come up; will retry on the next check")
    end
    publish()
  end, RUN_TIMEOUT_MS)
end

-- Resolve the interpreter, then launch. Resolving again on every start costs
-- one short python run and means a fixed environment is picked up at once.
local function startAgent()
  if starting then return end
  starting = true
  resolvePython(function(python, err)
    if not python then
      starting = false
      status.running = false
      status.python = ""
      setPythonError(err)
      publish()
      return
    end
    if python ~= status.python then
      noctalia.log("helper interpreter: " .. python)
    end
    status.python = python
    setPythonError("")
    launch(python)
  end)
end

local function preflight()
  -- The interpreter is checked by resolvePython at each launch instead: it has
  -- to import the bindings, not merely exist, and that takes running it.
  if not noctalia.commandExists("pkill") then
    status.error = noctalia.tr("errors.procps_missing")
  elseif not noctalia.commandExists("setsid") then
    status.error = noctalia.tr("errors.setsid_missing")
  elseif not noctalia.fileExists(pluginDir() .. SCRIPT) then
    status.error = noctalia.tr("errors.helper_missing")
  else
    status.error = ""
  end
  status.available = status.error == ""
  return status.available
end

function update()
  if not status.available then
    publish()
    return
  end
  isRunning(function(running)
    status.running = running
    if not running then
      noctalia.log("secret agent not running, starting it")
      startAgent()
    end
    publish()
  end)
end

function onConfigChanged()
  -- Settings become command-line flags, so the helper has to be replaced.
  notifiedError = "" -- a changed setting earns a fresh notification
  if not preflight() then
    publish()
    return
  end
  stopAgent(function()
    startAgent()
  end)
end

-- The helper is setsid-detached, so nothing takes it down with the plugin: without
-- this, disabling or uninstalling left it registered and still answering
-- NetworkManager from the wallet. Stop it on every exit except a hot reload, which
-- reboots this script in place and finds the running helper by its lock. SIGTERM
-- (pkill's default) makes the helper unregister from NetworkManager first.
function onExit(_signal, reason)
  if reason == "reload" then
    return
  end
  noctalia.runAsync(
    string.format("pkill -u \"$(id -u)\" -f '%s' >/dev/null 2>&1; exit 0", KILL_PATTERN))
end

if preflight() then
  noctalia.setUpdateInterval(CHECK_MS)
  update()
else
  noctalia.notifyError(noctalia.tr("title"), status.error)
  noctalia.log("disabled: " .. status.error)
  publish()
end
