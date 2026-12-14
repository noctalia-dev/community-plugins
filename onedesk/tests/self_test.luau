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
    assertTrue(files.isSafeBasename("  leading and trailing  "))
    assertTrue(files.isSafeBasename("line1\nline2.txt"), "valid Linux newline filename allowed")
    assertTrue(files.isSafeBasename("$HOME_quote (1).txt"))
    assertEq(files.isSafeBasename(""), false)
    assertEq(files.isSafeBasename("."), false)
    assertEq(files.isSafeBasename(".."), false)
    assertEq(files.isSafeBasename("a/b"), false)
    assertEq(files.isSafeBasename("a\0b"), false)
    assertEq(files.isSafeBasename("bad\rname"), false)
    assertEq(files.isSafeBasename("bad" .. string.char(27) .. "esc"), false)
    assertEq(files.isSafeBasename(string.rep("a", 256)), false)
  end)

  check("files.literalPaths_and_noZenityPickers", function()
    assertEq(files.pickFolder, nil, "Zenity folder picker must be removed")
    assertEq(files.pickImportFiles, nil, "Zenity file picker must be removed")
    assertTrue(files.isValidLiteralPath("/tmp/  leading/file "))
    assertTrue(files.isValidLiteralPath("/tmp/$HOME/line1\nline2 (1).txt"))
    assertTrue(files.isValidLiteralPath("/tmp/~backup.md"))
    assertEq(files.isValidLiteralPath("/tmp/../evil"), false)
    assertEq(files.isValidLiteralPath("/tmp/a\0b"), false)
    assertEq(files.isValidLiteralPath("relative/path"), false)

    local child = files.joinChildPath("/tmp/$HOME", "  file  ")
    assertEq(child, "/tmp/$HOME/  file  ", "joinChildPath must not trim or expand env vars")
    local nlChild = files.joinChildPath("/tmp/dir ", "a\nb.txt")
    assertEq(nlChild, "/tmp/dir /a\nb.txt", "joinChildPath must preserve spaces and newlines")
    assertEq(files.parentLiteralPath("/tmp/$HOME/  sub "), "/tmp/$HOME")
    assertEq(files.parentLiteralPath("/tmp"), "/")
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
    check("files.resolveStorageDir_and_initStorageDir_mock", function()
      -- Priority 1: Explicit storageDir config overrides XDG_DATA_HOME and HOME
      hostMock.setEnv({ HOME = "/home/test", XDG_DATA_HOME = "/xdg/data" })
      hostMock.setConfig({ storageDir = "/custom/vault" })
      local pCfg, eCfg = files.resolveStorageDir()
      assertEq(eCfg, nil)
      assertEq(pCfg, "/custom/vault")

      hostMock.setConfig({ storageDir = "/custom/vault/" })
      local pCfgSlash = files.resolveStorageDir()
      assertEq(pCfgSlash, "/custom/vault", "trailing slash stripped cleanly")

      hostMock.setConfig({ storageDir = "/custom/space_dir " })
      local pCfgTrail = files.resolveStorageDir()
      assertEq(pCfgTrail, "/custom/space_dir ", "must not trim trailing spaces on valid literal path")

      -- Invalid explicit storageDir values must fail safely without falling back to XDG or HOME
      for _, badStorage in ipairs({
        "relative/dir",
        "   ",
        "  /tmp/leading_space",
        "~/mydesk",
        "$HOME/mydesk",
        "/tmp/../evil",
        "/tmp/./sub",
        "/tmp/.",
        "/tmp/..",
        "/tmp/bad\0null",
      }) do
        hostMock.setConfig({ storageDir = badStorage })
        local pBad, eBad = files.resolveStorageDir()
        assertEq(pBad, nil, "invalid storageDir must fail closed without fallback: " .. tostring(badStorage))
        assertTrue(type(eBad) == "string" and eBad ~= "")
      end

      -- Priority 2 & 3: Empty/unset storageDir falls back to XDG_DATA_HOME/onedesk then HOME/.local/share/onedesk
      hostMock.setConfig({ storageDir = "" })
      local p1, e1 = files.resolveStorageDir()
      assertEq(e1, nil)
      assertEq(p1, "/xdg/data/onedesk")

      hostMock.setConfig({})
      hostMock.setEnv({ HOME = "/home/test/", XDG_DATA_HOME = "/xdg/data/" })
      local p2 = files.resolveStorageDir()
      assertEq(p2, "/xdg/data/onedesk", "trailing slashes trimmed cleanly")

      hostMock.setEnv({ HOME = "/home/test" })
      local pUnset, eUnset = files.resolveStorageDir()
      assertEq(eUnset, nil)
      assertEq(pUnset, "/home/test/.local/share/onedesk")

      hostMock.setEnv({ HOME = "/home/test/", XDG_DATA_HOME = "" })
      local pEmpty, eEmpty = files.resolveStorageDir()
      assertEq(eEmpty, nil)
      assertEq(pEmpty, "/home/test/.local/share/onedesk")

      hostMock.setEnv({ HOME = "/home/test", XDG_DATA_HOME = "relative/xdg" })
      local pRel, eRel = files.resolveStorageDir()
      assertEq(pRel, nil, "relative XDG_DATA_HOME must fail closed")
      assertTrue(type(eRel) == "string" and eRel ~= "")

      hostMock.setEnv({ HOME = "/home/test", XDG_DATA_HOME = "/tmp/../escape" })
      local pTrav = files.resolveStorageDir()
      assertEq(pTrav, nil, "traversal in XDG_DATA_HOME must fail closed")

      hostMock.setEnv({ HOME = "" })
      local pNoHome, eNoHome = files.resolveStorageDir()
      assertEq(pNoHome, nil, "missing HOME must fail closed")
      assertTrue(type(eNoHome) == "string" and eNoHome ~= "")

      -- initStorageDir creates missing directory with mode 0700 and never leaks path in error strings
      hostMock.setConfig({})
      hostMock.setEnv({ HOME = "/home/test", XDG_DATA_HOME = "/auto_xdg" })
      hostMock.setAvailableCommands({ mkdir = true })
      local mkdirCalls = {}
      hostMock.setAsyncHandler(function(cmd)
        table.insert(mkdirCalls, cmd)
        local target = cmd[#cmd]
        hostMock.setDir(target, 200)
        return { exitCode = 0, timedOut = false, stdout = "", stderr = "" }
      end)
      local initOk, initDir, initErr = false, nil, nil
      files.initStorageDir(function(ok, dir, err)
        initOk = ok
        initDir = dir
        initErr = err
      end)
      assertTrue(initOk, "initStorageDir must auto-create storage dir: " .. tostring(initErr))
      assertEq(initDir, "/auto_xdg/onedesk")
      assertTrue(mkdirCalls[1] ~= nil and mkdirCalls[1][1] == "mkdir" and mkdirCalls[1][2] == "-p" and mkdirCalls[1][3] == "-m" and mkdirCalls[1][4] == "0700" and mkdirCalls[1][5] == "--" and mkdirCalls[1][6] == "/auto_xdg/onedesk")

      -- Permission error in mkdir fails closed and strips raw storage path from UI error
      hostMock.setEnv({ HOME = "/home/test", XDG_DATA_HOME = "/locked_xdg" })
      hostMock.setAsyncHandler(function(cmd)
        return { exitCode = 1, timedOut = false, stdout = "", stderr = "mkdir: cannot create directory '" .. cmd[#cmd] .. "': Permission denied" }
      end)
      local permOk, permDir, permErr = true, nil, nil
      files.initStorageDir(function(ok, dir, err)
        permOk = ok
        permDir = dir
        permErr = err
      end)
      assertEq(permOk, false, "initStorageDir must fail closed on permission error")
      assertEq(permDir, nil)
      assertTrue(type(permErr) == "string" and permErr:find("Permission denied", 1, true) ~= nil)
      assertEq(permErr:find("/locked_xdg/onedesk", 1, true), nil, "UI-facing error must not expose storage path")

      -- Regular file blocking storage directory fails closed
      hostMock.setEnv({ HOME = "/home/test", XDG_DATA_HOME = "/blocked_xdg" })
      hostMock.setFile("/blocked_xdg/onedesk", "not-a-dir", 10)
      local fileBlockOk = true
      files.initStorageDir(function(ok)
        fileBlockOk = ok
      end)
      assertEq(fileBlockOk, false, "existing regular file at storage root must fail closed")

      hostMock.setAsyncHandler(nil)
      hostMock.setAvailableCommands({})
      hostMock.setConfig({})
      hostMock.setEnv({ HOME = "/home/test" })
    end)

    check("files.containment_open_vs_trash_mock", function()
      hostMock.setDir("/desk", 100)
      hostMock.setFile("/desk/ok.txt", "hello", 100)
      hostMock.setAvailableCommands({ realpath = true, gio = true })

      local calls = {}
      hostMock.setAsyncHandler(function(cmd)
        table.insert(calls, cmd)
        if cmd[1] == "realpath" then
          assertTrue(cmd[2] == "-z" and cmd[3] == "-e" and cmd[4] == "--", "realpath must invoke -z -e --")
          local target = cmd[5]
          if target == "/desk" then
            return { exitCode = 0, timedOut = false, stdout = "/desk\0", stderr = "" }
          elseif target == "/desk/escape_link" then
            return { exitCode = 0, timedOut = false, stdout = "/etc/passwd\0", stderr = "" }
          elseif target == "/desk/ok.txt" then
            return { exitCode = 0, timedOut = false, stdout = "/desk/ok.txt\0", stderr = "" }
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
          local target = cmd[5]
          if target == "/desk" then
            return { exitCode = 0, timedOut = false, stdout = "/desk\0", stderr = "" }
          elseif target == "/desk/escape_link" then
            return { exitCode = 0, timedOut = false, stdout = "/etc/passwd\0", stderr = "" }
          elseif target == "/desk/my file (1).txt" then
            return { exitCode = 0, timedOut = false, stdout = "/desk/my file (1).txt\0", stderr = "" }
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
          return { exitCode = 0, timedOut = false, stdout = cmd[5] .. "\0", stderr = "" }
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

    check("files.canonicalizeExisting_cr_and_malformed_mock", function()
      hostMock.setAvailableCommands({ realpath = true, gio = true })
      local decoy = "/vault"
      local crDir = "/vault\r"
      hostMock.setDir(decoy, 10)
      hostMock.setDir(crDir, 10)
      hostMock.setFile(decoy .. "/note.txt", "DECOY", 10)
      hostMock.setFile(crDir .. "/note.txt", "REAL_CR", 10)

      local trashedPaths = {}
      hostMock.setAsyncHandler(function(cmd)
        if cmd[1] == "realpath" then
          local t = cmd[5]
          if t == decoy or t == crDir or t == crDir .. "/note.txt" or t == decoy .. "/note.txt" then
            return { exitCode = 0, timedOut = false, stdout = t .. "\0", stderr = "" }
          end
          return { exitCode = 1, timedOut = false, stdout = "", stderr = "missing" }
        elseif cmd[1] == "gio" then
          table.insert(trashedPaths, cmd[4])
          hostMock.noctalia.removeFile(cmd[4])
          return { exitCode = 0, timedOut = false, stdout = "", stderr = "" }
        end
        return { exitCode = 1, timedOut = false, stdout = "", stderr = "" }
      end)

      local okCr, canCr = false, nil
      files.canonicalizeExisting(crDir, function(ok, c) okCr = ok; canCr = c end)
      assertTrue(okCr and canCr == crDir, "must preserve trailing \\r")
      local okDec, canDec = false, nil
      files.canonicalizeExisting(decoy, function(ok, c) okDec = ok; canDec = c end)
      assertTrue(okDec and canDec == decoy)
      assertTrue(canCr ~= canDec, "sibling CR and non-CR directories must stay distinct")

      local okTrash = false
      files.trashFile(crDir, "note.txt", true, function(ok) okTrash = ok end)
      assertTrue(okTrash, "trashFile against CR-ending root must succeed")
      assertEq(trashedPaths[1], crDir .. "/note.txt", "trash must target CR directory, not sibling")
      assertEq(hostMock.noctalia.fileExists(crDir .. "/note.txt"), false)
      assertEq(hostMock.noctalia.fileExists(decoy .. "/note.txt"), true, "sibling non-CR file must remain untouched")

      -- Malformed / truncated realpath stdout must fail closed
      for _, badRes in ipairs({
        { exitCode = 0, timedOut = false, stdout = "/vault\n", stderr = "" },
        { exitCode = 0, timedOut = false, stdout = "\0", stderr = "" },
        { exitCode = 0, timedOut = false, stdout = "/a\0/b\0", stderr = "" },
        { exitCode = 0, timedOut = false, stdout = "/vault\0", stdoutTruncated = true, stderr = "" },
      }) do
        hostMock.setAsyncHandler(function() return badRes end)
        local okBad, canBad = true, nil
        files.canonicalizeExisting("/vault", function(ok, c) okBad = ok; canBad = c end)
        assertEq(okBad, false, "malformed/truncated realpath output must fail closed")
        assertEq(canBad, nil)
      end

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
      assertEq(scanEntries[1].rootDir, "/bigdesk", "each entry must record exact rootDir")
    end)

    check("files.literal_import_and_native_picker_mock", function()
      local pickerRoot = "/picker_src"
      hostMock.setDir(pickerRoot, 55)
      hostMock.setDir(pickerRoot .. "/sub dir", 55)
      local trickyNames = {
        "  lead and trail  ",
        "$HOME_cost.txt",
        "~tilde.md",
        "multi\nline.txt",
        "unicodé (1).bin",
      }
      for _, name in ipairs(trickyNames) do
        hostMock.setFile(pickerRoot .. "/" .. name, "payload", 55)
      end

      local pickOk, pickEntries, pickErr = false, nil, nil
      files.scanPickerDirectory(pickerRoot, true, 10, nil, nil, function(ok, entries, err)
        pickOk = ok
        pickEntries = entries
        pickErr = err
      end)
      assertTrue(pickOk, "scanPickerDirectory must succeed: " .. tostring(pickErr))
      assertEq(#pickEntries, 6)
      assertTrue(pickEntries[1].isDir == true and pickEntries[1].name == "sub dir", "directories must sort first")

      local exactPaths = {}
      for _, e in ipairs(pickEntries) do
        if not e.isDir then
          table.insert(exactPaths, e.fullPath)
        end
      end
      assertEq(#exactPaths, 5)

      hostMock.setDir("/desk_dest", 55)
      hostMock.setAvailableCommands({ python3 = true })
      local capturedArgv = nil
      hostMock.setAsyncHandler(function(cmd)
        capturedArgv = cmd
        return { exitCode = 0, timedOut = false, stdout = '{"imported":[],"errors":[]}', stderr = "" }
      end)

      local impOk = false
      files.importFiles(exactPaths, "/desk_dest", "/plugin/helpers/fs_ops.py", function(ok)
        impOk = ok
      end)
      assertTrue(impOk, "importFiles must pass literal paths without error")
      assertTrue(capturedArgv ~= nil and capturedArgv[4] == "--" and capturedArgv[5] == "/desk_dest")

      local passedSet = {}
      for idx = 6, #capturedArgv do
        passedSet[capturedArgv[idx]] = true
      end
      for _, expectedPath in ipairs(exactPaths) do
        assertTrue(passedSet[expectedPath] == true, "Literal path altered before python3 helper: " .. expectedPath)
      end

      local missingOk = true
      files.scanPickerDirectory("/nonexistent_picker_dir", false, 10, nil, nil, function(ok)
        missingOk = ok
      end)
      assertEq(missingOk, false, "scanPickerDirectory must fail gracefully on missing dir")

      hostMock.setAsyncHandler(nil)
      hostMock.setAvailableCommands({})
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

    -- Unambiguous injective display formatting checks
    assertEq(shared.formatFilename("my report.txt"), "my report.txt")
    assertEq(shared.formatFilename("report\nfinal.txt"), "report\\nfinal.txt")
    assertEq(shared.formatFilename("report final.txt"), "report final.txt")
    assertEq(shared.formatFilename("report\\nfinal.txt"), "report\\\\nfinal.txt")
    assertEq(shared.formatFilename("cr\rname"), "cr\\rname")
    assertEq(shared.formatFilename("tab\tname"), "tab\\tname")
    assertEq(shared.formatFilename(" lead "), "\\x20lead\\x20")
    assertEq(shared.formatFilename("   "), "\\x20\\x20\\x20")
    assertEq(shared.formatFilename("café 日本語 🚀.txt"), "café 日本語 🚀.txt")
    assertTrue(shared.formatFilename("a\226\128\139b") ~= shared.formatFilename("ab"), "zero-width chars must be escaped")
    assertTrue(shared.formatFilename("a\226\128\174txt.exe") ~= shared.formatFilename("atxt.exe"), "bidi controls must be escaped")
    assertTrue(shared.formatFilename("a\n\t\r b") ~= shared.formatFilename("a   b"), "consecutive control chars must stay distinct")
    local longA = string.rep("x", 70) .. "_1\n.txt"
    local longB = string.rep("x", 70) .. "_2\n.txt"
    assertTrue(shared.formatFilenameShort(longA, 48) ~= shared.formatFilenameShort(longB, 48), "middle truncation must preserve distinguishing suffix")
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

      local function findStringMatch(node, pattern)
        if type(node) ~= "table" then return nil end
        local props = node.props or {}
        for _, field in ipairs({ "text", "value", "placeholder", "tooltip" }) do
          local v = props[field]
          if type(v) == "string" and v:find(pattern, 1, true) ~= nil then
            return field .. ":" .. v
          end
        end
        for _, child in ipairs(node.children or {}) do
          local hit = findStringMatch(child, pattern)
          if hit then return hit end
        end
        return nil
      end

      uiViews.clearRowCache()
      local storageSecretRoot = "/home/test/.local/share/onedesk"
      local baseCtx = {
        activeTab = "calculator",
        clock = { timeText = "12:34", dateText = "Mon, Dec 14, 2026" },
        useTrash = false,
        confirmTrashPath = storageSecretRoot .. "/a.txt",
        confirmTrashRoot = storageSecretRoot,
        files = {
          rootDir = storageSecretRoot,
          items = {
            { name = "a.txt", path = storageSecretRoot .. "/a.txt", rootDir = storageSecretRoot, isDir = false, size = 10, mtime = 10, pinned = false },
          },
        },
      }
      local builtFiles = uiViews.buildPanel(baseCtx)
      assertEq(builtFiles.tree.props.key, "onedesk-panel-single")

      -- Ensure storage path and all folder-configuration controls are completely absent from rendered UI
      assertEq(findStringMatch(builtFiles.tree, storageSecretRoot), nil, "UI must never display permanent storage path")
      assertEq(findStringMatch(builtFiles.tree, ".local/share"), nil, "UI must never display XDG share path")
      for _, forbiddenKey in ipairs({ "files-path-bar", "status-folder", "desk-path-0", "section-calculator", "calc-keypad", "calc-input-row", "header-nav-sep" }) do
        local hit = findNode(builtFiles.tree, function(n)
          return type(n.props) == "table" and n.props.key == forbiddenKey
        end)
        assertEq(hit, nil, "Forbidden node present: " .. forbiddenKey)
      end
      for _, forbiddenText in ipairs({ "Apply", "Browse", "Select Folder" }) do
        local hitBtn = findNode(builtFiles.tree, function(n)
          return n.type == "button" and n.props.text == forbiddenText
        end)
        assertEq(hitBtn, nil, "Removed folder-config button present: " .. forbiddenText)
      end

      local statusSummary = findNode(builtFiles.tree, function(n)
        return type(n.props) == "table" and n.props.key == "status-summary"
      end)
      assertTrue(statusSummary ~= nil and statusSummary.props.text == noctalia.tr("panel.items_count", { count = 1 }), "status-summary must show item count without path")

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
      assertTrue(confirmBtn ~= nil, "useTrash=false must show confirm_delete label when root matches")

      -- Mismatched confirmTrashRoot (stale folder switch guard) must NOT show confirm button
      uiViews.clearRowCache()
      baseCtx.confirmTrashRoot = "/other_desk"
      local builtStaleConfirm = uiViews.buildPanel(baseCtx)
      local staleConfirmBtn = findNode(builtStaleConfirm.tree, function(n)
        return n.type == "button" and n.props.text == noctalia.tr("panel.confirm_delete")
      end)
      assertEq(staleConfirmBtn, nil, "Mismatched confirmTrashRoot must suppress stale delete confirmation")
      baseCtx.confirmTrashRoot = storageSecretRoot
      uiViews.clearRowCache()
      builtFiles = uiViews.buildPanel(baseCtx)

      local copyFileBtn = findNode(builtFiles.tree, function(n)
        return n.type == "button" and n.props.tooltip == noctalia.tr("panel.copy_file")
      end)
      assertTrue(copyFileBtn ~= nil, "Copy File button must remain present")

      -- Multi-select visual indication, selection bar, and group delete confirmation
      uiViews.clearRowCache()
      local multiCtx = {
        clock = { timeText = "12:34", dateText = "Mon, Dec 14, 2026" },
        useTrash = true,
        files = {
          rootDir = storageSecretRoot,
          folderSeq = 2,
          items = {
            { name = "a.txt", path = storageSecretRoot .. "/a.txt", rootDir = storageSecretRoot, isDir = false, size = 10, mtime = 10, pinned = false },
            { name = "b.txt", path = storageSecretRoot .. "/b.txt", rootDir = storageSecretRoot, isDir = false, size = 20, mtime = 20, pinned = false },
            { name = "c.txt", path = storageSecretRoot .. "/c.txt", rootDir = storageSecretRoot, isDir = false, size = 30, mtime = 30, pinned = false },
          },
        },
        selectedFiles = {
          [storageSecretRoot .. "/a.txt"] = true,
          [storageSecretRoot .. "/c.txt"] = true,
        },
      }
      local builtMulti = uiViews.buildPanel(multiCtx)
      local rowA = findNode(builtMulti.tree, function(n)
        return type(n.props) == "table" and n.props.key == ("file-row-" .. storageSecretRoot .. "/a.txt")
      end)
      local rowB = findNode(builtMulti.tree, function(n)
        return type(n.props) == "table" and n.props.key == ("file-row-" .. storageSecretRoot .. "/b.txt")
      end)
      assertTrue(rowA ~= nil and rowA.props.border == "primary" and rowA.props.borderWidth == 1, "selected row must show primary border")
      assertTrue(rowB ~= nil and (rowB.props.borderWidth or 0) == 0, "unselected row must not show primary selection border")
      local checkA = findNode(rowA, function(n)
        return type(n.props) == "table" and n.props.key == ("file-check-" .. storageSecretRoot .. "/a.txt")
      end)
      local checkB = findNode(rowB, function(n)
        return type(n.props) == "table" and n.props.key == ("file-check-" .. storageSecretRoot .. "/b.txt")
      end)
      assertTrue(checkA ~= nil and checkA.props.glyph == "square-check" and checkA.props.selected == true, "selected row checkbox must show checked glyph")
      assertTrue(checkB ~= nil and checkB.props.glyph == "square" and checkB.props.selected == false, "unselected row checkbox must show square glyph")
      local nameBtnA = findNode(rowA, function(n)
        return type(n.props) == "table" and n.props.key == ("file-select-" .. storageSecretRoot .. "/a.txt")
      end)
      assertTrue(nameBtnA ~= nil and nameBtnA.props.contentAlign == "start", "filename button must use valid contentAlign='start'")
      local selCountLbl = findNode(builtMulti.tree, function(n)
        return type(n.props) == "table" and n.props.key == "selection-count-label"
      end)
      assertTrue(selCountLbl ~= nil and selCountLbl.props.text == noctalia.tr("panel.selection_count", { count = 2 }))
      local selAllBtn = findNode(builtMulti.tree, function(n)
        return type(n.props) == "table" and n.props.key == "select-all-btn"
      end)
      assertTrue(selAllBtn ~= nil and selAllBtn.props.text == noctalia.tr("panel.picker_select_all"))
      local delSelBtn = findNode(builtMulti.tree, function(n)
        return type(n.props) == "table" and n.props.key == "delete-selected-btn"
      end)
      assertTrue(delSelBtn ~= nil and delSelBtn.props.text == noctalia.tr("panel.delete_selected"))

      -- Matching group delete confirmation shows count; mismatched root suppresses it
      multiCtx.confirmGroup = {
        rootDir = storageSecretRoot,
        folderSeq = 2,
        items = { { name = "a.txt" }, { name = "c.txt" } },
      }
      local builtGroupConfirm = uiViews.buildPanel(multiCtx)
      local confirmPromptLbl = findNode(builtGroupConfirm.tree, function(n)
        return type(n.props) == "table" and n.props.key == "group-delete-confirm-label"
      end)
      assertTrue(confirmPromptLbl ~= nil and confirmPromptLbl.props.text == noctalia.tr("panel.confirm_trash_group_prompt", { count = 2, names = "a.txt, c.txt" }))
      local groupBar = findNode(builtGroupConfirm.tree, function(n)
        return type(n.props) == "table" and n.props.key == "files-group-confirm-bar"
      end)
      local groupActions = findNode(groupBar, function(n)
        return type(n.props) == "table" and n.props.key == "group-confirm-actions"
      end)
      local confirmGroupBtn = findNode(groupActions, function(n)
        return type(n.props) == "table" and n.props.key == "confirm-group-delete-btn"
      end)
      local cancelGroupBtn = findNode(groupActions, function(n)
        return type(n.props) == "table" and n.props.key == "cancel-group-delete-btn"
      end)
      assertTrue(groupBar ~= nil and groupBar.type == "column", "group confirm bar must stack prompt above actions")
      assertTrue(groupActions ~= nil and groupActions.type == "row" and groupActions.props.justify == "end")
      assertTrue(confirmGroupBtn ~= nil and cancelGroupBtn ~= nil, "Confirm and Cancel buttons must both render inside group-confirm-actions")

      -- Large selection with long filenames keeps Confirm Delete accessible and bounds prompt preview/tooltip
      local manyLong = {}
      for idx = 1, 40 do
        table.insert(manyLong, { name = string.rep("x", 180) .. "_" .. tostring(idx) .. ".txt" })
      end
      multiCtx.useTrash = false
      multiCtx.confirmGroup = {
        rootDir = storageSecretRoot,
        folderSeq = 2,
        items = manyLong,
      }
      local builtMany = uiViews.buildPanel(multiCtx)
      local manyConfirmBtn = findNode(builtMany.tree, function(n)
        return type(n.props) == "table" and n.props.key == "confirm-group-delete-btn"
      end)
      local manyLbl = findNode(builtMany.tree, function(n)
        return type(n.props) == "table" and n.props.key == "group-delete-confirm-label"
      end)
      assertTrue(manyConfirmBtn ~= nil and manyConfirmBtn.props.text == noctalia.tr("panel.confirm_delete"))
      assertTrue(manyLbl ~= nil and manyLbl.props.maxLines == 2)
      assertTrue(type(manyConfirmBtn.props.tooltip) == "string" and manyConfirmBtn.props.tooltip:find("... (+20)", 1, true) ~= nil, "large tooltip must be bounded")
      multiCtx.useTrash = true
      multiCtx.confirmGroup = {
        rootDir = storageSecretRoot,
        folderSeq = 2,
        items = { { name = "a.txt" }, { name = "c.txt" } },
      }

      -- Disambiguated newline vs space filenames in file list, picker, and delete confirmation
      uiViews.clearRowCache()
      local ambCtx = {
        clock = { timeText = "12:34", dateText = "Mon, Dec 14, 2026" },
        useTrash = false,
        confirmTrashPath = storageSecretRoot .. "/report\nfinal.txt",
        confirmTrashRoot = storageSecretRoot,
        files = {
          rootDir = storageSecretRoot,
          folderSeq = 3,
          items = {
            { name = "report\nfinal.txt", path = storageSecretRoot .. "/report\nfinal.txt", rootDir = storageSecretRoot, isDir = false, size = 10, mtime = 10 },
            { name = "report final.txt", path = storageSecretRoot .. "/report final.txt", rootDir = storageSecretRoot, isDir = false, size = 10, mtime = 10 },
            { name = "report\\nfinal.txt", path = storageSecretRoot .. "/report\\nfinal.txt", rootDir = storageSecretRoot, isDir = false, size = 10, mtime = 10 },
          },
        },
      }
      local builtAmb = uiViews.buildPanel(ambCtx)
      local btnNl = findNode(builtAmb.tree, function(n) return type(n.props) == "table" and n.props.key == ("file-select-" .. storageSecretRoot .. "/report\nfinal.txt") end)
      local btnSp = findNode(builtAmb.tree, function(n) return type(n.props) == "table" and n.props.key == ("file-select-" .. storageSecretRoot .. "/report final.txt") end)
      local btnBs = findNode(builtAmb.tree, function(n) return type(n.props) == "table" and n.props.key == ("file-select-" .. storageSecretRoot .. "/report\\nfinal.txt") end)
      assertTrue(btnNl ~= nil and btnSp ~= nil and btnBs ~= nil)
      assertTrue(btnNl.props.text ~= btnSp.props.text and btnNl.props.text ~= btnBs.props.text and btnSp.props.text ~= btnBs.props.text, "fileRow labels must distinguish newline, space, and literal backslash-n")
      assertEq(btnNl.props.text, "report\\nfinal.txt")
      assertEq(btnNl.props.tooltip, "report\\nfinal.txt")
      local singleConfirmLbl = findNode(builtAmb.tree, function(n) return type(n.props) == "table" and n.props.key == "single-delete-confirm-label" end)
      assertTrue(singleConfirmLbl ~= nil and singleConfirmLbl.props.text == noctalia.tr("panel.confirm_delete_single_prompt", { name = "report\\nfinal.txt" }), "single permanent-delete confirmation must show escaped filename")

      multiCtx.confirmGroup.rootDir = "/other_storage"
      local builtStaleGroup = uiViews.buildPanel(multiCtx)
      local staleConfirmLbl = findNode(builtStaleGroup.tree, function(n)
        return type(n.props) == "table" and n.props.key == "group-delete-confirm-label"
      end)
      assertEq(staleConfirmLbl, nil, "Mismatched confirmGroup.rootDir must suppress stale group confirmation")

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

      -- Native multi-file import picker view renders without Zenity and without Select Folder
      local builtPicker = uiViews.buildPanel({
        clock = { timeText = "12:34", dateText = "Mon, Dec 14, 2026" },
        picker = {
          open = true,
          mode = "folder",
          currentDir = "/src",
          parentDir = "/",
          homeDir = "/home/test",
          entries = {
            { name = "sub", fullPath = "/src/sub", isDir = true, size = 0 },
            { name = "pic.png", fullPath = "/src/pic.png", isDir = false, size = 2048 },
          },
        },
        pickerSelected = { ["/src/pic.png"] = true },
      })
      local pickerSection = findNode(builtPicker.tree, function(n)
        return type(n.props) == "table" and n.props.key == "section-picker"
      end)
      assertTrue(pickerSection ~= nil, "Native import picker section must render")
      local importBtn = findNode(pickerSection, function(n)
        return n.type == "button" and n.props.text == noctalia.tr("panel.picker_confirm_import", { count = 1 })
      end)
      assertTrue(importBtn ~= nil and importBtn.props.selected == true, "Import (1) primary button must render")
      local selectFolderBtn = findNode(pickerSection, function(n)
        return n.type == "button" and n.props.text == "Select Folder"
      end)
      assertEq(selectFolderBtn, nil, "Select Folder button must never render even with legacy mode")

      local ambPickerBuilt = uiViews.buildPanel({
        clock = { timeText = "12:34", dateText = "Mon, Dec 14, 2026" },
        picker = {
          open = true,
          currentDir = "/src",
          showHidden = false,
          entries = {
            { name = "report\nfinal.txt", fullPath = "/src/report\nfinal.txt", dirPath = "/src", isDir = false, size = 10 },
            { name = "report final.txt", fullPath = "/src/report final.txt", dirPath = "/src", isDir = false, size = 10 },
            { name = ".hidden_leftover", fullPath = "/src/.hidden_leftover", dirPath = "/src", isDir = false, size = 5 },
          },
        },
        pickerSelected = {
          ["/src/report\nfinal.txt"] = true,
          ["/src/.hidden_leftover"] = true,
        },
      })
      local pickNl = findNode(ambPickerBuilt.tree, function(n) return type(n.props) == "table" and n.props.key == "pick-file-/src/report\nfinal.txt" end)
      local pickSp = findNode(ambPickerBuilt.tree, function(n) return type(n.props) == "table" and n.props.key == "pick-file-/src/report final.txt" end)
      assertTrue(pickNl ~= nil and pickSp ~= nil)
      local pickNlBtn = findNode(pickNl, function(n) return n.type == "button" end)
      local pickSpBtn = findNode(pickSp, function(n) return n.type == "button" end)
      assertTrue(pickNlBtn.props.text == "report\\nfinal.txt" and pickSpBtn.props.text == "report final.txt", "pickerRow must distinguish newline vs space filenames")
      local pickSelLbl = findNode(ambPickerBuilt.tree, function(n) return type(n.props) == "table" and n.props.key == "picker-selection-count" end)
      assertTrue(pickSelLbl ~= nil and pickSelLbl.props.text == noctalia.tr("panel.picker_selected_count", { count = 1 }), "resolvePickerVisibleState must ignore hidden leftover selections")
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
        ["line1\nline2.txt"] = true,
        ["."] = true,
        [".."] = true,
        ["bad/path"] = true,
        ["bad\0null"] = true,
        ["bad\rctrl"] = true,
        ["bad" .. string.char(1) .. "soh"] = true,
        ["bad" .. string.char(127) .. "del"] = true,
        [string.rep("p", 256)] = true,
        ["notbool"] = "yes",
      },
    })
    assertEq(prefs.deskFolder, nil, "obsolete deskFolder must not persist in normalized preferences")
    assertEq(prefs.activeTab, "files")
    assertEq(prefs.sortBy, "mtime")
    assertEq(prefs.pinnedFiles["ok.txt"], true)
    assertEq(prefs.pinnedFiles[".env"], true)
    assertEq(prefs.pinnedFiles["line1\nline2.txt"], true)
    assertEq(prefs.pinnedFiles["."], nil)
    assertEq(prefs.pinnedFiles[".."], nil)
    assertEq(prefs.pinnedFiles["bad/path"], nil)
    assertEq(prefs.pinnedFiles["bad\0null"], nil)
    assertEq(prefs.pinnedFiles["bad\rctrl"], nil)
    assertEq(shared.normalizePreferences({ deskFolder = "/tmp/custom" }).deskFolder, nil)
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
    assertEq(readBack.deskFolder, nil)
    assertEq(readBack.activeTab, "files")
    assertEq(readBack.sortBy, "mtime")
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
