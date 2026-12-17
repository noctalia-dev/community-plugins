--!nonstrict
-- Hyprlaunch visual workflow manager and pipeline editor panel.

local Store = require("./lib/store.luau")
local Hypr = require("./lib/hypr.luau")

local panelOpen = false
local config, configError = Store.loadConfig()
local selectedWorkflow = (config and config.active_workflow) or ""
local runStatus: any = noctalia.state.get("run_status")

-- Active panel view: "main" | "new_workflow" | "prompt" | "add_step" | "pick_app" | "edit_step" | "health"
local currentView = "main"
local viewNonce = 0
local confirmDeleteWf = false

-- Cached desktop entries (loaded asynchronously so UI callbacks stay within CPU budget).
local desktopApps: { any }? = nil
local appsLoading = false
local appsWaiters: { (apps: { any }) -> () } = {}
local iconPathCache: { [string]: any } = {}
local appSearchQuery = ""

-- Prompt state for rename / clone / snapshot / new blank workflow.
local promptKind = "" -- "new" | "rename" | "clone" | "snapshot"
local promptValue = ""
local promptError: string? = nil

-- Step editor draft state.
local editStepIndex: number? = nil
local editDraft: any = nil
local editMonitorOptions: { string } = { "None" }
local editMonitorIndex = 0
local editBatteryIndex = 0

-- Health report cache.
local healthReports: { string } = {}

-- Forward declaration.
local render: () -> ()

local function ensureAppsLoadedAsync(onReady: ((apps: { any }) -> ())?, forceReload: boolean?)
  if forceReload then
    desktopApps = nil
  end
  if desktopApps then
    if onReady then
      onReady(desktopApps)
    end
    return
  end
  if onReady then
    table.insert(appsWaiters, onReady)
  end
  if appsLoading then
    return
  end
  appsLoading = true
  Store.scanDesktopEntriesAsync(function(entries)
    desktopApps = entries
    appsLoading = false
    local waiters = appsWaiters
    appsWaiters = {}
    for _, cb in ipairs(waiters) do
      cb(entries)
    end
    if panelOpen and (currentView == "add_step" or currentView == "pick_app" or currentView == "edit_step") then
      render()
    end
  end)
end

local function cachedAppIconPath(key: string, size: number): string?
  local cacheKey = key .. ":" .. tostring(size)
  local cached = iconPathCache[cacheKey]
  if cached ~= nil then
    return cached ~= false and cached or nil
  end
  local resolved = noctalia.appIconPath(key, size)
  iconPathCache[cacheKey] = resolved or false
  return resolved
end

local function ensureSelectedWorkflow()
  if not config or type(config.workflows) ~= "table" then
    selectedWorkflow = ""
    return
  end
  if type(selectedWorkflow) == "string" and config.workflows[selectedWorkflow] then
    return
  end
  if config.workflows[config.active_workflow] then
    selectedWorkflow = config.active_workflow
    return
  end
  local names = Store.sortedWorkflowNames(config)
  selectedWorkflow = names[1] or ""
end

local function persistConfig()
  if not config or configError ~= nil then
    noctalia.notifyError("Hyprlaunch", configError or "Cannot save config while load error is active")
    return
  end
  local ok, err = Store.saveConfig(config)
  if not ok then
    noctalia.notifyError("Hyprlaunch", err or "Failed to save config")
  end
end

local function switchView(view: string)
  currentView = view
  viewNonce = viewNonce + 1
  confirmDeleteWf = false
  promptError = nil
  render()
end

local function badgeNode(text: string, fillRole: string, textRole: string)
  return ui.row({
    paddingH = 6,
    paddingV = 2,
    radius = 4,
    fill = fillRole,
    align = "center",
  }, {
    ui.label({
      text = text,
      fontSize = 10,
      fontWeight = "bold",
      color = textRole,
    }),
  })
end

local function stepTypeMeta(stepType: string): (string, string, string, string)
  if stepType == "launch" then
    return "APP", "app-window", "primary_container", "on_primary_container"
  elseif stepType == "script" then
    return "CMD", "terminal", "secondary_container", "on_secondary_container"
  elseif stepType == "wait" then
    return "WAIT", "clock", "tertiary_container", "on_tertiary_container"
  elseif stepType == "wait_window" then
    return "WIN", "layout-grid", "tertiary_container", "on_tertiary_container"
  elseif stepType == "notify" then
    return "NOTE", "bell", "secondary_container", "on_secondary_container"
  else
    return "HYPR", "bolt", "primary_container", "on_primary_container"
  end
end

local function resolveAppIcon(desktop: string): string?
  local stem = (desktop:match("([^/]+)$") or desktop):match("^(.+)%.desktop$") or desktop
  local iconPath = cachedAppIconPath(stem, 24)
  if iconPath then
    return iconPath
  end
  local tail = stem:match("([^.]+)$")
  if tail and tail ~= stem then
    return cachedAppIconPath(tail, 24)
  end
  return nil
end

local function openStepEditor(stepIdx: number?, stepObj: any, forcedLaunchMode: string?)
  editStepIndex = stepIdx
  local copy = Store.deepCopy(stepObj)
  local cond = copy.condition or {}

  editMonitorOptions = { "None" }
  local seenMon = { None = true }
  for _, m in ipairs(Hypr.getActiveMonitors()) do
    if not seenMon[m] then
      seenMon[m] = true
      table.insert(editMonitorOptions, m)
    end
  end

  editMonitorIndex = 0
  local wsTrue = ""
  local wsFalse = ""
  if copy.type == "launch" and type(copy.monitor_cond) == "string" and copy.monitor_cond ~= "" then
    local mon, tWs, fWs = copy.monitor_cond:match("^([^?]+)%?([^:]*):(.*)$")
    if mon then
      mon = Store.trim(mon)
      wsTrue = Store.trim(tWs)
      wsFalse = Store.trim(fWs)
      local foundIdx = nil
      for i, opt in ipairs(editMonitorOptions) do
        if opt == mon then
          foundIdx = i - 1
          break
        end
      end
      if foundIdx then
        editMonitorIndex = foundIdx
      else
        table.insert(editMonitorOptions, mon)
        editMonitorIndex = #editMonitorOptions - 1
      end
    end
  end

  if cond.if_battery == true then
    editBatteryIndex = 1
  elseif cond.if_battery == false then
    editBatteryIndex = 2
  else
    editBatteryIndex = 0
  end

  local desktopVal = copy.desktop or ""
  local launchMode = forcedLaunchMode
  if launchMode ~= "desktop" and launchMode ~= "command" then
    if desktopVal == "" or desktopVal:sub(-8) == ".desktop" or Store.findDesktopFile(desktopVal) ~= nil then
      launchMode = "desktop"
    else
      launchMode = "command"
    end
  end

  editDraft = {
    type = copy.type,
    launch_mode = launchMode,
    desktop = desktopVal,
    workspace = copy.workspace or "",
    ws_true = wsTrue,
    ws_false = wsFalse,
    silent = copy.silent == true,
    terminal = copy.terminal == true,
    parallel = copy.parallel == true,
    command = copy.command or "",
    dir = copy.dir or "",
    ms = tostring(copy.ms or 1000),
    class = copy.class or "",
    timeout_ms = tostring(copy.timeout_ms or 15000),
    title = copy.title or "",
    body = copy.body or "",
    if_process = cond.if_process_not_running or "",
    if_time = cond.if_time or "",
  }

  switchView("edit_step")
end

local function saveStepEditor()
  local wf = config.workflows[selectedWorkflow]
  if not wf or not editDraft then
    switchView("main")
    return
  end

  local newStep: any = nil
  if editDraft.type == "launch" then
    local desktop = Store.trim(editDraft.desktop)
    if desktop == "" then
      noctalia.notifyError("Hyprlaunch", "Desktop file or command cannot be empty.")
      return
    end
    local ws = Store.trim(editDraft.workspace)
    local monName = editMonitorOptions[editMonitorIndex + 1]
    local monCond = nil
    if monName and monName ~= "None" then
      monCond = string.format("%s?%s:%s", monName, Store.trim(editDraft.ws_true), Store.trim(editDraft.ws_false))
    end
    newStep = {
      type = "launch",
      desktop = desktop,
      workspace = ws ~= "" and ws or nil,
      silent = editDraft.silent,
      monitor_cond = monCond,
      terminal = editDraft.terminal and true or nil,
      parallel = editDraft.parallel,
    }
  elseif editDraft.type == "script" then
    local cmd = Store.trim(editDraft.command)
    if cmd == "" then
      noctalia.notifyError("Hyprlaunch", "Script command cannot be empty.")
      return
    end
    local dir = Store.trim(editDraft.dir)
    newStep = {
      type = "script",
      command = cmd,
      dir = dir ~= "" and dir or nil,
      terminal = editDraft.terminal and true or nil,
    }
  elseif editDraft.type == "wait" then
    local ms = tonumber(Store.trim(editDraft.ms))
    if not ms or ms < 0 then
      noctalia.notifyError("Hyprlaunch", "Wait duration must be a valid number in ms.")
      return
    end
    newStep = { type = "wait", ms = math.floor(ms) }
  elseif editDraft.type == "wait_window" then
    local cls = Store.trim(editDraft.class)
    local timeout = tonumber(Store.trim(editDraft.timeout_ms))
    if cls == "" or not timeout or timeout <= 0 then
      noctalia.notifyError("Hyprlaunch", "Window class and positive timeout are required.")
      return
    end
    newStep = { type = "wait_window", class = cls, timeout_ms = math.floor(timeout) }
  elseif editDraft.type == "notify" then
    newStep = {
      type = "notify",
      title = Store.trim(editDraft.title),
      body = Store.trim(editDraft.body),
    }
  elseif editDraft.type == "dispatch" then
    local cmd = Store.trim(editDraft.command)
    if cmd == "" then
      noctalia.notifyError("Hyprlaunch", "Hyprland dispatch command cannot be empty.")
      return
    end
    newStep = { type = "dispatch", command = cmd }
  end

  if newStep then
    local ifBat: boolean? = nil
    if editBatteryIndex == 1 then
      ifBat = true
    elseif editBatteryIndex == 2 then
      ifBat = false
    end
    local ifProc = Store.trim(editDraft.if_process)
    local ifTime = Store.trim(editDraft.if_time)
    if ifBat ~= nil or ifProc ~= "" or ifTime ~= "" then
      newStep.condition = {
        if_battery = ifBat,
        if_process_not_running = ifProc ~= "" and ifProc or nil,
        if_time = ifTime ~= "" and ifTime or nil,
      }
    end

    if editStepIndex then
      wf.steps[editStepIndex] = newStep
    else
      table.insert(wf.steps, newStep)
    end
    persistConfig()
  end

  switchView("main")
end

local function submitPrompt()
  if not config or type(config.workflows) ~= "table" then
    return
  end
  local name = Store.trim(promptValue)
  if name == "" then
    return
  end

  local function rejectDuplicate(dupName: string)
    local msg = string.format("A workflow named '%s' already exists.", dupName)
    promptError = msg
    noctalia.notifyError("Hyprlaunch", msg)
    render()
  end

  if promptKind == "new" then
    if config.workflows[name] ~= nil then
      rejectDuplicate(name)
      return
    end
    config.workflows[name] = {
      name = name,
      on_error = "continue",
      steps = {},
    }
    persistConfig()
    selectedWorkflow = name
    switchView("main")
  elseif promptKind == "rename" then
    if name == selectedWorkflow then
      switchView("main")
      return
    end
    if config.workflows[name] ~= nil then
      rejectDuplicate(name)
      return
    end
    if config.workflows[selectedWorkflow] then
      local wf = config.workflows[selectedWorkflow]
      config.workflows[selectedWorkflow] = nil
      wf.name = name
      config.workflows[name] = wf
      if config.active_workflow == selectedWorkflow then
        config.active_workflow = name
      end
      selectedWorkflow = name
      persistConfig()
    end
    switchView("main")
  elseif promptKind == "clone" then
    if config.workflows[name] ~= nil then
      rejectDuplicate(name)
      return
    end
    if config.workflows[selectedWorkflow] then
      local cloned = Store.deepCopy(config.workflows[selectedWorkflow])
      cloned.name = name
      config.workflows[name] = cloned
      selectedWorkflow = name
      persistConfig()
    end
    switchView("main")
  elseif promptKind == "snapshot" then
    if config.workflows[name] ~= nil then
      rejectDuplicate(name)
      return
    end
    ensureAppsLoadedAsync(function(apps)
      Hypr.queryClientsAsync(function(clients)
        if not config or type(config.workflows) ~= "table" then
          return
        end
        if config.workflows[name] ~= nil then
          rejectDuplicate(name)
          return
        end
        table.sort(clients, function(a, b)
          local wa = (a.workspace and a.workspace.id) or 0
          local wb = (b.workspace and b.workspace.id) or 0
          return wa < wb
        end)
        local steps = {}
        local seen = {}
        local unmatched = {}
        local seenUnmatched = {}
        for _, c in ipairs(clients) do
          if c.mapped ~= false then
            local cls = Store.trim(c.class)
            local initCls = Store.trim(c.initialClass)
            if cls ~= "" or initCls ~= "" then
              local desktop = Hypr.matchClientToDesktop(cls, initCls, apps)
              if desktop then
                local ws = c.workspace and c.workspace.name or nil
                if ws == "" then
                  ws = nil
                end
                local dedupKey = desktop .. "::" .. tostring(ws or "")
                if not seen[dedupKey] then
                  seen[dedupKey] = true
                  table.insert(steps, {
                    type = "launch",
                    desktop = desktop,
                    workspace = ws,
                    silent = false,
                    parallel = true,
                  })
                end
              else
                local label = cls ~= "" and cls or initCls
                if not seenUnmatched[label] then
                  seenUnmatched[label] = true
                  table.insert(unmatched, label)
                end
              end
            end
          end
        end

        config.workflows[name] = {
          name = name,
          description = "Captured from active Hyprland session",
          on_error = "continue",
          steps = steps,
        }
        selectedWorkflow = name
        persistConfig()
        local msg = string.format("Captured %d desktop apps into '%s'.", #steps, name)
        if #unmatched > 0 then
          msg = msg .. string.format(" Skipped %d unmatched windows: %s.", #unmatched, table.concat(unmatched, ", "))
        end
        noctalia.notify("Hyprlaunch", msg)
        switchView("main")
      end)
    end)
  end
end

-- ── Shared Header ────────────────────────────────────────────────────────────

local function buildHeader(subtitle: string?, showBack: boolean, onBack: (() -> ())?)
  local isRunning = runStatus and runStatus.run_state == "running"
  local rightButtons = {}

  if showBack then
    table.insert(
      rightButtons,
      ui.button({
        text = noctalia.tr("panel.back"),
        glyph = "chevron-left",
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          if onBack then
            onBack()
          else
            switchView("main")
          end
        end,
      })
    )
  else
    table.insert(
      rightButtons,
      ui.button({
        glyph = "camera",
        variant = "ghost",
        controlSize = "sm",
        tooltip = "Capture open Hyprland windows as workflow",
        onClick = function()
          promptKind = "snapshot"
          promptValue = "snapshot"
          switchView("prompt")
        end,
      })
    )
    table.insert(
      rightButtons,
      ui.button({
        glyph = "heartbeat",
        variant = "ghost",
        controlSize = "sm",
        tooltip = "Run health check on selected workflow",
        onClick = function()
          local wf = config.workflows[selectedWorkflow]
          healthReports = wf and Store.validateWorkflowSteps(wf.steps or {}) or {}
          switchView("health")
        end,
      })
    )
    table.insert(
      rightButtons,
      ui.button({
        glyph = "settings",
        variant = "ghost",
        controlSize = "sm",
        tooltip = "Plugin settings",
        onClick = function()
          noctalia.openSettings()
        end,
      })
    )
  end

  table.insert(
    rightButtons,
    ui.button({
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      tooltip = "Close",
      onClick = function()
        panel.close()
      end,
    })
  )

  local titleColumn = {
    ui.label({
      text = noctalia.tr("panel.title"),
      fontSize = 15,
      fontWeight = "bold",
      color = "on_surface",
    }),
  }
  if subtitle and subtitle ~= "" then
    table.insert(
      titleColumn,
      ui.label({
        text = subtitle,
        fontSize = 11,
        color = "on_surface_variant",
      })
    )
  end

  local headerChildren = {
    ui.row({
      padding = 6,
      radius = 8,
      fill = "primary_container",
      align = "center",
      justify = "center",
    }, {
      ui.glyph({ name = "rocket", size = 18, color = "on_primary_container" }),
    }),
    ui.column({ flexGrow = 1, gap = 1 }, titleColumn),
  }

  if isRunning then
    table.insert(
      headerChildren,
      badgeNode(
        string.format("▶ %d/%d", runStatus.current_step or 0, runStatus.total_steps or 0),
        "primary",
        "on_primary"
      )
    )
  end

  for _, btn in ipairs(rightButtons) do
    table.insert(headerChildren, btn)
  end

  return ui.row({ gap = 8, align = "center" }, headerChildren)
end

-- ── Main Two-Column Manager View ─────────────────────────────────────────────

local function renderMainView()
  ensureSelectedWorkflow()
  local names = Store.sortedWorkflowNames(config)
  local wf = config.workflows[selectedWorkflow]
  local steps = (wf and wf.steps) or {}
  local isRunning = runStatus and runStatus.run_state == "running"
  local statusForWf = runStatus and runStatus.workflow_name == selectedWorkflow and runStatus or nil

  -- Left Sidebar: Workflow Cards
  local wfRows = {}
  for _, name in ipairs(names) do
    local itemWf = config.workflows[name]
    local isSel = (name == selectedWorkflow)
    local isDefault = (name == config.active_workflow)
    local count = itemWf and itemWf.steps and #itemWf.steps or 0
    local isStop = itemWf and itemWf.on_error == "stop"

    table.insert(
      wfRows,
      ui.row({
        key = "wf:" .. name,
        paddingH = 10,
        paddingV = 8,
        radius = 8,
        gap = 6,
        align = "center",
        fill = isSel and "primary_container" or "surface_container_low",
        border = isSel and "primary" or "outline_variant/0.25",
        borderWidth = isSel and 1 or 1,
        onClick = function()
          selectedWorkflow = name
          confirmDeleteWf = false
          render()
        end,
      }, {
        ui.glyph({
          name = isDefault and "star-filled" or "rocket",
          size = 14,
          color = isDefault and "primary" or (isSel and "on_primary_container" or "on_surface_variant"),
        }),
        ui.label({
          text = name,
          fontSize = 12,
          fontWeight = (isSel or isDefault) and "bold" or "medium",
          color = isSel and "on_primary_container" or "on_surface",
          flexGrow = 1,
          maxLines = 1,
        }),
        ui.label({
          text = isStop and (tostring(count) .. "!") or tostring(count),
          fontSize = 11,
          color = isSel and "on_primary_container" or "on_surface_variant",
        }),
      })
    )
  end

  local sidebar = ui.column({
    width = 192,
    gap = 8,
    align = "stretch",
  }, {
    ui.row({ align = "center", justify = "space_between" }, {
      ui.label({
        text = noctalia.tr("panel.workflows"),
        fontSize = 11,
        fontWeight = "bold",
        color = "on_surface_variant",
      }),
      ui.button({
        text = noctalia.tr("panel.new_workflow"),
        glyph = "plus",
        variant = "secondary",
        controlSize = "sm",
        onClick = function()
          promptValue = ""
          switchView("new_workflow")
        end,
      }),
    }),
    ui.scroll({
      flexGrow = 1,
      gap = 5,
      align = "stretch",
    }, wfRows),
    ui.row({ height = 32, gap = 4, align = "center", justify = "space_between" }, {
      ui.button({
        glyph = "edit",
        variant = "ghost",
        controlSize = "sm",
        tooltip = "Rename workflow",
        onClick = function()
          promptKind = "rename"
          promptValue = selectedWorkflow
          switchView("prompt")
        end,
      }),
      ui.button({
        glyph = "copy",
        variant = "ghost",
        controlSize = "sm",
        tooltip = "Clone workflow",
        onClick = function()
          promptKind = "clone"
          promptValue = selectedWorkflow .. "_copy"
          switchView("prompt")
        end,
      }),
      ui.button({
        glyph = confirmDeleteWf and "check" or "trash",
        text = confirmDeleteWf and "Sure?" or nil,
        variant = confirmDeleteWf and "destructive" or "ghost",
        controlSize = "sm",
        enabled = #names > 1,
        tooltip = confirmDeleteWf and "Click again to delete workflow" or "Delete workflow",
        onClick = function()
          if #names <= 1 then
            return
          end
          if not confirmDeleteWf then
            confirmDeleteWf = true
            render()
            return
          end
          config.workflows[selectedWorkflow] = nil
          local remaining = Store.sortedWorkflowNames(config)
          if config.active_workflow == selectedWorkflow then
            config.active_workflow = remaining[1] or ""
          end
          selectedWorkflow = remaining[1] or ""
          confirmDeleteWf = false
          persistConfig()
          render()
        end,
      }),
    }),
  })

  -- Right Pane: Pipeline Header, Live Progress, and Step Cards
  local isDefaultSelected = (selectedWorkflow == config.active_workflow)
  local policyStop = wf and wf.on_error == "stop"

  local stepCards = {}
  for idx, step in ipairs(steps) do
    local tag, glyphName, pillBg, pillFg = stepTypeMeta(step.type)
    local titleText = ""
    local subParts = {}

    if step.type == "launch" then
      titleText = Store.friendlyAppName(step.desktop or "")
      if step.workspace and step.workspace ~= "" then
        table.insert(subParts, "ws:" .. step.workspace)
      end
      if step.monitor_cond and step.monitor_cond ~= "" then
        table.insert(subParts, step.monitor_cond)
      end
      if step.silent then
        table.insert(subParts, "silent")
      end
      if step.terminal then
        table.insert(subParts, "term")
      end
      if step.parallel then
        table.insert(subParts, "parallel")
      end
    elseif step.type == "script" then
      titleText = step.command or ""
      if step.dir and step.dir ~= "" then
        table.insert(subParts, "in:" .. (step.dir:match("([^/]+)$") or step.dir))
      end
      if step.terminal then
        table.insert(subParts, "term")
      end
    elseif step.type == "wait" then
      titleText = Store.formatDurationMs(tonumber(step.ms) or 0)
    elseif step.type == "wait_window" then
      titleText = step.class or ""
      table.insert(subParts, "timeout " .. Store.formatDurationMs(tonumber(step.timeout_ms) or 15000))
    elseif step.type == "notify" then
      titleText = step.title or ""
      if step.body and step.body ~= "" then
        table.insert(subParts, step.body)
      end
    elseif step.type == "dispatch" then
      titleText = step.command or ""
    end

    if type(step.condition) == "table" then
      table.insert(subParts, "guard")
    end

    local sState = statusForWf and statusForWf.step_states and statusForWf.step_states[idx] or nil
    local statusNode = nil
    local errNode = nil
    if sState then
      if sState.state == "running" then
        statusNode = ui.glyph({ name = "player-play", size = 14, color = "primary" })
      elseif sState.state == "succeeded" then
        statusNode = ui.glyph({ name = "check", size = 14, color = "primary" })
      elseif sState.state == "failed" then
        statusNode = ui.glyph({ name = "alert-triangle", size = 14, color = "error" })
        if type(sState.error) == "string" and sState.error ~= "" then
          errNode = ui.label({
            text = sState.error,
            fontSize = 10,
            color = "error",
            maxLines = 2,
          })
        end
      end
    end

    local iconNode
    local resolvedIcon = (step.type == "launch") and resolveAppIcon(step.desktop or "") or nil
    if resolvedIcon then
      iconNode = ui.image({ path = resolvedIcon, width = 20, height = 20, radius = 4 })
    else
      iconNode = ui.glyph({ name = glyphName, size = 16, color = "on_surface_variant" })
    end

    local infoColChildren = {
      ui.row({ gap = 6, align = "center" }, {
        badgeNode(tag, pillBg, pillFg),
        ui.label({
          text = titleText,
          fontSize = 12,
          fontWeight = "semibold",
          color = "on_surface",
          flexGrow = 1,
          maxLines = 1,
        }),
        statusNode,
      }),
    }
    if #subParts > 0 then
      table.insert(
        infoColChildren,
        ui.label({
          text = table.concat(subParts, " · "),
          fontSize = 10,
          color = "on_surface_variant",
          maxLines = 1,
        })
      )
    end
    if errNode then
      table.insert(infoColChildren, errNode)
    end

    table.insert(
      stepCards,
      ui.row({
        key = "step:" .. tostring(idx),
        paddingH = 10,
        paddingV = 7,
        radius = 8,
        gap = 8,
        align = "center",
        fill = (step.type == "launch" and step.parallel) and "primary_container/0.25" or "surface_container_low",
        border = (sState and sState.state == "failed") and "error" or "outline_variant/0.25",
        borderWidth = 1,
      }, {
        ui.label({
          text = string.format("%02d", idx),
          fontSize = 10,
          color = "on_surface_variant",
          width = 16,
        }),
        iconNode,
        ui.column({ flexGrow = 1, gap = 2 }, infoColChildren),
        ui.row({ gap = 2, align = "center" }, {
          ui.button({
            glyph = "player-play",
            variant = "ghost",
            controlSize = "sm",
            tooltip = "Test this step",
            onClick = function()
              noctalia.state.set("run_request", {
                action = "test_step",
                step = Store.deepCopy(step),
                ts = noctalia.nowMs(),
              })
            end,
          }),
          ui.button({
            glyph = "arrow-up",
            variant = "ghost",
            controlSize = "sm",
            enabled = idx > 1,
            tooltip = "Move up",
            onClick = function()
              if idx > 1 then
                wf.steps[idx], wf.steps[idx - 1] = wf.steps[idx - 1], wf.steps[idx]
                persistConfig()
                render()
              end
            end,
          }),
          ui.button({
            glyph = "arrow-down",
            variant = "ghost",
            controlSize = "sm",
            enabled = idx < #steps,
            tooltip = "Move down",
            onClick = function()
              if idx < #steps then
                wf.steps[idx], wf.steps[idx + 1] = wf.steps[idx + 1], wf.steps[idx]
                persistConfig()
                render()
              end
            end,
          }),
          ui.button({
            glyph = "edit",
            variant = "ghost",
            controlSize = "sm",
            tooltip = "Edit step",
            onClick = function()
              openStepEditor(idx, step)
            end,
          }),
          ui.button({
            glyph = "trash",
            variant = "ghost",
            controlSize = "sm",
            tooltip = "Delete step",
            onClick = function()
              table.remove(wf.steps, idx)
              persistConfig()
              render()
            end,
          }),
        }),
      })
    )
  end

  local pipelineBody
  if #stepCards == 0 then
    pipelineBody = ui.column({
      flexGrow = 1,
      align = "center",
      justify = "center",
      gap = 10,
      padding = 20,
    }, {
      ui.glyph({ name = "rocket", size = 32, color = "on_surface_variant" }),
      ui.label({
        text = noctalia.tr("panel.empty_steps"),
        fontSize = 12,
        color = "on_surface_variant",
        textAlign = "center",
      }),
      ui.button({
        text = noctalia.tr("panel.add_step"),
        glyph = "plus",
        variant = "primary",
        controlSize = "sm",
        onClick = function()
          appSearchQuery = ""
          switchView("add_step")
        end,
      }),
    })
  else
    pipelineBody = ui.scroll({
      flexGrow = 1,
      gap = 6,
      align = "stretch",
    }, stepCards)
  end

  local rightChildren = {
    ui.row({ height = 34, gap = 6, align = "center" }, {
      ui.button({
        text = isRunning and noctalia.tr("panel.stop") or noctalia.tr("panel.run"),
        glyph = isRunning and "player-stop" or "player-play",
        variant = isRunning and "destructive" or "primary",
        controlSize = "sm",
        onClick = function()
          if isRunning then
            noctalia.state.set("run_request", { action = "cancel", ts = noctalia.nowMs() })
          else
            noctalia.state.set("run_request", {
              action = "run",
              workflow = selectedWorkflow,
              ts = noctalia.nowMs(),
            })
          end
        end,
      }),
      ui.button({
        text = isDefaultSelected and noctalia.tr("panel.default_badge") or noctalia.tr("panel.set_default"),
        glyph = isDefaultSelected and "star-filled" or "star",
        variant = isDefaultSelected and "secondary" or "outline",
        controlSize = "sm",
        onClick = function()
          config.active_workflow = selectedWorkflow
          persistConfig()
          render()
        end,
      }),
      ui.button({
        text = policyStop and noctalia.tr("panel.policy_stop") or noctalia.tr("panel.policy_continue"),
        variant = "outline",
        controlSize = "sm",
        tooltip = "Toggle failure policy between Continue and Stop on Error",
        onClick = function()
          if wf then
            wf.on_error = policyStop and "continue" or "stop"
            persistConfig()
            render()
          end
        end,
      }),
      ui.spacer({ flexGrow = 1 }),
      ui.button({
        text = noctalia.tr("panel.add_step"),
        glyph = "plus",
        variant = "secondary",
        controlSize = "sm",
        onClick = function()
          appSearchQuery = ""
          switchView("add_step")
        end,
      }),
    }),
  }

  if statusForWf then
    local total = math.max(1, tonumber(statusForWf.total_steps) or 1)
    local cur = tonumber(statusForWf.current_step) or 0
    local ratio = math.min(1, math.max(0, cur / total))
    local fillRole = statusForWf.run_state == "completed_with_errors" and "error" or "primary"
    table.insert(
      rightChildren,
      ui.column({
        paddingH = 10,
        paddingV = 6,
        radius = 8,
        gap = 4,
        fill = "surface_container",
        align = "stretch",
      }, {
        ui.row({ justify = "space_between", align = "center" }, {
          ui.label({
            text = statusForWf.step_description or "",
            fontSize = 11,
            fontWeight = "medium",
            color = "on_surface",
            maxLines = 1,
            flexGrow = 1,
          }),
          ui.label({
            text = string.format("%d/%d", cur, statusForWf.total_steps or 0),
            fontSize = 11,
            color = "on_surface_variant",
          }),
        }),
        ui.progress({
          height = 5,
          progress = ratio,
          fill = fillRole,
          track = "surface_container_highest",
          radius = 3,
        }),
      })
    )
  end

  table.insert(rightChildren, pipelineBody)

  local rightPane = ui.column({
    flexGrow = 1,
    gap = 8,
    align = "stretch",
  }, rightChildren)

  panel.render(ui.column({
    key = "view:main",
    padding = 14,
    gap = 12,
    flexGrow = 1,
    align = "stretch",
  }, {
    buildHeader(selectedWorkflow .. " · " .. tostring(#steps) .. " steps", false),
    ui.separator({}),
    ui.row({ flexGrow = 1, gap = 12, align = "stretch" }, {
      sidebar,
      ui.separator({ orientation = "vertical" }),
      rightPane,
    }),
  }))
end

-- ── New Workflow & Preset Picker View ────────────────────────────────────────

local function renderNewWorkflowView()
  local presetCards = {}
  for _, pName in ipairs(Store.presetNames()) do
    local preset = Store.presetWorkflow(pName)
    table.insert(
      presetCards,
      ui.row({
        key = "preset:" .. pName,
        padding = 10,
        radius = 8,
        gap = 10,
        align = "center",
        fill = "surface_container_low",
        border = "outline_variant/0.3",
        borderWidth = 1,
        onClick = function()
          if preset then
            if config.workflows[preset.name] ~= nil then
              noctalia.notify("Hyprlaunch", string.format("Workflow '%s' already exists.", preset.name))
            else
              config.workflows[preset.name] = preset
              persistConfig()
            end
            selectedWorkflow = preset.name
            switchView("main")
          end
        end,
      }, {
        ui.glyph({ name = "rocket", size = 18, color = "primary" }),
        ui.column({ flexGrow = 1, gap = 2 }, {
          ui.label({ text = pName, fontSize = 13, fontWeight = "bold", color = "on_surface" }),
          ui.label({
            text = (preset and preset.description or "") .. " · " .. tostring(preset and #preset.steps or 0) .. " steps",
            fontSize = 11,
            color = "on_surface_variant",
          }),
        }),
        ui.glyph({ name = "chevron-right", size = 16, color = "on_surface_variant" }),
      })
    )
  end

  local newWfChildren = {
    buildHeader("Create a blank workflow or start from a template", true),
    ui.separator({}),
    ui.row({ height = 38, gap = 8, align = "center" }, {
      ui.input({
        key = "new_wf_input:" .. tostring(viewNonce),
        flexGrow = 1,
        placeholder = "Enter new workflow name...",
        value = promptValue,
        focus = true,
        controlSize = "md",
        onChange = function(v)
          promptValue = v
          promptError = nil
        end,
        onSubmit = function(v)
          promptValue = v
          promptKind = "new"
          submitPrompt()
        end,
      }),
      ui.button({
        text = "Create Blank",
        glyph = "plus",
        variant = "primary",
        controlSize = "md",
        onClick = function()
          promptKind = "new"
          submitPrompt()
        end,
      }),
    }),
  }
  if promptError then
    table.insert(
      newWfChildren,
      ui.label({
        text = promptError,
        fontSize = 11,
        color = "error",
      })
    )
  end
  table.insert(
    newWfChildren,
    ui.label({
      text = "Or pick a starter preset",
      fontSize = 11,
      fontWeight = "bold",
      color = "on_surface_variant",
    })
  )
  table.insert(newWfChildren, ui.scroll({ flexGrow = 1, gap = 8, align = "stretch" }, presetCards))

  panel.render(ui.column({
    key = "view:new_workflow:" .. tostring(viewNonce),
    padding = 14,
    gap = 12,
    flexGrow = 1,
    align = "stretch",
  }, newWfChildren))
end

-- ── Single-Field Prompt View (Rename / Clone / Snapshot) ─────────────────────

local function renderPromptView()
  local subtitle = "Enter workflow name"
  local actionText = noctalia.tr("panel.save")
  if promptKind == "rename" then
    subtitle = "Rename workflow '" .. selectedWorkflow .. "'"
  elseif promptKind == "clone" then
    subtitle = "Duplicate workflow '" .. selectedWorkflow .. "'"
    actionText = "Clone"
  elseif promptKind == "snapshot" then
    subtitle = "Capture currently open Hyprland windows into a new workflow"
    actionText = "Capture"
  end

  local formChildren = {
    ui.input({
      key = "prompt_input:" .. tostring(viewNonce),
      value = promptValue,
      placeholder = "Workflow name",
      focus = true,
      controlSize = "md",
      onChange = function(v)
        promptValue = v
        promptError = nil
      end,
      onSubmit = function(v)
        promptValue = v
        submitPrompt()
      end,
    }),
  }
  if promptError then
    table.insert(
      formChildren,
      ui.label({
        text = promptError,
        fontSize = 11,
        color = "error",
      })
    )
  end
  table.insert(
    formChildren,
    ui.row({ height = 36, gap = 8, align = "center", justify = "end" }, {
      ui.button({
        text = noctalia.tr("panel.cancel"),
        variant = "outline",
        controlSize = "sm",
        height = 32,
        onClick = function()
          switchView("main")
        end,
      }),
      ui.button({
        text = actionText,
        variant = "primary",
        controlSize = "sm",
        height = 32,
        onClick = function()
          submitPrompt()
        end,
      }),
    })
  )

  panel.render(ui.column({
    key = "view:prompt:" .. tostring(viewNonce),
    padding = 14,
    gap = 12,
    flexGrow = 1,
    align = "stretch",
  }, {
    buildHeader(subtitle, true),
    ui.separator({}),
    ui.column({ gap = 12, paddingV = 8, align = "stretch" }, formChildren),
  }))
end

-- ── Add Step & Desktop App Picker Views ──────────────────────────────────────

local function filterDesktopApps(query: string): { any }
  local apps = desktopApps or {}
  local q = Store.trim(query)
  local matched = {}
  for _, app in ipairs(apps) do
    local score: number? = 0
    if q ~= "" then
      local s1 = noctalia.fuzzyScore(q, app.name)
      local s2 = noctalia.fuzzyScore(q, app.filename)
      if s1 and s2 then
        score = math.max(s1, s2)
      else
        score = s1 or s2
      end
    end
    if score ~= nil then
      table.insert(matched, { score = score, app = app })
    end
  end
  if q ~= "" then
    table.sort(matched, function(a, b)
      if a.score ~= b.score then
        return a.score > b.score
      end
      return a.app.name:lower() < b.app.name:lower()
    end)
  end
  return matched
end

local function buildDesktopAppRows(matched: { any }, mode: string): { any }
  if not desktopApps and appsLoading then
    return {
      ui.row({
        padding = 14,
        radius = 8,
        gap = 8,
        align = "center",
        fill = "surface_container_low",
      }, {
        ui.glyph({ name = "loader", size = 16, color = "primary" }),
        ui.label({
          text = "Scanning installed .desktop applications...",
          fontSize = 12,
          color = "on_surface_variant",
        }),
      }),
    }
  end

  if #matched == 0 then
    return {
      ui.row({
        padding = 14,
        radius = 8,
        gap = 8,
        align = "center",
        fill = "surface_container_low",
      }, {
        ui.glyph({ name = "search", size = 16, color = "on_surface_variant" }),
        ui.label({
          text = "No matching .desktop applications found.",
          fontSize = 12,
          color = "on_surface_variant",
        }),
      }),
    }
  end

  local appRows = {}
  local limit = math.min(#matched, 60)
  for i = 1, limit do
    local app = matched[i].app
    local iconKey = app.icon or (app.filename:match("^(.+)%.desktop$") or app.filename)
    local iconPath = cachedAppIconPath(iconKey, 20)
    local iconNode = iconPath and ui.image({ path = iconPath, width = 20, height = 20, radius = 4 })
      or ui.glyph({ name = "app-window", size = 16, color = "primary" })

    local rowChildren = {
      iconNode,
      ui.label({
        text = app.name,
        fontSize = 12,
        fontWeight = "medium",
        color = "on_surface",
        flexGrow = 1,
        maxLines = 1,
      }),
      ui.label({
        text = app.filename,
        fontSize = 10,
        color = "on_surface_variant",
        maxLines = 1,
      }),
    }

    if mode == "add_step" then
      table.insert(
        rowChildren,
        ui.button({
          glyph = "edit",
          variant = "ghost",
          controlSize = "sm",
          tooltip = "Configure workspace and options before adding",
          onClick = function()
            openStepEditor(nil, {
              type = "launch",
              desktop = app.filename,
              silent = false,
              parallel = false,
            }, "desktop")
          end,
        })
      )
    end

    table.insert(
      appRows,
      ui.row({
        key = mode .. ":app:" .. app.filename,
        paddingH = 10,
        paddingV = 6,
        radius = 6,
        gap = 8,
        align = "center",
        fill = "surface_container_low",
        border = "outline_variant/0.2",
        borderWidth = 1,
        onClick = function()
          if mode == "pick_app" then
            if editDraft then
              editDraft.desktop = app.filename
              editDraft.launch_mode = "desktop"
            end
            switchView("edit_step")
          else
            local wf = config.workflows[selectedWorkflow]
            if wf then
              table.insert(wf.steps, {
                type = "launch",
                desktop = app.filename,
                silent = false,
                parallel = false,
              })
              persistConfig()
            end
            switchView("main")
          end
        end,
      }, rowChildren)
    )
  end
  return appRows
end

local function renderAddStepView()
  ensureAppsLoadedAsync(nil)
  local matched = filterDesktopApps(appSearchQuery)
  local appRows = buildDesktopAppRows(matched, "add_step")
  local countLabel = desktopApps and (tostring(#matched) .. " / " .. tostring(#desktopApps) .. " apps") or "Scanning..."

  panel.render(ui.column({
    key = "view:add_step:" .. tostring(viewNonce),
    padding = 14,
    gap = 10,
    flexGrow = 1,
    align = "stretch",
  }, {
    buildHeader("Add a step to '" .. selectedWorkflow .. "'", true),
    ui.separator({}),
    ui.row({ height = 34, gap = 6, align = "center" }, {
      ui.button({
        text = "Custom Cmd",
        glyph = "terminal-2",
        variant = "outline",
        controlSize = "sm",
        tooltip = "Launch a custom binary or shell command as an app step",
        onClick = function()
          openStepEditor(nil, { type = "launch", desktop = "", silent = false, parallel = false }, "command")
        end,
      }),
      ui.button({
        text = "Script",
        glyph = "terminal",
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          openStepEditor(nil, { type = "script", command = "" })
        end,
      }),
      ui.button({
        text = "Wait",
        glyph = "clock",
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          openStepEditor(nil, { type = "wait", ms = 1000 })
        end,
      }),
      ui.button({
        text = "Window",
        glyph = "layout-grid",
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          openStepEditor(nil, { type = "wait_window", class = "", timeout_ms = 15000 })
        end,
      }),
      ui.button({
        text = "Notify",
        glyph = "bell",
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          openStepEditor(nil, { type = "notify", title = "Hyprlaunch", body = "" })
        end,
      }),
      ui.button({
        text = "Dispatch",
        glyph = "bolt",
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          openStepEditor(nil, { type = "dispatch", command = 'hl.dsp.focus({ workspace = "1" })' })
        end,
      }),
    }),
    ui.separator({}),
    ui.row({ height = 26, gap = 8, align = "center", justify = "space_between" }, {
      ui.label({
        text = "Installed Applications (.desktop) · Click to add",
        fontSize = 11,
        fontWeight = "bold",
        color = "on_surface_variant",
      }),
      ui.row({ gap = 6, align = "center" }, {
        ui.label({
          text = countLabel,
          fontSize = 11,
          color = "on_surface_variant",
        }),
        ui.button({
          glyph = "refresh",
          variant = "ghost",
          controlSize = "sm",
          tooltip = "Rescan installed .desktop applications",
          onClick = function()
            ensureAppsLoadedAsync(nil, true)
            render()
          end,
        }),
      }),
    }),
    ui.input({
      key = "app_search:" .. tostring(viewNonce),
      value = appSearchQuery,
      placeholder = noctalia.tr("panel.search_apps"),
      focus = true,
      controlSize = "sm",
      onChange = function(v)
        appSearchQuery = v
        render()
      end,
    }),
    ui.scroll({ flexGrow = 1, gap = 4, align = "stretch" }, appRows),
  }))
end

local function renderPickAppView()
  ensureAppsLoadedAsync(nil)
  local matched = filterDesktopApps(appSearchQuery)
  local appRows = buildDesktopAppRows(matched, "pick_app")

  panel.render(ui.column({
    key = "view:pick_app:" .. tostring(viewNonce),
    padding = 14,
    gap = 10,
    flexGrow = 1,
    align = "stretch",
  }, {
    buildHeader("Choose a .desktop application", true, function()
      switchView("edit_step")
    end),
    ui.separator({}),
    ui.input({
      key = "pick_app_search:" .. tostring(viewNonce),
      value = appSearchQuery,
      placeholder = noctalia.tr("panel.search_apps"),
      focus = true,
      controlSize = "sm",
      onChange = function(v)
        appSearchQuery = v
        render()
      end,
    }),
    ui.scroll({ flexGrow = 1, gap = 4, align = "stretch" }, appRows),
  }))
end

-- ── Step Editor View ─────────────────────────────────────────────────────────

local function fieldRow(labelText: string, control: any)
  return ui.row({ gap = 10, align = "center" }, {
    ui.label({
      text = labelText,
      width = 128,
      fontSize = 12,
      color = "on_surface_variant",
    }),
    control,
  })
end

local function renderEditStepView()
  local d = editDraft
  if not d then
    switchView("main")
    return
  end

  local kPrefix = "edit:" .. tostring(viewNonce) .. ":"
  local fields = {}

  if d.type == "launch" then
    local isDesktopMode = (d.launch_mode ~= "command")
    table.insert(
      fields,
      fieldRow(
        "Launch Mode",
        ui.row({ flexGrow = 1, gap = 6, align = "center" }, {
          ui.button({
            text = "Desktop App (.desktop)",
            glyph = "app-window",
            variant = isDesktopMode and "primary" or "outline",
            controlSize = "sm",
            height = 30,
            onClick = function()
              d.launch_mode = "desktop"
              render()
            end,
          }),
          ui.button({
            text = "Custom Command",
            glyph = "terminal-2",
            variant = (not isDesktopMode) and "primary" or "outline",
            controlSize = "sm",
            height = 30,
            onClick = function()
              d.launch_mode = "command"
              render()
            end,
          }),
        })
      )
    )
    if isDesktopMode then
      table.insert(
        fields,
        fieldRow(
          "Desktop App",
          ui.row({ flexGrow = 1, gap = 6, align = "center" }, {
            ui.input({
              key = kPrefix .. "desktop",
              flexGrow = 1,
              value = d.desktop,
              placeholder = "Click 'Browse' or enter foo.desktop",
              controlSize = "sm",
              onChange = function(v)
                d.desktop = v
              end,
            }),
            ui.button({
              text = "Browse",
              glyph = "search",
              variant = "secondary",
              controlSize = "sm",
              height = 30,
              onClick = function()
                appSearchQuery = ""
                ensureAppsLoadedAsync(nil)
                switchView("pick_app")
              end,
            }),
          })
        )
      )
    else
      table.insert(
        fields,
        fieldRow(
          "Command",
          ui.input({
            key = kPrefix .. "cmd_launch",
            flexGrow = 1,
            value = d.desktop,
            placeholder = "e.g. kitty --class dev or /usr/bin/my-tool",
            focus = true,
            controlSize = "sm",
            onChange = function(v)
              d.desktop = v
            end,
          })
        )
      )
    end
    table.insert(
      fields,
      fieldRow(
        "Workspace",
        ui.input({
          key = kPrefix .. "workspace",
          flexGrow = 1,
          value = d.workspace,
          placeholder = "Optional (e.g. 1, 2, special:magic)",
          controlSize = "sm",
          onChange = function(v)
            d.workspace = v
          end,
        })
      )
    )
    table.insert(
      fields,
      fieldRow(
        "Monitor Rule",
        ui.select({
          key = kPrefix .. "monitor",
          flexGrow = 1,
          options = editMonitorOptions,
          selectedIndex = editMonitorIndex,
          controlSize = "sm",
          onChange = function(idxStr)
            editMonitorIndex = tonumber(idxStr) or 0
            render()
          end,
        })
      )
    )
    if editMonitorIndex > 0 then
      table.insert(
        fields,
        fieldRow(
          "WS Connected",
          ui.input({
            key = kPrefix .. "ws_true",
            flexGrow = 1,
            value = d.ws_true,
            placeholder = "Workspace when monitor is attached",
            controlSize = "sm",
            onChange = function(v)
              d.ws_true = v
            end,
          })
        )
      )
      table.insert(
        fields,
        fieldRow(
          "WS Fallback",
          ui.input({
            key = kPrefix .. "ws_false",
            flexGrow = 1,
            value = d.ws_false,
            placeholder = "Workspace when monitor is absent",
            controlSize = "sm",
            onChange = function(v)
              d.ws_false = v
            end,
          })
        )
      )
    end
    table.insert(
      fields,
      ui.row({
        paddingH = 12,
        paddingV = 8,
        radius = 8,
        fill = "surface_container_low",
        border = "outline_variant/0.25",
        borderWidth = 1,
        align = "center",
        justify = "space_between",
      }, {
        ui.row({ gap = 8, align = "center" }, {
          ui.label({ text = "Silent", fontSize = 12, color = "on_surface" }),
          ui.toggle({
            key = kPrefix .. "silent",
            checked = d.silent,
            onChange = function(v)
              d.silent = (v == "true")
              render()
            end,
          }),
        }),
        ui.row({ gap = 8, align = "center" }, {
          ui.label({ text = "Terminal", fontSize = 12, color = "on_surface" }),
          ui.toggle({
            key = kPrefix .. "terminal",
            checked = d.terminal,
            onChange = function(v)
              d.terminal = (v == "true")
              render()
            end,
          }),
        }),
        ui.row({ gap = 8, align = "center" }, {
          ui.label({ text = "Parallel", fontSize = 12, color = "on_surface" }),
          ui.toggle({
            key = kPrefix .. "parallel",
            checked = d.parallel,
            onChange = function(v)
              d.parallel = (v == "true")
              render()
            end,
          }),
        }),
      })
    )
  elseif d.type == "script" then
    table.insert(
      fields,
      fieldRow(
        "Command",
        ui.input({
          key = kPrefix .. "cmd",
          flexGrow = 1,
          value = d.command,
          placeholder = "Shell command or script path",
          focus = true,
          controlSize = "sm",
          onChange = function(v)
            d.command = v
          end,
        })
      )
    )
    table.insert(
      fields,
      fieldRow(
        "Working Dir",
        ui.input({
          key = kPrefix .. "dir",
          flexGrow = 1,
          value = d.dir,
          placeholder = "Optional directory (e.g. ~/Projects)",
          controlSize = "sm",
          onChange = function(v)
            d.dir = v
          end,
        })
      )
    )
    table.insert(
      fields,
      fieldRow(
        "Run in Terminal",
        ui.toggle({
          key = kPrefix .. "script_term",
          checked = d.terminal,
          onChange = function(v)
            d.terminal = (v == "true")
            render()
          end,
        })
      )
    )
  elseif d.type == "wait" then
    table.insert(
      fields,
      fieldRow(
        "Duration (ms)",
        ui.input({
          key = kPrefix .. "ms",
          flexGrow = 1,
          value = d.ms,
          placeholder = "1000",
          focus = true,
          controlSize = "sm",
          onChange = function(v)
            d.ms = v
          end,
        })
      )
    )
  elseif d.type == "wait_window" then
    table.insert(
      fields,
      fieldRow(
        "Window Class",
        ui.input({
          key = kPrefix .. "class",
          flexGrow = 1,
          value = d.class,
          placeholder = "e.g. kitty or app.liten.Gram",
          focus = true,
          controlSize = "sm",
          onChange = function(v)
            d.class = v
          end,
        })
      )
    )
    table.insert(
      fields,
      fieldRow(
        "Timeout (ms)",
        ui.input({
          key = kPrefix .. "timeout",
          flexGrow = 1,
          value = d.timeout_ms,
          placeholder = "15000",
          controlSize = "sm",
          onChange = function(v)
            d.timeout_ms = v
          end,
        })
      )
    )
  elseif d.type == "notify" then
    table.insert(
      fields,
      fieldRow(
        "Title",
        ui.input({
          key = kPrefix .. "title",
          flexGrow = 1,
          value = d.title,
          placeholder = "Notification title",
          focus = true,
          controlSize = "sm",
          onChange = function(v)
            d.title = v
          end,
        })
      )
    )
    table.insert(
      fields,
      fieldRow(
        "Message",
        ui.input({
          key = kPrefix .. "body",
          flexGrow = 1,
          value = d.body,
          placeholder = "Notification body",
          controlSize = "sm",
          onChange = function(v)
            d.body = v
          end,
        })
      )
    )
  elseif d.type == "dispatch" then
    table.insert(
      fields,
      fieldRow(
        "Hyprland Cmd",
        ui.input({
          key = kPrefix .. "dispatch",
          flexGrow = 1,
          value = d.command,
          placeholder = 'hl.dsp.focus({ workspace = "2" }) or workspace 2',
          focus = true,
          controlSize = "sm",
          onChange = function(v)
            d.command = v
          end,
        })
      )
    )
  end

  -- Guard conditions section (shared across all step types).
  table.insert(fields, ui.separator({}))
  table.insert(
    fields,
    ui.label({
      text = "Optional Guard Conditions",
      fontSize = 11,
      fontWeight = "bold",
      color = "on_surface_variant",
    })
  )
  table.insert(
    fields,
    fieldRow(
      "Power Source",
      ui.select({
        key = kPrefix .. "battery",
        flexGrow = 1,
        options = { "Any power source", "Battery only", "AC power only" },
        selectedIndex = editBatteryIndex,
        controlSize = "sm",
        onChange = function(idxStr)
          editBatteryIndex = tonumber(idxStr) or 0
          render()
        end,
      })
    )
  )
  table.insert(
    fields,
    fieldRow(
      "Skip If Running",
      ui.input({
        key = kPrefix .. "proc",
        flexGrow = 1,
        value = d.if_process,
        placeholder = "Process name (optional)",
        controlSize = "sm",
        onChange = function(v)
          d.if_process = v
        end,
      })
    )
  )
  table.insert(
    fields,
    fieldRow(
      "Time Window",
      ui.input({
        key = kPrefix .. "time",
        flexGrow = 1,
        value = d.if_time,
        placeholder = "after 09:00 | before 18:00 | between 09:00-18:00",
        controlSize = "sm",
        onChange = function(v)
          d.if_time = v
        end,
      })
    )
  )

  local titleText = editStepIndex and ("Edit Step #" .. tostring(editStepIndex)) or "New Step"
  panel.render(ui.column({
    key = "view:edit_step:" .. tostring(viewNonce),
    padding = 14,
    gap = 10,
    flexGrow = 1,
    align = "stretch",
  }, {
    buildHeader(titleText .. " (" .. tostring(d.type) .. ")", true),
    ui.separator({}),
    ui.scroll({
      key = kPrefix .. "scroll",
      flexGrow = 1,
      gap = 10,
      paddingH = 2,
      paddingV = 2,
      align = "stretch",
    }, fields),
    ui.separator({}),
    ui.row({
      key = kPrefix .. "footer",
      height = 36,
      gap = 8,
      align = "center",
      justify = "end",
    }, {
      ui.button({
        text = noctalia.tr("panel.cancel"),
        variant = "outline",
        controlSize = "sm",
        height = 32,
        onClick = function()
          switchView("main")
        end,
      }),
      ui.button({
        text = noctalia.tr("panel.save"),
        glyph = "check",
        variant = "primary",
        controlSize = "sm",
        height = 32,
        onClick = function()
          saveStepEditor()
        end,
      }),
    }),
  }))
end

-- ── Health Diagnostics View ──────────────────────────────────────────────────

local function renderHealthView()
  local rows = {}
  if #healthReports == 0 then
    table.insert(
      rows,
      ui.row({
        padding = 14,
        radius = 8,
        gap = 10,
        align = "center",
        fill = "primary_container/0.35",
      }, {
        ui.glyph({ name = "check", size = 20, color = "primary" }),
        ui.label({
          text = "All checks passed. No configuration issues found.",
          fontSize = 13,
          fontWeight = "semibold",
          color = "on_surface",
        }),
      })
    )
  else
    for i, msg in ipairs(healthReports) do
      table.insert(
        rows,
        ui.row({
          key = "health:" .. tostring(i),
          padding = 10,
          radius = 8,
          gap = 8,
          align = "center",
          fill = "error_container/0.35",
        }, {
          ui.glyph({ name = "alert-triangle", size = 16, color = "error" }),
          ui.label({
            text = msg,
            fontSize = 12,
            color = "on_surface",
            flexGrow = 1,
          }),
        })
      )
    end
  end

  panel.render(ui.column({
    key = "view:health:" .. tostring(viewNonce),
    padding = 14,
    gap = 12,
    flexGrow = 1,
    align = "stretch",
  }, {
    buildHeader("Health diagnostics for '" .. selectedWorkflow .. "'", true),
    ui.separator({}),
    ui.scroll({ flexGrow = 1, gap = 8, align = "stretch" }, rows),
  }))
end

-- ── Config Error View ────────────────────────────────────────────────────────

local function renderConfigErrorView()
  panel.render(ui.column({
    key = "view:config_error:" .. tostring(viewNonce),
    padding = 14,
    gap = 12,
    flexGrow = 1,
    align = "stretch",
  }, {
    ui.row({ gap = 8, align = "center" }, {
      ui.row({
        padding = 6,
        radius = 8,
        fill = "error_container",
        align = "center",
        justify = "center",
      }, {
        ui.glyph({ name = "alert-triangle", size = 18, color = "on_error_container" }),
      }),
      ui.column({ flexGrow = 1, gap = 1 }, {
        ui.label({
          text = noctalia.tr("panel.title"),
          fontSize = 15,
          fontWeight = "bold",
          color = "on_surface",
        }),
        ui.label({
          text = "Configuration could not be loaded",
          fontSize = 11,
          color = "error",
        }),
      }),
      ui.button({
        glyph = "x",
        variant = "ghost",
        controlSize = "sm",
        tooltip = "Close",
        onClick = function()
          panel.close()
        end,
      }),
    }),
    ui.separator({}),
    ui.column({
      padding = 14,
      radius = 8,
      gap = 8,
      fill = "error_container/0.35",
      align = "stretch",
    }, {
      ui.label({
        text = configError or "Failed to load Hyprlaunch config.",
        fontSize = 12,
        fontWeight = "semibold",
        color = "on_surface",
      }),
      ui.label({
        text = "Hyprlaunch left the file untouched so your data is not overwritten. Fix or remove the file, or update config_path in Settings, then click Reload.",
        fontSize = 11,
        color = "on_surface_variant",
      }),
    }),
    ui.row({ height = 36, gap = 8, align = "center", justify = "end" }, {
      ui.button({
        text = "Settings",
        glyph = "settings",
        variant = "outline",
        controlSize = "sm",
        height = 32,
        onClick = function()
          noctalia.openSettings()
        end,
      }),
      ui.button({
        text = "Reload",
        glyph = "refresh",
        variant = "primary",
        controlSize = "sm",
        height = 32,
        onClick = function()
          config, configError = Store.loadConfig()
          ensureSelectedWorkflow()
          currentView = "main"
          viewNonce = viewNonce + 1
          render()
        end,
      }),
    }),
  }))
end

-- ── Root Render Dispatcher & Lifecycle ───────────────────────────────────────

render = function()
  if not panelOpen then
    return
  end
  if configError ~= nil or not config then
    renderConfigErrorView()
    return
  end
  if currentView == "new_workflow" then
    renderNewWorkflowView()
  elseif currentView == "prompt" then
    renderPromptView()
  elseif currentView == "add_step" then
    renderAddStepView()
  elseif currentView == "pick_app" then
    renderPickAppView()
  elseif currentView == "edit_step" then
    renderEditStepView()
  elseif currentView == "health" then
    renderHealthView()
  else
    renderMainView()
  end
end

noctalia.state.watch("run_status", function(status)
  runStatus = status
  if panelOpen and currentView == "main" then
    render()
  end
end)

noctalia.state.watch("config_rev", function(_)
  config, configError = Store.loadConfig()
  ensureSelectedWorkflow()
  if panelOpen and (currentView == "main" or configError ~= nil) then
    render()
  end
end)

function onOpen()
  panelOpen = true
  config, configError = Store.loadConfig()
  ensureSelectedWorkflow()
  runStatus = noctalia.state.get("run_status")
  currentView = "main"
  confirmDeleteWf = false
  promptError = nil
  ensureAppsLoadedAsync(nil)
  render()
end

function onClose()
  panelOpen = false
end
