local dataDir = noctalia.pluginDataDir()
local scriptPath = noctalia.pluginDir() .. "/companion.py"
local outputsPath = dataDir .. "/outputs.json"
local started = false

local function syncOutputs()
    local outputs = {}
    for _, output in ipairs(noctalia.outputs()) do
        table.insert(outputs, {
            name = output.name,
            width = math.max(1, math.floor(output.width)),
            height = math.max(1, math.floor(output.height)),
        })
    end
    local encoded = noctalia.json.encode(outputs)
    if encoded ~= nil then
        noctalia.writeFile(outputsPath, encoded)
    end
end

local function syncLayerOutput()
    local output = noctalia.getConfig("output") or "DP-2"
    noctalia.layer.configure("selection", { output = output })
end

local function startCompanion()
    if started then
        return
    end
    local command = "python3 " .. string.format("%q", scriptPath)
        .. " " .. string.format("%q", dataDir)
        .. " " .. string.format("%q", outputsPath)
    started = noctalia.runStream(command, function(line)
        if line ~= "" then
            noctalia.log(line)
        end
    end)
    if not started then
        noctalia.log("Could not start selection canvas companion")
    end
end

noctalia.setUpdateInterval(5000)
syncOutputs()
syncLayerOutput()
startCompanion()

function update()
    syncOutputs()
    startCompanion()
end

function onConfigChanged()
    syncOutputs()
    syncLayerOutput()
end

function onOutputsChanged()
    syncOutputs()
end
