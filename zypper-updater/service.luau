--!nonstrict
-- Headless [[service]] entry: monitors and manages zypper (openSUSE Tumbleweed) and Flatpak updates.
-- Publishes state updates to noctalia.state so the bar widget and panel stay synchronized.

local checkInterval = noctalia.getConfig("check_interval") or 30
local enableZypper = noctalia.getConfig("enable_zypper") ~= false
local enableFlatpak = noctalia.getConfig("enable_flatpak") ~= false
local notifyOnUpdates = noctalia.getConfig("notify_on_updates") ~= false
local updateInTerminal = noctalia.getConfig("update_in_terminal") ~= false
local includeFlatpakRuntimes = noctalia.getConfig("include_flatpak_runtimes") == true
-- `--all` adds packages that can only be updated by switching them to another repository.
-- They are what a plain `zypper list-updates` hides and what `zypper dup` often skips, so
-- they would otherwise sit in the list forever.
local includeVendorChanges = noctalia.getConfig("include_vendor_changes") == true
-- zypper keeps repo metadata in a root-owned cache, so an unprivileged `list-updates`
-- only ever sees what the last privileged run downloaded. A check therefore refreshes that
-- cache through the helper first, or the list silently lags behind until the user happens
-- to run `sudo zypper dup`.
local refreshBeforeCheck = noctalia.getConfig("refresh_before_check") ~= false
local allowVendorChange = noctalia.getConfig("allow_vendor_change") ~= false
-- A terminal that closes on the last command is fine for a clean run and useless for a
-- failed one: the error flashes past. Keep the window open unless the user opts out.

local SERVICE_VERSION = "1.3.2"
local PLUGIN_ID = "hjtan9809/zypper-updater"
local HELPER_BIN = "/usr/local/bin/zypper-updater-helper"

-- When Noctalia is started from the compositor, this service's stdout goes to the session
-- that spawned it, so nothing lands in `journalctl --user` and a failed refresh cannot be
-- diagnosed at all. Mirror every line into a file next to the persisted state instead, and
-- keep the last LOG_MAX_LINES so the file stays readable.
local LOG_MAX_LINES = 400
local LOG_PATH = (function()
  local dir = noctalia.pluginDataDir()
  if not dir then
    return nil
  end
  return dir .. "/service.log"
end)()

local logBuffer = {}
local function logStamp()
  local ok, stamp = pcall(os.date, "%Y-%m-%d %H:%M:%S")
  if ok and stamp then
    return stamp .. " "
  end
  return ""
end

local function logFlush()
  if not LOG_PATH then
    return
  end
  local ok = pcall(function()
    noctalia.writeFile(LOG_PATH, table.concat(logBuffer, "\n") .. "\n")
  end)
  -- A log that cannot be written must never take the service down with it.
  if not ok then
    LOG_PATH = nil
  end
end

if LOG_PATH then
  local existing = noctalia.readFile(LOG_PATH)
  if type(existing) == "string" then
    for line in existing:gmatch("[^\n]+") do
      table.insert(logBuffer, line)
    end
    while #logBuffer > LOG_MAX_LINES do
      table.remove(logBuffer, 1)
    end
  end
end

local stdoutPrint = print
local function log(...)
  local parts = {}
  for index = 1, select("#", ...) do
    parts[index] = tostring((select(index, ...)))
  end
  local line = logStamp() .. table.concat(parts, " ")
  table.insert(logBuffer, line)
  while #logBuffer > LOG_MAX_LINES do
    table.remove(logBuffer, 1)
  end
  logFlush()
  stdoutPrint(line)
end
-- Every `print` below writes to the journal (if anything reads stdout) and to the file.
local print = log

-- Codes above 100 are zypper's informational results: 100/101 = patches available,
-- 102 = reboot suggested, 103 = the package manager itself was replaced and the command
-- has to run again. Those still mean the transaction happened.
-- Deliberately NOT here:
--   104 ZYPPER_EXIT_INF_CAP_NOT_FOUND - a requested package name did not match, and in
--       non-interactive mode zypper aborts instead of installing the rest;
--   105 ZYPPER_EXIT_ON_SIGNAL          - zypper exited on SIGINT/SIGTERM, i.e. interrupted;
--   106 repositories were skipped, 107 a %post script failed.
-- Treating 105 as success turned a Ctrl-C'd update into "Update complete".
local OK_EXIT = {
  [0] = true,
  [100] = true,
  [101] = true,
  [102] = true,
  [103] = true,
}

-- A refresh round is judged separately: 100-103 still mean "the repositories were read",
-- while 104 (a configured repository is gone), 105 (SIGINT/SIGTERM), 106 (repositories
-- skipped) and 107 (a %post script failed) leave the cache incomplete. Accepting all of
-- 100-107 cleared the partial flag and suppressed the retry, so a half-refreshed cache
-- was presented as current.
local REFRESH_OK_EXIT = {
  [0] = true,
  [100] = true,
  [101] = true,
  [102] = true,
  [103] = true,
}
-- Usable, but not complete: keep the partial flag and schedule the extra round.
local REFRESH_PARTIAL_EXIT = {
  [104] = true,
  [106] = true,
  [107] = true,
}
-- Refreshing was cut short before it got going.
local REFRESH_INTERRUPTED_EXIT = 105

local function blankSection()
  return {
    count = 0,
    packages = {},
    total_download_bytes = 0,
    total_install_bytes = 0,
    total_delta_bytes = 0,
    total_download_formatted = "0 B",
    total_install_formatted = "0 B",
    total_delta_formatted = "0 B",
    status = "idle", -- "idle" | "checking" | "updating" | "waiting" | "done" | "error"
    error = nil,
    -- Runtime updates that exist but are not listed (see include_flatpak_runtimes):
    -- counted so the panel can say so instead of claiming everything is up to date.
    hidden_runtimes = 0,
    -- True when updates have to be deployed by root (system installation).
    system_install = false,
    -- True when the last metadata refresh failed, i.e. the list may be out of date.
    metadata_stale = false,
    refresh_error = nil,
    -- True when a refresh was killed halfway: some repos are current, some are not.
    metadata_partial = false,
    -- When a refresh round last reported success. An incremental refresh of an up-to-date
    -- repo set writes nothing, so the cache timestamps alone would call the metadata stale
    -- right after a successful refresh.
    last_refresh_ok = nil,
    -- Diagnostics for the panel/journal: when the current/last round started and which.
    refresh_started = nil,
    refresh_round = nil,
    -- "packagekit" when packagekitd holds /run/zypp.pid. Reading the cache still works,
    -- so the list can look current while `zypper dup` refuses to run.
    lock_holder = nil,
    lock_pid = nil,
  }
end

local state = {
  status = "IDLE", -- "IDLE" | "CHECKING" | "UPDATING" | "SUCCESS" | "ERROR"
  total_count = 0,
  total_download_bytes = 0,
  total_install_bytes = 0,
  total_delta_bytes = 0,
  total_download_formatted = "0 B",
  total_install_formatted = "0 B",
  total_delta_formatted = "0 B",
  system_arch = "",
  zypper = blankSection(),
  flatpak = blankSection(),
  last_check = nil,
  last_check_timestamp = 0,
  last_update_timestamp = 0,
  reboot_required = false,
  error_message = nil,
  -- Bumped whenever a cached result can no longer be trusted (parser or state layout
  -- change). A mismatch forces a fresh check instead of showing yesterday's list.
  state_version = 2,
}

-- Published so the panel can tell a stale service from a stale panel: the manifest version
-- it reads is the *installed* plugin, not the one actually running.
state.service_version = SERVICE_VERSION
-- Which plugin wrote this state. If another zypper-updater copy (the Fedora original, or an
-- older install) shares the same state key, the panel can say so instead of showing a stale
-- list from the other one.
state.plugin_id = PLUGIN_ID

local previousCount = 0
local isChecking = false
local isUpdating = false
-- After an update has been launched in a terminal we have no idea how it went: the
-- terminal is fire-and-forget and nothing pings us back when `zypper dup` finishes.
-- The lists are stale from that moment, so drop them and keep re-checking on the tick
-- until a clean check gets through. zypper's own lock tells us when the update is
-- still running, so retrying is safe.
local recheckRetries = 0
local retryingCheck = false
local lockBlocked = false
local MAX_RECHECK_ATTEMPTS = 40
-- A terminal update can legitimately run for a long time, and every minute we spend
-- retrying while zypper holds the lock must not eat the budget: that is what left the
-- panel sitting on the pre-update list after a slow dup. The wall clock is the real
-- bound; the attempt counter only limits *unproductive* retries.
local terminalUpdatePending = false
-- True while the terminal is expected to hold (or be about to take) zypper's lock: a
-- refresh round in that window only produces "System management is locked" and, worse,
-- competes for the lock with the dup the user just authenticated.
local terminalZypperBusy = false
local recheckStartedAt = 0
local RECHECK_WINDOW_SECONDS = 5400
local recheckConsumed = 0
-- A terminal update that has been launched and not yet reported back: { at, kinds }.
-- `kinds` is the set of sections the terminal was told to touch.
local pendingTerminalRun = nil
-- Assigned further down; declared here so launching a terminal can start polling at once.
local followTerminalRun = nil
local runningKernel = nil
-- A check spans several async hops; if any of them never calls back (spawn failure,
-- killed process, a wrapper that swallows the result) finalize() would never run and
-- the UI would sit on "Checking…" forever. This bounds the whole cycle.
local checkStartedAt = 0
-- Must stay above one refresh round plus the two list-updates runs, otherwise a slow
-- first refresh gets abandoned halfway and its cache looks "fresh but incomplete".
local CHECK_WATCHDOG_SECONDS = 1500
-- Repo metadata older than this is refreshed before a check. Two speeds exist and they are
-- an order of magnitude apart, so the windows differ per path:
--  * zypper refresh (through the helper) first downloads each repomd.xml only and compares
--    checksums, so an unchanged repo costs a few KB and finishes in seconds -> 1 hour is fine.
--  * PackageKit's force refresh re-downloads every repo unconditionally, which on this setup
--    takes minutes -> six hours, and never twice within 15 minutes.
local METADATA_MAX_AGE_FAST = 3600
local METADATA_MAX_AGE_SLOW = 21600
-- How long one refresh round may take. The first refresh after a service start has to
-- download every repo from scratch on a cold cache, which on a slow mirror is minutes,
-- so it gets a much larger budget than the incremental rounds that follow.
local REFRESH_BUDGET_FIRST = 1200
local REFRESH_BUDGET_LATER = 600
-- Never omit the timeout argument: the host falls back to 5 seconds when it is missing, so
-- "no timeout" killed `pkcon` four seconds into a refresh - the journal said `pkcon timed
-- out` and every round looked cut short. This is the same allowance the background update
-- path uses, and the round budget still shortens it.
local PKCON_TIMEOUT_MS = 1800000
-- A round that fails or times out is retried automatically, twice. Retries are driven by
-- the timer tick (60 s apart) so the UI keeps answering in between instead of freezing on
-- a spinner for another ten minutes.
local MAX_REFRESH_ROUNDS = 3

-- Set by user-initiated checks (panel button, launcher, `noctalia msg ... check`): those must
-- see the real remote state, so the age test is skipped for them.
local forceRefreshNext = false
-- Set when a finished update must refresh the repositories right away, even if the last
-- successful round was seconds ago: the list the user is looking at has just been made
-- obsolete by the update itself.
local refreshNowRequested = false
-- Bookkeeping for the refresh itself:
--  * refreshOkLast  nil = not tried in this session, true = cache current, false = failed.
--    A failed round must not be hidden behind the minimum gap, otherwise the next button
--    press just re-reads the same stale cache and reports "no updates".
--  * refreshRoundsUsed counts rounds of the current attempt (1 initial + up to 2 retries).
--  * pendingRefreshRetry is set when a round failed and the timer should try again.
local refreshOkLast = nil
local refreshRoundsUsed = 0
local pendingRefreshRetry = false
local firstRefreshDone = false
local refreshDeadline = 0
-- Two clicks in a row must not download the metadata twice, but anything above a few
-- seconds is a real "ask the repos now" request and has to be honoured.
local MANUAL_REFRESH_MIN_GAP = 15
local lastRefreshAttemptAt = 0

local function formatBytes(bytes)
  if not bytes or bytes <= 0 then
    return "0 B"
  end
  local units = { "B", "KiB", "MiB", "GiB", "TiB" }
  local b = tonumber(bytes) or 0
  local uIndex = 1
  while b >= 1024 and uIndex < #units do
    b = b / 1024
    uIndex = uIndex + 1
  end
  if uIndex == 1 then
    return string.format("%d %s", b, units[uIndex])
  else
    return string.format("%.1f %s", b, units[uIndex])
  end
end

local function formatDeltaBytes(bytes)
  if not bytes or bytes == 0 then
    return "0 B"
  end
  local sign = bytes > 0 and "+" or "-"
  local absVal = math.abs(bytes)
  return sign .. formatBytes(absVal)
end

-- `--columns` output is tab separated; empty fields must survive as empty strings.
local function splitTabs(line)
  local fields = {}
  local from = 1
  while true do
    local at = line:find("\t", from, true)
    if not at then
      fields[#fields + 1] = line:sub(from)
      return fields
    end
    fields[#fields + 1] = line:sub(from, at - 1)
    from = at + 1
  end
end

-- "app/org.gimp.GIMP/x86_64/stable" -> "org.gimp.GIMP"
local function idFromRef(ref)
  if type(ref) ~= "string" then
    return nil
  end
  local id = ref:match("^[^/]+/([^/]+)/")
  if id and id ~= "" then
    return id
  end
  return nil
end

local function parseSizeToBytes(sizeStr)
  if not sizeStr or type(sizeStr) ~= "string" or sizeStr == "" then
    return 0
  end
  local s = sizeStr:gsub(",", ".")
  local numStr, unit = s:match("([%d%.]+).-([%a]+)")
  if not numStr or not unit then
    return 0
  end
  local num = tonumber(numStr)
  if not num or num <= 0 then
    return 0
  end
  unit = string.upper(unit)
  if unit == "B" or unit == "BYTES" then
    return math.floor(num)
  elseif unit == "KIB" then
    return math.floor(num * 1024)
  elseif unit == "KB" or unit == "K" then
    return math.floor(num * 1000)
  elseif unit == "MIB" then
    return math.floor(num * 1024 * 1024)
  elseif unit == "MB" or unit == "M" then
    return math.floor(num * 1000 * 1000)
  elseif unit == "GIB" then
    return math.floor(num * 1024 * 1024 * 1024)
  elseif unit == "GB" or unit == "G" then
    return math.floor(num * 1000 * 1000 * 1000)
  elseif unit == "TIB" then
    return math.floor(num * 1024 * 1024 * 1024 * 1024)
  elseif unit == "TB" or unit == "T" then
    return math.floor(num * 1000 * 1000 * 1000 * 1000)
  end
  return math.floor(num)
end

local function firstLine(text, fallback)
  text = noctalia.string.trim(text or "")
  local first = text:match("^[^\r\n]+") or text
  if #first > 400 then
    first = first:sub(1, 400) .. "…"
  end
  if first == "" then
    return fallback
  end
  return first
end

-- zypper writes progress chatter to stdout and, in XML mode, errors as
-- <message type="error">…</message>; the XML prologue is never a useful message.
local function errText(result, fallback)
  if result then
    if result.stderr and result.stderr ~= "" then
      return firstLine(result.stderr, fallback)
    end
    if result.stdout and result.stdout ~= "" then
      local xmlError = result.stdout:match('<message type="error">(.-)</message>')
      if xmlError and xmlError ~= "" then
        return firstLine(xmlError, fallback)
      end
      if result.stdout:sub(1, 1) ~= "<" then
        return firstLine(result.stdout, fallback)
      end
    end
  end
  return fallback
end

-- "System management is locked by the application with pid 3122 (zypper)." means another
-- zypper holds the lock, i.e. the update we started in the terminal is still running -
-- not a real failure, just "ask again later".
local function isLockError(message)
  if type(message) ~= "string" then
    return false
  end
  local lower = message:lower()
  return lower:find("locked", 1, true) ~= nil or lower:find("system management", 1, true) ~= nil
end

-- PackageKit's own lock, which is a different situation from "an update of ours is
-- running": packagekitd is a daemon that keeps the zypp lock after its transaction and
-- makes every later zypper call fail until it is stopped or times out.
local PK_LOCK_HINT = "PackageKit (packagekitd) is holding the zypper lock; it clears on its own"

local function isPackageKitText(message)
  if type(message) ~= "string" then
    return false
  end
  return message:lower():find("packagekit", 1, true) ~= nil
end

-- Who holds the lock, best effort: /proc/<pid>/comm is world readable.
local function lockHolderName(pid)
  if not pid then
    return nil
  end
  local comm = noctalia.readFile("/proc/" .. tostring(pid) .. "/comm")
  if type(comm) == "string" then
    comm = noctalia.string.trim(comm)
    if comm ~= "" then
      return comm
    end
  end
  local cmdline = noctalia.readFile("/proc/" .. tostring(pid) .. "/cmdline")
  if type(cmdline) == "string" then
    local first = cmdline:match("^[^%z]+")
    if first then
      return first
    end
  end
  return nil
end

local function processParentName(pid)
  local status = noctalia.readFile("/proc/" .. tostring(pid) .. "/status")
  if type(status) ~= "string" then
    return nil
  end
  local ppid = status:match("PPid:%s*(%d+)")
  if not ppid or ppid == "0" then
    return nil
  end
  return lockHolderName(ppid)
end

-- Is this lock ours-to-report as PackageKit? The daemon holds the lock from a zypp worker
-- whose comm is `Zypp-main`, not `packagekitd`, so a plain name match missed it and the
-- panel then said "another update is running" while `sudo zypper dup` was refused with
-- "PackageKit is blocking zypper". `zypper` itself must stay a different case.
local function holderIsPackageKit(pid, holder)
  if holder and isPackageKitText(holder) then
    return true
  end
  local lower = holder and holder:lower() or ""
  if lower:find("zypp-", 1, true) then
    return true
  end
  local parent = pid and processParentName(pid)
  return parent ~= nil and isPackageKitText(parent)
end


local function resetSection(section, status, err)
  section.count = 0
  section.packages = {}
  section.total_download_bytes = 0
  section.total_install_bytes = 0
  section.total_delta_bytes = 0
  section.total_download_formatted = "0 B"
  section.total_install_formatted = "0 B"
  section.total_delta_formatted = "0 B"
  section.status = status
  section.error = err
  section.hidden_runtimes = 0
end

-- Persisted so a shell restart shows the last result instead of re-checking: with a
-- daily/weekly interval, checking on every login defeated the point.
local function stateFile()
  local dir = noctalia.pluginDataDir()
  return dir and (dir .. "/state.json") or nil
end

local function saveState()
  pcall(function()
    local path = stateFile()
    local encoded = path and noctalia.json.encode(state)
    if encoded then
      noctalia.writeFile(path, encoded)
    end
  end)
end

local function loadState()
  local path = stateFile()
  if not path or not noctalia.fileExists(path) then
    return false
  end
  local contents = noctalia.readFile(path)
  local saved = contents and noctalia.json.decode(contents)
  if type(saved) ~= "table" or type(saved.last_check_timestamp) ~= "number" then
    return false
  end
  if saved.state_version ~= 2 then
    return false
  end
  state = saved
  -- Sections may be missing when the file was written by an older build.
  state.zypper = type(state.zypper) == "table" and state.zypper or blankSection()
  state.flatpak = type(state.flatpak) == "table" and state.flatpak or blankSection()
  state.zypper.packages = state.zypper.packages or {}
  state.flatpak.packages = state.flatpak.packages or {}
  state.system_arch = state.system_arch or ""
  state.status = state.error_message and "ERROR" or (state.total_count == 0 and "SUCCESS" or "IDLE")
  state.reboot_required = saved.reboot_required == true
  previousCount = state.total_count or 0
  return true
end

local function checkDue()
  return checkInterval > 0 and os.time() - (state.last_check_timestamp or 0) >= checkInterval * 60
end

-- A failing IPC/serialization call must not be able to abort a callback midway: the
-- state machine would then never reach a terminal state and the UI would sit in
-- "Checking…" forever. Both helpers therefore swallow their own errors.
local function publishState()
  state.service_heartbeat = os.time()
  local ok, err = pcall(function()
    noctalia.state.set("update_state", state)
  end)
  if not ok then
    print("[zypper-updater] publishState failed: " .. tostring(err))
  end
end

local function getZypperBinary()
  if noctalia.commandExists("zypper") then
    return "zypper"
  end
  return nil
end

local function isValidPackageName(name)
  if type(name) ~= "string" or name == "" then
    return false
  end
  if name:sub(1, 1) == "-" then
    return false
  end
  return name:match("^[%w%._+%-]+$") ~= nil
end

local function isValidFlatpakId(id)
  if type(id) ~= "string" or id == "" then
    return false
  end
  if id:sub(1, 1) == "-" then
    return false
  end
  return id:match("^[%w%._%-%/]+$") ~= nil
end

local function shellQuote(str)
  return "'" .. string.gsub(str, "'", "'\\''") .. "'"
end

-- Noctalia aborts a callback that burns too much CPU ("exceeded its CPU budget"), and
-- zypper's XML for a large Tumbleweed update run reaches hundreds of kilobytes. Two
-- measures keep the parse inside that budget: plain substring searches instead of Lua
-- patterns, and fixed-size slices, each one continued from a fresh callback (a fresh
-- callback starts with a fresh budget).
local PARSE_SLICE_CHARS = 140000

local ATTR_NAME = 'name="'
local ATTR_ARCH = 'arch="'
local ATTR_EDITION = 'edition="'
local ATTR_EDITION_OLD = 'edition-old="'
local ATTR_ALIAS = 'alias="'
local ATTR_KIND = 'kind="'
local ATTR_REPOSITORY = 'repository="'

local function attrValue(head, key)
  local at = head:find(key, 1, true)
  if not at then
    return nil
  end
  local from = at + #key
  local to = head:find('"', from, true)
  if not to then
    return nil
  end
  return head:sub(from, to - 1)
end

-- Consumes one slice of the response. A block that straddles the boundary is left for
-- the next slice, so nothing is dropped and nothing is counted twice.
local function parseUpdateSlice(job)
  local raw = job.raw
  local len = #raw
  local pos = job.pos
  local stop = pos + PARSE_SLICE_CHARS
  if stop > len then
    stop = len
  end
  local startPos = pos
  local packages = job.packages
  local seen = job.seen

  while pos <= stop do
    local hs = raw:find("<update ", pos, true)
    if not hs then
      pos = len + 1
      break
    end
    local gt = raw:find(">", hs, true)
    if not gt then
      pos = len + 1
      break
    end

    local closeE
    if raw:sub(gt - 1, gt) == "/>" then
      closeE = gt
    else
      local closeS, closeE2 = raw:find("</update>", gt, true)
      if not closeS then
        pos = len + 1 -- truncated response: the trailing partial entry is unusable
        break
      end
      closeE = closeE2
    end

    if closeE > stop and pos > startPos then
      break
    end

    local head = raw:sub(hs, gt)
    local name = attrValue(head, ATTR_NAME)
    -- Names reach a privileged `zypper update` later, so validate them at the source:
    -- repository output is not a trusted input just because it is XML.
    if name and name ~= "" and isValidPackageName(name) then
      local arch = attrValue(head, ATTR_ARCH) or ""
      local key = name .. "." .. arch
      if not seen[key] then
        seen[key] = true
        local repo = ""
        local aliasAt = raw:find(ATTR_ALIAS, gt, true)
        if aliasAt and aliasAt < closeE then
          local from = aliasAt + #ATTR_ALIAS
          local to = raw:find('"', from, true)
          if to and to < closeE then
            repo = raw:sub(from, to - 1)
          end
        end
        if repo == "" then
          repo = attrValue(head, ATTR_REPOSITORY) or ""
        end
        packages[#packages + 1] = {
          name = name,
          arch = arch,
          evr = attrValue(head, ATTR_EDITION) or "",
          old_evr = attrValue(head, ATTR_EDITION_OLD) or "",
          repo = repo,
          kind = attrValue(head, ATTR_KIND) or "package",
          download_bytes = 0,
          install_bytes = 0,
          delta_bytes = 0,
          download_formatted = "",
          install_formatted = "",
          delta_formatted = "",
        }
      end
    end

    pos = closeE + 1
  end

  job.pos = pos
  job.done = pos > len or raw:find("<update ", pos, true) == nil
end

-- Parses the whole response, sliced. `true` is only a way to obtain the next callback:
-- its exit status is irrelevant.
local function parseUpdateXml(raw, onDone)
  local job = { raw = raw, pos = 1, packages = {}, seen = {}, done = false }
  local function step()
    parseUpdateSlice(job)
    if job.done then
      onDone(job.packages)
      return
    end
    noctalia.runAsync({ "true" }, function()
      step()
    end, 5000)
  end
  step()
end

-- Everything that follows a successful parse.
local function applyZypperResult(raw, packages, result, onFinished)
  -- One line per check: with the refresh logging above this answers "did it look, and did
  -- it see anything" without guessing from the panel.
  print("[zypper-updater] zypper list-updates: " .. tostring(#packages) .. " update(s)"
    .. (includeVendorChanges and " (--all)" or ""))
  if #packages > 0 then
    state.zypper.count = #packages
    state.zypper.packages = packages
    state.zypper.total_download_bytes = 0
    state.zypper.total_install_bytes = 0
    state.zypper.total_delta_bytes = 0
    state.zypper.total_download_formatted = "0 B"
    state.zypper.total_install_formatted = "0 B"
    state.zypper.total_delta_formatted = "0 B"
    state.zypper.status = "done"
    state.zypper.error = nil
    onFinished(true)
    return
  end

  -- No <update> elements: either a clean system or a failure reported in-band.
  local xmlError = raw:match('<message type="error">(.-)</message>')
  local code = tonumber(result.exitCode) or 0

  if xmlError and noctalia.string.trim(xmlError) ~= "" then
    if isPackageKitText(xmlError) then
      resetSection(state.zypper, "error", PK_LOCK_HINT)
      state.zypper.metadata_stale = true
      state.zypper.refresh_error = PK_LOCK_HINT
      onFinished(false)
      return
    end
    if retryingCheck and isLockError(xmlError) then
      lockBlocked = true
      onFinished(true)
      return
    end
    resetSection(state.zypper, "error", firstLine(xmlError, "zypper list-updates failed"))
    onFinished(false)
  elseif code ~= 0 and not OK_EXIT[code] then
    local message = errText(result, "zypper list-updates failed (exit " .. tostring(code) .. ")")
    if isPackageKitText(message) then
      resetSection(state.zypper, "error", PK_LOCK_HINT)
      state.zypper.metadata_stale = true
      state.zypper.refresh_error = PK_LOCK_HINT
      onFinished(false)
      return
    end
    if retryingCheck and isLockError(message) then
      lockBlocked = true
      onFinished(true)
      return
    end
    resetSection(state.zypper, "error", message)
    onFinished(false)
  else
    resetSection(state.zypper, "done", nil)
    onFinished(true)
  end
end

-- zypper talks XML, which is the only output format stable enough to parse.
-- `--no-refresh` keeps this runnable as the logged-in user: refreshing the metadata
-- cache writes below /var/cache/zypp and belongs to root (the update path does it).
-- Age of the repo metadata cache in seconds, or nil when it cannot be read.
-- Newest write anywhere in zypper's metadata cache. The directory `/var/cache/zypp/raw`
-- itself only changes when a repo directory appears or disappears, so a refresh that
-- rewrites `raw/<alias>/repomd.xml` in place leaves the parent's mtime untouched - asking
-- the directory gave a 12-hour-old timestamp on a cache that had just been refreshed.
-- The newest file (plus the solv caches) is what answers "did anything get written".
local function cacheWriteTime(cb)
  local cmd = "stat -c %Y /var/cache/zypp/raw /var/cache/zypp/raw/*/repomd.xml"
    .. " /var/cache/zypp/solv/* 2>/dev/null | sort -n | tail -1"
  noctalia.runAsync({ "sh", "-c", cmd }, function(result)
    local ts = result and tonumber((noctalia.string.trim(result.stdout or "")))
    if not ts or ts <= 0 then
      cb(nil)
      return
    end
    cb(ts)
  end, 5000)
end

local function withMetadataAge(cb)
  cacheWriteTime(function(ts)
    if not ts then
      cb(nil)
      return
    end
    cb(os.time() - ts)
  end)
end

-- How old the metadata is, as far as we can tell: the newest cache file, or the last
-- successful refresh, whichever is more recent. The second half matters because both
-- refresh routes are incremental now - a repo set with nothing new produces no writes at
-- all, and the plugin would otherwise keep reporting a stale cache it had just refreshed.
local function effectiveMetadataAge(fileAge)
  local lastOk = state.zypper.last_refresh_ok
  if not lastOk or lastOk <= 0 then
    return fileAge
  end
  local sinceOk = os.time() - lastOk
  if not fileAge then
    return sinceOk
  end
  if sinceOk < fileAge then
    return sinceOk
  end
  return fileAge
end

-- Refreshing metadata needs write access to /var/cache/zypp, which zypper only grants to
-- root: `zypper refresh` bails out with "root privileges are required" for a normal user,
-- whatever cache directory you point it at, and every workaround (ZYPP_CONF, alternate
-- raw/solv cache dirs, a zero cache age) fails for the same reason. PackageKit is the route
-- that works without becoming root: packagekitd is a system daemon, it is allowed to refresh
-- system sources for an active session, and it writes the very same /var/cache/zypp cache.
local REFRESH_FRESH_WINDOW = 300 -- seconds; a cache touched this recently counts as refreshed

local function fastRefreshAvailable()
  return noctalia.commandExists("pkcon") or noctalia.fileExists("/usr/bin/pkcon")
end

-- zypper keeps its transaction lock in /run/zypp.pid and deletes it on exit. Both the
-- pid file and /proc are world readable, so this answers "is an update still running?"
-- without privileges. Without the probe every refresh attempt during a terminal `dup`
-- could only fail with "System management is locked", which used to be recorded as a
-- real refresh failure (and retried forever).
local function zypperLockPid()
  local text = noctalia.readFile("/run/zypp.pid")
  if type(text) ~= "string" then
    return nil
  end
  local pid = text:match("(%d+)")
  if not pid then
    return nil
  end
  if noctalia.fileExists("/proc/" .. pid) then
    return pid
  end
  return nil
end

local function metadataMaxAge()
  if fastRefreshAvailable() then
    return METADATA_MAX_AGE_FAST
  end
  return METADATA_MAX_AGE_SLOW
end

-- One refresh round gets a wall-clock budget instead of a per-command timeout alone: the
-- sum of the attempts must not exceed it, otherwise the watchdog would abandon the check
-- while a third attempt is still downloading.
local function refreshBudget()
  if firstRefreshDone then
    return REFRESH_BUDGET_LATER
  end
  return REFRESH_BUDGET_FIRST
end

-- packagekitd is D-Bus activated and can keep the zypp lock for a moment after `pkcon`
-- exits. The list that follows a refresh runs the moment the refresh finishes, so without
-- this wait a *successful* refresh would be reported as a lock conflict. Wait for the lock
-- to clear, but never block the check forever: if it is still there after the cap, list
-- anyway and let the usual lock hint explain it.
local PKCON_LOCK_WAIT_SECONDS = 20

local function waitForLockRelease(maxSeconds, onDone)
  local started = os.time()
  local function tick()
    local pid = zypperLockPid()
    if not pid then
      onDone()
      return
    end
    if os.time() - started >= maxSeconds then
      print("[zypper-updater] zypper lock still held by pid " .. tostring(pid) .. " "
        .. tostring(maxSeconds) .. "s after the refresh; listing anyway")
      onDone()
      return
    end
    noctalia.runAsync({ "sleep", "1" }, tick, 5000)
  end
  tick()
end

-- The host stops waiting for a spawned process at its own ceiling (60 s here), no matter how
-- large a timeout is requested. Killing `pkcon` does not stop the transaction inside
-- packagekitd: it keeps the zypp lock and keeps writing the cache. So a timed-out `pkcon` is
-- "still running", not "failed" - wait for the lock to go, then judge by what landed.
local PKCON_BACKGROUND_WAIT_SECONDS = 420

local function pkconBinary()
  if noctalia.commandExists("pkcon") then
    return "pkcon"
  end
  if noctalia.fileExists("/usr/bin/pkcon") then
    return "/usr/bin/pkcon"
  end
  return nil
end

-- `pkcon get-time refresh` needs no authorization and reports how long ago the last refresh
-- transaction finished, which is the only way to see a refresh that wrote nothing because
-- every repository was already current.
local function pkconLastRefreshAge(cb)
  local bin = pkconBinary()
  if not bin then
    cb(nil)
    return
  end
  noctalia.runAsync({ bin, "get-time", "refresh" }, function(result)
    local code = tonumber(result and result.exitCode)
    local text = code == 0 and result.stdout or nil
    local digits = text and text:match("(%d+)")
    local seconds = digits and tonumber(digits)
    cb(seconds)
  end, 20000)
end

local function waitForBackgroundRefresh(sigBefore, onDone)
  local started = os.time()
  local function decide()
    cacheWriteTime(function(ts)
      if ts and sigBefore and ts > sigBefore then
        print("[zypper-updater] the background refresh wrote the cache; treating it as done")
        onDone(true)
        return
      end
      pkconLastRefreshAge(function(seconds)
        if seconds and seconds <= REFRESH_FRESH_WINDOW then
          print("[zypper-updater] PackageKit reports a refresh " .. tostring(seconds)
            .. "s ago; treating it as done")
          onDone(true)
        else
          onDone(false)
        end
      end)
    end)
  end
  local function tick()
    local pid = zypperLockPid()
    if not pid then
      decide()
      return
    end
    if os.time() - started >= PKCON_BACKGROUND_WAIT_SECONDS then
      print("[zypper-updater] packagekitd still holds the lock " .. tostring(PKCON_BACKGROUND_WAIT_SECONDS)
        .. "s after the refresh began; leaving the rest to the next round")
      onDone(false)
      return
    end
    noctalia.runAsync({ "sleep", "2" }, tick, 15000)
  end
  tick()
end

local function refreshAttempts()
  local attempts = {}
  -- Look for pkcon both the normal way and where distributions put it: this route must not
  -- silently disappear because a lookup returned false.
  local pkcon = pkconBinary()
  if not pkcon then
    return attempts
  end
  -- Plain `refresh`, never `refresh force`: PackageKit honours its own cache age, so a
  -- current cache costs seconds instead of re-downloading every repository. `force` was
  -- the slow, lock-holding variant.
  -- A generous explicit timeout, never a missing one: killing `pkcon` does not stop the job
  -- inside packagekitd - the daemon keeps running and holds the zypp lock while the cache
  -- lands with nobody watching. Because the client is given room to finish, its exit code is
  -- the verdict. `waitsForLock` then keeps the list from running into that same lock.
  table.insert(attempts, {
    name = "pkcon",
    args = { pkcon, "refresh" },
    tolerant = false,
    timeout = PKCON_TIMEOUT_MS,
    waitsForLock = true,
  })
  return attempts
end

-- The goal is a fresh cache, not a particular exit code: a refresh can be killed by our own
-- timeout while still having written part of the metadata. So a recently touched cache counts as usable even if every attempt "failed" -
-- but a round that was cut short only refreshed part of the repos, so it is marked
-- partial and one more round is scheduled in the background.
local function confirmFresh(onDone, reason, partial)
  withMetadataAge(function(age)
    if age and age <= REFRESH_FRESH_WINDOW then
      print("[zypper-updater] metadata cache was written " .. tostring(age) .. "s ago; treating refresh as done")
      state.zypper.refresh_error = nil
      state.zypper.metadata_partial = partial == true
      if partial ~= true then
        state.zypper.last_refresh_ok = os.time()
      end
      if partial and refreshRoundsUsed < MAX_REFRESH_ROUNDS then
        pendingRefreshRetry = true
        print("[zypper-updater] refresh was cut short; scheduling a round to finish it")
      end
      onDone(true)
      return
    end
    -- Short enough for the two-line hint in the panel; the full route log stays in the journal.
    local short = tostring(reason)
    if #short > 70 then
      short = short:sub(1, 67) .. "..."
    end
    state.zypper.refresh_error = short
      .. " - install PackageKit (`pkcon`) or run `sudo zypper refresh`"
    -- Keep the partial flag on a failed round too: "nothing was refreshed" and "part of it
    -- was" are both not-current, and the flag is what keeps the panel from calling the
    -- cache up to date.
    state.zypper.metadata_partial = partial == true
    print("[zypper-updater] metadata refresh failed: " .. tostring(reason))
    onDone(false)
  end)
end

-- `sigBefore` is the newest cache write seen when the round started: an attempt that
-- claims success without moving it did not write anything here.
local function runAttempt(attempts, index, reasons, onDone, sigBefore, flags)
  flags = flags or {}
  local attempt = attempts[index]
  if not attempt then
    -- An interrupted or partly skipped round must stay visible as incomplete even when
    -- the cache it did write is recent enough to list from.
    confirmFresh(onDone, table.concat(reasons, "; "), flags.incomplete == true)
    return
  end
  -- Never let one attempt overrun the round's budget: a single hung mirror would eat the
  -- whole allowance and leave no time for the next route.
  local remaining = refreshDeadline - os.time()
  if remaining < 10 then
    table.insert(reasons, "refresh budget of " .. tostring(refreshBudget()) .. "s used up")
    confirmFresh(onDone, table.concat(reasons, "; "), true)
    return
  end
  -- Every recursive call has to carry the flag table along, otherwise a partial round
  -- started on attempt 1 and finished on attempt 3 would look clean again.
  local function retry(nextIndex)
    runAttempt(attempts, nextIndex, reasons, onDone, sigBefore, flags)
  end
  local timeout = attempt.timeout
  if timeout and timeout > remaining * 1000 then
    timeout = remaining * 1000
  end

  local startedAt = os.time()

  local function handleResult(result)
    local code = tonumber(result and result.exitCode)
    -- zypper's own exit codes, per class. Only the clean/informational ones count as a
    -- finished refresh; 105/106 are a separate outcome further down.
    local ok = code == 0 and true or (attempt.tolerant and code and REFRESH_OK_EXIT[code] == true) or false
    local interrupted = attempt.tolerant and code == REFRESH_INTERRUPTED_EXIT
    local incomplete = attempt.tolerant
      and (interrupted or (code and REFRESH_PARTIAL_EXIT[code] == true))

    local function accept()
      -- Remember the success itself before anything else: the files may not have moved, and
      -- the next check has to be able to tell "just refreshed" from "nobody refreshed".
      state.zypper.last_refresh_ok = os.time()
      local function finish()
        print("[zypper-updater] repository metadata refreshed via " .. attempt.name)
        state.zypper.refresh_error = nil
        state.zypper.metadata_partial = false
        onDone(true)
      end
      if attempt.waitsForLock then
        -- packagekitd can still hold the zypp lock right after pkcon exits, and the list
        -- that follows would then fail with "PackageKit is blocking zypper" - a refresh
        -- that reports failure precisely because it succeeded.
        waitForLockRelease(PKCON_LOCK_WAIT_SECONDS, finish)
      else
        finish()
      end
    end

    -- The cache moved, but the round did not finish: good enough to list from, not good
    -- enough to call current. Keeps the partial flag and asks for another round.
    local function acceptIncomplete()
      flags.incomplete = true
      state.zypper.metadata_partial = true
      if interrupted then
        state.zypper.refresh_error = "refresh was interrupted; another round will follow"
      end
      if refreshRoundsUsed < MAX_REFRESH_ROUNDS then
        pendingRefreshRetry = true
        print("[zypper-updater] refresh was incomplete; scheduling a round to finish it")
      end
      print("[zypper-updater] metadata was written, but the refresh of "
        .. attempt.name .. " did not finish (exit " .. tostring(code or "stopped") .. ")")
      onDone(true)
    end

    local function nextAttempt()
      retry(index + 1)
    end

    if ok then
      accept()
      return
    end
    if result and result.timedOut and attempt.waitsForLock then
      -- Stopped by the host's own ceiling, not by us: the transaction in packagekitd is
      -- still going. Wait for it instead of burning another round to find out.
      print("[zypper-updater] " .. attempt.name .. " was stopped after "
        .. tostring(os.time() - startedAt) .. "s (allowance " .. tostring(timeout)
        .. "ms); the refresh continues inside packagekitd")
      waitForBackgroundRefresh(sigBefore, function(done)
        if done then
          accept()
          return
        end
        table.insert(reasons, attempt.name .. " was stopped after "
          .. tostring(os.time() - startedAt) .. "s and its background job wrote nothing")
        acceptIncomplete()
      end)
      return
    end
    local why
    if result and result.timedOut then
      why = attempt.name .. " timed out after " .. tostring(os.time() - startedAt) .. "s"
    elseif interrupted then
      why = attempt.name .. " was interrupted (exit 105)"
    elseif incomplete then
      why = attempt.name .. " skipped repositories (exit " .. tostring(code) .. ")"
    else
      why = attempt.name .. " exit " .. tostring(code or "?")
    end
    if incomplete then
      flags.incomplete = true
    end
    local detail = firstLine(result and result.stderr)
    if detail then
      why = why .. " (" .. detail .. ")"
      if isPackageKitText(detail) then
        why = why .. " - " .. PK_LOCK_HINT
      end
    end
    table.insert(reasons, why)
    print("[zypper-updater] " .. why)
    -- A non-zero exit does not necessarily mean nothing was downloaded: zypper can exit
    -- non-zero after a partial failure, and our own timeout can kill it mid-write. Compare the cache with
    -- what it looked like when the round started before escalating to the next route.
    cacheWriteTime(function(ts)
      local moved = (ts and sigBefore and ts > sigBefore) or false
      local age = ts and (os.time() - ts) or nil
      -- `moved` is the dependable signal. The age check remains as a fallback for the case
      -- where the cache could not be read before the round started.
      local wrote = moved or (not sigBefore and age and age <= REFRESH_FRESH_WINDOW)
      if wrote and not (result and result.timedOut) then
        if incomplete then
          acceptIncomplete()
          return
        end
        print("[zypper-updater] cache was still written; treating refresh as done")
        state.zypper.refresh_error = nil
        state.zypper.metadata_partial = false
        onDone(true)
        return
      end
      if wrote and result and result.timedOut then
        -- Killed mid-download: some repos are current, the rest are not. Escalate to the
        -- next attempt if the budget allows, otherwise report a partial refresh.
        if index < #attempts and refreshDeadline - os.time() > 10 then
          retry(index + 1)
          return
        end
        confirmFresh(onDone, table.concat(reasons, "; "), true)
        return
      end
      retry(index + 1)
    end)
  end

  noctalia.runAsync(attempt.args, handleResult, timeout)
end

-- A terminal is fire-and-forget: it cannot call back into the service, and holding the
-- window open only made the user click it away without telling the plugin anything. The
-- terminal therefore records each step's exit code in a file next to the log, and the tick
-- picks it up - that is what lets the panel report the result itself.
local RUN_RESULT_PATH = (function()
  local dir = noctalia.pluginDataDir()
  if not dir then
    return nil
  end
  return dir .. "/last-run"
end)()

local function clearRunResult()
  if RUN_RESULT_PATH then
    pcall(noctalia.writeFile, RUN_RESULT_PATH, "")
  end
end

-- `steps` is a list of { kind = "zypper"|"flatpak", cmd = "..." }. Each step appends its
-- own exit code, so a failing zypper cannot be hidden by a successful Flatpak behind it.
local function terminalScript(steps)
  local parts = {}
  for _, step in ipairs(steps) do
    local cmd = step.cmd
    if RUN_RESULT_PATH then
      cmd = cmd .. ' ; printf "%s %s\\n" ' .. shellQuote(step.kind)
        .. ' "$?" >> ' .. shellQuote(RUN_RESULT_PATH)
    end
    table.insert(parts, cmd)
  end
  return table.concat(parts, " ; ")
end

-- { zypper = 0, flatpak = 1 } or nil while the terminal is still running.
local function readRunResult()
  if not RUN_RESULT_PATH then
    return nil
  end
  local text = noctalia.readFile(RUN_RESULT_PATH)
  if type(text) ~= "string" or text == "" then
    return nil
  end
  local worst = {}
  local seen = false
  for kind, code in text:gmatch("([%a]+) (%d+)") do
    seen = true
    local n = tonumber(code)
    if n then
      local prev = worst[kind]
      if prev == nil or (prev == 0 and n ~= 0) then
        worst[kind] = n
      end
    end
  end
  if not seen then
    return nil
  end
  return worst
end

local function refreshMetadata(onDone)
  local attempts = refreshAttempts()
  if #attempts == 0 then
    confirmFresh(onDone, "no refresh route: pkcon is not installed", false)
    return
  end
  refreshRoundsUsed = refreshRoundsUsed + 1
  refreshDeadline = os.time() + refreshBudget()
  lastRefreshAttemptAt = os.time()
  -- This round is the queued retry: clear the flag now so a success is not mistaken for
  -- "another round still pending".
  pendingRefreshRetry = false
  print("[zypper-updater] refreshing repository metadata (round "
    .. tostring(refreshRoundsUsed) .. "/" .. tostring(MAX_REFRESH_ROUNDS)
    .. ", budget " .. tostring(refreshBudget()) .. "s)")
  -- A slow PackageKit refresh blocks the check for minutes; say so instead of leaving the
  -- panel on a generic "checking" card.
  state.zypper.status = "refreshing"
  state.zypper.refresh_started = os.time()
  state.zypper.refresh_round = refreshRoundsUsed
  publishState()
  cacheWriteTime(function(sigBefore)
    runAttempt(attempts, 1, {}, onDone, sigBefore, { incomplete = false })
  end)
end

local function checkZypper(onFinished, isRetry)
  if not enableZypper then
    resetSection(state.zypper, "idle", nil)
    onFinished(true)
    return
  end

  if not getZypperBinary() then
    resetSection(state.zypper, "error", "zypper not found")
    onFinished(false)
    return
  end

  state.zypper.status = "checking"
  state.zypper.error = nil
  -- Re-derived below from /run/zypp.pid: a lock that has been released must stop being
  -- reported, otherwise the hint would outlive the condition forever.
  state.zypper.lock_holder = nil
  state.zypper.lock_pid = nil

  local function runList()
    local args = {
      "zypper",
      "--non-interactive",
      "--xmlout",
      "--no-color",
      "--no-refresh",
      "list-updates",
    }
    if includeVendorChanges then
      table.insert(args, "--all")
    end

    noctalia.runAsync(args, function(result)
      if result.timedOut then
        if not isRetry then
          print("[zypper-updater] zypper check timed out; retrying once...")
          checkZypper(onFinished, true)
          return
        end
        resetSection(state.zypper, "error", "zypper check timed out")
        onFinished(false)
        return
      end

      local raw = result.stdout or ""
      parseUpdateXml(raw, function(packages)
        applyZypperResult(raw, packages, result, onFinished)
      end)
    end, 180000)
  end

  local forced = forceRefreshNext
  forceRefreshNext = false
  local refreshNow = refreshNowRequested
  refreshNowRequested = false

  if not refreshBeforeCheck then
    runList()
    return
  end

  local function afterRefresh(ok)
    refreshOkLast = ok
    -- A round that only read part of the repositories leaves a usable but incomplete list;
    -- that has to read as "may be out of date" in the panel, not as a clean result.
    state.zypper.metadata_stale = (not ok) or state.zypper.metadata_partial == true
    state.zypper.status = "checking"
    if ok then
      state.zypper.refresh_error = nil
      if not state.zypper.metadata_partial then
        refreshRoundsUsed = 0
        pendingRefreshRetry = false
      end
      -- metadata_partial keeps the round that confirmFresh queued to finish the job.
    elseif refreshRoundsUsed < MAX_REFRESH_ROUNDS then
      -- The round failed or was cut short; let the timer run another one instead of
      -- leaving the user with a stale list and no way to tell why.
      pendingRefreshRetry = true
      -- No round was started at all when there is no route (no helper installed); saying
      -- "round 0/3" there would only be confusing.
      if refreshRoundsUsed > 0 then
        print("[zypper-updater] refresh round " .. tostring(refreshRoundsUsed) .. "/"
          .. tostring(MAX_REFRESH_ROUNDS) .. " did not finish; a retry is queued")
      end
    else
      pendingRefreshRetry = false
      print("[zypper-updater] metadata refresh failed after " .. tostring(refreshRoundsUsed) .. " rounds")
    end
    firstRefreshDone = true
    runList()
  end

  -- An update started in a terminal owns the zypper lock. A refresh attempt can only
  -- answer "System management is locked", which is not a metadata problem: wait for the
  -- lock and just list what we have.
  -- sudo may still be asking for the password here: zypper has not taken its lock yet, but
  -- starting a refresh now would grab it the moment it does, and the dup the user just
  -- authorised would die with "System management is locked" - right after the password.
  -- Cleared first: once the re-check loop has ended there is no terminal update to avoid
  -- any more, so the next check is free to refresh normally.
  if not terminalUpdatePending then
    terminalZypperBusy = false
  end
  if terminalZypperBusy and os.time() - (recheckStartedAt or 0) < 1800 then
    print("[zypper-updater] a terminal update is running; listing with the current cache")
    state.zypper.status = "checking"
    runList()
    return
  end

  local lockPid = zypperLockPid()
  if lockPid then
    local holder = lockHolderName(lockPid)
    if holderIsPackageKit(lockPid, holder) then
      -- Not our update: another PackageKit client (a desktop updater, Discover) can leave
      -- packagekitd holding the lock, and zypper cannot run at all until it is stopped. Silence here is what made the plugin look
      -- like it "cannot see updates" while zypper was blocked.
      print("[zypper-updater] PackageKit (pid " .. tostring(lockPid) .. ") holds the zypper lock")
      state.zypper.lock_holder = "packagekit"
      state.zypper.lock_pid = lockPid
      state.zypper.metadata_stale = true
      state.zypper.refresh_error = PK_LOCK_HINT
      state.zypper.status = "checking"
      runList()
      return
    end
    print("[zypper-updater] zypper lock held by pid " .. tostring(lockPid)
      .. " (" .. tostring(holder or "unknown") .. "); listing with the current cache")
    -- A zypper of our own holds it during an update, which is expected and not worth a
    -- warning; anything else is reported by name so the panel can offer the fix.
    state.zypper.lock_holder = holder and holder:lower():find("zypper", 1, true) and nil or (holder or "unknown")
    state.zypper.lock_pid = lockPid
    state.zypper.status = "checking"
    runList()
    return
  end

  -- Giving up does not mean never trying again: an hour after the last failed round the
  -- budget starts over, so a mirror that was down at breakfast heals by itself.
  if refreshOkLast == false and refreshRoundsUsed >= MAX_REFRESH_ROUNDS
    and os.time() - lastRefreshAttemptAt > 3600 then
    print("[zypper-updater] an hour has passed since the failed refresh; starting a new round budget")
    refreshRoundsUsed = 0
  end

  -- A manual check has to reflect the repos right now; an interval check only refreshes
  -- when the cache has gone stale, so a 5-minute interval does not mean 5-minute downloads.
  if forced then
    withMetadataAge(function(age)
      -- A click means "ask the repos now". This used to be debounced by MIN_REFRESH_GAP
      -- (120s, or 900s without the helper): a press shortly after an earlier round was
      -- silently skipped, which looked exactly like "the plugin cannot see any updates" -
      -- no refresh, no error, the same stale list. Only back-to-back presses within
      -- seconds are collapsed now, and only when the previous round really succeeded.
      if not refreshNow and refreshOkLast == true and not state.zypper.metadata_partial
        and age and age < MANUAL_REFRESH_MIN_GAP then
        print("[zypper-updater] last refresh finished " .. tostring(age)
          .. "s ago; not repeating it for this click")
        runList()
        return
      end
      if refreshRoundsUsed >= MAX_REFRESH_ROUNDS then
        print("[zypper-updater] refresh rounds were exhausted; this click starts a new budget")
        refreshRoundsUsed = 0
      end
      refreshMetadata(afterRefresh)
    end)
    return
  end

  withMetadataAge(function(age)
    local freshAge = effectiveMetadataAge(age)
    if refreshOkLast ~= false and not state.zypper.metadata_partial
      and age and freshAge and freshAge < metadataMaxAge() then
      -- The cache is inside the freshness window, so nothing is stale: clear a flag left
      -- over from an earlier failed refresh instead of showing it forever.
      print("[zypper-updater] cache is " .. tostring(age) .. "s old, refreshed "
        .. tostring(freshAge) .. "s ago (window " .. tostring(metadataMaxAge())
        .. "s); listing without refreshing")
      state.zypper.metadata_stale = false
      state.zypper.refresh_error = nil
      runList()
      return
    end
    if refreshRoundsUsed >= MAX_REFRESH_ROUNDS then
      print("[zypper-updater] refresh rounds exhausted; listing with the cache at "
        .. tostring(age) .. "s")
      runList()
      return
    end
    refreshMetadata(afterRefresh)
  end)
end

-- Flatpak has two installations and they need opposite treatment: a *system* installation
-- must be deployed by root, a *per-user* one must not be (`sudo flatpak update` looks at
-- root's own installation, which usually does not exist, so a user app listed in the panel
-- could never update). "A system installation exists" is therefore NOT a reason to run
-- everything as root - the scope is tracked per row instead.
local function flatpakSystemPresent()
  return noctalia.fileExists("/var/lib/flatpak/repo") or noctalia.fileExists("/var/lib/flatpak/app")
end

-- Ref -> installation, from the rows we listed. Rows written by an older build carry no
-- scope, so fall back to the old rule for those.
local function flatpakScopeOf(ref)
  for _, pkg in ipairs((state.flatpak and state.flatpak.packages) or {}) do
    if pkg.ref == ref then
      return pkg.scope or (flatpakSystemPresent() and "system" or "user")
    end
  end
  return flatpakSystemPresent() and "system" or "user"
end

-- Terminal form. The helper wraps flatpak for the system installation (polkit, no password
-- prompt); a user installation runs as the desktop user with --user and no prefix at all.
local function flatpakCommandFor(refs, scope)
  local cmd
  if scope == "system" then
    -- Same elevation as the zypper command that runs next to it in the same terminal: the
    -- password is typed where the update is, instead of a polkit dialog appearing over it.
    -- The helper is the fallback, so a machine without sudo still works.
    if noctalia.commandExists("sudo") then
      cmd = "sudo flatpak update -y --noninteractive --system"
    elseif noctalia.fileExists(HELPER_BIN) and noctalia.commandExists("pkexec") then
      cmd = "pkexec " .. HELPER_BIN .. " flatpak"
    else
      -- Without --system the elevated account's *own* installation is meant, which on a
      -- normal install does not exist: the update would be a silent no-op.
      cmd = "pkexec flatpak update -y --noninteractive --system"
    end
  else
    cmd = "flatpak update -y --noninteractive --user"
  end
  for _, ref in ipairs(refs or {}) do
    cmd = cmd .. " " .. shellQuote(ref)
  end
  return cmd
end

-- Background form: the same split, as an argument vector.
local function flatpakUpdateArgs(refs, scope)
  local args
  if scope == "system" then
    if noctalia.fileExists(HELPER_BIN) then
      args = { "pkexec", HELPER_BIN, "flatpak" }
    else
      args = { "pkexec", "flatpak", "update", "-y", "--noninteractive", "--system" }
    end
  else
    args = { "flatpak", "update", "-y", "--noninteractive", "--user" }
  end
  for _, ref in ipairs(refs or {}) do
    table.insert(args, ref)
  end
  return args
end

local FLATPAK_SCOPES = { "system", "user" }

-- Installations that actually have something pending, as seen by the last check.
local function flatpakScopesToUpdate()
  local present = state.flatpak and state.flatpak.scopes
  local out = {}
  for _, scope in ipairs(FLATPAK_SCOPES) do
    local has
    if type(present) == "table" then
      has = present[scope] == true
    else
      -- State written by a build that did not track scopes: the system installation is
      -- all those builds could ever update, so do not invent a user one.
      has = (scope == "system" and flatpakSystemPresent())
        or (scope == "user" and not flatpakSystemPresent())
    end
    if has then
      table.insert(out, scope)
    end
  end
  if #out == 0 then
    -- State written by a build that marked a scope without listing anything, or no scopes
    -- at all: derive them from the rows instead of assuming the system installation.
    local fromRows = {}
    for _, pkg in ipairs((state.flatpak and state.flatpak.packages) or {}) do
      local scope = pkg.scope or "system"
      if not fromRows[scope] then
        fromRows[scope] = true
        table.insert(out, scope)
      end
    end
  end
  return out
end

-- The panel sends "system:<ref>" / "user:<ref>" so the same ref installed twice stays two
-- rows; a bare ref (older panel build) is resolved from the last check.
local function parseFlatpakSelection(entry)
  if type(entry) ~= "string" then
    return nil, nil
  end
  local scope, ref = entry:match("^(%a+):(.+)$")
  if scope and (scope == "system" or scope == "user") and isValidFlatpakId(ref) then
    return scope, ref
  end
  if isValidFlatpakId(entry) then
    return nil, entry
  end
  return nil, nil
end

-- What to run, split per installation. `items` nil means "everything pending"; a list is
-- the subset selected in the panel, as {"scope","ref"} records. Splitting matters: a
-- user-installed app must NOT be handed to sudo/pkexec, or it can never update.
local function flatpakPlan(items)
  local plan = {}
  if items and #items > 0 then
    local byScope = {}
    for _, item in ipairs(items) do
      local scope, ref
      if type(item) == "table" then
        ref = item.ref
        scope = item.scope
      else
        ref = item
      end
      scope = scope or flatpakScopeOf(ref)
      byScope[scope] = byScope[scope] or {}
      table.insert(byScope[scope], ref)
    end
    for _, scope in ipairs(FLATPAK_SCOPES) do
      if byScope[scope] then
        table.insert(plan, { scope = scope, refs = byScope[scope] })
      end
    end
  else
    -- "Everything pending" still goes out as the refs we listed: an empty argument list
    -- lets flatpak update whatever it likes in that installation, including rows the
    -- panel deliberately hides (runtimes, extensions).
    local byScope = {}
    for _, pkg in ipairs((state.flatpak and state.flatpak.packages) or {}) do
      local ref = pkg.ref
      local scope = pkg.scope or flatpakScopeOf(ref)
      if type(ref) == "string" and ref ~= "" then
        byScope[scope] = byScope[scope] or {}
        local dup = false
        for _, existing in ipairs(byScope[scope]) do
          if existing == ref then
            dup = true
            break
          end
        end
        if not dup then
          table.insert(byScope[scope], ref)
        end
      end
    end
    for _, scope in ipairs(FLATPAK_SCOPES) do
      if byScope[scope] and #byScope[scope] > 0 then
        table.insert(plan, { scope = scope, refs = byScope[scope] })
      end
    end
    if #plan == 0 then
      for _, scope in ipairs(flatpakScopesToUpdate()) do
        table.insert(plan, { scope = scope, refs = nil })
      end
    end
  end
  return plan
end

local function checkFlatpak(onFinished, isRetry)
  if not enableFlatpak then
    resetSection(state.flatpak, "idle", nil)
    onFinished(true)
    return
  end

  if not noctalia.commandExists("flatpak") then
    -- openSUSE does not install Flatpak by default. A missing binary is "nothing to
    -- track", not a failure, otherwise the widget would sit in an error state forever.
    resetSection(state.flatpak, "idle", nil)
    print("[zypper-updater] flatpak not installed; skipping Flatpak checks")
    onFinished(true)
    return
  end

  state.flatpak.status = "checking"
  state.flatpak.error = nil
  state.flatpak.system_install = flatpakSystemPresent()

  local packages = {}
  local seen = {}
  local flatpakTotalDownload = 0
  local flatpakTotalInstall = 0
  local hiddenRuntimes = 0
  local scopesOk = 0
  local firstError = nil
  local scopesPresent = {}
  -- Rows per installation. A scope that answered successfully with an empty list has
  -- nothing to update, so it must not be marked as pending: doing that made every
  -- "update all" run an unrestricted elevated Flatpak update.
  local scopeRows = {}

  -- Tab-separated columns instead of `-j`: the JSON key names are not part of flatpak's
  -- documented interface and differ between builds, while the column order is exactly
  -- what was requested. `--all` because `flatpak update` counts locale extensions that
  -- plain `remote-ls` hides; `.Debug` rows are dropped below.
  local function rowsFor(scope)
    return {
      "flatpak",
      "remote-ls",
      "--" .. scope,
      "--updates",
      "--all",
      "--columns=application,name,version,branch,origin,installed-size,download-size,ref",
    }
  end

  local function consume(scope, result)
    scopesOk = scopesOk + 1
    local raw = noctalia.string.trim((result and result.stdout) or "")
    if raw == "" then
      return
    end
    for line in raw:gmatch("[^\r\n]+") do
      local cols = splitTabs(line)
      local appId = cols[1] or ""
      local name = cols[2] or ""
      local version = cols[3] or ""
      local branch = cols[4] or ""
      local origin = cols[5] or ""
      local instText = cols[6] or ""
      local dlText = cols[7] or ""
      local ref = cols[8] or ""

      local isDebug = ref:find(".Debug/", 1, true) ~= nil
      if (appId ~= "" or ref ~= "") and not isDebug then
        local isRuntime = ref:sub(1, 8) == "runtime/"
        -- No `goto` here on purpose: Luau supports `continue` but not labels, and this
        -- file has to stay parseable by both Lua 5.3 (syntax checks) and Luau.
        if isRuntime and not includeFlatpakRuntimes then
          hiddenRuntimes = hiddenRuntimes + 1
        else
          local id = appId ~= "" and appId or (idFromRef(ref) or "")
          local label = name
          if label == "" then
            -- Without appstream data there is no display name; the app id is accurate
            -- and stable, unlike a placeholder.
            label = id ~= "" and id or ref
          end
          -- The same ref can be installed in both installations; they are separate rows
          -- because they are separate deployments with separate versions.
          local dedupeKey = scope .. ":" .. ref
          if ref == "" or not seen[dedupeKey] then
            seen[dedupeKey] = true
            scopeRows[scope] = (scopeRows[scope] or 0) + 1
            local dlBytes = parseSizeToBytes(dlText)
            local instBytes = parseSizeToBytes(instText)
            flatpakTotalDownload = flatpakTotalDownload + dlBytes
            flatpakTotalInstall = flatpakTotalInstall + instBytes

            table.insert(packages, {
              name = label,
              id = id,
              ref = ref,
              scope = scope,
              version = version ~= "" and version or branch,
              branch = branch,
              origin = origin,
              is_runtime = isRuntime,
              download_bytes = dlBytes,
              install_bytes = instBytes,
              download_formatted = dlText ~= "" and dlText or formatBytes(dlBytes),
              install_formatted = instText ~= "" and instText or formatBytes(instBytes),
            })
          end
        end
      end
    end
  end

  local function finish()
    for scope, rows in pairs(scopeRows) do
      if rows > 0 then
        scopesPresent[scope] = true
      end
    end
    state.flatpak.count = #packages
    state.flatpak.scopes = scopesPresent
    state.flatpak.packages = packages
    state.flatpak.hidden_runtimes = hiddenRuntimes

    if #packages > 0 then
      -- Same rule as for zypper: settle the section first, then compute the disk
      -- delta in a follow-up call that is allowed to fail silently.
      state.flatpak.total_download_bytes = flatpakTotalDownload
      state.flatpak.total_install_bytes = flatpakTotalInstall
      state.flatpak.total_download_formatted = formatBytes(flatpakTotalDownload)
      state.flatpak.total_install_formatted = formatBytes(flatpakTotalInstall)
      state.flatpak.status = "done"
      state.flatpak.error = nil
      onFinished(true)

      noctalia.runAsync({ "flatpak", "list", "--columns=ref,size" }, function(resList)
        local oldFpSizes = {}
        if resList and resList.stdout and resList.stdout ~= "" then
          for line in resList.stdout:gmatch("[^\r\n]+") do
            local ref, sz = line:match("(%S+)%s+(.+)")
            if ref and sz then
              local b = parseSizeToBytes(sz)
              oldFpSizes[ref] = b
              local shortRef = ref:gsub("^[^/]+/", "")
              oldFpSizes[shortRef] = b
            end
          end
        end

        local fpTotalDelta = 0
        for _, pkg in ipairs(packages) do
          local shortRef = (pkg.ref or ""):gsub("^[^/]+/", "")
          -- An unknown old size (for example a per-user install that the default listing
          -- did not cover) is reported as no change instead of a bogus full download.
          local oldSize = oldFpSizes[pkg.ref] or oldFpSizes[shortRef]
          local delta = oldSize and ((pkg.install_bytes or 0) - oldSize) or 0
          pkg.delta_bytes = delta
          pkg.delta_formatted = oldSize and formatDeltaBytes(delta) or ""
          fpTotalDelta = fpTotalDelta + delta
        end

        state.flatpak.total_delta_bytes = fpTotalDelta
        state.flatpak.total_delta_formatted = formatDeltaBytes(fpTotalDelta)
        publishState()
        saveState()
      end, 10000)
    else
      resetSection(state.flatpak, "done", nil)
      onFinished(true)
    end
  end

  local scopeIndex = 1
  local function nextScope()
    if scopeIndex > #FLATPAK_SCOPES then
      if scopesOk == 0 then
        resetSection(state.flatpak, "error", firstError or "Flatpak check failed")
        onFinished(false)
        return
      end
      finish()
      return
    end
    local scope = FLATPAK_SCOPES[scopeIndex]
    scopeIndex = scopeIndex + 1

    noctalia.runAsync(rowsFor(scope), function(result)
      if result and result.timedOut then
        if not isRetry then
          print("[zypper-updater] Flatpak check timed out; retrying once...")
          checkFlatpak(onFinished, true)
          return
        end
        firstError = firstError or "Flatpak check timed out"
      elseif tonumber(result and result.exitCode) ~= 0 then
        -- A missing installation answers non-zero too ("No installations"), which is not
        -- an error as long as the other scope produced something.
        firstError = firstError or errText(result, "Flatpak check failed (" .. scope .. ")")
        print("[zypper-updater] flatpak " .. scope .. " listing failed: " .. tostring(firstError))
      else
        consume(scope, result)
      end
      nextScope()
    end, 30000)
  end

  nextScope()
end

-- zypper has no transaction history command. /var/log/zypp/history is the record, but it
-- ships 0640 root:root (it can carry repo URLs with credentials), so an unprivileged
-- plugin cannot read it. rpm's own INSTALLTIME is the portable substitute: a dup stamps
-- every upgraded package with the transaction's timestamp, so the newest wins.
local function refreshLastUpdate()
  noctalia.runAsync({ "rpm", "-qa", "--queryformat", "%{INSTALLTIME}\n" }, function(result)
    if not result or result.exitCode ~= 0 or not result.stdout then
      return
    end

    local latest = 0
    for field in result.stdout:gmatch("%d+") do
      local ts = tonumber(field)
      if ts and ts > latest then
        latest = ts
      end
    end

    if latest > 0 and latest ~= state.last_update_timestamp then
      state.last_update_timestamp = latest
      publishState()
      saveState()
    end
  end, 15000)
end

-- Tumbleweed ships no patches, so zypper's reboot flag rarely fires. `needs-rebooting`
-- covers kernels/core libs listed in /etc/zypp/needreboot*, and comparing the running
-- kernel with the newest installed one catches the common "dup installed a kernel" case.
-- Seconds since boot -> wall clock of the last boot. Comparing a kernel package's
-- INSTALLTIME against this answers "was the running kernel installed after we started?"
-- without any of the version-string guesswork (`uname -r` is 6.18.1-1-default while rpm
-- says 6.18.1-1.1, and the two only line up by luck).
local function bootTimestamp()
  local text = noctalia.readFile("/proc/uptime")
  if type(text) ~= "string" then
    return nil
  end
  local seconds = tonumber(text:match("^([%d%.]+)"))
  if not seconds then
    return nil
  end
  return os.time() - math.floor(seconds)
end

local function checkReboot(onDone)
  local source = nil
  if noctalia.fileExists("/run/reboot-needed") or noctalia.fileExists("/var/run/reboot-needed") then
    source = "reboot-needed file"
  end

  noctalia.runAsync({ "zypper", "--quiet", "needs-rebooting" }, function(result)
    if not source and result and tonumber(result.exitCode) == 102 then
      source = "zypper needs-rebooting"
    end

    -- kernel-default keeps every installed version around, so ask for them all and use
    -- the newest install time; `rpm -q --last` would order by install time but only give
    -- us a version string we would have to compare against uname -r textually.
    noctalia.runAsync({ "rpm", "-q", "--queryformat", "%{INSTALLTIME}\n", "kernel-default" }, function(kres)
      if not source and kres and tonumber(kres.exitCode) == 0 and kres.stdout then
        local boot = bootTimestamp()
        local newestInstall = 0
        for line in kres.stdout:gmatch("[^\r\n]+") do
          local ts = tonumber((noctalia.string.trim(line)))
          if ts and ts > newestInstall then
            newestInstall = ts
          end
        end
        -- A minute of slack: the kernel package may legitimately land during this boot.
        if boot and newestInstall > 0 and newestInstall > boot + 60 then
          source = "kernel installed after boot"
        end
      end

      local needed = source ~= nil
      if needed ~= state.reboot_required then
        state.reboot_required = needed
        publishState()
      end
      if needed then
        print("[zypper-updater] reboot required (" .. tostring(source) .. ")")
      end
      if onDone then
        onDone()
      end
    end, 15000)
  end, 15000)
end

local function ensureSystemInfo()
  if not state.system_arch or state.system_arch == "" then
    noctalia.runAsync({ "uname", "-m" }, function(result)
      local arch = result and noctalia.string.trim(result.stdout)
      if arch and arch ~= "" then
        state.system_arch = arch
        publishState()
      end
    end, 5000)
  end

  if not runningKernel or runningKernel == "" then
    noctalia.runAsync({ "uname", "-r" }, function(result)
      local release = result and noctalia.string.trim(result.stdout)
      if release and release ~= "" then
        runningKernel = release
      end
    end, 5000)
  end
end

local function checkAll(force)
  if isChecking or isUpdating then
    -- Allow a manual "check now" to break out of a wedged cycle instead of being
    -- swallowed by the re-entrancy guard.
    if isChecking and checkStartedAt > 0 and os.time() - checkStartedAt > CHECK_WATCHDOG_SECONDS then
      print("[zypper-updater] previous check never finished; starting a new one")
      isChecking = false
      checkStartedAt = 0
    else
      return
    end
  end

  isChecking = true
  checkStartedAt = os.time()
  state.status = "CHECKING"
  publishState()
  print("[zypper-updater] check started")
  ensureSystemInfo()
  refreshLastUpdate()
  checkReboot()

  local zypperDone = false
  local flatpakDone = false

  local function finalize()
    if not zypperDone or not flatpakDone then
      return
    end

    isChecking = false
    checkStartedAt = 0
    state.total_count = state.zypper.count + state.flatpak.count
    state.total_download_bytes = (state.zypper.total_download_bytes or 0) + (state.flatpak.total_download_bytes or 0)
    state.total_install_bytes = (state.zypper.total_install_bytes or 0) + (state.flatpak.total_install_bytes or 0)
    state.total_delta_bytes = (state.zypper.total_delta_bytes or 0) + (state.flatpak.total_delta_bytes or 0)
    state.total_download_formatted = formatBytes(state.total_download_bytes)
    state.total_install_formatted = formatBytes(state.total_install_bytes)
    state.total_delta_formatted = formatDeltaBytes(state.total_delta_bytes)
    state.last_check = noctalia.formatTime("%d/%m %H:%M")
    state.last_check_timestamp = os.time()

    if lockBlocked then
      -- zypper is busy: the terminal update is still running, so neither "up to date"
      -- nor an error is true. Stay on "updating" and let the next tick ask again.
      state.status = "UPDATING"
      state.zypper.status = "updating"
      state.zypper.error = nil
      state.error_message = nil
      if recheckConsumed > 0 then
        -- Waiting for the lock is not an attempt that failed: give the minute back so a
        -- long dup cannot exhaust the budget before it finishes.
        recheckRetries = math.min(recheckRetries + 1, MAX_RECHECK_ATTEMPTS)
        recheckConsumed = recheckConsumed - 1
      end
    elseif state.zypper.error and state.flatpak.error then
      state.status = "ERROR"
      state.error_message = state.zypper.error .. " | " .. state.flatpak.error
    elseif state.zypper.error then
      state.status = "ERROR"
      state.error_message = state.zypper.error
    elseif state.flatpak.error then
      state.status = "ERROR"
      state.error_message = state.flatpak.error
    else
      state.status = state.total_count == 0 and "SUCCESS" or "IDLE"
      state.error_message = nil
    end

    if state.status ~= "UPDATING" then
      -- Only a genuinely running update may keep this stamp; anything else would leave the
      -- "update still running" hint (and the busy state) alive forever.
      state.updating_since = nil
    end

    -- A clean answer ends the post-update re-check loop. Also drop "updating", otherwise
    -- the panel keeps the update button disabled after the terminal has finished.
    if not lockBlocked and not state.zypper.error then
      recheckRetries = 0
      retryingCheck = false
      if terminalUpdatePending then
        print("[zypper-updater] post-update re-check finished ("
          .. tostring(state.total_count) .. " remaining)")
        terminalUpdatePending = false
      end
      state.updating_since = nil
    end

    -- Send notification when new updates are detected
    if notifyOnUpdates and state.total_count > previousCount and state.total_count > 0 then
      noctalia.notify(
        noctalia.tr("notifications.updates_available_title"),
        noctalia.trp("notifications.updates_available_body", state.total_count, { count = state.total_count })
      )
    end
    previousCount = state.total_count

    publishState()
    saveState()
  end

  checkZypper(function()
    zypperDone = true
    finalize()
  end)

  checkFlatpak(function()
    flatpakDone = true
    finalize()
  end)
end

-- runInTerminal is fire-and-forget: nothing comes back to us when the terminal process
-- exits, which is why each step writes its exit code to `last-run` (see terminalScript).
-- It does return whether a terminal could be started at all, and that answer matters:
-- without it a host without a terminal leaves the panel saying "updating" forever while
-- nothing runs. Returns true when the command was handed to a terminal.
local function runInTerminalThenRecheck(steps, zypperBusy, flatpakBusy)
  if type(steps) ~= "table" or #steps == 0 then
    return false
  end
  clearRunResult()
  local launched = noctalia.runInTerminal("sh -c " .. shellQuote(terminalScript(steps)))
  if launched == false then
    -- Keep the sections exactly as they are: the packages are still pending, and the
    -- selection the user made is still valid.
    state.status = "ERROR"
    state.error_message = "Could not open a terminal to run the update"
    state.updating_since = nil
    publishState()
    noctalia.notifyError(
      noctalia.tr("notifications.update_failed_title"),
      noctalia.tr("notifications.update_failed_body")
    )
    print("[zypper-updater] runInTerminal refused to launch; nothing was run")
    return false
  end

  -- Nothing tells us when the terminal finishes, and the lists we are showing describe
  -- the system *before* the update, so they would keep listing packages that are gone.
  -- Drop the affected sections now, then let the tick re-check until zypper's lock is
  -- free again.
  if zypperBusy then
    resetSection(state.zypper, "updating", nil)
  end
  if flatpakBusy then
    resetSection(state.flatpak, "updating", nil)
  end
  state.total_count = state.zypper.count + state.flatpak.count
  state.total_download_bytes = (state.zypper.total_download_bytes or 0) + (state.flatpak.total_download_bytes or 0)
  state.total_install_bytes = (state.zypper.total_install_bytes or 0) + (state.flatpak.total_install_bytes or 0)
  state.total_delta_bytes = (state.zypper.total_delta_bytes or 0) + (state.flatpak.total_delta_bytes or 0)
  state.total_download_formatted = formatBytes(state.total_download_bytes)
  state.total_install_formatted = formatBytes(state.total_install_bytes)
  state.total_delta_formatted = formatDeltaBytes(state.total_delta_bytes)
  state.error_message = nil
  state.status = "UPDATING"
  -- The panel uses this to tell a running update from an update whose terminal has long
  -- finished without telling us (which is the normal case: runInTerminal never reports
  -- back). Without it a stuck "UPDATING" disabled both buttons forever.
  state.updating_since = os.time()
  -- The stored result no longer describes the system: make a check due immediately,
  -- also after a shell restart (loadState restores this timestamp).
  state.last_check_timestamp = 0
  retryingCheck = true
  lockBlocked = false
  recheckRetries = MAX_RECHECK_ATTEMPTS
  terminalUpdatePending = true
  terminalZypperBusy = zypperBusy == true
  recheckStartedAt = os.time()
  recheckConsumed = 0
  -- The exit-code file is the primary path; the re-check loop above stays as the fallback
  -- for a terminal that never got as far as writing it (killed window, no `sh`).
  pendingTerminalRun = { at = os.time() }
  publishState()
  saveState()
  -- Start looking for the exit code immediately instead of on the next 60 s tick.
  if followTerminalRun then
    followTerminalRun()
  end
  return true
end

-- The panel sends the keys it unchecked; everything else is what we update.
-- zypper has no equivalent of dnf's --exclude and locks are persistent system state,
-- so a partial selection is expressed as an explicit `zypper update <names>`.
local function selectedZypperNames(excludedList)
  local excluded = {}
  if type(excludedList) == "table" then
    for _, name in ipairs(excludedList) do
      if isValidPackageName(name) then
        excluded[name] = true
      end
    end
  end

  local packages = (state.zypper and state.zypper.packages) or {}
  local names = {}
  local skipped = 0
  for _, pkg in ipairs(packages) do
    -- Must match the panel's key exactly (name.arch, or the bare name when zypper gave
    -- no arch), otherwise an excluded row would silently be updated anyway.
    local pkgKey = (pkg.name or "")
    if pkg.arch and pkg.arch ~= "" then
      pkgKey = pkgKey .. "." .. pkg.arch
    end
    if not isValidPackageName(pkg.name) then
      -- A name that fails validation is never passed on; the row is simply not updated.
      skipped = skipped + 1
      if pkg.name and pkg.name ~= "" then
        print("[zypper-updater] refusing invalid package name: " .. tostring(pkg.name))
      end
    elseif not excluded[pkgKey] then
      table.insert(names, pkg.name)
    end
  end

  return names, #packages, skipped
end

-- Command options come first and package names only after `--`: shell quoting keeps an
-- argument intact, it does not stop zypper from reading a name that starts with "-" as an
-- option. Names are validated as well (see isValidPackageName), so this is the second lock.
local function zypperUpdateArgs(names, full)
  local args = { "zypper", "--non-interactive" }
  if full then
    table.insert(args, "dup")
  else
    table.insert(args, "update")
  end
  table.insert(args, "--auto-agree-with-licenses")
  if allowVendorChange then
    table.insert(args, "--allow-vendor-change")
  end
  if not full then
    table.insert(args, "--")
    for _, name in ipairs(names) do
      table.insert(args, name)
    end
  end
  return args
end

local function updateZypper(excludedList, onFinished)
  if not getZypperBinary() then
    state.zypper.status = "error"
    state.zypper.error = "zypper not found"
    if onFinished then
      onFinished(false)
    end
    return
  end

  local names, total = selectedZypperNames(excludedList)

  if total == 0 then
    state.zypper.status = "done"
    publishState()
    if onFinished then
      onFinished(true)
    end
    return
  end

  if #names == 0 then
    -- Everything was unchecked: nothing to do.
    state.zypper.status = "done"
    publishState()
    if onFinished then
      onFinished(true)
    end
    return
  end

  local full = (#names == total)

  if updateInTerminal then
    local sudoCmd = noctalia.commandExists("sudo") and "sudo" or "pkexec"
    local cmd = sudoCmd .. " zypper --non-interactive "
    if full then
      cmd = cmd .. "dup"
    else
      cmd = cmd .. "update"
    end
    cmd = cmd .. " --auto-agree-with-licenses"
    if allowVendorChange then
      cmd = cmd .. " --allow-vendor-change"
    end
    if not full then
      -- `--` before the operands: quoting protects the shell, not zypper's option parser.
      cmd = cmd .. " --"
      for _, name in ipairs(names) do
        cmd = cmd .. " " .. shellQuote(name)
      end
    end
    local launched = runInTerminalThenRecheck({ { kind = "zypper", cmd = cmd } }, true, false)
    if onFinished then
      onFinished(launched)
    end
    return
  end

  state.zypper.status = "updating"
  state.status = "UPDATING"
  state.updating_since = os.time()
  publishState()

  local args
  if noctalia.fileExists(HELPER_BIN) then
    args = { "pkexec", HELPER_BIN }
    if full then
      table.insert(args, "dup")
    else
      table.insert(args, "update")
      for _, name in ipairs(names) do
        table.insert(args, name)
      end
    end
    if not allowVendorChange then
      table.insert(args, "--no-vendor-change")
    end
  else
    -- No helper installed: ask polkit for zypper itself. This grants a much wider
    -- privilege surface, which is why the packaged helper is the recommended path.
    args = zypperUpdateArgs(names, full)
    table.insert(args, 1, "pkexec")
  end

  noctalia.runAsync(args, function(result)
    local code = tonumber(result.exitCode) or 1
    if OK_EXIT[code] then
      state.zypper.status = "done"
      state.zypper.error = nil
      if onFinished then
        onFinished(true)
      end
    else
      state.zypper.status = "error"
      local errMsg = "zypper update failed"
      if code == 105 then
        errMsg = "zypper was interrupted (SIGINT/SIGTERM); the update is incomplete"
      elseif code == 104 then
        errMsg = "zypper did not find all requested packages; nothing was updated"
      elseif result.timedOut then
        errMsg = "zypper update timed out (consider running updates in terminal)"
      else
        errMsg = errText(result, errMsg)
      end
      state.zypper.error = errMsg
      -- Also at the top level: the caller suppresses the immediate re-check on failure,
      -- and without this the panel would show an ERROR status with no message.
      state.status = "ERROR"
      state.error_message = errMsg
      if onFinished then
        onFinished(false)
      end
    end
    publishState()
  end, 1800000)
end

local function updateFlatpak(selectedList, onFinished)
  if not noctalia.commandExists("flatpak") then
    state.flatpak.status = "error"
    state.flatpak.error = "Flatpak not found"
    if onFinished then
      onFinished(false)
    end
    return
  end

  local validSelected = nil
  if selectedList and type(selectedList) == "table" then
    validSelected = {}
    local seen = {}
    for _, entry in ipairs(selectedList) do
      local scope, ref = parseFlatpakSelection(entry)
      if ref then
        local key = tostring(scope) .. ":" .. ref
        if not seen[key] then
          seen[key] = true
          table.insert(validSelected, { scope = scope, ref = ref })
        end
      else
        print(string.format("[zypper-updater] Warning: invalid Flatpak ID skipped: %s", tostring(entry)))
      end
    end
  end

  if selectedList and type(selectedList) == "table" and #selectedList == 0 and (state.flatpak.count or 0) > 0 then
    state.flatpak.status = "done"
    publishState()
    if onFinished then
      onFinished(true)
    end
    return
  end

  if selectedList and type(selectedList) == "table" and #selectedList > 0 and validSelected and #validSelected == 0 then
    print("[zypper-updater] Warning: all selected Flatpak IDs were invalid; skipping update")
    state.flatpak.status = "done"
    publishState()
    if onFinished then
      onFinished(true)
    end
    return
  end

  -- The selection is passed through even when it covers every row: dropping it turned a
  -- per-user selection into an unrestricted elevated "update everything".
  local plan = flatpakPlan(validSelected)

  if updateInTerminal then
    local steps = {}
    for _, step in ipairs(plan) do
      table.insert(steps, { kind = "flatpak", cmd = flatpakCommandFor(step.refs, step.scope) })
    end
    if #steps == 0 then
      if onFinished then
        onFinished(true)
      end
      return
    end
    -- `;`: one installation failing must not stop the other; each step records its own
    -- exit code, so the panel reports which half failed.
    local launched = runInTerminalThenRecheck(steps, false, true)
    if onFinished then
      onFinished(launched)
    end
    return
  end

  state.flatpak.status = "updating"
  state.status = "UPDATING"
  state.updating_since = os.time()
  publishState()

  local failedMessage = nil

  local function runStep(index)
    local step = plan[index]
    if not step then
      if failedMessage then
        state.flatpak.status = "error"
        state.flatpak.error = failedMessage
        state.status = "ERROR"
        state.error_message = failedMessage
        publishState()
        if onFinished then
          onFinished(false)
        end
      else
        state.flatpak.status = "done"
        state.flatpak.error = nil
        publishState()
        if onFinished then
          onFinished(true)
        end
      end
      return
    end

    noctalia.runAsync(flatpakUpdateArgs(step.refs, step.scope), function(result)
      if tonumber(result and result.exitCode) ~= 0 and not failedMessage then
        local errMsg = "Flatpak update failed (" .. step.scope .. ")"
        if result and result.timedOut then
          errMsg = "Flatpak update timed out (consider running updates in terminal)"
        else
          errMsg = errText(result, errMsg)
          if errMsg:lower():find("not allowed for user", 1, true) then
            errMsg = "Flatpak system install needs root: enable \"Run Updates in Terminal\" or install the helper"
          end
        end
        failedMessage = errMsg
      end
      runStep(index + 1)
    end, 600000)
  end

  runStep(1)
end

local function updateAll(excludedZypper, selectedFlatpaks)
  if isUpdating or isChecking then
    return
  end

  isUpdating = true
  state.status = "UPDATING"

  local zypperNames, zypperCount = selectedZypperNames(excludedZypper)
  local zypperFull = zypperCount > 0 and #zypperNames == zypperCount
  local zypperNeedsUpdate = enableZypper and #zypperNames > 0

  local flatpakCount = (state.flatpak and state.flatpak.count) or 0
  local validSelected = nil
  if selectedFlatpaks and type(selectedFlatpaks) == "table" then
    validSelected = {}
    local seen = {}
    for _, entry in ipairs(selectedFlatpaks) do
      local scope, ref = parseFlatpakSelection(entry)
      if ref then
        local key = tostring(scope) .. ":" .. ref
        if not seen[key] then
          seen[key] = true
          table.insert(validSelected, { scope = scope, ref = ref })
        end
      end
    end
  end
  local flatpakNeedsUpdate = enableFlatpak and flatpakCount > 0
  if flatpakNeedsUpdate and selectedFlatpaks and type(selectedFlatpaks) == "table" and #validSelected == 0 then
    flatpakNeedsUpdate = false
  end

  if not zypperNeedsUpdate and not flatpakNeedsUpdate then
    isUpdating = false
    checkAll(true)
    return
  end

  if updateInTerminal then
    local steps = {}

    if zypperNeedsUpdate then
      local sudoCmd = noctalia.commandExists("sudo") and "sudo" or "pkexec"
      local zypperCmd = sudoCmd .. " zypper --non-interactive "
      if zypperFull then
        zypperCmd = zypperCmd .. "dup"
      else
        zypperCmd = zypperCmd .. "update"
      end
      zypperCmd = zypperCmd .. " --auto-agree-with-licenses"
      if allowVendorChange then
        zypperCmd = zypperCmd .. " --allow-vendor-change"
      end
      if not zypperFull then
        zypperCmd = zypperCmd .. " --"
        for _, name in ipairs(zypperNames) do
          zypperCmd = zypperCmd .. " " .. shellQuote(name)
        end
      end
      table.insert(steps, { kind = "zypper", cmd = zypperCmd })
    end

    if flatpakNeedsUpdate then
      for _, step in ipairs(flatpakPlan(validSelected)) do
        table.insert(steps, { kind = "flatpak", cmd = flatpakCommandFor(step.refs, step.scope) })
      end
    end

    if #steps > 0 then
      -- runInTerminalThenRecheck already marks the touched sections "updating" and
      -- clears their stale lists; do not paint "done"/"SUCCESS" over an update the
      -- terminal has not finished yet. When no terminal could be started it leaves the
      -- lists alone and reports the failure itself.
      runInTerminalThenRecheck(steps, zypperNeedsUpdate, flatpakNeedsUpdate)
    end

    isUpdating = false
    return
  end

  local function notifyResult(ok)
    if ok then
      noctalia.notify(
        noctalia.tr("notifications.update_complete_title"),
        noctalia.tr("notifications.update_complete_body")
      )
    else
      noctalia.notifyError(
        noctalia.tr("notifications.update_failed_title"),
        noctalia.tr("notifications.update_failed_body")
      )
    end
  end

  if zypperNeedsUpdate and flatpakNeedsUpdate then
    state.zypper.status = "updating"
    state.flatpak.status = "waiting"
    publishState()

    updateZypper(excludedZypper, function(zypperOk)
      state.flatpak.status = "updating"
      publishState()

      updateFlatpak(selectedFlatpaks, function(flatpakOk)
        isUpdating = false
        notifyResult(zypperOk and flatpakOk)
        -- On failure keep the error on screen (a re-check would overwrite it with a fresh
        -- list within the same tick); the normal interval picks it up again later.
        if zypperOk and flatpakOk then
          checkAll(true)
        else
          publishState()
        end
      end)
    end)
  elseif zypperNeedsUpdate then
    state.zypper.status = "updating"
    publishState()
    updateZypper(excludedZypper, function(ok)
      isUpdating = false
      notifyResult(ok)
      if ok then
        checkAll(true)
      else
        publishState()
      end
    end)
  elseif flatpakNeedsUpdate then
    state.flatpak.status = "updating"
    publishState()
    updateFlatpak(selectedFlatpaks, function(ok)
      isUpdating = false
      notifyResult(ok)
      if ok then
        checkAll(true)
      else
        publishState()
      end
    end)
  end
end

local lastCommandTimestamp = os.time()

-- Watch for commands from widget and panel
noctalia.state.watch("service_command", function(cmd)
  if type(cmd) ~= "table" or not cmd.action then
    return
  end

  -- Same-second repeats are legitimate (two clicks, a widget and a panel), so only
  -- strictly older timestamps are dropped.
  if cmd.ts and cmd.ts < lastCommandTimestamp then
    return
  end
  lastCommandTimestamp = cmd.ts or os.time()
  -- Echo the command back so the panel can tell "service never saw it" from "service is
  -- busy checking". Without this a dead service looks exactly like a slow one.
  state.command_ack = lastCommandTimestamp
  publishState()

  if cmd.action == "check_now" then
    -- Panel button / launcher: always ask the repos, not the cache. An explicit click
    -- also restarts the refresh budget, so a user can retry a slow refresh right away
    -- instead of waiting for the automatic rounds.
    refreshRoundsUsed = 0
    pendingRefreshRetry = false
    forceRefreshNext = true
    checkAll(true)
  elseif cmd.action == "update_all" then
    updateAll(cmd.excluded_zypper, cmd.selected_flatpak)
  elseif cmd.action == "update_zypper" then
    if not isUpdating and not isChecking then
      isUpdating = true
      updateZypper(cmd.excluded_zypper, function(ok)
        isUpdating = false
        if ok then
          checkAll(true)
        else
          publishState()
        end
      end)
    end
  elseif cmd.action == "update_flatpak" then
    if not isUpdating and not isChecking then
      isUpdating = true
      updateFlatpak(cmd.selected_flatpak, function(ok)
        isUpdating = false
        if ok then
          checkAll(true)
        else
          publishState()
        end
      end)
    end
  end
end)

function onConfigChanged()
  checkInterval = noctalia.getConfig("check_interval") or 30
  enableZypper = noctalia.getConfig("enable_zypper") ~= false
  enableFlatpak = noctalia.getConfig("enable_flatpak") ~= false
  includeFlatpakRuntimes = noctalia.getConfig("include_flatpak_runtimes") == true
  includeVendorChanges = noctalia.getConfig("include_vendor_changes") == true
  notifyOnUpdates = noctalia.getConfig("notify_on_updates") ~= false
  updateInTerminal = noctalia.getConfig("update_in_terminal") ~= false
  refreshBeforeCheck = noctalia.getConfig("refresh_before_check") ~= false
  allowVendorChange = noctalia.getConfig("allow_vendor_change") ~= false
  if checkDue() then
    checkAll(true)
  end
end

function onIpc(event, payload)
  local p = (type(payload) == "table") and payload or {}
  if event == "check" or event == "check_now" then
    refreshRoundsUsed = 0
    pendingRefreshRetry = false
    forceRefreshNext = true
    checkAll(true)
  elseif event == "update" or event == "update_all" then
    updateAll(p.excluded_zypper, p.selected_flatpak)
  elseif event == "update_zypper" then
    if not isUpdating then
      isUpdating = true
      updateZypper(p.excluded_zypper, function(ok)
        isUpdating = false
        if ok then
          checkAll(true)
        else
          publishState()
        end
      end)
    end
  elseif event == "update_flatpak" then
    if not isUpdating then
      isUpdating = true
      updateFlatpak(p.selected_flatpak, function(ok)
        isUpdating = false
        if ok then
          checkAll(true)
        else
          publishState()
        end
      end)
    end
  end
end

-- What a terminal step's exit code means, in the words the panel will show.
local function describeRunFailure(kind, code)
  if kind == "zypper" then
    if code == 104 then
      return "zypper could not find all the requested packages; nothing was updated (exit 104)"
    elseif code == 105 then
      return "zypper was interrupted; the update is incomplete (exit 105)"
    elseif code == 106 or code == 107 then
      return "zypper skipped or failed some repositories (exit " .. tostring(code) .. ")"
    end
    return "zypper update failed (exit " .. tostring(code) .. ")"
  end
  if code == 130 then
    return "flatpak was interrupted (exit 130)"
  end
  return "flatpak update failed (exit " .. tostring(code) .. ")"
end

-- The terminal has told us how it went. This is the whole point of recording the exit
-- codes: until now the plugin could only guess from "is the lock gone and is the list
-- clean", which cannot tell a failed dup from an update that simply had nothing to do.
local function handleTerminalResult(codes)
  terminalUpdatePending = false
  terminalZypperBusy = false
  retryingCheck = false
  recheckRetries = 0
  recheckConsumed = 0

  local failures = {}
  for kind, code in pairs(codes) do
    if not OK_EXIT[code] then
      table.insert(failures, describeRunFailure(kind, code))
    end
  end
  if #failures > 0 then
    table.sort(failures)
    local msg = table.concat(failures, " | ")
    print("[zypper-updater] " .. msg)
    state.status = "ERROR"
    state.error_message = msg
    state.updating_since = nil
    for kind, code in pairs(codes) do
      if not OK_EXIT[code] then
        if kind == "zypper" then
          state.zypper.status = "error"
          state.zypper.error = msg
        elseif kind == "flatpak" then
          state.flatpak.status = "error"
          state.flatpak.error = msg
        else
          -- A step we do not recognise: still report it rather than swallow it.
          state.status = "ERROR"
          state.error_message = msg
        end
      end
    end
    publishState()
    saveState()
    noctalia.notifyError(
      noctalia.tr("notifications.update_failed_title"),
      noctalia.tr("notifications.update_failed_body")
    )
    return
  end

  -- Every step exited cleanly: the lists on screen describe the system *before* the
  -- update, so ask again. With `Refresh Before Check` on, that check refreshes the
  -- repositories as well (forced past the manual-click gap, which exists for repeated
  -- clicks and not for "an update has just changed the system underneath us").
  print("[zypper-updater] terminal update finished cleanly; checking again")
  state.error_message = nil
  state.updating_since = nil
  if codes.zypper then
    state.zypper.error = nil
  end
  if codes.flatpak then
    state.flatpak.error = nil
  end
  state.status = "CHECKING"
  refreshRoundsUsed = 0
  pendingRefreshRetry = false
  forceRefreshNext = true
  refreshNowRequested = refreshBeforeCheck == true
  publishState()
  checkAll(true)
end

-- Polled by the tick and by the short follow-up loop below; whichever gets there first
-- consumes the result.
local function pollTerminalRun()
  if not pendingTerminalRun or isChecking or isUpdating then
    return
  end
  local codes = readRunResult()
  if not codes then
    return
  end
  pendingTerminalRun = nil
  clearRunResult()
  handleTerminalResult(codes)
end

-- A 60 s tick would make the panel sit on "Updating…" for up to a minute after the
-- terminal has already closed. While a run is pending, look every 5 s instead.
followTerminalRun = function()
  if not pendingTerminalRun then
    return
  end
  pollTerminalRun()
  if pendingTerminalRun then
    noctalia.runAsync({ "sleep", "5" }, followTerminalRun, 15000)
  end
end

-- Timer tick: runs once every 60 seconds (60000ms)
noctalia.setUpdateInterval(60000)

function update()
  -- Heartbeat: the panel uses this to tell "service is gone" from "check is slow".
  state.service_heartbeat = os.time()

  -- One stat per tick, no privileges: the panel shows this next to "last checked" so an
  -- old cache is visible without reading the journal.
  cacheWriteTime(function(ts)
    local age = ts and (os.time() - ts) or nil
    -- A successful refresh of an unchanged repo set writes nothing; without this the panel
    -- would keep showing the hint for metadata it had just refreshed.
    local shownAge = effectiveMetadataAge(age)
    if state.zypper.metadata_age ~= shownAge then
      state.zypper.metadata_age = shownAge
    end
  end)
  -- Published on every tick, including during a check: the panel decides "the service is
  -- gone" from this heartbeat, and a refresh that legitimately takes minutes used to look
  -- exactly like a dead service.
  publishState()

  -- The timer doubles as the watchdog: a cycle that never finalizes is abandoned so
  -- the widget shows an actionable error instead of a spinner that never resolves.
  if isChecking and checkStartedAt > 0 and os.time() - checkStartedAt > CHECK_WATCHDOG_SECONDS then
    print("[zypper-updater] check watchdog fired; abandoning this cycle")
    isChecking = false
    checkStartedAt = 0
    state.status = "ERROR"
    state.error_message = "Checking for updates timed out"
    -- Do not retry on the very next tick; wait for the normal interval (or the user).
    state.last_check_timestamp = os.time()
    publishState()
    saveState()
  end

  -- A refresh round that failed or was cut short gets up to two more tries, one per tick.
  -- Spacing them keeps the panel answerable between attempts and lets a transient mirror
  -- problem clear; a fresh user click restarts the budget (see the command handler).
  if pendingRefreshRetry and not isChecking and not isUpdating then
    if refreshRoundsUsed < MAX_REFRESH_ROUNDS then
      print("[zypper-updater] retrying the metadata refresh (round "
        .. tostring(refreshRoundsUsed + 1) .. "/" .. tostring(MAX_REFRESH_ROUNDS) .. ")")
      forceRefreshNext = true
      checkAll(true)
      return
    end
    pendingRefreshRetry = false
  end

  -- Post-update re-check: the terminal cannot call back into the service, so the tick
  -- does it. Each attempt is cheap and a locked zypper just means "still running", so
  -- keep asking until the lock disappears - bounded by wall clock, not by the number of
  -- minutes an update happened to need.
  pollTerminalRun()
  -- Nothing wrote an exit code and no zypper process is running either: the window was
  -- probably closed before `sh -c` got anywhere. Hand the situation back to the re-check
  -- loop instead of leaving "Updating…" on screen.
  if pendingTerminalRun and os.time() - pendingTerminalRun.at > 120 and not zypperLockPid() then
    print("[zypper-updater] no exit code from the terminal and no transaction running; "
      .. "falling back to re-checks")
    pendingTerminalRun = nil
    clearRunResult()
  end

  if terminalUpdatePending and not isChecking and not isUpdating then
    if recheckRetries <= 0 or os.time() - recheckStartedAt > RECHECK_WINDOW_SECONDS then
      -- Ninety minutes of a held lock is not a slow update any more; say that the result
      -- is unknown instead of leaving "updating" (and greyed-out buttons) forever.
      print("[zypper-updater] post-update re-check window closed; stopping")
      terminalUpdatePending = false
      state.updating_since = nil
      state.status = "ERROR"
      state.error_message = "zypper still reports a running transaction; update result unknown"
      if state.zypper.status == "updating" then
        state.zypper.status = "error"
        state.zypper.error = state.error_message
      end
      if state.flatpak.status == "updating" then
        state.flatpak.status = "error"
        state.flatpak.error = state.error_message
      end
      publishState()
      saveState()
    else
      recheckRetries = recheckRetries - 1
      recheckConsumed = recheckConsumed + 1
      lockBlocked = false
      -- The last attempt is a normal check again: a lock that outlives the whole budget is
      -- a real problem and deserves the error message instead of an endless "updating".
      retryingCheck = recheckRetries > 0
      checkAll(true)
      return
    end
  end

  if checkDue() then
    checkAll(false)
  end
end

print("[zypper-updater] service starting (v" .. SERVICE_VERSION .. ", id " .. PLUGIN_ID .. ")"
  .. (LOG_PATH and (", log " .. LOG_PATH) or ""))
local restored = loadState()
-- An exit code left over from a terminal this session never launched describes nothing
-- here; the re-check loop below is what restores the truth after a restart.
clearRunResult()
publishState()
ensureSystemInfo()
-- A restored "updating" state means the shell went away while an update was running, so
-- the lists it carries are guesses. Never show those: check right away.
local restoredMidUpdate = restored
  and (state.zypper.status == "updating" or state.flatpak.status == "updating")
if restoredMidUpdate then
  -- Same situation as a terminal update in this session: the lists are guesses and
  -- zypper may still be busy, so keep re-checking instead of freezing on "updating".
  terminalUpdatePending = true
  recheckStartedAt = os.time()
  recheckRetries = MAX_RECHECK_ATTEMPTS
  recheckConsumed = 0
  retryingCheck = true
  state.updating_since = state.updating_since or os.time()
  print("[zypper-updater] restored mid-update state; re-checking until zypper is free")
end
if not restored or restoredMidUpdate or checkDue() then
  if not restoredMidUpdate then
    recheckRetries = 0
  end
  checkAll(true)
else
  refreshLastUpdate()
  checkReboot()
end