-- Umbriel full-snapshot normalization. Native string IDs never become numeric commands.
local Umbriel = {}

function Umbriel.new(Model)
    local workspaceIds, windowIds = {}, {}
    local nextWorkspace, nextWindow = 0, 0
    local families = {workspaces = nil, windows = nil}
    local function safeId(value)
        return type(value) == "string" and #value > 0 and #value <= 4096
            and not string.find(value, "[%c]")
    end
    local function workspace(record)
        return type(record) == "table" and safeId(record.id)
            and type(record.output) == "string" and record.output ~= ""
            and #record.output <= 4096
            and type(record.name) == "string" and type(record.named) == "boolean"
            and type(record.active) == "boolean" and type(record.focused) == "boolean"
            and type(record.index) == "number" and record.index >= 1
            and record.index <= 255 and record.index == math.floor(record.index)
    end
    local function coordinate(value)
        return type(value) == "number" and value == value and value ~= math.huge
            and value ~= -math.huge and math.abs(value) <= 1000000000
    end
    local function window(record)
        return type(record) == "table" and type(record.id) == "string"
            and #record.id == 32 and string.match(record.id, "^[0-9a-fA-F]+$") ~= nil
            and type(record.title) == "string" and type(record.app_id) == "string"
            and type(record.workspace) == "string" and type(record.focused) == "boolean"
            and type(record.active) == "boolean" and type(record.floating) == "boolean"
            and (record.x == nil or coordinate(record.x))
            and (record.y == nil or coordinate(record.y))
            and ((record.x == nil) == (record.y == nil))
    end
    local self = {}
    function self.hasBoth()
        return families.workspaces ~= nil and families.windows ~= nil
    end
    function self.missing()
        local missing = {}
        if families.workspaces == nil then missing[#missing + 1] = "workspaces" end
        if families.windows == nil then missing[#missing + 1] = "windows" end
        return table.concat(missing, ", ")
    end
    function self.accept(kind, data)
        if kind ~= "workspaces" and kind ~= "windows" or type(data) ~= "table" then return false end
        local seen, count = {}, 0
        for key in pairs(data) do
            count += 1
            if type(key) ~= "number" or key < 1 or key ~= math.floor(key)
                or count > 4096 then return false end
        end
        local retained = {}
        local active = 0
        for index = 1, count do
            local record = data[index]
            if record == nil or not (if kind == "workspaces" then workspace(record) else window(record))
                or seen[record.id] then return false end
            seen[record.id] = true
            if kind == "windows" and record.active == true then
                active += 1
                if active > 1 then return false end
            end
            retained[index] = record
        end
        families[kind] = retained
        return true
    end
    function self.records()
        if not self.hasBoth() then return nil end
        local workspaces, windows, byNative, focusedWorkspace = {}, {}, {}, {}
        for _, record in ipairs(families.workspaces) do
            local id = workspaceIds[record.id]
            if id == nil then
                nextWorkspace += 1
                id = nextWorkspace
                workspaceIds[record.id] = id
            end
            byNative[record.id] = id
            focusedWorkspace[id] = record.focused
            workspaces[#workspaces + 1] = {
                id = id, native_id = record.id, idx = record.index, name = record.name,
                named = record.named, output = record.output,
                is_active = record.active, is_focused = record.focused,
            }
        end
        for _, record in ipairs(families.windows) do
            local workspaceId = byNative[record.workspace]
            -- Hidden scratchpad windows have no visible workspace; never invent membership.
            if workspaceId ~= nil then
                local id = windowIds[record.id]
                if id == nil then
                    nextWindow += 1
                    id = nextWindow
                    windowIds[record.id] = id
                end
                windows[#windows + 1] = {
                    id = id, native_id = record.id, workspace_id = workspaceId,
                    title = record.title, app_id = record.app_id,
                    is_focused = record.active and focusedWorkspace[workspaceId] == true,
                    is_floating = record.floating, layout = {},
                    order_x = record.x, order_y = record.y,
                }
                if record.focused then
                    for _, ws in ipairs(workspaces) do
                        if ws.id == workspaceId then ws.active_window_id = id; break end
                    end
                end
            end
        end
        return workspaces, windows
    end
    return self
end

return Umbriel
