-- Noctalia owns one runtime per output and stops its stream on hide.
local state=noctalia.state
local name=layer.outputName()
local started=os.clock()
local function quote(s)
    return "'" .. string.gsub(s,"'","'\\''") .. "'"
end
local function report(status,path)
    state.set("layerStatus",{output=name,status=status,path=path,started=started})
end
local function start()
    for i,out in ipairs(noctalia.outputs()) do
        if out.name~=name then continue end
        local w,h=out.width,out.height
        local cmd=table.concat({"asciispace-render","--layer",
            quote(noctalia.pluginDataDir()),tostring(w),tostring(h),if i==1 then "1" else "0",
            "; echo exited"}," ")
        local backdrop
        return noctalia.runStream(cmd,function(line)
            if line=="exited" then report("failed");return end
            local mirror=line:match("^backdrop (/.*%.bmp)$")
            if mirror then backdrop=mirror;return end
            local path=line:match("^socket (/.*)$")
            if path then
                layer.render(ui.pixelStream({path=path,width=w,height=h}))
            elseif line=="ready" then
                report("ready",backdrop)
            end
        end)
    end
    return false
end
if not start() then report("failed") end
