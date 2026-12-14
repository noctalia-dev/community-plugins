--!nonstrict
local util = require("./util.luau")
local deps = require("./deps.luau")
local renderer = require("./renderer.luau")
local wallhaven = require("./wallhaven.luau")

local M = {}

-- Pure: report summary from a list of checks.
function M.summarize(checks)
  local ok, warn, fail = 0, 0, 0
  for _, c in ipairs(checks) do
    if c.ok then
      ok = ok + 1
    elseif c.warn then
      warn = warn + 1
    else
      fail = fail + 1
    end
  end
  return { ok = ok, warn = warn, fail = fail, total = #checks,
    summary = string.format("%d passed, %d %s, %d failed", ok, warn, warn == 1 and "warning" or "warnings", fail) }
end

local OTHER_TOOLS = { "awww-daemon", "swww-daemon", "hyprpaper", "swaybg", "mpvpaper", "wpaperd" }

-- Pure: wallpaper tools in `pgrep -a` output other than this plugin's awww namespace.
-- Returns labels such as "awww (default namespace)" or "hyprpaper".
function M.otherWallpaperTools(text)
  local found, seen = {}, {}
  for line in string.gmatch(text or "", "[^\n]+") do
    local cmd = string.match(line, "^%d+%s+(%S+)")
    local name = cmd and util.basename(cmd)
    if name and util.contains(OTHER_TOOLS, name) then
      local label = name
      if name == "awww-daemon" or name == "swww-daemon" then
        local ns = string.match(line, "%s%-n%s+(%S+)") or string.match(line, "%s%-%-namespace[%s=]+(%S+)")
        if ns ~= renderer.NAMESPACE then
          label = string.gsub(name, "%-daemon$", "") .. " (" .. (ns and ("namespace " .. ns) or "default namespace") .. ")"
        else
          label = nil
        end
      end
      if label and not seen[label] then
        seen[label] = true
        table.insert(found, label)
      end
    end
  end
  return found
end

local function awwwCheck(core, res)
  local state = core.renderer.daemon.state
  local up = res ~= nil and res.exitCode == 0
  -- Not running is normal while no GIF is shown; only a daemon the renderer thinks is ready
  -- but cannot be reached is a problem.
  local idle = not up and state ~= "ready"
  return { name = "awww namespace", ok = up or idle, warn = (not up and not idle) or nil,
    detail = up and "reachable" or (idle and "idle (no GIF shown)" or ("not running (" .. tostring(state) .. ")")) }
end

-- Re-runs the cheap awww check in the last report, so the Status screen does not show a
-- result older than the renderer section next to it. No notification.
function M.refresh(core, done)
  local report = core.selftestReport
  if type(report) ~= "table" or core.rendererMode() == "noctalia" then
    if done then
      done()
    end
    return
  end
  util.run(renderer.queryArgv(), function(res)
    local fresh = awwwCheck(core, res)
    for i, c in ipairs(report.checks) do
      if c.name == fresh.name then
        report.checks[i] = fresh
      end
    end
    local s = M.summarize(report.checks)
    report.summary, report.failed, report.refreshedAt = s.summary, s.fail, util.nowMs()
    core.markDirty()
    if done then
      done()
    end
  end, 3000)
end

-- Runs every check; network and awww checks are asynchronous. done(report).
function M.run(core, done)
  local checks = {}
  local pending = 0
  local finished = false
  local tr = util.tr

  local function add(name, ok, detail, warn)
    table.insert(checks, { name = name, ok = ok == true, warn = (not ok) and warn == true or nil, detail = detail })
  end

  local function maybeFinish()
    if pending > 0 or finished then
      return
    end
    finished = true
    local s = M.summarize(checks)
    local report = { checks = checks, summary = s.summary, at = util.nowMs(), failed = s.fail }
    core.selftestReport = report
    for _, c in ipairs(checks) do
      util.log(string.format("wallpaper-station selftest: %s %s %s", c.ok and "ok  " or (c.warn and "warn" or "FAIL"), c.name, c.detail or ""))
    end
    if s.fail > 0 then
      noctalia.notifyError(tr("notify.selftest_title"), s.summary)
    else
      noctalia.notify(tr("notify.selftest_title"), s.summary)
    end
    core.markDirty()
    if done then
      done(report)
    end
  end

  local found = deps.detect()
  local missing = {}
  for _, tool in ipairs(deps.TOOLS) do
    if not found[tool] then
      table.insert(missing, tool)
    end
  end
  add("dependencies", #missing == 0, #missing == 0 and "all found" or ("missing: " .. table.concat(missing, ", ")), found.find == true)

  local root = core.cacheDir()
  local wrote = false
  if root ~= nil then
    local probe = util.joinPath(util.joinPath(root, "work"), ".selftest")
    noctalia.mkdirAll(util.joinPath(root, "work"))
    wrote = noctalia.writeFile(probe, "ok") == true
    if wrote then
      noctalia.removeFile(probe)
    end
  end
  add("cache writable", wrote, root or "no data folder from Noctalia")

  local issue = core.state.loadIssue
  add("state file", issue == nil or issue == "empty", issue and ("load: " .. issue) or "valid", issue == "corrupt")

  local list = core.outputsList()
  local names = {}
  for _, o in ipairs(list) do
    table.insert(names, string.format("%s %dx%d", o.name, o.width, o.height))
  end
  add("outputs", #list > 0, table.concat(names, ", "))

  add("compositor events", core.compositor.subscribed == true, tostring(noctalia.compositor.name()), not core.compositor.supported)

  local conflict = noctalia.getSetting("wallpaper.automation.enabled") == true and core.cfg("rotation_enabled") == true
  add("noctalia rotation", not conflict, conflict and tr("notify.conflict_howto") or "no conflict", true)

  if core.rendererMode() ~= "noctalia" then
    pending = pending + 1
    util.run(renderer.queryArgv(), function(res)
      pending = pending - 1
      table.insert(checks, awwwCheck(core, res))
      maybeFinish()
    end, 3000)
  else
    add("awww namespace", true, "renderer is noctalia")
  end

  if noctalia.commandExists("pgrep") then
    pending = pending + 1
    util.run({ "pgrep", "-a", "-f", "awww-daemon|swww-daemon|hyprpaper|swaybg|mpvpaper|wpaperd" }, function(res)
      pending = pending - 1
      local others = M.otherWallpaperTools(res and res.stdout or "")
      add("other wallpaper tools", #others == 0, #others == 0 and "none running" or tr("selftest.other_tools", { tools = table.concat(others, ", ") }), true)
      maybeFinish()
    end, 3000)
  end

  if core.client.blockedReason() == "offline" then
    add("wallhaven", false, "offline mode", true)
  else
    pending = pending + 1
    local hasKey = core.client.key() ~= ""
    local url = hasKey and (wallhaven.BASE .. "/collections") or (wallhaven.BASE .. "/search?purity=100&categories=111&page=1")
    core.client.get(url, function(body, err)
      pending = pending - 1
      if body ~= nil then
        add("wallhaven", true, hasKey and "reachable, key accepted" or "reachable, no key")
      else
        add("wallhaven", false, tostring(err), err ~= "auth")
      end
      maybeFinish()
    end)
  end

  maybeFinish()
end

return M
