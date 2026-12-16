--!nonstrict
local dir = noctalia.pluginDir()
local busy = false
local last = { ok = false, error = "Connecting to display controller…", outputs = {} }
local lastStart = -10000

local function startController()
    if not dir or noctalia.nowMs() - lastStart < 10000 then return end
    lastStart = noctalia.nowMs()
    local path = "'" .. string.gsub(dir .. "/controller.py", "'", "'\\''") .. "'"
    -- runStream owns the process group; disabling the plugin stops the controller.
    if not noctalia.runStream("python3 " .. path .. " serve", function(_line) end) then
        noctalia.log("display-modes: unable to start controller")
    end
end

local function publish(value)
    last = value
    noctalia.state.set("status", value)
end

local function execute(args, action)
    if busy or not dir then return end
    busy = true
    local argv = { "python3", dir .. "/controller.py" }
    for _, arg in ipairs(args) do table.insert(argv, arg) end
    local started = noctalia.runAsync(argv, function(result)
        busy = false
        local ok, data = pcall(noctalia.json.decode, result.stdout or "")
        if not ok or type(data) ~= "table" then
            data = { ok = false, error = "Display controller did not respond", outputs = {} }
        end
        if data.unavailable == true then startController() end
        if data.ok == false and action then
            noctalia.notifyError("Display modes", data.error or "Could not change display mode")
        end
        publish(data)
        if action and data.ok == false then update() end
    end)
    if not started then
        busy = false
        publish({ ok = false, error = "Could not start display controller client", outputs = {} })
    end
end

function update()
    execute({ "status" }, false)
end

function onOutputsChanged()
    update()
end

function onIpc(event)
    if not dir then return end
    if event == "menu" then
        noctalia.runAsync({ "python3", dir .. "/menu.py" })
    elseif event == "recover" then
        noctalia.runAsync({ "python3", dir .. "/controller.py", "recover" })
    elseif event == "refresh" then
        update()
    end
end

noctalia.state.watch("request", function(request)
    if type(request) ~= "table" or request.action ~= "select" then return end
    if type(request.mode) ~= "string" or type(request.target) ~= "string" then return end
    if busy then
        noctalia.notifyError("Display modes", "A display operation is already in progress")
        return
    end
    execute({ "select", request.mode, request.target }, true)
end)

noctalia.setUpdateInterval(3000)
publish(last)
update()
