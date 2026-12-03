-- Host modules are explicitly injected by widget.luau. Watches never render or read geometry.
local View = {}

function View.new(host, bar, ui, modules)
    local Model, Settings, Layout = modules.Model, modules.Settings, modules.Layout
    local Actions, Presentation = modules.Actions, modules.Presentation
    local cache = Presentation.newCache(256)
    local current, pending, hasPending = nil, nil, false
    local epoch, sequence = nil, nil
    local dirty, bootstrapped = true, false
    local now = 0
    local output, orientation, configKey, config
    local lastSignature, lastError, lastPage
    local lastStructureToken
    local plan, planKey, anchor, previousFocus
    local hovered = {}
    local notified = false
    local resetPending = false
    local watchGeneration = 0
    local hoverGeneration = 0
    local hoverRevision = 0
    local phases = modules.Phase and modules.Phase.new(host) or nil
    local actions = Actions.new(host, Model, {onDirty = function() dirty = true end})
    local self = {}

    local function settingsKey(s)
        return table.concat({s.max_width, s.item_width, s.item_gap, s.workspace_gap,
            s.min_title_width, s.workspace_label_mode}, ":")
    end

    local productionKey = modules.productionSettings and settingsKey(modules.productionSettings) or nil

    local function store(snapshot)
        -- Accept only the shared snapshot contract, retaining watermarks through null resets.
        if snapshot == nil then
            pending = nil; hasPending = true; resetPending = true; dirty = true
            return
        end
        if not Presentation.validSnapshot(snapshot) then return end
        if epoch and (snapshot.epoch < epoch or
            (snapshot.epoch == epoch and snapshot.sequence <= sequence)) then return end
        if epoch == nil or snapshot.epoch ~= epoch or snapshot.status ~= "ready"
            or (current ~= nil and snapshot.compositor ~= current.compositor) then resetPending = true end
        epoch, sequence = snapshot.epoch, snapshot.sequence
        pending = snapshot; hasPending = true; dirty = true
    end

    local function resetCaches()
        cache:clear()
        plan, planKey, anchor, previousFocus = nil, nil, nil, nil
        hovered = {}
        hoverGeneration += 1
        hoverRevision += 1
        lastSignature, lastPage = nil, nil
        lastStructureToken = nil
        actions.reset(epoch or 0)
    end

    local function cached(kind, key, signature, factory)
        return cache:get(kind, key, signature, factory)
    end

    local function statusTree(text, width, height)
        return ui.row({key = "taskbar", width = width, height = height or 32,
            paddingH = 0, paddingV = 0, gap = 0, align = "center"}, {
            ui.label({key = "status", text = text, width = width, maxWidth = width,
                height = height, maxLines = 1, color = "on_surface"}),
        })
    end

    local function groupsFor()
        if phases then phases.mark("widget_grouping") end
        local result = cached("groups", "current", tostring(current.structureRevision) .. ":" .. output, function()
            if phases then phases.count("grouping") end
            return Model.groups(current, output)
        end)
        if phases then phases.stop() end
        return result
    end

    local function focused()
        for _, window in pairs(current.windows) do
            if window.is_focused then return window.id end
        end
        return nil
    end

    local function ensurePlan()
        local focus = focused()
        local changedFocus = focus ~= previousFocus
        local key = tostring(current.structureRevision) .. ":" .. output .. ":" .. configKey
        if not plan or key ~= planKey then
            local first = plan == nil
            local groups = groupsFor()
            if phases then phases.mark("widget_layout") end
            if phases then phases.count("layout") end
            plan = Layout.plan(groups, config, changedFocus and nil or anchor,
                (first or changedFocus) and focus or nil)
            if phases then phases.stop() end
            planKey = key
        elseif changedFocus and focus ~= nil then
            if phases then
                phases.mark("widget_layout")
                phases.count("layout")
            end
            for index, page in ipairs(plan.pages) do
                local found = false
                for _, group in ipairs(page.groups) do
                    for _, window in ipairs(group.windows) do if window.id == focus then found = true end end
                end
                if found then plan = Layout.page(plan, index); break end
            end
            if phases then phases.stop() end
        end
        previousFocus = focus
        anchor = plan.anchor
    end

    local function iconFor(window, foreground)
        local app = window.app_id or ""
        local path = cached("icons", app .. ":20", app, function()
            -- The host also accepts file paths; window metadata must supply only an app ID.
            if app == "" or app == "." or app == ".."
                or string.find(app, "/", 1, true) or string.find(app, "\\", 1, true)
                or string.find(app, "[%z\1-\31\127]") then return nil end
            local value = host.appIconPath(app, 20)
            return type(value) == "string" and value ~= "" and value or nil
        end)
        local signature = (path or "") .. ":" .. foreground
        return cached("iconNodes", Model.idString(window.id), signature, function()
            if path then return ui.image({key = "icon", path = path, width = 20, height = 20, fit = "contain"}) end
            return ui.label({key = "icon", text = "◇", width = 20, maxWidth = 20, height = 20,
                maxLines = 1, color = foreground})
        end)
    end

    local function windowRow(window, workspace)
        local id = Model.idString(window.id)
        local remembered = not window.is_focused and workspace.active_window_id == window.id
        local isHovered = hovered[id] == true
        local foreground = window.is_focused and "on_primary" or (isHovered and "on_tertiary" or "on_surface")
        local signature = table.concat({window.revision, tostring(remembered), tostring(isHovered), plan.itemWidth,
            plan.titleWidth, output}, ":")
        return cached("windowRows", id, signature, function()
            local clickCallback = cached("windowCallbacks", id, output, function()
                return actions.bindWindow(window.id, output, epoch)
            end)
            local hoverCallback = cached("hoverCallbacks", id, table.concat({hoverGeneration, output, tostring(epoch), tostring(window.workspace_id)}, ":"), function()
                local callbackGeneration = hoverGeneration
                local callbackOutput = output
                local callbackEpoch = epoch
                local callbackWindowId = window.id
                local callbackWorkspaceId = window.workspace_id
                return function(state, key)
                    -- Noctalia delivers onHover as string state plus the node key.
                    -- Keep this callback output-free: the next normal update owns all reads/rendering.
                    if callbackGeneration ~= hoverGeneration or callbackOutput ~= output
                        or callbackEpoch ~= epoch or not current or current.status ~= "ready" then return end
                    local liveWindow = current.windows[Model.idString(callbackWindowId)]
                    if not liveWindow or liveWindow.workspace_id ~= callbackWorkspaceId then return end
                    if key ~= "window:" .. id then return end
                    if state == "true" then
                        if hovered[id] == true then return end
                        hovered[id] = true
                    elseif state == "false" and hovered[id] == true then
                        hovered[id] = nil
                    else
                        return
                    end
                    hoverRevision += 1
                    dirty = true
                end
            end)
            local children = {iconFor(window, foreground)}
            if plan.mode == "text" then
                children[2] = ui.label({key = "title", text = Presentation.windowTitle(window),
                    width = plan.titleWidth, maxWidth = plan.titleWidth, maxLines = 1, color = foreground})
            end
            return ui.row({key = "window:" .. id, width = plan.itemWidth, height = 28,
                paddingH = 6, paddingV = 0, gap = plan.mode == "text" and 4 or 0,
                align = "center", radius = 14,
                fill = window.is_focused and "primary" or (isHovered and "tertiary" or "on_surface/0.10"),
                border = isHovered and "tertiary" or (window.is_focused and "on_surface/0.35"
                    or (remembered and "secondary" or "on_surface/0.35")),
                borderWidth = isHovered and 1 or (window.is_focused and 0 or (remembered and 2 or 0)),
                onClick = clickCallback, onHover = hoverCallback}, children)
        end)
    end

    local function workspaceRow(pageGroup)
        local id = Model.idString(pageGroup.id)
        local workspace = current.workspaces[id]
        local signatureParts = {workspace.revision, plan.itemWidth, plan.titleWidth, plan.labelWidth, configKey,
            output}
        local windows = {}
        for _, record in ipairs(pageGroup.windows) do
            local window = current.windows[Model.idString(record.id)]
            if window then
                windows[#windows + 1] = window
                signatureParts[#signatureParts + 1] = Model.idString(window.id) .. "=" .. window.revision
                    .. "@" .. tostring(hovered[Model.idString(window.id)] == true)
            end
        end
        local signature = table.concat(signatureParts, ":")
        return cached("workspaceRows", id, signature, function()
            local callback = cached("workspaceCallbacks", id, output, function()
                return actions.bindWorkspace(workspace.id, output, epoch)
            end)
            local intrinsicInitial = config.workspace_label_mode == "initial"
            local label = cached("workspaceLabels", id, table.concat({workspace.revision, plan.labelWidth,
                configKey, tostring(intrinsicInitial)}, ":"), function()
                local labelProps = {key = "index", text = Presentation.workspaceLabel(workspace, config),
                    maxLines = 1, textAlign = "end",
                    color = workspace.is_focused and "primary" or "secondary"}
                local labelWrapperProps = {key = "workspace-label", height = 28,
                    paddingH = 0, paddingV = 0, gap = 0, align = "center", onClick = callback}
                if not intrinsicInitial then
                    labelProps.width = plan.labelWidth
                    labelProps.maxWidth = plan.labelWidth
                    labelWrapperProps.width = plan.labelWidth
                end
                return ui.row(labelWrapperProps, {ui.label(labelProps)})
            end)
            local children = {label}
            -- Initial labels are intrinsic; give them a small window-side breathing room.
            local labelWindowGap = config.workspace_label_mode == "initial"
                and Layout.GEOMETRY.initialLabelWindowGap or Layout.GEOMETRY.labelWindowGap
            if #windows > 0 then
                children[#children + 1] = ui.row({key = "label-gap", width = labelWindowGap, height = 28}, {})
                for index, window in ipairs(windows) do
                    if index > 1 then children[#children + 1] = ui.row({key = "gap:" .. index,
                        width = config.item_gap, height = 28}, {}) end
                    children[#children + 1] = windowRow(window, workspace)
                end
            end
            local width = 2 * Layout.GEOMETRY.workspacePaddingH + plan.labelWidth
            if #windows > 0 then
                width += labelWindowGap + #windows * plan.itemWidth
                    + (#windows - 1) * config.item_gap
            end
            local workspaceProps = {key = "workspace:" .. id, height = 32,
                paddingH = Layout.GEOMETRY.workspacePaddingH, paddingV = 2, gap = 0, align = "center", radius = 16,
                fill = "surface", border = workspace.is_active and "primary" or "on_surface/0.35",
                borderWidth = 1}
            if not intrinsicInitial then workspaceProps.width = width end
            return ui.row(workspaceProps, children)
        end)
    end

    local function pageControl(kind)
        local enabled = plan.controls[kind].enabled
        local callback = cached("pageCallbacks", kind, output, function()
            return actions.bindPage(epoch, output, function()
                if not plan then return end
                local nextPlan = Layout.navigate(plan, kind)
                if nextPlan.pageIndex ~= plan.pageIndex then
                    plan = nextPlan; anchor = plan.anchor; dirty = true
                end
            end)
        end)
        return ui.row({key = "page:" .. kind, width = 24, height = 28, gap = 0,
            paddingH = 0, paddingV = 0, align = "center", onClick = enabled and callback or nil}, {
            ui.label({key = "glyph", text = kind == "next" and ">" or "<", width = 24,
                maxWidth = 24, maxLines = 1, color = enabled and "on_surface" or "on_surface/0.35"}),
        })
    end

    local function prune()
        if not cache.prune or not current then return false end
        local structureToken = tostring(current.epoch) .. "\31" .. tostring(current.structureRevision)
        if structureToken == lastStructureToken then return false end
        lastStructureToken = structureToken
        local windows, workspaces = {}, {}
        for id in pairs(current.windows) do windows[id] = true end
        for id in pairs(current.workspaces) do workspaces[id] = true end
        for _, kind in ipairs({"windowRows", "windowCallbacks", "hoverCallbacks", "iconNodes"}) do cache:prune(kind, windows) end
        for _, kind in ipairs({"workspaceRows", "workspaceCallbacks", "workspaceLabels"}) do cache:prune(kind, workspaces) end
        return true
    end

    local function makeTreeInternal(errorText)
        if orientation then
            if not notified then
                notified = true
                host.notify("Unified Taskbar", "This taskbar supports horizontal bars only.")
            end
            return statusTree("↔", 20, 20)
        end
        if type(output) ~= "string" or output == "" then return statusTree(Presentation.OUTPUT_NOTICE, config.max_width) end
        if not current then return statusTree(Presentation.LOADING_NOTICE, config.max_width) end
        local status = Presentation.statusText(current.status, current.compositor)
        if status then return statusTree(status, config.max_width) end
        if errorText then return statusTree(errorText, config.max_width) end
        if plan.diagnostic then return statusTree("Taskbar: layout unavailable", config.max_width) end
        if #plan.groups == 0 then return statusTree(Presentation.EMPTY_NOTICE, config.max_width) end
        local children = {}
        if plan.paginated then
            children[#children + 1] = pageControl("previous")
            children[#children + 1] = ui.row({key = "previous-gap", width = 4, height = 32}, {})
        end
        for index, group in ipairs(plan.groups) do
            if index > 1 then children[#children + 1] = ui.row({key = "workspace-gap:" .. index,
                width = config.workspace_gap, height = 32}, {}) end
            children[#children + 1] = workspaceRow(group)
        end
        if plan.paginated then
            children[#children + 1] = ui.row({key = "next-gap", width = 4, height = 32}, {})
            children[#children + 1] = pageControl("next")
        end
        return ui.row({key = "taskbar", width = plan.rootWidth, height = 32,
            paddingH = 0, paddingV = 0, gap = 0, align = "center"}, children)
    end

    local function makeTree(errorText)
        if phases then
            phases.count("tree_construction")
            phases.mark("widget_presentation")
        end
        local tree = makeTreeInternal(errorText)
        if phases then phases.stop(); phases.mark("widget_tree") end
        return tree
    end

    function self.init()
        current, pending, hasPending = nil, nil, false
        epoch, sequence = nil, nil
        dirty, bootstrapped, resetPending = true, false, false
        now, notified = 0, false
        output, orientation, configKey = nil, nil, nil
        lastError = nil
        resetCaches()
        watchGeneration += 1
        local generation = watchGeneration
        -- Noctalia removes the watch at teardown; it returns no disposer.
        host.state.watch("taskbar", function(snapshot)
            if generation == watchGeneration then store(snapshot) end
        end)
        host.setUpdateInterval(33)
    end

    function self.update()
        now += 33
        -- These are the only idle host lookups, always from a normal widget context.
        if phases then phases.mark("widget_context") end
        local nextOutput, nextOrientation = bar.outputName(), bar.isVertical() == true
        if phases then phases.stop(); phases.mark("widget_prepare") end
        local outputChanged = nextOutput ~= output
        local contextChanged = outputChanged or nextOrientation ~= orientation
        if outputChanged then
            plan, planKey, anchor, previousFocus = nil, nil, nil, nil
            hovered = {}
            hoverGeneration += 1
            hoverRevision += 1
        end
        output, orientation = nextOutput, nextOrientation
        -- Production widget settings are normalized once at construction; injected settings remain
        -- live inputs so tests can exercise config changes without emulating widget rebuilds.
        local rawSettings = modules.rawSettings or {}
        local nextConfig = modules.productionSettings or Settings.normalize(rawSettings)
        local nextKey = modules.productionSettings and productionKey or settingsKey(nextConfig)
        local settingsChanged = nextKey ~= configKey
        config, configKey = nextConfig, nextKey
        if not bootstrapped then
            bootstrapped = true
            local snapshot = host.state.get("taskbar")
            if not hasPending then store(snapshot) end
        end
        if hasPending then
            local nextCurrent = pending
            if current and nextCurrent and nextCurrent.epoch ~= current.epoch then
                hovered = {}
                hoverGeneration += 1
                hoverRevision += 1
            end
            current = nextCurrent; pending = nil; hasPending = false
            if current == nil or current.status ~= "ready" then
                hovered = {}
                hoverGeneration += 1
                hoverRevision += 1
            end
        end
        if resetPending then resetCaches(); resetPending = false end
        actions.update(now)
        local errorText = actions.error(now)
        if actions.consumeDirty() then dirty = true end
        if not dirty and not contextChanged and not settingsChanged and errorText == lastError then
            if phases then phases.stop() end
            return false
        end
        if phases then phases.stop(); phases.mark("widget_signature") end
        local signature = Presentation.visibleSignature(current, output, Model) .. "\31hover=" .. tostring(hoverRevision)
        if phases then phases.stop() end
        if current and current.status == "ready" and type(output) == "string" and output ~= "" then ensurePlan() end
        if phases then phases.mark("widget_prune") end
        local page = plan and plan.pageIndex or 0
        -- Prune even when a removal affects only a previously viewed output and needs no render.
        prune()
        if phases then phases.stop() end
        if not contextChanged and not settingsChanged and signature == lastSignature and
            page == lastPage and errorText == lastError then dirty = false; return false end
        local tree = makeTree(errorText)
        bar.render(tree)
        if phases then phases.stop() end
        lastSignature, lastError, lastPage = signature, errorText, page
        dirty = false
        return true
    end

    function self.markDirty() dirty = true end
    function self.inspect()
        return {dirty = dirty, bootstrapped = bootstrapped, epoch = epoch, sequence = sequence,
            logicalNow = now, cache = cache:stats(), page = plan and plan.pageIndex or 0}
    end
    function self.destroy()
        watchGeneration += 1
        hoverGeneration += 1
        hoverRevision += 1
        hovered = {}
        actions.cancel(); current, pending, hasPending = nil, nil, false; dirty = false
        cache:clear()
    end
    return self
end
return View
