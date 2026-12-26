local scenes = require("./scenes.luau")
local state = noctalia.state
local dir = noctalia.pluginDataDir()
local file = dir .. "/session.json"
local scene = scenes.presets[1]
local library = require("./library.luau")
local legacy=nil
local enabled=false
local wallpapers = {}
local shown=false
local layerStart,layout=0,""

local function replace(path, text)
    return noctalia.writeFile(path .. ".tmp",text) and noctalia.renameFile(path .. ".tmp",path)
end
local function save()
    if not replace(file,noctalia.json.encode({scene=scene, enabled=enabled, favorite=legacy})) then
        noctalia.notifyError("asciispace","Could not save the scene")
    end
end
-- Only manage the optional include inside our own data directory.
local lockConfig=dir.."/lockscreen.toml"
local backdrop
local function setBackdrop(path)
    if not noctalia.fileExists(lockConfig) then return end
    local text=if path then [[
[lockscreen]
transition = []
blurred_desktop = false
blur_intensity = 0.0
tint_intensity = 0.0
wallpaper = ]]..noctalia.json.encode(path)..'\n' else ""
    if noctalia.readFile(lockConfig)~=text and not replace(lockConfig,text) then
        noctalia.notifyError("asciispace","Could not update the lock screen background")
    end
    backdrop=path
end
local function restore()
    if shown then
        shown=false
        noctalia.layer.hide("background")
    end
    if backdrop then noctalia.removeFile(backdrop) end
    setBackdrop(nil)
    wallpapers={}
end
local function remember(output)
    for _,out in ipairs(noctalia.outputs()) do
        if (not output or output==out.name) and wallpapers[out.name]==nil then
            wallpapers[out.name]=noctalia.wallpaperPath(out.name) or ""
        end
    end
end
local function publish()
    state.set("scene",scene)
    state.set("active",enabled)
    noctalia.setUpdateInterval(if enabled then 1200 else 60000)
    save()
end
-- Both processes need the same phase even when the lock widget starts
-- hours later or the user has changed either speed in the meantime.
local at,motion,snow,motionSpeed,snowSpeed=0,0,0,0,0
local function timedScene()
    local t=os.clock()
    if shown then
        motion+=(t-at)*motionSpeed/100
        snow+=(t-at)*snowSpeed/100
    else
        motion,snow=0,0
    end
    at,motionSpeed,snowSpeed=t,scene.motionSpeed or scene.speed,scene.speed
    return scenes.encode(scene)..string.format("\nclock %.9f %.9f %.9f",at,motion,snow)
end

local function outputs()
    local names={}
    for _,out in ipairs(noctalia.outputs()) do
        table.insert(names,out.name.."@"..out.width.."x"..out.height)
    end
    return table.concat(names,";")
end
local function showLayer()
    layerStart,layout=os.clock(),outputs()
    shown=true
    noctalia.layer.hide("background")
    noctalia.layer.show("background")
end

-- Keep the accelerated timeline out of sessions and templates. Selecting
-- 1× returns to wall time. Other rate changes continue from the current pose.
local orbit
local function syncOrbit()
    local rate=scene.orbitSpeed or 1
    if scene.shape~=scenes.jupiter or rate==1 then orbit=nil;return end
    if orbit and orbit.rate==rate then return end
    local t=os.clock()
    local utc=if orbit then orbit.utc+(t-orbit.at)*orbit.rate else os.time()
    orbit={at=t,utc=utc,rate=rate}
    state.set("orbitClock",orbit)
end

local function apply()
    syncOrbit()
    if not enabled then
        if shown then
            if not replace(dir.."/scene","off") then noctalia.removeFile(dir.."/scene") end
        end
        restore()
        publish()
        return
    end
    local text=timedScene()
    if not replace(dir.."/scene",text) then
        enabled=false
        noctalia.notifyError("asciispace","Could not write settings")
        apply()
        return
    end
    if not shown then showLayer() end
    publish()
end

state.watch("layerStatus",function(event)
    if not shown or type(event)~="table" or (event.started or 0)<layerStart then return end
    if event.status=="ready" then
        if type(event.path)=="string" and event.path:match("^/[^%c]+/asciispace%-lock%-%w+%.bmp$") then
            setBackdrop(event.path)
        end
        remember(event.output)
    elseif event.status=="failed" then
        enabled=false
        apply()
        noctalia.notifyError("asciispace","Background layer stopped. Restored the system wallpaper.")
    end
end)
state.watch("switch",function(value)
    if type(value)=="boolean" and enabled~=value then enabled=value; apply() end
end)
state.watch("edit",function(value)
    if scenes.valid(value) then scene=value; apply() end
end)
state.watch("store",function(value)
    if type(value)=="table" then library.add(value.name,value.scene) end
end)
state.watch("remove",library.remove)
state.watch("restore",library.restore)
state.watch("load",function(id)
    local value=library.load(id)
    if scenes.valid(value) then orbit=nil;scene=value;apply() end
end)
function onIpc(event,payload)
    if event=="toggle" then enabled=not enabled
    elseif event=="on" then enabled=true
    elseif event=="off" then enabled=false
    elseif event=="preset" and scenes.presets[tonumber(payload)] then scene=scenes.presets[tonumber(payload)]
    else return end
    apply()
end
function update()
    if not enabled then return end
    for _,out in ipairs(noctalia.outputs()) do
        local before=wallpapers[out.name]
        if before~=nil and before~=(noctalia.wallpaperPath(out.name) or "") then
            enabled=false
            apply()
            return
        end
    end
end
function onOutputsChanged()
    if not enabled then return end
    if shown and layout~=outputs() then
        -- A retained layer runtime can have stale geometry or lose the primary mirror.
        restore()
        showLayer()
    end
end
function onExit(_,reason)
    if reason=="disable" or reason=="uninstall" then enabled=false;save() end
    restore()
    replace(dir.."/scene","off")
end

local data=noctalia.readFile(file)
if data then
    local ok,s=pcall(noctalia.json.decode,data)
    if ok and type(s)=="table" then
        s.scene=scenes.restore(s.scene)
        s.favorite=scenes.restore(s.favorite)
        if scenes.valid(s.scene) then
            scene=s.scene
            enabled=s.enabled==true
        end
        if scenes.valid(s.favorite) then legacy=s.favorite end
    end
end
if library.init(legacy) then legacy=nil end
apply()
