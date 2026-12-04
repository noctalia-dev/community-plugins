-- Pure width allocation and contiguous pagination for the Unified Taskbar v0.2.
-- This module never reads host globals, titles, or measured UI sizes. It consumes
-- already ordered model groups and an explicit logical-pixel settings budget.

local Layout = {}

Layout.GEOMETRY = {
    windowHeight = 28,
    workspaceHeight = 32,
    windowRadius = 14,
    workspaceRadius = 16,
    iconSize = 20,
    iconOnlyWidth = 32,
    windowPaddingH = 6,
    iconTitleGap = 4,
    workspacePaddingH = 8,
    labelWindowGap = 0,
    initialLabelWindowGap = 4,
    numericalLabelWidth = 20,
    fullnameLabelMaxWidth = 96,
    navigationControlWidth = 24,
    navigationGap = 4,
}

local function finite(value)
    return type(value) == "number" and value == value
        and value ~= math.huge and value ~= -math.huge
end

local function idString(id)
    if type(id) == "number" and finite(id) and math.floor(id) == id then
        return string.format("%.0f", id)
    end
    return tostring(id)
end

local function count(counters, name, amount)
    if type(counters) == "table" then counters[name] = (counters[name] or 0) + (amount or 1) end
end

local function cloneArray(source, counters)
    local result = {}
    if type(source) == "table" then
        for index, value in ipairs(source) do
            result[index] = value
            count(counters, "copied_window_references")
        end
    end
    return result
end

local function windowsOf(group)
    if type(group) ~= "table" then return {} end
    if type(group.windows) == "table" then return group.windows end
    if type(group.items) == "table" then return group.items end
    return {}
end

local function windowAnchor(window)
    local id = type(window) == "table" and window.id or nil
    return {
        kind = "window",
        type = "window",
        id = id,
        key = "window:" .. idString(id),
    }
end

local function workspaceAnchor(group)
    local id = type(group) == "table" and group.id or nil
    return {
        kind = "workspace",
        type = "workspace",
        id = id,
        key = "workspace:" .. idString(id),
    }
end

local function groupAnchor(group)
    return workspaceAnchor(group)
end

local function copyGroup(group, windows)
    local result = {}
    if type(group) == "table" then
        for key, value in pairs(group) do
            if key ~= "windows" and key ~= "items" then result[key] = value end
        end
    end
    result.windows = windows
    result.items = windows
    result.anchor = groupAnchor(group)
    return result
end

local function labelWidthFor(settings, mode)
    if settings.workspace_label_mode == "fullname" then
        return mode == "pagination" and Layout.GEOMETRY.fullnameLabelMaxWidth
            or Layout.GEOMETRY.fullnameLabelMaxWidth
    end
    return Layout.GEOMETRY.numericalLabelWidth
end

local function groupWidth(group, itemWidth, labelWidth, itemGap, iconOnly, labelWindowGap)
    local count = #windowsOf(group)
    local width = 2 * Layout.GEOMETRY.workspacePaddingH + labelWidth
    if count > 0 then
        width += (labelWindowGap or Layout.GEOMETRY.labelWindowGap) + count * itemWidth
        width += math.max(0, count - 1) * itemGap
    end
    return width
end

local function groupsWidth(groups, itemWidth, labelWidth, itemGap, workspaceGap, iconOnly, labelWindowGap)
    local width = 0
    for index, group in ipairs(groups) do
        if index > 1 then width += workspaceGap end
        width += groupWidth(group, itemWidth, labelWidth, itemGap, iconOnly, labelWindowGap)
    end
    return width
end

local function countWindows(groups)
    local count = 0
    for _, group in ipairs(groups) do count += #windowsOf(group) end
    return count
end

local function copyOrderedGroups(groups, counters)
    local result = {}
    if type(groups) ~= "table" then return result end
    for _, group in ipairs(groups) do
        if type(group) == "table" then
            count(counters, "group_copies")
            result[#result + 1] = copyGroup(group, cloneArray(windowsOf(group), counters))
        end
    end
    return result
end

local function textAllocation(groups, settings, labelWidth, labelWindowGap)
    local windows = countWindows(groups)
    if windows == 0 then
        return nil, groupsWidth(groups, 0, labelWidth, settings.item_gap, settings.workspace_gap, false, labelWindowGap)
    end
    local overhead = groupsWidth(groups, 0, labelWidth, settings.item_gap, settings.workspace_gap, false, labelWindowGap)
    local available = settings.max_width - overhead
    local candidate = math.floor(available / windows)
    candidate = math.min(settings.item_width, candidate)
    local titleWidth = candidate - 2 * Layout.GEOMETRY.windowPaddingH
        - Layout.GEOMETRY.iconSize - Layout.GEOMETRY.iconTitleGap
    if candidate >= 0 and titleWidth >= settings.min_title_width then
        return candidate, overhead + candidate * windows
    end
    return nil, nil
end

local function unitsFor(groups, counters)
    local units = {}
    for groupIndex, group in ipairs(groups) do
        local windows = windowsOf(group)
        if #windows == 0 then
            count(counters, "unit_visits")
            units[#units + 1] = {
                groupIndex = groupIndex,
                group = group,
                window = nil,
                anchor = groupAnchor(group),
            }
        else
            for windowIndex, window in ipairs(windows) do
                count(counters, "unit_visits")
                units[#units + 1] = {
                    groupIndex = groupIndex,
                    group = group,
                    windowIndex = windowIndex,
                    window = window,
                    anchor = windowAnchor(window),
                }
            end
        end
    end
    return units
end

local function pageContentWidth(pageGroups, itemWidth, labelWidth, itemGap, workspaceGap, iconOnly)
    return groupsWidth(pageGroups, itemWidth, labelWidth, itemGap, workspaceGap, iconOnly)
end

local function appendUnit(pageGroups, unit)
    local last = pageGroups[#pageGroups]
    local lastId = last and idString(last.id) or nil
    local groupId = idString(unit.group.id)
    if last ~= nil and lastId == groupId then
        last.windows[#last.windows + 1] = unit.window
        last.items = last.windows
        return
    end
    pageGroups[#pageGroups + 1] = copyGroup(unit.group, if unit.window then { unit.window } else {})
end

local function lastAnchor(page)
    if page == nil then return nil end
    local firstGroup = page.groups[1]
    if firstGroup == nil then return nil end
    local firstWindows = windowsOf(firstGroup)
    if #firstWindows > 0 then return windowAnchor(firstWindows[1]) end
    return groupAnchor(firstGroup)
end

local function makePages(groups, settings, labelWidth, itemWidth, counters, units, labelWindowGap)
    local pages = {}
    local budget = settings.max_width
        - 2 * Layout.GEOMETRY.navigationControlWidth
        - 2 * Layout.GEOMETRY.navigationGap
    local current = {}
    local currentWidth = 0
    local diagnostic = nil

    local function unitWidth(unit)
        if unit.window == nil then
            return 2 * Layout.GEOMETRY.workspacePaddingH + labelWidth
        end
        return 2 * Layout.GEOMETRY.workspacePaddingH + labelWidth + (labelWindowGap or Layout.GEOMETRY.labelWindowGap)
            + itemWidth
    end

    local function appendIncremental(unit)
        local last = current[#current]
        if last ~= nil and idString(last.id) == idString(unit.group.id) then
            local windows = windowsOf(last)
            windows[#windows + 1] = unit.window
            last.items = windows
            count(counters, "group_width_visits")
            currentWidth += itemWidth + settings.item_gap
        else
            current[#current + 1] = copyGroup(unit.group, if unit.window then {unit.window} else {})
            count(counters, "group_copies")
            if unit.window ~= nil then count(counters, "copied_window_references") end
            if #current > 1 then currentWidth += settings.workspace_gap end
            currentWidth += unitWidth(unit)
        end
    end

    local function finish()
        if #current == 0 then return end
        local page = {groups = current, units = {}}
        for _, group in ipairs(current) do
            local groupWindows = windowsOf(group)
            if #groupWindows == 0 then
                page.units[#page.units + 1] = {group = group, window = nil, anchor = groupAnchor(group)}
            else
                for _, window in ipairs(groupWindows) do
                    page.units[#page.units + 1] = {group = group, window = window, anchor = windowAnchor(window)}
                end
            end
        end
        page.contentWidth = currentWidth
        page.rootWidth = page.contentWidth + 2 * Layout.GEOMETRY.navigationControlWidth
            + 2 * Layout.GEOMETRY.navigationGap
        page.totalWidth, page.width = page.rootWidth, page.rootWidth
        page.anchor = lastAnchor(page)
        page.windowWidth = itemWidth
        page.pageIndex = #pages + 1
        if page.anchor ~= nil then page.anchor.pageIndex = page.pageIndex end
        pages[#pages + 1] = page
        current, currentWidth = {}, 0
    end

    for _, unit in ipairs(units) do
        count(counters, "unit_visits")
        local beforeWidth = currentWidth
        local beforeCount = #current
        appendIncremental(unit)
        if currentWidth > budget then
            local singleWidth = unitWidth(unit)
            if beforeCount > 0 then
                -- Remove the candidate unit from the mutable current page by finalizing the
                -- prior page, then retrying this unit as the first item of the next page.
                local prior = current
                -- The last unit is already present in prior. Remove it without cloning all groups;
                -- it is either the last window in the final group or the final group itself.
                local last = prior[#prior]
                if last ~= nil and idString(last.id) == idString(unit.group.id)
                    and unit.window ~= nil then
                    local list = windowsOf(last)
                    list[#list] = nil
                    last.items = list
                    if #list == 0 then prior[#prior] = nil end
                else
                    prior[#prior] = nil
                end
                current, currentWidth = prior, beforeWidth
                finish()
                current, currentWidth = {}, 0
                if singleWidth <= budget then appendIncremental(unit)
                else diagnostic = {kind = "impossible_geometry", unit = unit.anchor,
                    width = singleWidth, cap = budget}
                end
            else
                -- A single oversized unit is dropped, but later units are still inspected.
                current, currentWidth = {}, 0
                diagnostic = {kind = "impossible_geometry", unit = unit.anchor,
                    width = singleWidth, cap = budget}
            end
        end
    end
    finish()
    return pages, budget, diagnostic
end

local function anchorKey(anchor)
    if anchor == nil then return nil end
    if type(anchor) == "number" or type(anchor) == "string" then
        local value = tostring(anchor)
        if string.sub(value, 1, 8) == "window:" or string.sub(value, 1, 10) == "workspace:" then
            return value
        end
        return "window:" .. value
    end
    if type(anchor) ~= "table" then return nil end
    if anchor.key ~= nil then return tostring(anchor.key) end
    if anchor.kind ~= nil and anchor.id ~= nil then
        return tostring(anchor.kind) .. ":" .. idString(anchor.id)
    end
    if anchor.type ~= nil and anchor.id ~= nil then
        return tostring(anchor.type) .. ":" .. idString(anchor.id)
    end
    if anchor.window_id ~= nil then return "window:" .. idString(anchor.window_id) end
    if anchor.workspace_id ~= nil then return "workspace:" .. idString(anchor.workspace_id) end
    return nil
end

local function pageHasAnchor(page, key)
    if key == nil then return false end
    for _, unit in ipairs(page.units) do
        if unit.anchor and unit.anchor.key == key then return true end
    end
    return false
end

local function pageHasFocusedWindow(page, focusedId)
    if focusedId == nil then return false end
    local key = "window:" .. idString(focusedId)
    return pageHasAnchor(page, key)
end

local function decorate(plan, index)
    index = math.max(1, math.min(#plan.pages, math.floor(index or 1)))
    local page = plan.pages[index]
    plan.pageIndex = index
    plan.currentPage = page
    plan.groups = page and page.groups or {}
    plan.visibleGroups = plan.groups
    plan.units = page and page.units or {}
    plan.visibleUnits = plan.units
    plan.contentWidth = page and page.contentWidth or 0
    plan.rootWidth = if plan.paginated then plan.contentWidth + plan.chrome.reserved else plan.contentWidth
    plan.width = plan.rootWidth
    plan.previous = {
        key = "page:previous",
        kind = "previous",
        enabled = plan.paginated and index > 1,
        targetPage = math.max(1, index - 1),
    }
    plan.next = {
        key = "page:next",
        kind = "next",
        enabled = plan.paginated and index < #plan.pages,
        targetPage = math.min(#plan.pages, index + 1),
    }
    plan.controls = { previous = plan.previous, next = plan.next }
    plan.navigation = {
        page = index,
        pageIndex = index,
        pageCount = #plan.pages,
        previous = plan.previous,
        next = plan.next,
        hasPrevious = plan.previous.enabled,
        hasNext = plan.next.enabled,
        reservedWidth = plan.chrome.reserved,
    }
    plan.anchor = page and page.anchor or nil
    if plan.anchor ~= nil then plan.anchor.pageIndex = index end
    plan.anchorKey = plan.anchor and plan.anchor.key or nil
    return plan
end

-- orderedGroups must already be ordered by Model.groups and rawSettings must be
-- the result of Settings.normalize. Keeping normalization outside this module
-- makes this planner dependency-free and deterministic.
function Layout.plan(orderedGroups, settings, pageAnchor, focusedId, counters)
    local groups = copyOrderedGroups(orderedGroups, counters)
    local windows = countWindows(groups)
    local units = unitsFor(groups, counters)
    local labelWidth = labelWidthFor(settings, "content")
    local labelWindowGap = settings.workspace_label_mode == "initial"
        and Layout.GEOMETRY.initialLabelWindowGap or Layout.GEOMETRY.labelWindowGap
    local textWidth, textTotal = textAllocation(groups, settings, labelWidth, labelWindowGap)
    local mode = "empty"
    local itemWidth = 0
    local titleWidth = 0
    local contentTotal = textTotal or 0
    local paginated = false
    local pageBudget = nil
    local pageDiagnostic = nil
    local pages

    if windows > 0 and textWidth ~= nil then
        mode = "text"
        itemWidth = textWidth
        titleWidth = itemWidth - 2 * Layout.GEOMETRY.windowPaddingH
            - Layout.GEOMETRY.iconSize - Layout.GEOMETRY.iconTitleGap
        contentTotal = groupsWidth(groups, itemWidth, labelWidth, settings.item_gap,
            settings.workspace_gap, false, labelWindowGap)
        pages = {{groups = groups, units = units, contentWidth = contentTotal,
            rootWidth = contentTotal, totalWidth = contentTotal, width = contentTotal,
            anchor = lastAnchor({ groups = groups, units = units })}}
    else
        if windows > 0 then mode = "icon" end
        itemWidth = Layout.GEOMETRY.iconOnlyWidth
        titleWidth = 0
        contentTotal = groupsWidth(groups, itemWidth, labelWidth, settings.item_gap,
            settings.workspace_gap, true, labelWindowGap)
        if contentTotal <= settings.max_width then
            local pageGroups = groups
            local pageUnits = units
            pages = {{groups = pageGroups, units = pageUnits, contentWidth = contentTotal,
                rootWidth = contentTotal, totalWidth = contentTotal, width = contentTotal,
                anchor = lastAnchor({ groups = pageGroups, units = pageUnits })}}
        else
            paginated = true
            pageBudget = settings.max_width
                - 2 * Layout.GEOMETRY.navigationControlWidth
                - 2 * Layout.GEOMETRY.navigationGap
            -- A full-name label is allowed to shrink only for the paged icon-only
            -- representation. This reserves room for one icon plus both controls,
            -- even at the normalized minimum max_width of 160.
            if settings.workspace_label_mode == "fullname" then
                local hasWindow = windows > 0
                local unitChrome = 2 * Layout.GEOMETRY.workspacePaddingH
                    + (hasWindow and Layout.GEOMETRY.labelWindowGap
                        + Layout.GEOMETRY.iconOnlyWidth or 0)
                labelWidth = math.min(labelWidth, math.max(0, pageBudget - unitChrome))
            end
            pages, pageBudget, pageDiagnostic = makePages(groups, settings, labelWidth, itemWidth,
                counters, units, labelWindowGap)
            if #pages == 0 then
                pages = {{groups = {}, units = {}, contentWidth = 0,
                    rootWidth = 0, totalWidth = 0, width = 0, anchor = nil}}
            end
        end
    end

    local plan = {
        settings = settings,
        allGroups = groups,
        allUnits = units,
        totalWindows = windows,
        mode = mode,
        displayMode = mode,
        iconOnly = mode == "icon",
        paginated = paginated,
        pageCount = #pages,
        pages = pages,
        itemWidth = itemWidth,
        windowWidth = itemWidth,
        titleWidth = titleWidth,
        labelWidth = labelWidth,
        maxWidth = settings.max_width,
        budget = settings.max_width,
        pageBudget = pageBudget,
        chrome = {
            workspacePaddingH = Layout.GEOMETRY.workspacePaddingH,
            labelWindowGap = labelWindowGap,
            itemGap = settings.item_gap,
            workspaceGap = settings.workspace_gap,
            reserved = 2 * Layout.GEOMETRY.navigationControlWidth
                + 2 * Layout.GEOMETRY.navigationGap,
            controls = 2 * Layout.GEOMETRY.navigationControlWidth,
            controlGap = 2 * Layout.GEOMETRY.navigationGap,
        },
        geometry = Layout.GEOMETRY,
        focusedId = focusedId,
        diagnostic = pageDiagnostic,
    }

    local requestedKey = anchorKey(pageAnchor)
    local focusedPage = nil
    if focusedId ~= nil then
        for index, page in ipairs(pages) do
            if pageHasFocusedWindow(page, focusedId) then focusedPage = index; break end
        end
    end
    local anchorPage = nil
    if requestedKey ~= nil then
        for index, page in ipairs(pages) do
            if pageHasAnchor(page, requestedKey) then anchorPage = index; break end
        end
    end
    local priorPage = nil
    if anchorPage == nil and requestedKey ~= nil and type(pageAnchor) == "table"
        and finite(pageAnchor.pageIndex) then
        priorPage = math.max(1, math.min(#pages, math.floor(pageAnchor.pageIndex)))
    end
    local chosenPage = anchorPage or priorPage or focusedPage or 1
    plan.focusedPage = focusedPage or 1
    plan.focusTarget = if focusedId ~= nil then {
        kind = "window", id = focusedId, key = "window:" .. idString(focusedId),
    } else nil
    plan.anchorRequest = pageAnchor
    plan.revealedFocus = anchorPage == nil and focusedPage ~= nil
    plan.anchorPolicy = {
        requested = requestedKey,
        retained = anchorPage ~= nil,
        focusPage = focusedPage or 1,
        structuralFallback = anchorPage == nil and pageAnchor ~= nil,
        priorPage = priorPage,
    }
    decorate(plan, chosenPage)
    return plan
end

function Layout.page(plan, index)
    if type(plan) ~= "table" or type(plan.pages) ~= "table" or #plan.pages == 0 then
        return plan
    end
    -- Navigation returns a new view over immutable page data; callers can retain
    -- an old tree/anchor while constructing the next one.
    local nextPlan = {}
    for key, value in pairs(plan) do nextPlan[key] = value end
    return decorate(nextPlan, index)
end

function Layout.navigate(plan, direction)
    if type(plan) ~= "table" then return plan end
    local delta = if direction == "previous" or direction == "prev" or direction == -1 then -1
        elseif direction == "next" or direction == 1 then 1 else 0
    return Layout.page(plan, (plan.pageIndex or 1) + delta)
end

function Layout.nextPage(plan)
    return Layout.navigate(plan, "next")
end

function Layout.previousPage(plan)
    return Layout.navigate(plan, "previous")
end

return Layout
