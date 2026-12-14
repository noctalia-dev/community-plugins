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
-- only ever sees what the last privileged run downloaded. Without refreshing that cache
-- the list silently lags behind until the user happens to run `sudo zypper dup`.
local refreshBeforeCheck = noctalia.getConfig("refresh_before_check") ~= false
local refreshOnUpdate = noctalia.getConfig("refresh_on_update") == true
local allowVendorChange = noctalia.getConfig("allow_vendor_change") ~= false

local SERVICE_VERSION = "1.1.0"
local PLUGIN_ID = "hjtan9809/zypper-updater"
local HELPER_BIN = "/usr/local/bin/zypper-updater-helper"

-- zypper reports "finished, but ..." as codes above 100 (100 = no updates left,
-- 102 = reboot needed, 103/104/105 = security/update/restart pending). All are
-- successful runs as far as a caller is concerned.
local OK_EXIT = {
  [0] = true,
  [100] = true,
  [101] = true,
  [102] = true,
  [103] = true,
  [104] = true,
  [105] = true,
}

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
    -- Diagnostics for the panel/journal: when the current/last round started and which.
    refresh_started = nil,
    refresh_round = nil,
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
local recheckStartedAt = 0
local RECHECK_WINDOW_SECONDS = 5400
local recheckConsumed = 0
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
local MIN_REFRESH_GAP_FAST = 120
local MIN_REFRESH_GAP_SLOW = 900
-- How long one refresh round may take. The first refresh after a service start has to
-- download every repo from scratch on a cold cache, which on a slow mirror is minutes,
-- so it gets a much larger budget than the incremental rounds that follow.
local REFRESH_BUDGET_FIRST = 1200
local REFRESH_BUDGET_LATER = 600
local REFRESH_ATTEMPT_TIMEOUT_MS = 600000
-- A round that fails or times out is retried automatically, twice. Retries are driven by
-- the timer tick (60 s apart) so the UI keeps answering in between instead of freezing on
-- a spinner for another ten minutes.
local MAX_REFRESH_ROUNDS = 3

-- Set by user-initiated checks (panel button, launcher, `noctalia msg ... check`): those must
-- see the real remote state, so the age test is skipped for them.
local forceRefreshNext = false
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
    if name and name ~= "" then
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
    if retryingCheck and isLockError(xmlError) then
      lockBlocked = true
      onFinished(true)
      return
    end
    resetSection(state.zypper, "error", firstLine(xmlError, "zypper list-updates failed"))
    onFinished(false)
  elseif code ~= 0 and not OK_EXIT[code] then
    local message = errText(result, "zypper list-updates failed (exit " .. tostring(code) .. ")")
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
local function withMetadataAge(cb)
  noctalia.runAsync({ "stat", "-c", "%Y", "/var/cache/zypp/raw" }, function(result)
    local ts = result and tonumber((noctalia.string.trim(result.stdout or "")))
    if not ts or ts <= 0 then
      cb(nil)
      return
    end
    cb(os.time() - ts)
  end, 5000)
end

-- Refreshing metadata needs write access to /var/cache/zypp, which zypper only grants to
-- root: `zypper refresh` bails out with "root privileges are required" for a normal user,
-- whatever cache directory you point it at. The password-free route is PackageKit:
-- packagekitd is a system daemon, openSUSE allows system-sources-refresh for active
-- sessions without auth, and it writes the very same /var/cache/zypp cache. The bundled
-- helper is kept as a fallback for machines without PackageKit.
local REFRESH_FRESH_WINDOW = 300 -- seconds; a cache touched this recently counts as refreshed

-- zypper refresh itself is incremental; PackageKit is not. Prefer the former whenever the
-- passwordless helper is in place, and keep PackageKit for machines without it.
local function fastRefreshAvailable()
  return noctalia.fileExists(HELPER_BIN) and noctalia.commandExists("pkexec")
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

local function minRefreshGap()
  if fastRefreshAvailable() then
    return MIN_REFRESH_GAP_FAST
  end
  return MIN_REFRESH_GAP_SLOW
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

local function refreshAttempts()
  local attempts = {}
  -- Split the round's budget across the attempts up front instead of letting the first
  -- one swallow all of it: a single hung mirror must not be able to starve the fallbacks.
  local budgetMs = refreshBudget() * 1000
  local helperTimeout = math.min(REFRESH_ATTEMPT_TIMEOUT_MS, math.floor(budgetMs * 0.45))
  local pkconTimeout = math.min(REFRESH_ATTEMPT_TIMEOUT_MS * 2, math.floor(budgetMs * 0.7))
  -- Helper first: `zypper refresh` only re-downloads repos whose repomd checksum changed,
  -- while `pkcon refresh force` ignores checksums and fetches everything again. On a full
  -- Tumbleweed repo set that is seconds versus minutes for the same result.
  if noctalia.fileExists(HELPER_BIN) then
    if noctalia.commandExists("pkexec") then
      table.insert(attempts, { name = "pkexec helper", args = { "pkexec", HELPER_BIN, "refresh" }, tolerant = true, timeout = helperTimeout })
    end
    if noctalia.commandExists("sudo") then
      table.insert(attempts, { name = "sudo helper", args = { "sudo", "-n", HELPER_BIN, "refresh" }, tolerant = true, timeout = helperTimeout })
    end
  end
  -- Look for pkcon both the normal way and where distributions usually put it: this path
  -- must not silently disappear because a lookup returned false.
  local pkcon
  if noctalia.commandExists("pkcon") then
    pkcon = "pkcon"
  elseif noctalia.fileExists("/usr/bin/pkcon") then
    pkcon = "/usr/bin/pkcon"
  end
  if pkcon then
    -- `force` is what makes PackageKit ignore its own cache age and really download.
    table.insert(attempts, { name = "pkcon", args = { pkcon, "refresh", "force" }, tolerant = false, timeout = pkconTimeout })
  end
  return attempts
end

-- The goal is a fresh cache, not a particular exit code: PackageKit returns non-zero for
-- partial failures and can be killed by our own timeout while still having written the
-- metadata. So a recently touched cache counts as usable even if every attempt "failed" -
-- but a round that was cut short only refreshed part of the repos, so it is marked
-- partial and one more round is scheduled in the background.
local function confirmFresh(onDone, reason, partial)
  withMetadataAge(function(age)
    if age and age <= REFRESH_FRESH_WINDOW then
      print("[zypper-updater] metadata cache was written " .. tostring(age) .. "s ago; treating refresh as done")
      state.zypper.refresh_error = nil
      state.zypper.metadata_partial = partial == true
      if partial and refreshRoundsUsed < MAX_REFRESH_ROUNDS then
        pendingRefreshRetry = true
        print("[zypper-updater] refresh was cut short; scheduling a round to finish it")
      end
      onDone(true)
      return
    end
    state.zypper.refresh_error = reason
    state.zypper.metadata_partial = false
    print("[zypper-updater] metadata refresh failed: " .. tostring(reason))
    onDone(false)
  end)
end

local function runAttempt(attempts, index, reasons, onDone)
  local attempt = attempts[index]
  if not attempt then
    confirmFresh(onDone, table.concat(reasons, "; "), false)
    return
  end
  -- Never let one attempt overrun the round's budget: a single hung mirror would eat the
  -- whole allowance and leave the later attempts (pkcon) no time to run at all.
  local remaining = refreshDeadline - os.time()
  if remaining < 10 then
    table.insert(reasons, "refresh budget of " .. tostring(refreshBudget()) .. "s used up")
    confirmFresh(onDone, table.concat(reasons, "; "), true)
    return
  end
  local timeout = attempt.timeout
  if timeout > remaining * 1000 then
    timeout = remaining * 1000
  end

  noctalia.runAsync(attempt.args, function(result)
    local code = tonumber(result and result.exitCode)
    -- 0 is clean; 100-107 are zypper's informational results (a repo that failed to
    -- refresh leaves the others usable, which still beats a stale cache).
    local ok = code == 0 or (attempt.tolerant and code and code >= 100 and code <= 107)
    if ok then
      print("[zypper-updater] repository metadata refreshed via " .. attempt.name)
      state.zypper.refresh_error = nil
      state.zypper.metadata_partial = false
      onDone(true)
      return
    end
    local why
    if result and result.timedOut then
      why = attempt.name .. " timed out"
    else
      why = attempt.name .. " exit " .. tostring(code or "?")
    end
    local detail = firstLine(result and result.stderr)
    if detail then
      why = why .. " (" .. detail .. ")"
    end
    table.insert(reasons, why)
    print("[zypper-updater] " .. why)
    -- A non-zero exit does not necessarily mean nothing was downloaded: PackageKit reports
    -- partial failures, and our own timeout can kill it mid-write. Check the cache before
    -- escalating to the privileged fallbacks.
    withMetadataAge(function(age)
      if age and age <= REFRESH_FRESH_WINDOW and not (result and result.timedOut) then
        print("[zypper-updater] cache was still written; treating refresh as done")
        state.zypper.refresh_error = nil
        state.zypper.metadata_partial = false
        onDone(true)
        return
      end
      if age and age <= REFRESH_FRESH_WINDOW and result and result.timedOut then
        -- Killed mid-download: some repos are current, the rest are not. Escalate to the
        -- next attempt if the budget allows, otherwise report a partial refresh.
        if index < #attempts and refreshDeadline - os.time() > 10 then
          runAttempt(attempts, index + 1, reasons, onDone)
          return
        end
        confirmFresh(onDone, table.concat(reasons, "; "), true)
        return
      end
      runAttempt(attempts, index + 1, reasons, onDone)
    end)
  end, timeout)
end

local function refreshMetadata(onDone)
  local attempts = refreshAttempts()
  if #attempts == 0 then
    confirmFresh(onDone, "no pkcon and no helper available", false)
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
  runAttempt(attempts, 1, {}, onDone)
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

  if not refreshBeforeCheck then
    runList()
    return
  end

  local function afterRefresh(ok)
    refreshOkLast = ok
    state.zypper.metadata_stale = not ok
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
      print("[zypper-updater] refresh round " .. tostring(refreshRoundsUsed) .. "/"
        .. tostring(MAX_REFRESH_ROUNDS) .. " did not finish; a retry is queued")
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
  local lockPid = zypperLockPid()
  if lockPid then
    print("[zypper-updater] zypper lock held by pid " .. tostring(lockPid) .. "; listing with the current cache")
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
      -- Only skip the download when the previous round actually succeeded. A failed round
      -- leaves a freshly *touched* but incomplete cache behind, and skipping on that is
      -- exactly what made a second press repeat the same empty list.
      if refreshOkLast ~= false and not state.zypper.metadata_partial
        and age and age < minRefreshGap() then
        print("[zypper-updater] metadata was refreshed " .. tostring(age) .. "s ago; skipping manual refresh")
        state.zypper.metadata_stale = false
        state.zypper.refresh_error = nil
        runList()
        return
      end
      if refreshRoundsUsed >= MAX_REFRESH_ROUNDS then
        print("[zypper-updater] refresh rounds exhausted; listing with the current cache")
        runList()
        return
      end
      refreshMetadata(afterRefresh)
    end)
    return
  end

  withMetadataAge(function(age)
    if refreshOkLast ~= false and not state.zypper.metadata_partial
      and age and age < metadataMaxAge() then
      -- The cache is inside the freshness window, so nothing is stale: clear a flag left
      -- over from an earlier failed refresh instead of showing it forever.
      state.zypper.metadata_stale = false
      state.zypper.refresh_error = nil
      runList()
      return
    end
    if refreshRoundsUsed >= MAX_REFRESH_ROUNDS then
      runList()
      return
    end
    refreshMetadata(afterRefresh)
  end)
end

-- A Flatpak *system* installation cannot be deployed by an unprivileged user: flatpak
-- asks polkit for org.freedesktop.Flatpak.update and a plain session is usually denied
-- ("Flatpak system operation Deploy not allowed for user"). So system installs need
-- sudo (terminal) or the privileged helper (background).
local function flatpakNeedsRoot()
  if state.flatpak and state.flatpak.system_install == true then
    return true
  end
  -- The default system installation lives below /var/lib/flatpak; a per-user one lives
  -- in ~/.local/share/flatpak and needs no privileges.
  return noctalia.fileExists("/var/lib/flatpak/repo") or noctalia.fileExists("/var/lib/flatpak/app")
end

local function flatpakUpdateArgs(selected)
  local args = {}
  if flatpakNeedsRoot() then
    if noctalia.fileExists(HELPER_BIN) then
      args = { "pkexec", HELPER_BIN, "flatpak" }
    else
      args = { "pkexec", "flatpak", "update", "-y", "--noninteractive" }
    end
  else
    args = { "flatpak", "update", "-y", "--noninteractive" }
  end
  for _, ref in ipairs(selected or {}) do
    table.insert(args, ref)
  end
  return args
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
  state.flatpak.system_install = flatpakNeedsRoot()

  -- Tab-separated columns instead of `-j`: the JSON key names are not part of flatpak's
  -- documented interface and differ between builds, while the column order is exactly
  -- what was requested. One call for everything, too — `--app` alone would hide runtime
  -- updates and make "nothing to do" indistinguishable from "only runtimes pending".
  local flatpakArgs = {
    "flatpak",
    "remote-ls",
    "--updates",
    -- Locale extensions are hidden without --all, yet `flatpak update` counts them
    -- (org.gnome.Platform.Locale is often the bigger half of the download). Debug
    -- extensions come along with --all and are dropped below.
    "--all",
    "--columns=application,name,version,branch,origin,installed-size,download-size,ref",
  }

  noctalia.runAsync(flatpakArgs, function(result)
    if result.timedOut then
      if not isRetry then
        print("[zypper-updater] Flatpak check timed out; retrying once...")
        checkFlatpak(onFinished, true)
        return
      end
      resetSection(state.flatpak, "error", "Flatpak check timed out")
      onFinished(false)
      return
    end

    if tonumber(result.exitCode) ~= 0 then
      resetSection(state.flatpak, "error", errText(result, "Flatpak check failed"))
      onFinished(false)
      return
    end

    local raw = noctalia.string.trim(result.stdout)
    if raw == "" then
      resetSection(state.flatpak, "done", nil)
      onFinished(true)
      return
    end

    local packages = {}
    local flatpakTotalDownload = 0
    local flatpakTotalInstall = 0
    local hiddenRuntimes = 0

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
          local dlBytes = parseSizeToBytes(dlText)
          local instBytes = parseSizeToBytes(instText)
          flatpakTotalDownload = flatpakTotalDownload + dlBytes
          flatpakTotalInstall = flatpakTotalInstall + instBytes

          table.insert(packages, {
            name = label,
            id = id,
            ref = ref,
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

      state.flatpak.count = #packages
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
            local oldSize = oldFpSizes[pkg.ref] or oldFpSizes[shortRef] or 0
            local delta = (pkg.install_bytes or 0) - oldSize
            pkg.delta_bytes = delta
            pkg.delta_formatted = formatDeltaBytes(delta)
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
  end, 30000)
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
-- exits, so the result is picked up by the post-update re-check on the timer tick.
local function runInTerminalThenRecheck(cmd, zypperBusy, flatpakBusy)
  noctalia.runInTerminal(cmd)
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
  recheckStartedAt = os.time()
  recheckConsumed = 0
  publishState()
  saveState()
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
  for _, pkg in ipairs(packages) do
    local pkgKey = (pkg.name or "") .. "." .. (pkg.arch or "")
    if pkg.name and pkg.name ~= "" and not excluded[pkgKey] then
      table.insert(names, pkg.name)
    end
  end

  return names, #packages
end

local function zypperUpdateArgs(names, full)
  local args = { "zypper", "--non-interactive" }
  if full then
    table.insert(args, "dup")
  else
    table.insert(args, "update")
    for _, name in ipairs(names) do
      table.insert(args, name)
    end
  end
  table.insert(args, "--auto-agree-with-licenses")
  if allowVendorChange then
    table.insert(args, "--allow-vendor-change")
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
      for _, name in ipairs(names) do
        cmd = cmd .. " " .. shellQuote(name)
      end
    end
    cmd = cmd .. " --auto-agree-with-licenses"
    if allowVendorChange then
      cmd = cmd .. " --allow-vendor-change"
    end
    if refreshOnUpdate then
      cmd = sudoCmd .. " zypper refresh && " .. cmd
    end
    runInTerminalThenRecheck(cmd, true, false)
    if onFinished then
      onFinished(true)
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
    if refreshOnUpdate then
      table.insert(args, "--refresh")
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
      if result.timedOut then
        errMsg = "zypper update timed out (consider running updates in terminal)"
      else
        errMsg = errText(result, errMsg)
      end
      state.zypper.error = errMsg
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
    for _, ref in ipairs(selectedList) do
      if isValidFlatpakId(ref) and not seen[ref] then
        seen[ref] = true
        table.insert(validSelected, ref)
      elseif not isValidFlatpakId(ref) then
        print(string.format("[zypper-updater] Warning: invalid Flatpak ID skipped: %s", tostring(ref)))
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

  local flatpakCount = (state.flatpak and state.flatpak.count) or 0
  local hasSubset = validSelected and #validSelected > 0 and #validSelected < flatpakCount

  if updateInTerminal then
    local prefix = ""
    if flatpakNeedsRoot() then
      prefix = noctalia.commandExists("sudo") and "sudo " or "pkexec "
    end
    local cmd = prefix .. "flatpak update -y"
    if hasSubset then
      for _, ref in ipairs(validSelected) do
        cmd = cmd .. " " .. shellQuote(ref)
      end
    end
    runInTerminalThenRecheck(cmd, false, true)
    if onFinished then
      onFinished(true)
    end
    return
  end

  state.flatpak.status = "updating"
  state.status = "UPDATING"
  state.updating_since = os.time()
  publishState()

  local args = flatpakUpdateArgs(hasSubset and validSelected or nil)

  noctalia.runAsync(args, function(result)
    if result.exitCode == 0 then
      state.flatpak.status = "done"
      state.flatpak.error = nil
      if onFinished then
        onFinished(true)
      end
    else
      state.flatpak.status = "error"
      local errMsg = "Flatpak update failed"
      if result.timedOut then
        errMsg = "Flatpak update timed out (consider running updates in terminal)"
      else
        errMsg = errText(result, errMsg)
        if errMsg:lower():find("not allowed for user", 1, true) then
          errMsg = "Flatpak system install needs root: enable \"Run Updates in Terminal\" or install the helper"
        end
      end
      state.flatpak.error = errMsg
      if onFinished then
        onFinished(false)
      end
    end
    publishState()
  end, 600000)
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
    for _, ref in ipairs(selectedFlatpaks) do
      if isValidFlatpakId(ref) and not seen[ref] then
        seen[ref] = true
        table.insert(validSelected, ref)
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
    local cmds = {}

    if zypperNeedsUpdate then
      local sudoCmd = noctalia.commandExists("sudo") and "sudo" or "pkexec"
      local zypperCmd = sudoCmd .. " zypper --non-interactive "
      if zypperFull then
        zypperCmd = zypperCmd .. "dup"
      else
        zypperCmd = zypperCmd .. "update"
        for _, name in ipairs(zypperNames) do
          zypperCmd = zypperCmd .. " " .. shellQuote(name)
        end
      end
      zypperCmd = zypperCmd .. " --auto-agree-with-licenses"
      if allowVendorChange then
        zypperCmd = zypperCmd .. " --allow-vendor-change"
      end
      if refreshOnUpdate then
        zypperCmd = sudoCmd .. " zypper refresh && " .. zypperCmd
      end
      table.insert(cmds, zypperCmd)
    end

    if flatpakNeedsUpdate then
      local fpPrefix = ""
      if flatpakNeedsRoot() then
        fpPrefix = noctalia.commandExists("sudo") and "sudo " or "pkexec "
      end
      local fpCmd = fpPrefix .. "flatpak update -y"
      if validSelected and #validSelected > 0 and #validSelected < flatpakCount then
        for _, ref in ipairs(validSelected) do
          fpCmd = fpCmd .. " " .. shellQuote(ref)
        end
      end
      table.insert(cmds, fpCmd)
    end

    if #cmds > 0 then
      -- `;` not `&&`: a failing zypper must not stop the Flatpak half from running.
      local fullCmd = table.concat(cmds, "; ")
      -- runInTerminalThenRecheck already marks the touched sections "updating" and
      -- clears their stale lists; do not paint "done"/"SUCCESS" over an update the
      -- terminal has not finished yet.
      runInTerminalThenRecheck(fullCmd, zypperNeedsUpdate, flatpakNeedsUpdate)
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
        checkAll(true)
      end)
    end)
  elseif zypperNeedsUpdate then
    state.zypper.status = "updating"
    publishState()
    updateZypper(excludedZypper, function(ok)
      isUpdating = false
      notifyResult(ok)
      checkAll(true)
    end)
  elseif flatpakNeedsUpdate then
    state.flatpak.status = "updating"
    publishState()
    updateFlatpak(selectedFlatpaks, function(ok)
      isUpdating = false
      notifyResult(ok)
      checkAll(true)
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
      updateZypper(cmd.excluded_zypper, function()
        isUpdating = false
        checkAll(true)
      end)
    end
  elseif cmd.action == "update_flatpak" then
    if not isUpdating and not isChecking then
      isUpdating = true
      updateFlatpak(cmd.selected_flatpak, function()
        isUpdating = false
        checkAll(true)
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
  refreshBeforeCheck = noctalia.getConfig("refresh_before_check") ~= false
  notifyOnUpdates = noctalia.getConfig("notify_on_updates") ~= false
  updateInTerminal = noctalia.getConfig("update_in_terminal") ~= false
  refreshOnUpdate = noctalia.getConfig("refresh_on_update") == true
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
      updateZypper(p.excluded_zypper, function()
        isUpdating = false
        checkAll(true)
      end)
    end
  elseif event == "update_flatpak" then
    if not isUpdating then
      isUpdating = true
      updateFlatpak(p.selected_flatpak, function()
        isUpdating = false
        checkAll(true)
      end)
    end
  end
end

-- Timer tick: runs once every 60 seconds (60000ms)
noctalia.setUpdateInterval(60000)

function update()
  -- Heartbeat: the panel uses this to tell "service is gone" from "check is slow".
  state.service_heartbeat = os.time()
  if state.status ~= "CHECKING" then
    publishState()
  end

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

print("[zypper-updater] service starting (v" .. SERVICE_VERSION .. ", id " .. PLUGIN_ID .. ")")
local restored = loadState()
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