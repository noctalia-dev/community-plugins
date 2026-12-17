--!nonstrict
-- Background workflow execution service for Hyprlaunch.
-- Runs sequential steps, parallel launch groups, Hyprland 0.57+ Lua dispatches,
-- and event-driven window waits via noctalia.compositor.subscribe.

local Store = require("./lib/store.luau")
local Hypr = require("./lib/hypr.luau")

local activeRun: any = nil
local startupTriggered = false
local nextRunId = 0

local function isRunActive(runId: number): boolean
  return activeRun ~= nil and activeRun.id == runId and activeRun.runState == "running"
end

local function showOsd(icon: string, text: string, opts: any?)
  if noctalia.getConfig("show_osd") ~= false then
    noctalia.osd.show(icon, text, opts)
  end
end

local function publishStatus()
  if not activeRun then
    return
  end
  local snap = {
    workflow_name = activeRun.workflowName,
    run_state = activeRun.runState,
    current_step = activeRun.currentStep,
    total_steps = activeRun.totalSteps,
    step_description = activeRun.stepDescription,
    step_states = Store.deepCopy(activeRun.stepStates),
    updated_at = noctalia.nowMs(),
  }
  noctalia.state.set("run_status", snap)
end

local function cleanupWindowSub()
  if activeRun and activeRun.windowSubId then
    noctalia.compositor.unsubscribe(activeRun.windowSubId)
    activeRun.windowSubId = nil
  end
end

local function finishRun(finalState: string, message: string)
  if not activeRun then
    return
  end
  cleanupWindowSub()
  activeRun.waitUntilMs = nil
  activeRun.windowWait = nil
  activeRun.runState = finalState
  activeRun.stepDescription = message
  if finalState ~= "cancelled" then
    activeRun.currentStep = activeRun.totalSteps
  end
  publishStatus()

  if finalState == "completed" then
    showOsd("check", activeRun.workflowName .. " complete")
  elseif finalState == "completed_with_errors" then
    showOsd("alert-triangle", activeRun.workflowName .. " finished with errors")
  elseif finalState == "cancelled" then
    showOsd("player-stop", activeRun.workflowName .. " cancelled", { inactive = true })
  end

  noctalia.setUpdateInterval(5000)
end

local function stepDesc(step: any): string
  if step.type == "launch" then
    return "Launching " .. Store.friendlyAppName(step.desktop or "")
  elseif step.type == "script" then
    return "Running script"
  elseif step.type == "wait" then
    return "Waiting " .. Store.formatDurationMs(tonumber(step.ms) or 0)
  elseif step.type == "wait_window" then
    return "Waiting for " .. (step.class or "window")
  elseif step.type == "notify" then
    return "Notify: " .. (step.title or "")
  elseif step.type == "dispatch" then
    return "Dispatch: " .. (step.command or "")
  end
  return "Running step"
end

local function ipcOk(res: any): boolean
  if res.exitCode ~= 0 then
    return false
  end
  local out = Store.trim(res.stdout)
  if out == "" or out == "ok" then
    return true
  end
  if out:find("error:", 1, true) or out:find("Invalid", 1, true) or out:find("Not found", 1, true) then
    return false
  end
  return true
end

local function dispatchLaunchCommand(
  finalCmd: string,
  workspace: string?,
  silent: boolean,
  onDone: (ok: boolean, err: string?) -> ()
)
  local lua = Hypr.buildExecLua(finalCmd, workspace, silent)
  local started = noctalia.runAsync({ "hyprctl", "dispatch", lua }, function(res)
    if ipcOk(res) then
      onDone(true, nil)
    else
      local out = Store.trim(res.stdout .. " " .. res.stderr)
      onDone(false, out ~= "" and out or "Hyprland exec failed")
    end
  end, 4000)
  if not started then
    onDone(false, "Failed to start hyprctl")
  end
end

local function executeLaunchStep(
  step: any,
  monitors: { string },
  cachedClients: { any }?,
  onDone: (ok: boolean, err: string?) -> (),
  isActive: (() -> boolean)?
)
  local desktop = Store.trim(step.desktop)
  if desktop == "" then
    onDone(false, "Empty application or command")
    return
  end

  local resolvedWs = Hypr.resolveWorkspace(step.workspace, step.monitor_cond, monitors)
  local entry = nil
  local isDesktop = false
  local foundPath = Store.findDesktopFile(desktop)
  if foundPath then
    entry = Store.parseDesktopFile(foundPath)
    if not entry then
      onDone(false, "Failed to parse desktop file: " .. foundPath)
      return
    end
    isDesktop = true
  elseif desktop:sub(-8) == ".desktop" then
    onDone(false, "Desktop file not found: " .. desktop)
    return
  else
    local args = Store.parseExecLine(desktop) or { desktop }
    entry = {
      filename = desktop,
      name = desktop,
      exec = args,
      path = nil,
      terminal = false,
      startup_wm_class = nil,
    }
  end

  local function proceed()
    if isActive and not isActive() then
      return
    end
    local runTerm = (step.terminal ~= nil) and (step.terminal == true) or (entry.terminal == true)
    local needsPlacement = (resolvedWs ~= nil) or (step.silent == true)
    local hasCustomTerminal = Store.trim(noctalia.getConfig("terminal_command")) ~= ""

    if isDesktop then
      if runTerm then
        local termArgv, err = Hypr.wrapArgvInTerminal(entry.exec, entry.path)
        if not termArgv then
          onDone(false, err or "No available terminal emulator found")
          return
        end
        if needsPlacement then
          dispatchLaunchCommand(Hypr.buildExecShellCommand(termArgv, nil), resolvedWs, step.silent == true, onDone)
        else
          local started = noctalia.runAsync(termArgv)
          onDone(started == true, started and nil or "Failed to launch terminal")
        end
      elseif needsPlacement then
        dispatchLaunchCommand(Hypr.buildExecShellCommand(entry.exec, entry.path), resolvedWs, step.silent == true, onDone)
      else
        local argv = Hypr.buildDirectArgv(entry.exec, entry.path)
        local started = noctalia.runAsync(argv)
        onDone(started == true, started and nil or ("Failed to launch " .. entry.name))
      end
      return
    end

    -- Explicit custom command step: shell evaluation is intentional here.
    if runTerm then
      if not needsPlacement and not hasCustomTerminal then
        local started = noctalia.runInTerminal(desktop)
        onDone(started == true, started and nil or "No available terminal emulator found")
        return
      end
      local termArgv, err = Hypr.wrapShellInTerminal(desktop, nil)
      if not termArgv then
        onDone(false, err or "No available terminal emulator found")
        return
      end
      if needsPlacement then
        dispatchLaunchCommand(Hypr.buildExecShellCommand(termArgv, nil), resolvedWs, step.silent == true, onDone)
      else
        local started = noctalia.runAsync(termArgv)
        onDone(started == true, started and nil or "Failed to launch terminal")
      end
    else
      dispatchLaunchCommand(desktop, resolvedWs, step.silent == true, onDone)
    end
  end

  if Hypr.isTerminalApp(entry) then
    proceed()
    return
  end

  if cachedClients then
    if Hypr.entryHasOpenWindow(entry, cachedClients) then
      onDone(true, nil)
    else
      proceed()
    end
  else
    Hypr.queryClientsAsync(function(clients)
      if isActive and not isActive() then
        return
      end
      if Hypr.entryHasOpenWindow(entry, clients) then
        onDone(true, nil)
      else
        proceed()
      end
    end)
  end
end

local function executeSimpleStep(step: any, onDone: (ok: boolean, err: string?) -> ())
  if step.type == "script" then
    local command = Store.trim(step.command)
    if command == "" then
      onDone(false, "Empty script command")
      return
    end
    local rawDir = Store.trim(step.dir)
    local dirPath = rawDir ~= "" and noctalia.expandPath(rawDir) or nil

    if step.terminal == true then
      local hasCustomTerminal = Store.trim(noctalia.getConfig("terminal_command")) ~= ""
      if not hasCustomTerminal then
        local termCmd = dirPath and ("cd -- " .. Hypr.shellQuoteArg(dirPath) .. " && " .. command) or command
        local started = noctalia.runInTerminal(termCmd)
        onDone(started == true, started and nil or "No available terminal emulator found")
        return
      end
      local termArgv, err = Hypr.wrapShellInTerminal(command, dirPath)
      if not termArgv then
        onDone(false, err or "No available terminal emulator found")
        return
      end
      local started = noctalia.runAsync(termArgv)
      onDone(started == true, started and nil or "Failed to launch terminal")
      return
    end

    local argv
    if dirPath then
      argv = { "sh", "-c", 'cd -- "$1" && shift && exec sh -c "$1"', "_", dirPath, command }
    else
      argv = { "sh", "-c", command }
    end
    local started = noctalia.runAsync(argv, function(res)
      if res.timedOut then
        onDone(false, "Script timed out")
      elseif res.exitCode == 0 then
        onDone(true, nil)
      else
        local errOut = Store.trim((res.stderr and res.stderr ~= "") and res.stderr or (res.stdout or ""))
        if errOut ~= "" then
          onDone(false, string.format("Script exited with code %d: %s", res.exitCode or -1, errOut))
        else
          onDone(false, string.format("Script exited with code %d", res.exitCode or -1))
        end
      end
    end, 60000)
    if not started then
      onDone(false, "Failed to start script process")
    end
  elseif step.type == "notify" then
    noctalia.notify(step.title or "Hyprlaunch", step.body or "")
    onDone(true, nil)
  elseif step.type == "dispatch" then
    local command = Store.trim(step.command)
    if command == "" then
      onDone(false, "Empty dispatch command")
      return
    end
    local lua = Hypr.translateToLuaDispatch(command)
    local argv = (lua:sub(1, 12) == "hl.dispatch(")
      and { "hyprctl", "eval", lua }
      or { "hyprctl", "dispatch", lua }
    local started = noctalia.runAsync(argv, function(res)
      if ipcOk(res) then
        onDone(true, nil)
      else
        local err = Store.trim(res.stdout .. " " .. res.stderr)
        onDone(false, err ~= "" and err or "Dispatch failed")
      end
    end, 4000)
    if not started then
      onDone(false, "Failed to start hyprctl")
    end
  else
    onDone(false, "Unknown step type: " .. tostring(step.type))
  end
end

local runNextGroup: (runId: number) -> ()

local function completeGroup(runId: number, nextIndex: number)
  if not activeRun or activeRun.id ~= runId or activeRun.runState ~= "running" then
    return
  end
  activeRun.nextIndex = nextIndex
  if activeRun.hadErrors and activeRun.onError == "stop" then
    for i = nextIndex, activeRun.totalSteps do
      activeRun.stepStates[i] = { state = "skipped" }
    end
    finishRun("completed_with_errors", "Stopped after error")
    return
  end
  runNextGroup(runId)
end

local function startWaitWindow(runId: number, stepIdx: number, step: any, nextIndex: number)
  local expected = Store.trim(step.class)
  local timeoutMs = tonumber(step.timeout_ms) or 15000
  if expected == "" then
    activeRun.hadErrors = true
    activeRun.stepStates[stepIdx] = { state = "failed", error = "Window class cannot be empty" }
    publishStatus()
    completeGroup(runId, nextIndex)
    return
  end

  local function matched()
    if not activeRun or activeRun.id ~= runId or activeRun.runState ~= "running" then
      return
    end
    cleanupWindowSub()
    activeRun.windowWait = nil
    activeRun.stepStates[stepIdx] = { state = "succeeded" }
    publishStatus()
    completeGroup(runId, nextIndex)
  end

  -- Fast check: window might already exist.
  Hypr.queryClientsAsync(function(clients)
    if not activeRun or activeRun.id ~= runId or activeRun.runState ~= "running" then
      return
    end
    for _, client in ipairs(clients) do
      if client.mapped ~= false and (Hypr.classMatches(client.class, expected) or Hypr.classMatches(client.initialClass, expected)) then
        matched()
        return
      end
    end

    local deadline = noctalia.nowMs() + timeoutMs
    activeRun.windowWait = {
      stepIdx = stepIdx,
      expected = expected,
      deadline = deadline,
      nextIndex = nextIndex,
      timeoutMs = timeoutMs,
    }

    -- Subscribe to native Hyprland socket2 events via Noctalia compositor API.
    if noctalia.compositor.name() == "hyprland" then
      activeRun.windowSubId = noctalia.compositor.subscribe(nil, function(event, data)
        if not isRunActive(runId) or not activeRun.windowWait then
          return
        end
        if event == "openwindow" and type(data) == "string" then
          -- Format: ADDRESS,WORKSPACE,CLASS,TITLE
          local _, _, winClass = data:match("^([^,]*),([^,]*),([^,]*)")
          if Hypr.classMatches(winClass, expected) then
            matched()
          end
        end
      end)
    end
  end)
end

runNextGroup = function(runId: number)
  if not activeRun or activeRun.id ~= runId or activeRun.runState ~= "running" then
    return
  end

  local idx = activeRun.nextIndex
  local steps = activeRun.steps
  if idx > #steps then
    if activeRun.hadErrors then
      finishRun("completed_with_errors", "Workflow finished with errors")
    else
      finishRun("completed", "Workflow finished successfully")
    end
    return
  end

  local first = steps[idx]
  local isParallelGroup = (first.type == "launch" and first.parallel == true)
  local endIdx = idx
  if isParallelGroup then
    while endIdx + 1 <= #steps and steps[endIdx + 1].type == "launch" and steps[endIdx + 1].parallel == true do
      endIdx = endIdx + 1
    end
  end

  local groupIndices = {}
  for i = idx, endIdx do
    table.insert(groupIndices, i)
  end

  -- Evaluate step guard conditions asynchronously for the group.
  local runnable = {}
  local pendingConds = #groupIndices

  local function onAllConditionsEvaluated()
    if not activeRun or activeRun.id ~= runId or activeRun.runState ~= "running" then
      return
    end
    if #runnable == 0 then
      completeGroup(runId, endIdx + 1)
      return
    end

    local function activeCheck(): boolean
      return isRunActive(runId)
    end

    if isParallelGroup then
      Hypr.queryClientsAsync(function(clients)
        if not isRunActive(runId) then
          return
        end
        local remaining = #runnable
        for _, item in ipairs(runnable) do
          executeLaunchStep(item.step, activeRun.monitors, clients, function(ok, err)
            if not isRunActive(runId) then
              return
            end
            if ok then
              activeRun.stepStates[item.idx] = { state = "succeeded" }
            else
              activeRun.hadErrors = true
              activeRun.stepStates[item.idx] = { state = "failed", error = err or "Launch failed" }
            end
            publishStatus()
            remaining = remaining - 1
            if remaining == 0 then
              completeGroup(runId, endIdx + 1)
            end
          end, activeCheck)
        end
      end)
      return
    end

    local item = runnable[1]
    local step = item.step
    if step.type == "launch" then
      executeLaunchStep(step, activeRun.monitors, nil, function(ok, err)
        if not isRunActive(runId) then
          return
        end
        if ok then
          activeRun.stepStates[item.idx] = { state = "succeeded" }
        else
          activeRun.hadErrors = true
          activeRun.stepStates[item.idx] = { state = "failed", error = err or "Launch failed" }
        end
        publishStatus()
        completeGroup(runId, endIdx + 1)
      end, activeCheck)
    elseif step.type == "wait" then
      local ms = tonumber(step.ms) or 0
      activeRun.waitUntilMs = noctalia.nowMs() + ms
      activeRun.waitStepIdx = item.idx
      activeRun.waitNextIndex = endIdx + 1
    elseif step.type == "wait_window" then
      startWaitWindow(runId, item.idx, step, endIdx + 1)
    else
      executeSimpleStep(step, function(ok, err)
        if not isRunActive(runId) then
          return
        end
        if ok then
          activeRun.stepStates[item.idx] = { state = "succeeded" }
        else
          activeRun.hadErrors = true
          activeRun.stepStates[item.idx] = { state = "failed", error = err or "Step failed" }
        end
        publishStatus()
        completeGroup(runId, endIdx + 1)
      end)
    end
  end

  for _, stepIdx in ipairs(groupIndices) do
    local step = steps[stepIdx]
    Hypr.evaluateConditionAsync(step.condition, function(met)
      if not activeRun or activeRun.id ~= runId or activeRun.runState ~= "running" then
        return
      end
      activeRun.currentStep = stepIdx
      activeRun.stepDescription = stepDesc(step)
      if met then
        activeRun.stepStates[stepIdx] = { state = "running" }
        table.insert(runnable, { idx = stepIdx, step = step })
      else
        activeRun.stepStates[stepIdx] = { state = "skipped" }
      end
      publishStatus()
      pendingConds = pendingConds - 1
      if pendingConds == 0 then
        table.sort(runnable, function(a, b)
          return a.idx < b.idx
        end)
        onAllConditionsEvaluated()
      end
    end)
  end
end

local function startWorkflow(workflowName: string?)
  if activeRun and activeRun.runState == "running" then
    noctalia.notifyError("Hyprlaunch", "Workflow '" .. activeRun.workflowName .. "' is already running.")
    return
  end

  local cfg, cfgErr = Store.loadConfig()
  if not cfg then
    noctalia.notifyError("Hyprlaunch", cfgErr or "Failed to load Hyprlaunch config")
    return
  end
  local targetName = (type(workflowName) == "string" and Store.trim(workflowName) ~= "")
    and Store.trim(workflowName)
    or cfg.active_workflow
  local wf = cfg.workflows[targetName]
  if not wf then
    noctalia.notifyError("Hyprlaunch", "Workflow not found: " .. tostring(targetName))
    return
  end

  local steps = Store.deepCopy(wf.steps or {})
  local states = {}
  for i = 1, #steps do
    states[i] = { state = "pending" }
  end

  nextRunId = nextRunId + 1
  local runId = nextRunId
  activeRun = {
    id = runId,
    workflowName = targetName,
    onError = wf.on_error or "continue",
    steps = steps,
    totalSteps = #steps,
    currentStep = 0,
    nextIndex = 1,
    runState = "running",
    stepDescription = "Starting " .. targetName,
    stepStates = states,
    hadErrors = false,
    monitors = Hypr.getActiveMonitors(),
    waitUntilMs = nil,
    windowWait = nil,
    windowSubId = nil,
  }

  noctalia.setUpdateInterval(100)
  publishStatus()
  showOsd("rocket", "Running " .. targetName)
  runNextGroup(runId)
end

local function runSingleStep(step: any)
  if type(step) ~= "table" then
    return
  end
  local monitors = Hypr.getActiveMonitors()
  Hypr.evaluateConditionAsync(step.condition, function(met)
    if not met then
      showOsd("player-skip-forward", "Step skipped (guard condition not met)", { inactive = true })
      return
    end
    if step.type == "launch" then
      executeLaunchStep(step, monitors, nil, function(ok, err)
        if not ok then
          noctalia.notifyError("Hyprlaunch", err or "Failed to launch step")
        end
      end)
    elseif step.type == "wait" then
      showOsd("clock", "Wait " .. Store.formatDurationMs(tonumber(step.ms) or 0))
    elseif step.type == "wait_window" then
      Hypr.queryClientsAsync(function(clients)
        local found = false
        for _, c in ipairs(clients) do
          if c.mapped ~= false and (Hypr.classMatches(c.class, step.class) or Hypr.classMatches(c.initialClass, step.class)) then
            found = true
            break
          end
        end
        showOsd(found and "check" or "clock", found and ("Window ready: " .. step.class) or ("Not open yet: " .. step.class))
      end)
    else
      executeSimpleStep(step, function(ok, err)
        if not ok then
          noctalia.notifyError("Hyprlaunch", err or "Step execution failed")
        end
      end)
    end
  end)
end

local function cancelRun()
  if not activeRun or activeRun.runState ~= "running" then
    return
  end
  for i = activeRun.nextIndex, activeRun.totalSteps do
    if activeRun.stepStates[i] and (activeRun.stepStates[i].state == "pending" or activeRun.stepStates[i].state == "running") then
      activeRun.stepStates[i] = { state = "skipped" }
    end
  end
  finishRun("cancelled", "Cancelled by user")
end

-- ── Reactive Triggers & Lifecycle Hooks ──────────────────────────────────────

noctalia.state.watch("run_request", function(req)
  if type(req) ~= "table" then
    return
  end
  if req.action == "run" then
    startWorkflow(req.workflow)
  elseif req.action == "cancel" then
    cancelRun()
  elseif req.action == "test_step" then
    runSingleStep(req.step)
  end
end)

function update()
  if not startupTriggered then
    startupTriggered = true
    if not noctalia.state.get("startup_ran") then
      noctalia.state.set("startup_ran", true)
      if noctalia.getConfig("auto_run_on_startup") == true then
        startWorkflow(nil)
      end
    end
  end

  if not activeRun or activeRun.runState ~= "running" then
    return
  end

  local now = noctalia.nowMs()
  if activeRun.waitUntilMs and now >= activeRun.waitUntilMs then
    local stepIdx = activeRun.waitStepIdx
    local nextIndex = activeRun.waitNextIndex
    local runId = activeRun.id
    activeRun.waitUntilMs = nil
    activeRun.waitStepIdx = nil
    activeRun.waitNextIndex = nil
    activeRun.stepStates[stepIdx] = { state = "succeeded" }
    publishStatus()
    completeGroup(runId, nextIndex)
    return
  end

  if activeRun.windowWait and now >= activeRun.windowWait.deadline then
    local ww = activeRun.windowWait
    local runId = activeRun.id
    cleanupWindowSub()
    activeRun.windowWait = nil
    activeRun.hadErrors = true
    activeRun.stepStates[ww.stepIdx] = {
      state = "failed",
      error = string.format("Timed out waiting for '%s' after %dms", ww.expected, ww.timeoutMs),
    }
    publishStatus()
    completeGroup(runId, ww.nextIndex)
  end
end

function onIpc(event: string, payload: string?)
  if event == "run" then
    startWorkflow(payload)
  elseif event == "run-default" then
    startWorkflow(nil)
  elseif event == "cancel" then
    cancelRun()
  end
end

function onExit()
  cleanupWindowSub()
end

noctalia.setUpdateInterval(1500)
