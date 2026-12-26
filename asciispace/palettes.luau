local scenes=require("./scenes.luau")
local palettes={}
local file=noctalia.pluginDataDir().."/palettes.json"
local defaults={
    {name="Mono",ink="#FFFFFF",glow="#777777",bg="#000000",accent="#A6A6A6"},
    {name="Graphite",ink="#000000",glow="#000000",bg="#292929",accent="#858585"},
    {name="Paper",ink="#151515",glow="#858585",bg="#F4F4F4",accent="#686868"},
    {name="Dusk",ink="#F8E6FF",glow="#8136DC",bg="#090410",accent="#FF8DAD"},
    {name="Frost",ink="#DBF5FF",glow="#226AD2",bg="#020308",accent="#62FFCD"},
}
local data={items=table.clone(defaults)}
local function valid(d)
    if type(d)~="table" or type(d.items)~="table" then return false end
    for _,p in ipairs(d.items) do
        if type(p)~="table" or type(p.name)~="string" or not scenes.hex(p.ink)
            or not scenes.hex(p.glow) or not scenes.hex(p.bg)
            or (p.accent~=nil and not scenes.hex(p.accent))
            or (p.moonColor~=nil and not scenes.hex(p.moonColor))
            or (p.starColor~=nil and not scenes.hex(p.starColor)) then return false end
    end
    return d.preferred==nil or type(d.preferred)=="number" and d.items[d.preferred]~=nil
end
local function sameBase(p,q)
    return p.name==q.name and p.ink==q.ink and p.glow==q.glow and p.bg==q.bg
        and p.moonColor==q.moonColor and p.starColor==q.starColor
end
local raw=noctalia.readFile(file)
local readable=true
if raw then
    local ok,d=pcall(noctalia.json.decode,raw)
    if ok and valid(d) then
        data=d
        -- Upgrade only untouched defaults, in place so favorites keep their index.
        if not data.version then
            for _,p in ipairs(data.items) do
                if not p.accent then
                    for _,q in ipairs(defaults) do
                        if sameBase(p,q) then p.accent=q.accent;break end
                    end
                end
            end
        end
    else readable=false end
end
local function save(items,preferred)
    local nextData={version=2,items=items,preferred=preferred}
    if not readable or not noctalia.writeFile(file..".tmp",noctalia.json.encode(nextData))
        or not noctalia.renameFile(file..".tmp",file) then
        noctalia.notifyError("asciispace","Could not save palettes")
        return false
    end
    data=nextData
    return true
end
function palettes.get() return data end
function palettes.apply(s,index)
    local p=data.items[index]
    if not p then return end
    if s.shape==7 and s.sourceColors then s.sourceColors=false end
    s.ink,s.glow,s.bg=p.ink,p.glow,p.bg
    s.starColor,s.accent=p.starColor,p.accent
    if not scenes.models[s.shape] then s.moonColor=p.moonColor end
end
function palettes.prefer(index)
    return save(data.items,if index==data.preferred then nil else index)
end
function palettes.add(s,name)
    name=name:gsub("%c"," "):match("^%s*(.-)%s*$")
    if (utf8.len(name) or 100)>32 then
        noctalia.notifyError("asciispace","Use up to 32 characters for the name")
        return false
    end
    local items=table.clone(data.items)
    if name=="" then name="Palette "..(#items+1) end
    table.insert(items,1,{name=name,ink=scenes.ink(s),glow=scenes.glow(s),bg=s.bg,
        moonColor=s.moonColor,starColor=s.starColor,accent=s.accent})
    return save(items,data.preferred and data.preferred+1)
end
function palettes.remove(index)
    local items=table.clone(data.items)
    table.remove(items,index)
    local preferred=data.preferred
    if preferred==index then preferred=nil
    elseif preferred and preferred>index then preferred-=1 end
    return save(items,preferred)
end
function palettes.restore()
    local items=table.clone(data.items)
    for _,p in ipairs(defaults) do
        local found=false
        for _,q in ipairs(items) do
            if sameBase(p,q) and p.accent==q.accent then found=true;break end
        end
        if not found then table.insert(items,p) end
    end
    return save(items,data.preferred)
end
return palettes
