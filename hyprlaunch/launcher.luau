--!nonstrict
-- Noctalia launcher provider (/wf): fuzzy-search and run Hyprlaunch workflows.

local Store = require("./lib/store.luau")

function onQuery(query: string)
  local cfg, cfgErr = Store.loadConfig()
  if not cfg then
    launcher.setResults(query, {
      {
        id = "__open_manager__",
        title = noctalia.tr("launcher.config_error_title"),
        subtitle = cfgErr or "Failed to load Hyprlaunch config",
        glyph = "alert-triangle",
      },
    })
    return
  end
  local names = Store.sortedWorkflowNames(cfg)
  local q = Store.trim(query)
  local results = {}

  for _, name in ipairs(names) do
    local wf = cfg.workflows[name]
    local desc = (wf and wf.description) or ""
    local score: number? = 0
    if q ~= "" then
      local s1 = noctalia.fuzzyScore(q, name)
      local s2 = desc ~= "" and noctalia.fuzzyScore(q, desc) or nil
      if s1 and s2 then
        score = math.max(s1, s2)
      else
        score = s1 or s2
      end
    end

    if score ~= nil then
      local stepCount = wf and wf.steps and #wf.steps or 0
      local isActive = (name == cfg.active_workflow)
      local policy = (wf and wf.on_error == "stop") and " · stop on error" or ""
      local subtitle = string.format("%d %s%s", stepCount, noctalia.tr("launcher.steps_suffix"), policy)
      if desc ~= "" then
        subtitle = desc .. " · " .. subtitle
      end
      table.insert(results, {
        id = name,
        title = name,
        subtitle = subtitle,
        glyph = isActive and "star-filled" or "rocket",
        badge = isActive and noctalia.tr("launcher.active_badge") or nil,
        score = score + (isActive and 10 or 0),
      })
    end
  end

  if #results == 0 then
    table.insert(results, {
      id = "__open_manager__",
      title = noctalia.tr("launcher.empty_title"),
      subtitle = noctalia.tr("launcher.empty_subtitle"),
      glyph = "settings",
    })
  end

  launcher.setResults(query, results)
end

function onActivate(id: string)
  if id == "__open_manager__" then
    noctalia.togglePanel("lehkost16/hyprlaunch:manager")
    return
  end
  noctalia.state.set("run_request", {
    action = "run",
    workflow = id,
    ts = noctalia.nowMs(),
  })
end
