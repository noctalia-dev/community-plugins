--!nonstrict
-- Self-test suite for OneDesk.
-- Works both inside Noctalia (via service.luau onIpc("self-test")) and offline with tests/host_mock.luau.

local usingHostMock = false
local hostMock = nil
local env = getfenv()

if env.noctalia == nil then
  usingHostMock = true
  local okMock, mock = pcall(require, "./tests/host_mock.luau")
  if not okMock then
    mock = require("./host_mock.luau")
  end
  hostMock = mock
  if type(_G) == "table" then
    _G.noctalia = mock.noctalia
    _G.ui = mock.ui
    _G.panel = mock.panel
    _G.barWidget = mock.barWidget
  end
  env.noctalia = mock.noctalia
  env.ui = mock.ui
  env.panel = mock.panel
  env.barWidget = mock.barWidget
end

local function loadModule(name)
  local okRoot, modRoot = pcall(require, "./" .. name)
  if okRoot and type(modRoot) == "table" then
    return modRoot
  end
  local okParent, modParent = pcall(require, "../" .. name)
  if okParent and type(modParent) == "table" then
    return modParent
  end
  error("Failed to load module " .. name .. ": " .. tostring(modRoot) .. " | " .. tostring(modParent))
end

local shared = loadModule("shared.luau")
local files = loadModule("files.luau")
local clock = loadModule("clock.luau")
local uiViews = loadModule("ui_views.luau")

local M = {}

local function makeRunner()
  local passed = 0
  local failed = 0
  local results = {}

  local function check(name, fn)
    local ok, err = pcall(fn)
    if ok then
      passed += 1
      table.insert(results, { name = name, passed = true })
    else
      failed += 1
      table.insert(results, { name = name, passed = false, error = tostring(err) })
    end
  end

  local function assertTrue(cond, msg)
    if not cond then
      error(msg or "assertion failed", 2)
    end
  end

  local function assertEq(actual, expected, msg)
    if actual ~= expected then
      error((msg or "mismatch") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
  end

  return check, assertTrue, assertEq, function()
    return passed, failed, results
  end
end

function M.runAll()
  if usingHostMock and hostMock ~= nil then
    hostMock.resetRuntime()
  end

  local capabilities = {
    usingHostMock = usingHostMock,
    isValidTimezoneAvailable = type(noctalia.isValidTimezone) == "function",
    uiGlobalPresent = type(env.ui) == "table",
  }

  local check, assertTrue, assertEq, finishCounts = makeRunner()

  -- 1. files.luau tests
  check("files.normalizePath", function()
    assertEq(files.normalizePath("/a/b/../c//./d/"), "/a/c/d")
    assertEq(files.normalizePath("a/b/../c"), "a/c")
    assertEq(files.normalizePath("/../../a"), "/a")
    assertEq(files.normalizePath(""), "")
    assertEq(files.normalizePath("a\0b"), "")
  end)

  check("files.isSafeBasename", function()
    assertTrue(files.isSafeBasename("notes.txt"))
    assertTrue(files.isSafeBasename(".env"))
    assertEq(files.isSafeBasename(""), false)
    assertEq(files.isSafeBasename("."), false)
    assertEq(files.isSafeBasename(".."), false)
    assertEq(files.isSafeBasename("a/b"), false)
    assertEq(files.isSafeBasename("a\0b"), false)
    assertEq(files.isSafeBasename("bad\nname"), false)
    assertEq(files.isSafeBasename(string.rep("a", 256)), false)
  end)

  check("files.nextCollisionName", function()
    local existing = {
      ["report.txt"] = true,
      ["report (1).txt"] = true,
    }
    local cand, err = files.nextCollisionName("report.txt", existing)
    assertEq(err, nil)
    assertEq(cand, "report (2).txt")

    local fresh, err2 = files.nextCollisionName("new.txt", existing)
    assertEq(err2, nil)
    assertEq(fresh, "new.txt")

    local bad, err3 = files.nextCollisionName("../evil", existing)
    assertEq(bad, nil)
    assertTrue(err3 ~= nil)

    local long255 = string.rep("a", 251) .. ".txt"
    assertEq(#long255, 255)
    local candLong, errLong = files.nextCollisionName(long255, { [long255] = true })
    assertEq(errLong, nil)
    assertTrue(candLong ~= nil and #candLong <= 255 and files.isSafeBasename(candLong), "long collision must stay <=255 bytes")

    local utfLong = string.rep("é", 127)
    assertEq(#utfLong, 254)
    local candUtf, errUtf = files.nextCollisionName(utfLong, { [utfLong] = true })
    assertEq(errUtf, nil)
    assertTrue(candUtf ~= nil and #candUtf <= 255 and files.isSafeBasename(candUtf), "utf8 collision must stay <=255 bytes")
  end)

  check("files.isContainedInRoot", function()
    assertTrue(files.isContainedInRoot("/desk/file.txt", "/desk"))
    assertTrue(files.isContainedInRoot("/desk/sub/file.txt", "/desk"))
    assertEq(files.isContainedInRoot("/desk2/file.txt", "/desk"), false, "must block prefix trap")
    assertEq(files.isContainedInRoot("/desk", "/desk"), false, "must reject root itself")
    assertEq(files.isContainedInRoot("/etc/passwd", "/desk"), false)
    assertEq(files.isContainedInRoot("/desk/../desk2/file.txt", "/desk"), false)
  end)

  if usingHostMock and hostMock ~= nil then
    check("files.containment_open_vs_trash_mock", function()
      hostMock.setDir("/desk", 100)
      hostMock.setFile("/desk/ok.txt", "hello", 100)
      hostMock.setAvailableCommands({ realpath = true, gio = true })

      local calls = {}
      hostMock.setAsyncHandler(function(cmd)
        table.insert(calls, cmd)
        if cmd[1] == "realpath" then
          local target = cmd[4]
          if target == "/desk" then
            return { exitCode = 0, timedOut = false, stdout = "/desk\n", stderr = "" }
          elseif target == "/desk/escape_link" then
            return { exitCode = 0, timedOut = false, stdout = "/etc/passwd\n", stderr = "" }
          elseif target == "/desk/ok.txt" then
            return { exitCode = 0, timedOut = false, stdout = "/desk/ok.txt\n", stderr = "" }
          end
          return { exitCode = 1, timedOut = false, stdout = "", stderr = "missing" }
        elseif cmd[1] == "gio" then
          return { exitCode = 0, timedOut = false, stdout = "", stderr = "" }
        end
        return { exitCode = 1, timedOut = false, stdout = "", stderr = "unexpected" }
      end)

      -- openFile uses resolveContainedTarget -> follows symlink and rejects escape
      local openEscOk, openEscErr = true, nil
      files.openFile("/desk", "escape_link", function(ok, err)
        openEscOk = ok
        openEscErr = err
      end)
      assertEq(openEscOk, false, "openFile must block escaping symlink")
      assertTrue(tostring(openEscErr):find("escapes", 1, true) ~= nil)

      -- openFile rejects .. traversal immediately
      local openTravOk = true
      files.openFile("/desk", "../secret", function(ok)
        openTravOk = ok
      end)
      assertEq(openTravOk, false, "openFile must reject .. traversal")

      -- trashFile uses resolveContainedEntry -> trashes symlink itself, NOT /etc/passwd
      calls = {}
      local trashLinkOk, trashLinkErr = false, nil
      files.trashFile("/desk", "escape_link", true, function(ok, err)
        trashLinkOk = ok
        trashLinkErr = err
      end)
      assertTrue(trashLinkOk, "trashFile must succeed on in-root symlink: " .. tostring(trashLinkErr))
      local lastCall = calls[#calls]
      assertTrue(lastCall ~= nil and lastCall[1] == "gio" and lastCall[2] == "trash" and lastCall[3] == "--" and lastCall[4] == "/desk/escape_link")

      -- trashFile refuses silent permanent delete when gio is unavailable
      hostMock.setAvailableCommands({ realpath = true })
      local noGioOk = true
      files.trashFile("/desk", "ok.txt", true, function(ok)
        noGioOk = ok
      end)
      assertEq(noGioOk, false, "trashFile must fail when gio is missing and useTrash=true")

      -- copyFileToClipboard validates traversal, escaping symlinks, helper argv, and errors
      hostMock.setAvailableCommands({ realpath = true, python3 = true })
      calls = {}
      hostMock.setAsyncHandler(function(cmd)
        table.insert(calls, cmd)
        if cmd[1] == "realpath" then
          local target = cmd[4]
          if target == "/desk" then
            return { exitCode = 0, timedOut = false, stdout = "/desk\n", stderr = "" }
          elseif target == "/desk/escape_link" then
            return { exitCode = 0, timedOut = false, stdout = "/etc/passwd\n", stderr = "" }
          elseif target == "/desk/my file (1).txt" then
            return { exitCode = 0, timedOut = false, stdout = "/desk/my file (1).txt\n", stderr = "" }
          end
          return { exitCode = 1, timedOut = false, stdout = "", stderr = "missing" }
        elseif cmd[1] == "python3" then
          return { exitCode = 0, timedOut = false, stdout = '{"ok":true,"uri":"file:///desk/my%20file%20%281%29.txt"}', stderr = "" }
        end
        return { exitCode = 1, timedOut = false, stdout = "", stderr = "unexpected" }
      end)

      local copyOk, copyErr = false, nil
      files.copyFileToClipboard("/desk", "my file (1).txt", "/plugin/helpers/fs_ops.py", "/data/file-clipboard.pid", function(ok, err)
        copyOk = ok
        copyErr = err
      end)
      assertTrue(copyOk, "copyFileToClipboard must succeed for contained file: " .. tostring(copyErr))
      local pyCall = calls[#calls]
      assertTrue(
        pyCall ~= nil
          and pyCall[1] == "python3"
          and pyCall[2] == "/plugin/helpers/fs_ops.py"
          and pyCall[3] == "copy-file"
          and pyCall[4] == "--pid-file"
          and pyCall[5] == "/data/file-clipboard.pid"
          and pyCall[6] == "--"
          and pyCall[7] == "/desk/my file (1).txt"
      )

      local copyEscOk = true
      files.copyFileToClipboard("/desk", "escape_link", "/plugin/helpers/fs_ops.py", nil, function(ok)
        copyEscOk = ok
      end)
      assertEq(copyEscOk, false, "copyFileToClipboard must block escaping symlink")

      local copyTravOk = true
      files.copyFileToClipboard("/desk", "../secret", "/plugin/helpers/fs_ops.py", nil, function(ok)
        copyTravOk = ok
      end)
      assertEq(copyTravOk, false, "copyFileToClipboard must reject .. traversal")

      hostMock.setAsyncHandler(function(cmd)
        if cmd[1] == "realpath" then
          return { exitCode = 0, timedOut = false, stdout = cmd[4] .. "\n", stderr = "" }
        elseif cmd[1] == "python3" then
          return { exitCode = 1, timedOut = false, stdout = '{"ok":false,"error":"clipboard unavailable"}', stderr = "" }
        end
        return { exitCode = 1, timedOut = false, stdout = "", stderr = "" }
      end)
      local copyFailOk, copyFailErr = true, nil
      files.copyFileToClipboard("/desk", "my file (1).txt", "/plugin/helpers/fs_ops.py", nil, function(ok, err)
        copyFailOk = ok
        copyFailErr = err
      end)
      assertEq(copyFailOk, false, "copyFileToClipboard must propagate helper failure")
      assertEq(copyFailErr, "clipboard unavailable")

      hostMock.setAsyncHandler(nil)
      hostMock.setAvailableCommands({})
    end)

    check("files.scanDirectory_max_entries_cap_mock", function()
      assertEq(files.MAX_SCAN_ENTRIES, 2000)
      hostMock.setDir("/bigdesk", 123)
      for idx = 1, files.MAX_SCAN_ENTRIES + 5 do
        hostMock.setFile("/bigdesk/f_" .. string.format("%04d", idx) .. ".txt", "x", 123)
      end

      local scanOk, scanEntries, scanErr, scanMtime, scanTruncated = false, nil, nil, nil, false
      files.scanDirectory("/bigdesk", false, {}, "name", 250, nil, nil, function(ok, entries, err, dirMtime, truncated)
        scanOk = ok
        scanEntries = entries
        scanErr = err
        scanMtime = dirMtime
        scanTruncated = truncated
      end)

      assertTrue(scanOk, "scanDirectory must succeed: " .. tostring(scanErr))
      assertEq(type(scanEntries), "table")
      assertEq(#scanEntries, files.MAX_SCAN_ENTRIES, "must cap entries at MAX_SCAN_ENTRIES")
      assertEq(scanMtime, 123)
      assertEq(scanTruncated, true, "must report truncated=true when exceeding MAX_SCAN_ENTRIES")
    end)
  else
    check("files.max_scan_entries_constant", function()
      assertEq(files.MAX_SCAN_ENTRIES, 2000)
    end)
  end

  -- 2. clock.luau tests
  check("clock.formatting_and_interval", function()
    local ts = 1700000000
    local c24 = clock.formatClock(ts, true, false, "UTC")
    assertTrue(c24.timeText:match("^%d%d:%d%d$") ~= nil, "24h format: " .. tostring(c24.timeText))
    assertTrue(c24.dateText ~= "", "dateText non-empty")

    local c24s = clock.formatClock(ts, true, true, "UTC")
    assertTrue(c24s.timeText:match("^%d%d:%d%d:%d%d$") ~= nil, "24h+sec format: " .. tostring(c24s.timeText))

    local c12 = clock.formatClock(ts, false, false, "UTC")
    assertTrue(c12.timeText:match("^%d%d:%d%d [AaPp][Mm]$") ~= nil, "12h format: " .. tostring(c12.timeText))

    local c12s = clock.formatClock(ts, false, true, "UTC")
    assertTrue(c12s.timeText:match("^%d%d:%d%d:%d%d [AaPp][Mm]$") ~= nil, "12h+sec format: " .. tostring(c12s.timeText))

    assertEq(clock.tickIntervalMs(true), 1000)
    assertEq(clock.tickIntervalMs(false), 15000)

    local cBadTz = clock.formatClock(ts, true, false, "Invalid/Zone")
    assertTrue(cBadTz.timeText:match("^%d%d:%d%d$") ~= nil, "invalid tz falls back safely")

    local cNan = clock.formatClock(0 / 0, true, false, "UTC")
    assertTrue(cNan.timeText:match("^%d%d:%d%d$") ~= nil, "NaN timestamp falls back safely")
    local cInf = clock.formatClock(math.huge, true, false, "UTC")
    assertTrue(cInf.timeText:match("^%d%d:%d%d$") ~= nil, "Inf timestamp falls back safely")

    local cHuge = clock.formatClock(1e20, true, false, "UTC")
    assertTrue(cHuge.timeText:match("^%d%d:%d%d$") ~= nil, "1e20 timestamp falls back safely")
    local cNegHuge = clock.formatClock(-1e20, true, false, "UTC")
    assertTrue(cNegHuge.timeText:match("^%d%d:%d%d$") ~= nil, "-1e20 timestamp falls back safely")
  end)

  -- 3. shared.luau tests
  check("shared.utf8_safeNonNegInt_and_calcRemoved", function()
    local emoji = "a🚀b"
    assertEq(shared.utf8TruncateBytes(emoji, 1), "a")
    assertEq(shared.utf8TruncateBytes(emoji, 2), "a")
    assertEq(shared.utf8TruncateBytes(emoji, 4), "a")
    assertEq(shared.utf8TruncateBytes(emoji, 5), "a🚀")

    assertEq(shared.STATE_CALC, nil, "STATE_CALC must be removed")
    assertEq(shared.MAX_CALC_INPUT, nil, "MAX_CALC_INPUT must be removed")
    assertEq(shared.MAX_CALC_HISTORY, nil, "MAX_CALC_HISTORY must be removed")
    assertEq(shared.utf8PopLast, nil, "utf8PopLast must be removed")

    local nan = 0 / 0
    assertEq(shared.safeNonNegInt(nan, 7), 7)
    assertEq(shared.safeNonNegInt(math.huge, 7), 7)
    assertEq(shared.safeNonNegInt(-math.huge, 7), 7)
    assertEq(shared.safeNonNegInt(-5, 7), 0)
    assertEq(shared.safeNonNegInt(12.9, 7), 12)
    assertEq(shared.formatBytes(nan), "0 B")
  end)

  -- 4. ui_views.luau regression checks (only when ui global exists; [[service]] has no ui global)
  if type(env.ui) == "table" and type(env.ui.column) == "function" then
    check("ui_views.files_only_header_and_deleteLabel", function()
      local function findNode(node, pred)
        if type(node) ~= "table" then return nil end
        if pred(node) then return node end
        for _, child in ipairs(node.children or {}) do
          local hit = findNode(child, pred)
          if hit then return hit end
        end
        return nil
      end

      uiViews.clearRowCache()
      local baseCtx = {
        activeTab = "calculator",
        clock = { timeText = "12:34", dateText = "Mon, Dec 14, 2026" },
        useTrash = false,
        confirmTrashPath = "/desk/a.txt",
        files = {
          rootDir = "/desk",
          items = {
            { name = "a.txt", path = "/desk/a.txt", isDir = false, size = 10, mtime = 10, pinned = false },
          },
        },
      }
      local builtFiles = uiViews.buildPanel(baseCtx)
      assertEq(builtFiles.tree.props.key, "onedesk-panel-single")

      local filesSection = findNode(builtFiles.tree, function(n)
        return type(n.props) == "table" and n.props.key == "section-files"
      end)
      assertTrue(filesSection ~= nil, "Files section must render")

      local headerClock = findNode(builtFiles.tree, function(n)
        return type(n.props) == "table" and n.props.key == "header-clock"
      end)
      assertTrue(headerClock ~= nil, "Header clock must render")

      local confirmBtn = findNode(builtFiles.tree, function(n)
        return n.type == "button" and n.props.text == noctalia.tr("panel.confirm_delete")
      end)
      assertTrue(confirmBtn ~= nil, "useTrash=false must show confirm_delete label")

      local copyFileBtn = findNode(builtFiles.tree, function(n)
        return n.type == "button" and n.props.tooltip == noctalia.tr("panel.copy_file")
      end)
      assertTrue(copyFileBtn ~= nil, "Copy File button must remain present")

      for _, forbiddenKey in ipairs({ "section-calculator", "calc-keypad", "calc-input-row", "header-nav-sep" }) do
        local hit = findNode(builtFiles.tree, function(n)
          return type(n.props) == "table" and n.props.key == forbiddenKey
        end)
        assertEq(hit, nil, "Forbidden Calculator/tab node present: " .. forbiddenKey)
      end

      for _, forbiddenTab in ipairs({
        "Files",
        "Calculator",
        "Clipboard",
        noctalia.tr("panel.tab_files"),
        noctalia.tr("panel.tab_calculator"),
      }) do
        local tabBtn = findNode(builtFiles.tree, function(n)
          return n.type == "button" and (n.props.text == forbiddenTab or (type(n.props.onClick) == "string" and n.props.onClick:find("tab_", 1, true) ~= nil))
        end)
        assertEq(tabBtn, nil, "Tab button must not exist: " .. tostring(forbiddenTab))
      end

      -- Filtered empty state when items exist but search query matches nothing
      baseCtx.fileSearch = "no-such-file-match"
      baseCtx.onClearFileSearch = function() end
      local builtNoMatches = uiViews.buildPanel(baseCtx)
      local noMatchNode = findNode(builtNoMatches.tree, function(n)
        return type(n.props) == "table" and n.props.key == "files-no-matches"
      end)
      assertTrue(noMatchNode ~= nil, "files-no-matches container must render when filter yields 0 hits")
      local noMatchLabel = findNode(noMatchNode, function(n)
        return n.type == "label" and n.props.text == noctalia.tr("panel.files_no_matches")
      end)
      assertTrue(noMatchLabel ~= nil, "panel.files_no_matches label must render")
      local noMatchClearBtn = findNode(noMatchNode, function(n)
        return n.type == "button" and n.props.text == noctalia.tr("panel.clear")
      end)
      assertTrue(noMatchClearBtn ~= nil, "Clear button must render in files-no-matches")
    end)
  end
  check("shared.normalizePreferences_and_atomicJson", function()
    local legacyCalcTab = shared.normalizePreferences({ activeTab = "calculator" })
    assertEq(legacyCalcTab.activeTab, "files", "Legacy calculator activeTab falls back to files")
    local legacyClipTab = shared.normalizePreferences({ activeTab = "clipboard" })
    assertEq(legacyClipTab.activeTab, "files", "Legacy clipboard activeTab falls back to files")

    local prefs = shared.normalizePreferences({
      deskFolder = "  ~/Desktop  ",
      sortBy = "mtime",
      pinnedFiles = {
        ["ok.txt"] = true,
        [".env"] = true,
        ["."] = true,
        [".."] = true,
        ["bad/path"] = true,
        ["bad\0null"] = true,
        ["bad\nctrl"] = true,
        ["bad" .. string.char(1) .. "soh"] = true,
        ["bad" .. string.char(127) .. "del"] = true,
        [string.rep("p", 256)] = true,
        ["notbool"] = "yes",
      },
    })
    assertEq(prefs.deskFolder, "~/Desktop")
    assertEq(prefs.activeTab, "files")
    assertEq(prefs.sortBy, "mtime")
    assertEq(prefs.pinnedFiles["ok.txt"], true)
    assertEq(prefs.pinnedFiles[".env"], true)
    assertEq(prefs.pinnedFiles["."], nil)
    assertEq(prefs.pinnedFiles[".."], nil)
    assertEq(prefs.pinnedFiles["bad/path"], nil)
    assertEq(prefs.pinnedFiles["bad\0null"], nil)
    assertEq(prefs.pinnedFiles["bad\nctrl"], nil)
    assertEq(prefs.pinnedFiles["bad" .. string.char(1) .. "soh"], nil)
    assertEq(prefs.pinnedFiles["bad" .. string.char(127) .. "del"], nil)
    assertEq(prefs.pinnedFiles[string.rep("p", 256)], nil)
    assertEq(prefs.pinnedFiles["notbool"], nil)

    local tmpPath, pathErr = shared.dataFilePath("selftest_tmp_prefs.json")
    assertTrue(tmpPath ~= nil, pathErr)
    local wrote, writeErr = shared.atomicWriteJson(tmpPath, prefs)
    assertTrue(wrote, writeErr)
    local readBack, readErr = shared.readJsonFile(tmpPath)
    assertTrue(type(readBack) == "table", readErr)
    assertEq(readBack.deskFolder, "~/Desktop")
    assertEq(readBack.activeTab, "files")
    assertEq(readBack.pinnedFiles["ok.txt"], true)
    noctalia.removeFile(tmpPath)
  end)

  local passed, failed, results = finishCounts()
  local report = {
    pluginId = shared.PLUGIN_ID,
    ok = failed == 0,
    passed = passed,
    failed = failed,
    capabilities = capabilities,
    results = results,
  }

  local reportPath = shared.dataFilePath("selftest.json")
  if reportPath ~= nil then
    shared.atomicWriteJson(reportPath, report)
  end

  return report
end

return M
