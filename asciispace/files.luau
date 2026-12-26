local files={}
local home=noctalia.expandPath("~")
local current={folder=home,items={},places={},page=1,pages=1,total=0}
local history,future={},{}
local grid,hidden=true,false
local initial,wallpaper,loading,message
local request,draft,field=0,"",0
local thumbnails,workers={},0
local function parent(path)
    local up=path:match("^(.*)/[^/]+$")
    return if up and up~="" then up else "/"
end
local function join(path,name)
    return (if path=="/" then "" else path).."/"..name
end
function files.supported(path)
    local ext=path:lower():match("%.([^%.]+)$")
    return ext and ({png=true,jpg=true,jpeg=true,webp=true})[ext]
end

-- Keep the shell's texture cache away from full-size source images. At most
-- two conversions may run, and leaving a folder drops all remaining work.
local function pump(render)
    while workers<2 and #thumbnails>0 do
        local item=table.remove(thumbnails,1)
        local token=request
        local ok=noctalia.runAsync({"ffmpeg","-v","error","-nostdin","-protocol_whitelist","file",
            "-threads","1","-f","image2","-pattern_type","none","-i",join(current.folder,item.name),
            "-frames:v","1","-filter_threads","1","-vf","scale=220:128:force_original_aspect_ratio=decrease:flags=area",
            "-threads","1","-c:v","mjpeg","-q:v","4","-f","image2pipe","pipe:1"},function(result)
            workers-=1
            if token==request and result.exitCode==0 and not result.stdoutTruncated and #result.stdout>0 then
                item.ready=noctalia.writeFile(item.thumb..".tmp",result.stdout)
                    and noctalia.renameFile(item.thumb..".tmp",item.thumb)
                if item.ready then render() end
            end
            pump(render)
        end)
        if ok then workers+=1 end
    end
end

function files.close()
    request+=1
    thumbnails={}
    loading=false
    initial=nil
end
function files.start(path)
    files.close()
    draft=""
    message=nil
    wallpaper=if path and path:sub(1,1)=="/" then parent(path) else noctalia.wallpaperDirectory()
    if not wallpaper or wallpaper=="" then wallpaper=home end
    if not current.loaded then current.folder=noctalia.expandPath(wallpaper) end
    initial=current.folder
end

local function compact(s,n)
    s=s:gsub("%c"," ")
    return if (utf8.len(s) or 0)>n then s:sub(1,utf8.offset(s,n)-1).."…" else s
end
local function short(text,icon,action,tooltip,enabled)
    return ui.button({text=text,glyph=icon,onClick=action,tooltip=tooltip,enabled=enabled~=false,
        variant="outline",controlSize="sm"})
end
local function caption(text)
    return ui.label({text=text,color="on_surface_variant",fontSize=13})
end
local function location(path,navigate)
    local parts={}
    local cursor=path
    for i=1,3 do
        local dir=cursor
        local name=dir:match("([^/]+)$") or "/"
        local label=if i==1 then 18 else 9
        table.insert(parts,1,ui.button({text=compact(name,label),tooltip=dir,variant="ghost",
            fontSize=13,controlSize="sm",onClick=function() navigate(dir) end}))
        if dir=="/" then break end
        cursor=parent(dir)
        if i<3 then table.insert(parts,1,caption("›")) end
    end
    return ui.row({flexGrow=1,align="center"},parts)
end

function files.view(back,select,render)
    local function load(path,page,move)
        files.close()
        local token,submitted=request,draft
        loading=true
        message=nil
        local function failed(reason)
            loading=false
            message=reason
        end
        local ok=noctalia.runAsync({"node",noctalia.pluginDir().."/browse.mjs",path,tostring(page or 1),
            if grid then "12" else "80",if hidden then "yes" else "no",if grid then "grid" else "list"},function(result)
            if token~=request then return end
            local parsed,nextPage=pcall(noctalia.json.decode,result.stdout)
            if result.exitCode~=0 or not parsed or type(nextPage)~="table" then
                failed("Could not read the folder. Check Node.js.")
            elseif nextPage.error then
                failed(nextPage.error)
            elseif nextPage.image then
                loading=false
                select(nextPage.image)
                return
            else
                -- Inputs keep their own text. Replace the field after a
                -- successful navigation, preserving edits made while waiting.
                if draft==submitted and draft~="" then draft="";field+=1 end
                if move or nextPage.folder~=current.folder then
                    local target=if move=="back" then future else history
                    if move then table.remove(if move=="back" then history else future) else future={} end
                    if current.loaded then
                        table.insert(target,{path=current.folder,page=current.page})
                        if #target>80 then table.remove(target,1) end
                    end
                end
                current=nextPage
                current.loaded=true
                loading=false
                for _,item in ipairs(current.items) do
                    if item.thumb and not item.ready then table.insert(thumbnails,item) end
                end
                pump(render)
            end
            render()
        end)
        if not ok then failed("Could not start the file browser") end
    end
    local function navigate(path,page,move)
        load(path,page,move)
        render()
    end
    local function submit(text)
        local path=text:match("^%s*(.-)%s*$")
        if path=="" then return end
        path=path:match('^"(.*)"$') or path:match("^'(.*)'$") or path
        if path:sub(1,1)=="~" then path=noctalia.expandPath(path)
        elseif path:sub(1,1)~="/" and path:sub(1,7)~="file://" then path=join(current.folder,path) end
        navigate(path)
    end
    if initial then load(initial,current.page) end

    local places,seen={},{}
    local function place(name,icon,path)
        path=noctalia.expandPath(path)
        if seen[path] then return end
        seen[path]=true
        table.insert(places,ui.button({text=compact(name,14),glyph=icon,tooltip=path,contentAlign="start",
            variant=if current.folder==path then "primary" else "ghost",controlSize="sm",fontSize=13,
            onClick=function() navigate(path) end}))
    end
    place("Home","home",home)
    place("Wallpapers","photo",wallpaper)
    for _,link in ipairs(current.places) do place(link.label,"folder",link.path) end
    table.insert(places,ui.separator({spacing=6}))
    place("Filesystem","device-desktop","/")
    for _,mount in ipairs(noctalia.diskMounts()) do
        place(mount.path:match("([^/]+)$") or mount.path,"device-sd-card",mount.path)
    end

    local rows={}
    if loading then table.insert(rows,caption("Opening…"))
    elseif current.total==0 then table.insert(rows,caption("No images or folders here"))
    else
        local row={}
        for i,item in ipairs(current.items) do
            local path=join(current.folder,item.name)
            local function pick()
                if item.dir then navigate(path)
                else files.close();select(path) end
            end
            local glyph=if item.dir then "folder" else "photo"
            if grid then
                local icon=if item.ready then ui.image({path=item.thumb,width=148,height=95,fit="contain",radius=5})
                    else ui.glyph({name=glyph,size=32,color="primary"})
                table.insert(row,ui.column({width=154,gap=5,align="center",tooltip=item.name,onClick=pick},{
                    ui.row({height=99,align="center",justify="center"},{icon}),
                    ui.label({text=item.name,maxWidth=150,maxLines=1,fontSize=12}),
                }))
                if #row==4 or i==#current.items then
                    while #row<4 do table.insert(row,ui.column({width=154},{})) end
                    table.insert(rows,ui.row({gap=8,justify="space_between"},row))
                    row={}
                end
            else
                table.insert(rows,ui.button({text=compact(item.name,68),glyph=glyph,tooltip=item.name,
                    contentAlign="start",variant="ghost",controlSize="sm",onClick=pick}))
            end
        end
    end
    local footer={caption(message or (tostring(current.total).." items")),ui.spacer({flexGrow=1})}
    if current.pages>1 then
        local function go(page) navigate(current.folder,math.clamp(page,1,current.pages)) end
        table.insert(footer,short(nil,"chevron-left",function() go(current.page-1) end,"Previous page",current.page>1))
        table.insert(footer,ui.input({key="page"..current.page,value=tostring(current.page),width=70,controlSize="sm",
            onSubmit=function(v) if v:match("^%d+$") then go(tonumber(v)) end end}))
        table.insert(footer,caption("/ "..current.pages))
        table.insert(footer,short(nil,"chevron-right",function() go(current.page+1) end,"Next page",current.page<current.pages))
    end
    local function step(stack,direction)
        local entry=stack[#stack]
        if entry then navigate(entry.path,entry.page,direction) end
    end
    panel.render(ui.column({key="files",gap=14},{
        ui.row({align="center",gap=10},{
            short("Studio","arrow-left",back),
            ui.label({text="Choose image",fontWeight="bold",fontSize=20}),
            ui.input({key="path"..field,value=draft,placeholder="Paste an image or folder path",focus=true,flexGrow=1,
                onChange=function(v) draft=v end,onSubmit=submit}),
            ui.button({text="Open",variant="primary",onClick=function() submit(draft) end}),
        }),
        ui.row({gap=6,align="center"},{
            short(nil,"arrow-left",function() step(history,"back") end,"Back",#history>0),
            short(nil,"arrow-right",function() step(future,"forward") end,"Forward",#future>0),
            short(nil,"arrow-up",function() navigate(parent(current.folder)) end,"Up",current.folder~="/"),
            short(nil,"refresh",function() navigate(current.folder,current.page) end,"Reload"),
            location(current.folder,navigate),
            caption("Hidden"),
            ui.toggle({checked=hidden,onChange=function(v) hidden=v=="true";navigate(current.folder) end}),
            short(if grid then "List" else "Grid",if grid then "list" else "layout-grid",function()
                local index=(current.page-1)*(if grid then 12 else 80)
                grid=not grid
                navigate(current.folder,math.floor(index/(if grid then 12 else 80))+1)
            end),
        }),
        ui.row({gap=15,height=424},{
            ui.column({width=168},{ui.scroll({gap=5,flexGrow=1},places)}),
            ui.separator({orientation="vertical"}),
            ui.scroll({key="items"..request,gap=if grid then 12 else 2,flexGrow=1},rows),
        }),
        ui.row({align="center",gap=10},footer),
    }))
end
return files
