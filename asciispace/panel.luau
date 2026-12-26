local scenes=require("./scenes.luau")
local state=noctalia.state
local s=table.clone(state.get("scene") or scenes.presets[1])
local opened=false
local files=require("./files.luau")
local selecting=false
local render
local preview=require("./preview.luau")
local palettes=require("./palettes.luau")
local tab=if scenes.hasSettings(s.shape) then "Scene" else "Image"
local editing
local collections={"Classics","Space","Ocean","Animals"}
local members={
    {1,2,3,4,5,6,8,9,10,11,13,14,16,17,21,22,24,25},
    {scenes.jupiter,27,28,29,30,31,32,33,34},
    {scenes.manta,scenes.koi,scenes.shark,scenes.clown,scenes.tang,scenes.lion},
    {scenes.hamster,scenes.cat,scenes.dog,scenes.fox,scenes.penguin},
}
local function collection(shape)
    for i,ids in ipairs(members) do
        if table.find(ids,shape) then return i end
    end
    return 1
end
local group=collection(s.shape)
local function sync()
    local previous=s.shape
    s=table.clone(state.get("scene") or s)
    if previous~=s.shape then group=collection(s.shape) end
    if scenes.hasSettings(s.shape) and previous~=s.shape then tab="Scene" end
    if not scenes.hasSettings(s.shape) and tab=="Scene" then tab="Image" end
    if s.shape~=7 and tab=="Framing" then tab="Image" end
    s.glowLevel=scenes.glowLevel(s)
    s.motionSpeed=s.motionSpeed or s.speed
    s.detail=s.detail or 3
end
local function submit()
    state.set("edit",table.clone(s))
end
local function wallpaper()
    local outputs=noctalia.outputs()
    local first=outputs[1] and outputs[1].name or ""
    return noctalia.wallpaperPath(noctalia.focusedOutputName() or "") or noctalia.wallpaperPath(first) or ""
end
local pending=false
local function import(path)
    if pending then return end
    local dir=noctalia.pluginDataDir()
    local function failure(reason)
        noctalia.log("image import: "..reason)
        pending=false
        render()
        noctalia.notifyError("asciispace","Could not import image. Check the file and FFmpeg installation.")
    end
    path=noctalia.expandPath(path)
    if path:sub(1,1)~="/" or not files.supported(path) or not noctalia.fileExists(path) then
        failure("no supported local image")
        return
    end
    pending=true
    render()
    local temp=dir.."/incoming.gray"
    local ok=noctalia.runAsync({"ffmpeg","-v","error","-nostdin","-y","-protocol_whitelist","file",
        "-f","image2","-pattern_type","none","-i",path,"-frames:v","1","-vf",
        "scale=1280:720:force_original_aspect_ratio=decrease:flags=lanczos,format=rgb24",
        "-c:v","ppm","-f","image2","-update","1",temp},function(result)
        local info=noctalia.fileInfo(temp)
        if result.exitCode~=0 or not info or info.size<14 or info.size>1280*720*3+32 or not noctalia.renameFile(temp,dir.."/image.gray") then
            failure("converter exit "..tostring(result.exitCode)..", bytes "..tostring(info and info.size))
            return
        end
        pending=false
        if selecting then files.close() end
        selecting=false
        editing=nil
        tab="Image"
        if opened then preview.start(render) end
        group=1
        scenes.select(s,7)
        scenes.originalColors(s)
        s.detail=s.detail or 3
        s.imageVersion=(s.imageVersion or 0)+1
        submit()
    end)
    if not ok then failure("failed to start ffmpeg") end
end
local function edit(key,value)
    if s.shape==7 and s.sourceColors and (key=="ink" or key=="glow") then s.sourceColors=false end
    s[key]=value
    submit()
end
local function button(text,action,selected)
    return ui.button({text=text,onClick=action,variant=if selected then "primary" else "outline",
        fontSize=13,controlSize="sm",flexGrow=1})
end
local function label(text)
    return ui.label({text=text,color="on_surface_variant",fontSize=13})
end
local function choices(key,names,default)
    local items={}
    for i,name in ipairs(names) do
        table.insert(items,button(name,function() edit(key,i) end,(s[key] or default)==i))
    end
    return ui.row({gap=5,flexGrow=1},items)
end
local function slider(title,value,minimum,maximum,step,suffix,change,display)
    return ui.row({gap=10,align="center"},{
        ui.row({minWidth=94},{ui.label({text=title})}),
        ui.slider({min=minimum,max=maximum,step=step,value=value,flexGrow=1,
            onChange=function(v) change(math.floor(tonumber(v)+.5)) end}),
        ui.row({minWidth=54,justify="end"},{ui.label({text=tostring(display or value)..suffix})}),
    })
end
local function adjust(title,key,minimum,maximum,step,suffix)
    return slider(title,s[key],minimum,maximum,step,suffix,function(v) edit(key,v) end)
end
local browsing=false
local confirm=nil
local draft=""
local revision=0
local page=1
local perPage=5
local function browse(value)
    page=1
    if selecting then files.close() end
    selecting=false
    editing=nil
    browsing=value
    if value then preview.stop() else preview.start(render);preview.change(s) end
    confirm=nil
    render()
end
local function choose(id)
    state.set("load",id)
    browse(false)
end
local function saveTemplate()
    state.set("store",{name=draft,scene=s})
    draft=""
    revision+=1
    page=1
    confirm=nil
    render()
end
local function catalog(lib)
    local rows={}
    local pages=math.max(1,math.ceil(#lib.items/perPage))
    page=math.min(page,pages)
    for i=(page-1)*perPage+1,math.min(#lib.items,page*perPage) do
        local item=lib.items[i]
        local scene=item.scene
        local desc=(scenes.names[scene.shape] or "Image").." · "..scenes.ink(scene).." · "..scene.fps.." fps"
        local buttons={
            ui.column({gap=3,flexGrow=1},{
                ui.label({text=item.name,fontWeight="bold",maxWidth=265,maxLines=1}),
                label(desc),
            }),
        }
        if confirm==item.id then
            table.insert(buttons,ui.button({text="Cancel",controlSize="sm",variant="outline",
                onClick=function() confirm=nil;render() end}))
            table.insert(buttons,ui.button({text="Delete",variant="destructive",controlSize="sm",
                onClick=function() confirm=nil;state.set("remove",item.id) end}))
        else
            table.insert(buttons,ui.button({text="Apply",controlSize="sm",variant="outline",
                onClick=function() choose(item.id) end}))
            table.insert(buttons,ui.button({glyph="trash",controlSize="sm",tooltip="Delete template",
                onClick=function() confirm=item.id;render() end}))
        end
        table.insert(rows,ui.row({gap=8,padding=7,align="center"},buttons))
    end
    if #rows==0 then table.insert(rows,label("No templates yet")) end
    local body={
        ui.row({align="center",gap=12},{
            ui.button({text="Back",glyph="arrow-left",variant="ghost",onClick=function() browse(false) end}),
            ui.label({text="Templates",fontSize=20,fontWeight="bold",flexGrow=1}),
            label(tostring(#lib.items)),
        }),
        ui.row({gap=8},{
            ui.input({key="name"..revision,value=draft,placeholder="Name this scene",flexGrow=1,
                onChange=function(v) draft=v end,onSubmit=function(v) draft=v;saveTemplate() end}),
            ui.button({text="Save current",glyph="plus",variant="primary",onClick=saveTemplate}),
        }),
        ui.column({gap=5},rows),
    }
    if pages>1 then
        local function move(delta)
            page=math.clamp(page+delta,1,pages)
            confirm=nil
            render()
        end
        table.insert(body,ui.row({gap=12,align="center",justify="center"},{
            ui.button({text="Previous",variant="outline",enabled=page>1,onClick=function() move(-1) end}),
            label(page.." / "..pages),
            ui.button({text="Next",variant="outline",enabled=page<pages,onClick=function() move(1) end}),
        }))
    end
    if lib.hidden>0 then
        table.insert(body,ui.button({text="Restore built-in templates",variant="outline",
            onClick=function() state.set("restore",true) end}))
    end
    panel.render(ui.column({key="templates",gap=14},body))
end

local function title(text)
    return ui.label({text=text,fontWeight="bold",fontSize=16,flexGrow=1})
end
local function toggle(text,checked,change)
    return ui.row({align="center",gap=10,height=32},{
        ui.label({text=text,flexGrow=1}),
        ui.toggle({checked=checked==true,onChange=function(v) change(v=="true") end}),
    })
end
local function swatch(hex,tooltip)
    return ui.box({fill=hex,tooltip=tooltip,width=25,height=25,radius=5,border="on_surface/0.4",borderWidth=1})
end
local colors={ink=scenes.ink,glow=scenes.glow,bg=function(v) return v.bg end,
    moonColor=scenes.moonColor,starColor=scenes.starColor,accent=scenes.accent}
for _,key in ipairs(scenes.seasonKeys) do colors[key]=scenes.fallColor end
local function color(name,key)
    local hex=colors[key](s)
    return ui.row({gap=12,align="center",height=40,onClick=function()
        editing={name=name,key=key,original=s[key],sourceColors=s.sourceColors}
        render()
    end},{
        swatch(hex),ui.label({text=name,flexGrow=1}),label(hex),ui.glyph({name="chevron-right",size=17}),
    })
end
local function editor()
    local key=editing.key
    local hex=colors[key](s)
    local function apply(v)
        if v:sub(1,1)~="#" then v="#"..v end
        if scenes.hex(v) then edit(key,v:upper()) end
    end
    local rows={
        ui.row({gap=10,align="center"},{
            title(editing.name),ui.button({text="Reset",controlSize="sm",variant="outline",
                onClick=function()
                    s[key],s.sourceColors=editing.original,editing.sourceColors
                    submit()
                end}),
            ui.button({text="Done",controlSize="sm",variant="primary",
                onClick=function() editing=nil;render() end}),
        }),
        ui.box({height=66,fill=hex,radius=6,border="on_surface/0.3",borderWidth=1}),
        ui.row({gap=8,align="center"},{
            title(hex),
            ui.input({key="hex-"..key,placeholder="Paste hex",width=134,controlSize="sm",onChange=apply}),
            ui.button({text="Picker",glyph="palette",variant="outline",controlSize="sm",onClick=function()
                noctalia.openColorPicker(hex,function(v) if v then apply(v) end end)
            end}),
        }),
    }
    for i,name in ipairs({"Red","Green","Blue"}) do
        local pos=2*i
        local value=tonumber(hex:sub(pos,pos+1),16)
        table.insert(rows,slider(name,value,0,255,1,"",function(v)
            local current=colors[key](s)
            -- A slider may echo a programmatic reset. Keep inherited colors linked.
            if v==tonumber(current:sub(pos,pos+1),16) then return end
            edit(key,current:sub(1,pos-1)..string.format("%02X",v)..current:sub(pos+2))
        end))
    end
    if key=="moonColor" or key=="starColor" or key=="accent" then
        table.insert(rows,button("Follow text color",function() edit(key,nil) end,s[key]==nil))
    end
    local grays={}
    for i=0,9 do
        local gray="#"..string.rep(string.format("%02X",math.floor(255*i/9)),3)
        table.insert(grays,ui.box({fill=gray,height=30,flexGrow=1,radius=4,tooltip=gray,
            border="on_surface/0.3",borderWidth=1,onClick=function() apply(gray) end}))
    end
    table.insert(rows,ui.row({gap=6},grays))
    return ui.column({key="editor",gap=18},rows)
end

local paletteName=""
local palettePage=1
local paletteRev=0
local deleting
local function paletteList()
    local data=palettes.get()
    local pages=math.max(1,math.ceil(#data.items/5))
    palettePage=math.min(pages,palettePage)
    local function add()
        if palettes.add(s,paletteName) then
            paletteName=""
            palettePage=1
            paletteRev+=1
            deleting=nil
            render()
        end
    end
    local body={
        ui.row({gap=8},{
            ui.input({key="palette"..paletteRev,value=paletteName,placeholder="Palette name",flexGrow=1,
                controlSize="sm",onChange=function(v) paletteName=v end,onSubmit=function(v) paletteName=v;add() end}),
            ui.button({text="Save colors",controlSize="sm",variant="primary",onClick=add}),
        }),
        label("Star a palette to mark it and apply its colors."),
    }
    for index=(palettePage-1)*5+1,math.min(palettePage*5,#data.items) do
        local p=data.items[index]
        local function apply()
            palettes.apply(s,index)
            submit()
        end
        local row={
            ui.row({gap=6,align="center",flexGrow=1,onClick=apply,tooltip=p.name},{
                swatch(p.ink,"Text"),swatch(p.glow,"Glow"),swatch(p.bg,"Background"),
                swatch(scenes.accent(p),if p.accent then "Accent "..p.accent else "Accent follows text"),
                ui.label({text=p.name,maxWidth=113,maxLines=1}),
            }),
        }
        if deleting==index then
            table.insert(row,ui.button({text="Cancel",controlSize="sm",variant="outline",
                onClick=function() deleting=nil;render() end}))
            table.insert(row,ui.button({text="Delete",controlSize="sm",variant="destructive",
                onClick=function() palettes.remove(index);deleting=nil;render() end}))
        else
            table.insert(row,ui.button({glyph="star",controlSize="sm",tooltip="Mark as favorite and apply",
                variant=if data.preferred==index then "primary" else "outline",
                onClick=function()
                    if palettes.prefer(index) and palettes.get().preferred==index then apply() end
                    render()
                end}))
            table.insert(row,ui.button({text="Apply",variant="outline",controlSize="sm",onClick=apply}))
            table.insert(row,ui.button({glyph="trash",controlSize="sm",tooltip="Delete palette",
                onClick=function() deleting=index;render() end}))
        end
        table.insert(body,ui.row({key="palette-row-"..index,gap=6,height=42,align="center"},row))
    end
    local function move(n)
        deleting=nil
        palettePage+=n
        render()
    end
    table.insert(body,ui.row({key="palette-pages",gap=6,align="center"},{
        ui.button({text="Restore defaults",variant="outline",controlSize="sm",flexGrow=1,
            onClick=function() palettes.restore();render() end}),
        ui.button({glyph="chevron-left",enabled=palettePage>1,controlSize="sm",onClick=function() move(-1) end}),
        label(palettePage.." / "..pages),
        ui.button({glyph="chevron-right",enabled=palettePage<pages,controlSize="sm",onClick=function() move(1) end}),
    }))
    return ui.column({key="palettes",gap=12},body)
end

local function petSettings()
    local coats={}
    local options=if s.shape==scenes.hamster then scenes.coats else {scenes.models[s.shape],scenes.coats[2],scenes.coats[3]}
    for _,coat in ipairs(options) do
        local c=coat.colors
        table.insert(coats,button(if coat==scenes.models[s.shape] then "Original" else coat.name,function()
            s.ink,s.glow,s.accent=c[2],c[3],c[4]
            submit()
        end,scenes.ink(s)==c[2] and scenes.glow(s)==c[3] and scenes.accent(s)==c[4]))
    end
    local body={
        label("Coat"),ui.row({gap=5},coats),color(if s.shape==scenes.hamster then "Paws and ears" else "Accent","accent"),
        ui.separator({color="on_surface/0.18"}),
        toggle("Paw prints",s.tracks~=false,function(v) edit("tracks",v) end),
    }
    return ui.column({key="pet",gap=14},body)
end
local function sceneSettings()
    if scenes.isPet(s.shape) then return petSettings() end
    local model=scenes.models[s.shape]
    local body={}
    if model then
        for _,c in ipairs(model.controls) do
            local key=c[2]
            table.insert(body,slider(c[1],s[key] or c[3] or 100,if c[3] then 1 else 0,
                c[3] or 200,1,if c[3] then "" else "%",function(v) edit(key,v) end))
        end
        table.insert(body,color("Accent","accent"))
    else
        table.insert(body,toggle("Moons and shadows",s.moons~=false,function(v) edit("moons",v) end))
        if s.moons~=false then table.insert(body,color("Moon color","moonColor")) end
    end
    table.insert(body,ui.separator({color="on_surface/0.18"}))
    if scenes.isReef(s.shape) then
        table.insert(body,slider("Swim range",s.route or 100,25,125,1,"%",function(v) edit("route",v) end))
        table.insert(body,slider("Small fish",s.shoal or 24,0,48,1,"",function(v) edit("shoal",v) end))
        table.insert(body,slider("Plankton",s.plankton or 135,0,600,1,"",function(v) edit("plankton",v) end))
        table.insert(body,color("Water life","starColor"))
        return ui.column({key="reef"..s.shape,gap=12},body)
    end
    if s.shape==scenes.koi then
        table.insert(body,slider("Motes",s.motes or 65,0,600,1,"",function(v) edit("motes",v) end))
        table.insert(body,color("Mote color","starColor"))
        return ui.column({key="koi",gap=14},body)
    end
    table.insert(body,toggle("Stars",s.stars~=false,function(v) edit("stars",v) end))
    if s.stars~=false then
        table.insert(body,slider("Amount",s.starCount or 220,1,600,1,"",function(v) edit("starCount",v) end))
        table.insert(body,color("Star color","starColor"))
    end
    return ui.column({key="space"..s.shape,gap=14},body)
end
local function framingSettings()
    local mode=s.framing or 1
    local items={}
    for i,name in ipairs(scenes.framing) do
        table.insert(items,button(name,function()
            s.framing=i
            s.size=100
            submit()
        end,mode==i))
    end
    local descriptions={
        "Show the whole image against the background color.",
        "Fill the screen and trim edges without stretching.",
        "Fill the screen by changing the image proportions.",
    }
    return ui.column({key="framing",gap=15},{
        ui.row({gap=5},items),
        label(descriptions[mode]),
        adjust("Scale","size",25,200,1,"%"),
        ui.separator({color="on_surface/0.18"}),
        label("Position"),
        slider("Horizontal",s.alignX or 50,0,100,1,"%",function(v) edit("alignX",v) end),
        slider("Vertical",s.alignY or 50,0,100,1,"%",function(v) edit("alignY",v) end),
        button("Center image",function()
            s.alignX,s.alignY=50,50
            submit()
        end,false),
        label("An axis only moves when the image and screen sizes differ."),
    })
end
local snowCount=44
local function settings()
    if editing then return editor() end
    if tab=="Scene" then return sceneSettings() end
    if tab=="Framing" then return framingSettings() end
    if tab=="Palettes" then return paletteList() end
    local picture=s.shape==7
    local body={}
    local function add(node) table.insert(body,node) end
    if tab=="Seasons" then
        add(toggle("Falling particles",s.snow>0,function(on)
            if not on then snowCount=s.snow end
            edit("snow",if on then snowCount else 0)
        end))
        add(adjust("Amount","snow",0,240,1,""))
        add(adjust("Fall speed","speed",1,200,1,"%"))
        add(choices("season",scenes.seasons,1))
        local season=s.season or 1
        add(color(({"Snow","Petal","Seed","Leaf"})[season].." color",scenes.seasonKeys[season]))
        add(label(({"Winter · snowflakes","Spring · blossom petals","Summer · dandelion seeds","Autumn · maple leaves"})[season]))
    elseif tab=="Motion" then
        if s.shape==scenes.jupiter then
            local rates=scenes.orbitSpeeds
            local rate=s.orbitSpeed or 1
            add(slider("Orbit speed",table.find(rates,rate),1,#rates,1,"×",function(i)
                edit("orbitSpeed",rates[i])
            end,rate))
            local unit=if rate<60 then rate.." seconds" elseif rate==60 then "1 minute"
                elseif rate==3600 then "1 hour" else (rate/60).." minutes"
            add(label(if rate==1 then "Jupiter and its moons follow the system clock."
                else "1 second = "..unit..". Set 1× to return to now."))
            add(ui.separator({color="on_surface/0.18"}))
        elseif scenes.isPet(s.shape) then
            add(toggle("Run",scenes.moving(s),function(v) edit("run",v) end))
        elseif s.shape==scenes.koi or scenes.isReef(s.shape) then
            add(toggle("Swim",scenes.moving(s),function(v) edit("swim",v) end))
        elseif scenes.models[s.shape] then
            add(toggle("Animate scene",scenes.moving(s),function(v) edit("spaceMotion",v) end))
        elseif not picture then
            add(toggle(scenes.motions[s.shape],s.motion,function(v) edit("motion",v) end))
        end
        local model=scenes.models[s.shape]
        if model and model.wave then
            local name,key=model.wave[1],model.wave[2]
            add(slider(name,s[key] or 100,0,100,1,"%",function(v) edit(key,v) end))
        end
        add(toggle(if s.shape==scenes.jupiter then "Planet shimmer" else "Shimmer",
            s.shimmer,function(v) edit("shimmer",v) end))
        if scenes.isSpace(s.shape) and s.stars~=false then
            add(toggle("Star twinkle",s.starTwinkle~=false,function(v) edit("starTwinkle",v) end))
            add(toggle("Star drift",s.starDrift~=false,function(v) edit("starDrift",v) end))
        end
        add(adjust(if s.shape==scenes.jupiter then "FX speed" else "Speed","motionSpeed",1,200,1,"%"))
        add(ui.separator({color="on_surface/0.18"}))
        add(adjust("FPS limit","fps",5,120,1,""))
        add(label(if s.shape==scenes.jupiter then "FX speed controls effects on the planet and stars."
            elseif scenes.isPet(s.shape) then "Up to 60 fps in turns, 30 fps while running."
            elseif scenes.isReef(s.shape) then "Swimming and currents run at up to 24 fps."
            elseif s.shape==scenes.koi then "Fish and ripples move together at up to 24 fps."
            elseif scenes.models[s.shape] then "Speed also controls stars. Scene animation runs up to 24 fps."
            else "Frame limit applies to the whole wallpaper."))
    else
        add(ui.column({gap=3},{
            color(if scenes.isPet(s.shape) then "Markings" else "Text","ink"),
            color(if scenes.isPet(s.shape) then "Fur" else "Glow","glow"),color("Background","bg"),
        }))
        add(ui.separator({color="on_surface/0.18"}))
        add(adjust("Glow level","glowLevel",0,200,1,"%"))
        if picture then
            add(button("Framing · "..scenes.framing[s.framing or 1].." · "..s.size.."%",function()
                tab="Framing"
                render()
            end,false))
            add(toggle("Invert image",s.invert,function(v) edit("invert",v) end))
        else
            add(adjust("Scale","size",25,200,1,"%"))
        end
        add(label("Detail"))
        add(choices("detail",scenes.details))
        if picture and s.sourceColors==nil then
            add(label("Choose the image again to recover its original colors."))
        elseif picture or scenes.hasSettings(s.shape) then
            local original=picture and s.sourceColors and not s.invert and s.bg==scenes.imageBackground
            add(button("Original colors",function() scenes.originalColors(s);submit() end,original))
        end
    end
    return ui.column({key=tab,gap=15},body)
end

local function source()
    local shapes={{},{},{},{}}
    local columns=if group==1 then 5 else 3
    local tabs={}
    for i,name in ipairs(collections) do
        table.insert(tabs,button(name,function() group=i;render() end,group==i))
    end
    for index,i in ipairs(members[group]) do
        local name=scenes.names[i]
        local row=math.ceil(index/columns)
        table.insert(shapes[row],button(name,function()
            editing=nil
            if scenes.hasSettings(i) then tab="Scene" end
            scenes.select(s,i)
            submit()
        end,s.shape==i))
    end
    local quick={}
    local lib=state.get("library") or {items={}}
    for i,item in ipairs(lib.items) do
        if i>3 then break end
        local name=item.name
        if utf8.len(name)>11 then name=name:sub(1,utf8.offset(name,11)-1).."…" end
        table.insert(quick,ui.button({text=name,variant=if group==1 then "secondary" else "outline",tooltip=item.name,enabled=not pending,
            controlSize="sm",fontSize=13,flexGrow=1,onClick=function() choose(item.id) end}))
    end
    local body={
        ui.row({gap=6,height=32,align="center"},{
            title(scenes.names[s.shape]),
            ui.button({text="Fit",variant=if not preview.crop then "primary" else "outline",controlSize="sm",
                onClick=function() preview.crop=false;preview.change(s);render() end}),
            ui.button({text="100%",variant=if preview.crop then "primary" else "outline",controlSize="sm",
                onClick=function() preview.crop=true;preview.change(s);render() end}),
        }),
        ui.row({key="preview",height=225},{preview.view()}),
        ui.row({key="import",gap=8,height=38},{
            ui.button({text=if pending then "Importing…" else "Choose image",glyph="folder",
                enabled=not pending,variant=if s.shape==7 then "primary" else "secondary",flexGrow=1,
                onClick=function()
                    preview.stop()
                    files.start(wallpaper())
                    selecting=true
                    render()
                end}),
            ui.button({text="Use wallpaper",tooltip="Use current system wallpaper",glyph="photo",enabled=not pending,variant="outline",
                flexGrow=1,onClick=function() import(wallpaper()) end}),
        }),
        ui.row({gap=5,height=28},tabs),
        ui.row({key="shapes1",gap=6,height=32},shapes[1]),
        ui.row({key="shapes2",gap=6,height=32},shapes[2]),
    }
    if #shapes[3]>0 then table.insert(body,ui.row({key="shapes3",gap=6,height=32},shapes[3])) end
    if #shapes[4]>0 then table.insert(body,ui.row({key="shapes4",gap=6,height=32},shapes[4])) end
    if #quick>0 then
        if #shapes[4]==0 then table.insert(body,label("Quick templates")) end
        table.insert(body,ui.row({key="quick",gap=6,height=32},quick))
    end
    return ui.column({width=400,gap=if #shapes[4]>0 then 5 elseif #shapes[3]>0 then 6 else 12},body)
end
render=function()
    if not opened then return end
    if selecting then files.view(function() browse(false) end,import,render);return end
    if browsing then catalog(state.get("library") or {items={},hidden=0});return end
    local active=state.get("active")==true
    local tabs={}
    local names={"Image","Motion","Seasons","Palettes"}
    if scenes.hasSettings(s.shape) then table.insert(names,3,"Scene") end
    if s.shape==7 then table.insert(names,3,"Framing") end
    for _,name in ipairs(names) do
        table.insert(tabs,button(name,function() tab=name;editing=nil;deleting=nil;render() end,tab==name))
    end
    panel.render(ui.column({key="studio",gap=18},{
        ui.row({gap=12,align="center"},{
            ui.label({text="asciispace",fontSize=21,fontWeight="bold",flexGrow=1}),
            ui.button({text="Templates",glyph="folders",variant="outline",controlSize="sm",
                enabled=not pending,onClick=function() browse(true) end}),
            label(if active then "On" else "Off"),
            ui.toggle({checked=active,onChange=function(v) state.set("switch",v=="true") end}),
        }),
        ui.separator({color="on_surface/0.18"}),
        ui.row({gap=28,align="start"},{
            source(),
            ui.column({flexGrow=1,gap=18},{
                ui.row({gap=5},tabs),
                settings(),
            }),
        }),
    }))
end
function onOpen()
    opened=true
    deleting=nil
    sync()
    browse(false)
end
function onClose()
    opened=false
    -- Noctalia restores its last tree before onOpen, so drop temporary paths.
    panel.render(ui.column({},{}))
    preview.stop()
    if selecting then files.close();selecting=false end
end
function onFrameTick(delta)
    if opened and not selecting and not browsing then preview.tick(s,delta) end
end
state.watch("scene",function()
    sync()
    if opened and not selecting and not browsing then preview.change(s) end
    render()
end)
state.watch("active",render)
state.watch("library",render)
