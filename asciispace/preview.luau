local scenes=require("./scenes.luau")
local preview={crop=false}
local path,previous
local frame,refresh
local width,height=1920,1080
local busy=false
local elapsed,last=0,-1000
local motion,snow=0,0
local dir=noctalia.pluginDataDir()
local binary="asciispace-render"

-- Only edits cross the filesystem. Keep one stream and one UI node alive
-- while the studio is open, including changes to the crop and scene.
local studio,socket
local function quote(s)
    return "'" .. string.gsub(s,"'","'\\''") .. "'"
end
local function stream(s)
    local file=studio or string.format("preview-%.0f",os.clock()*1e6)
    local target=dir.."/"..file
    local config=(if preview.crop then "1 " else "0 ")..scenes.encode(s)
    if not noctalia.writeFile(target..".tmp",config) or not noctalia.renameFile(target..".tmp",target) then
        preview.failed=true
        return
    end
    if studio then return end
    studio=file
    local cmd=table.concat({quote(binary),"--studio",quote(dir),tostring(width),tostring(height),file,"; echo exited"}," ")
    if not noctalia.runStream(cmd,function(line)
        if studio~=file then return end
        socket=line:match("^socket (/.*)$")
        if not socket then
            noctalia.removeFile(target)
            studio=nil
            preview.failed=true
        end
        if refresh then refresh() end
    end) then
        noctalia.removeFile(target)
        studio=nil
        preview.failed=true
    end
end

-- Only one render in flight. Drop intermediate slider positions, never the last.
local function request()
    if busy or not refresh or not frame then return end
    local args={binary,"--preview",dir,frame,tostring(width),tostring(height),
        if preview.crop then "1" else "0",tostring(motion),tostring(snow)}
    frame=nil
    busy=true
    last=elapsed
    local ok=noctalia.runAsync(args,function(result)
        busy=false
        local nextPath=result.stdout:match("^(/[^\n]+%.bmp)\n?$")
        if result.exitCode==0 and nextPath then
            if refresh then
                preview.failed=false
                if previous then noctalia.removeFile(previous) end
                previous,path=path,nextPath
                refresh()
            else
                noctalia.removeFile(nextPath)
            end
        else
            preview.failed=true
            if refresh then refresh() end
        end
        request()
    end)
    if not ok then busy=false;preview.failed=true end
end
function preview.start(render)
    refresh=render
    preview.failed=false
    for _,out in ipairs(noctalia.outputs()) do
        if out.focused or out.name==noctalia.focusedOutputName() then
            width,height=out.width,out.height
            break
        end
    end
end
function preview.change(s)
    if not refresh then return end
    preview.failed=false
    if ui.pixelStream then stream(s);return end
    frame=scenes.encode(s)
    local stars=scenes.isSpace(s.shape) and s.stars~=false and (s.starTwinkle~=false or s.starDrift~=false)
    panel.setNeedsFrameTick(s.shape==scenes.jupiter or stars or s.shimmer or s.snow>0 or (s.shape~=7 and scenes.moving(s)))
    request()
end
function preview.tick(s,delta)
    if ui.pixelStream then return end
    elapsed+=delta
    motion+=delta*s.motionSpeed/100000
    snow+=delta*s.speed/100000
    local fps=math.min(s.fps,10)
    local movingStars=s.stars~=false and (s.starTwinkle~=false or s.starDrift~=false)
    if s.shape==scenes.jupiter and not (s.shimmer or s.snow>0 or movingStars) then
        fps=math.min(fps,1+math.floor((s.orbitSpeed or 1)/20))
    end
    if not busy and not preview.failed and elapsed-last>=1000/fps then
        frame=scenes.encode(s)
        request()
    end
end
function preview.stop()
    if studio then noctalia.removeFile(dir.."/"..studio);studio=nil;socket=nil end
    refresh=nil
    frame=nil
    panel.setNeedsFrameTick(false)
    if path then noctalia.removeFile(path);path=nil end
    if previous then noctalia.removeFile(previous);previous=nil end
end
function preview.view()
    if socket and not preview.failed then
        return ui.pixelStream({key="studio",path=socket,width=400,height=225,radius=6})
    end
    if path and not preview.failed then
        return ui.image({path=path,width=400,height=225,fit="contain",radius=6})
    end
    return ui.row({width=400,height=225,align="center",justify="center"},{
        ui.label({text=if preview.failed then "Preview unavailable" else "Rendering…"}),
    })
end
return preview
