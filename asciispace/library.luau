local scenes = require("./scenes.luau")
local dir = noctalia.pluginDataDir()
local file = dir.."/templates.json"
local current = dir.."/image.gray"
local library = {}
local data = {items={}, hidden={}, serial=0}
local function path(id)
    return dir.."/template-"..tostring(id)..".gray"
end
local function copy(from,to)
    local contents=noctalia.readFile(from)
    if not contents then return false end
    local format,w,h,start=contents:match("^P([56])\n(%d+) (%d+)\n255\n()")
    if format then
        local width,height=tonumber(w),tonumber(h)
        local channels=if format=="6" then 3 else 1
        if width<1 or width>1280 or height<1 or height>720 or #contents~=start-1+width*height*channels then return false end
    elseif #contents~=38400 then return false end
    return noctalia.writeFile(to..".tmp",contents)
        and noctalia.renameFile(to..".tmp",to)
end
local function save(nextData)
    if not noctalia.writeFile(file..".tmp",noctalia.json.encode(nextData))
        or not noctalia.renameFile(file..".tmp",file) then
        noctalia.notifyError("asciispace","Could not save templates")
        return false
    end
    data=nextData
    library.publish()
    return true
end
function library.publish()
    local items=table.clone(data.items)
    -- Display a fallback without rewriting saved templates.
    for index,item in ipairs(items) do
        local name=if item.id==1 and item.name=="моя" then "My scene" else item.name
        items[index]={id=item.id,name=name,scene=scenes.restore(item.scene)}
    end
    local hidden=0
    for i,preset in ipairs(scenes.presets) do
        if data.hidden[tostring(i)] then
            hidden+=1
        else
            table.insert(items,{id=-i,name=preset.name,scene=preset})
        end
    end
    noctalia.state.set("library",{items=items,hidden=hidden})
end
function library.add(name,s)
    if not scenes.valid(s) or type(name)~="string" then return false end
    name=name:gsub("%c"," "):match("^%s*(.-)%s*$")
    if (utf8.len(name) or 100)>40 then
        noctalia.notifyError("asciispace","Use up to 40 characters for the name")
        return false
    end
    local id=data.serial+1
    if name=="" then name="Scene "..tostring(id) end
    if s.shape==7 and not copy(current,path(id)) then
        noctalia.notifyError("asciispace","Could not save the image")
        return false
    end
    local items=table.clone(data.items)
    table.insert(items,1,{id=id,name=name,scene=s})
    return save({items=items,hidden=data.hidden,serial=id})
end
function library.load(id)
    if type(id)~="number" then return end
    if id<0 then return scenes.presets[-id] end
    for _,item in ipairs(data.items) do
        if item.id==id then
            if item.scene.shape==7 and not copy(path(id),current) then
                noctalia.notifyError("asciispace","Template image unavailable")
                return
            end
            return scenes.restore(item.scene)
        end
    end
end
function library.remove(id)
    if type(id)~="number" then return end
    local updated=table.clone(data)
    if id<0 and scenes.presets[-id] then
        updated.hidden=table.clone(data.hidden)
        updated.hidden[tostring(-id)]=true
        save(updated)
        return
    end
    for index,item in ipairs(data.items) do
        if item.id==id then
            updated.items=table.clone(data.items)
            table.remove(updated.items,index)
            if save(updated) and item.scene.shape==7 then noctalia.removeFile(path(id)) end
            return
        end
    end
end
function library.restore()
    save({items=data.items,hidden={},serial=data.serial})
end
function library.init(favorite)
    local raw=noctalia.readFile(file)
    if raw then
        local ok,parsed=pcall(noctalia.json.decode,raw)
        if not ok or type(parsed)~="table" or type(parsed.items)~="table"
            or type(parsed.hidden)~="table" or type(parsed.serial)~="number" then
            error("Cannot read the template library")
        end
        data=parsed
    elseif scenes.valid(favorite) then
        if not library.add("My scene",favorite) then return false end
    end
    library.publish()
    return true
end
return library
