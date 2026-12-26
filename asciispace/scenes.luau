local scenes = {jupiter=26,helix=31,koi=35,hamster=36,cat=37,dog=38,fox=39,penguin=40,manta=23,shark=41,clown=42,tang=43,lion=44}
-- Stable one-based IDs, including the image slot at 7. Removed shapes
-- leave gaps so existing templates always select the same drawing.
scenes.names = {"Rift", "Moth", "Star", "Quill", "Moon", "Thorn", "Image",
    "Luna", "Saturn", "Jelly", "Bloom", [13]="Tide", [14]="Abyss", [16]="Eclipse", [17]="Galaxy",
    [21]="Aurora", [22]="Sakura", [23]="Manta", [24]="Eye", [25]="Peaks", [26]="Jupiter"}
scenes.motions = {"Split","Flap wings","Spin","Bend","Orbit","Unfurl",
    [8]="Rotate",[9]="Orbit",[10]="Swim",[11]="Open petals",[13]="Ripples",
    [14]="Swirl",[16]="Move shadow",[17]="Revolve",[21]="Drift",
    [22]="Fall",[23]="Glide",[24]="Blink",[25]="Move fog"}
scenes.coats={
    {name="Golden",colors={"#07080C","#FFF2D6","#FFAE52","#FF9D87"}},
    {name="Winter",colors={"#07080C","#FFFFFF","#D2D3E2","#FFACA6"}},
    {name="Smoky",colors={"#07080C","#FFF1D7","#807C9E","#F1A298"}},
}
-- Each model supplies the original background, ink, glow and accent.
-- The three controls follow the same order as the projection in space.h.
scenes.models={
    [27]={name="Whirlpool",wave={"Arm wave","armWave"},colors={"#030711","#C0EFFF","#4169CF","#FFDB9C"},
        controls={{"Arm density","arms"},{"Companion","companion"},{"Tilt","spiralTilt"}}},
    [28]={name="Nursery",wave={"Spiral light","spiralLight"},colors={"#080712","#FFCB98","#B85A43","#CFEEFF"},
        controls={{"Planets","planets",4},{"Disk density","diskDensity"},{"Tilt","diskTilt"}}},
    [29]={name="Comet",wave={"Tail wave","tailWave"},colors={"#020910","#83DCFF","#1183AC","#FFDFA7"},
        controls={{"Dust tail","dustTail"},{"Ion tail","ionTail"},{"Nucleus","nucleus"}}},
    [30]={name="Binary",wave={"Gas pulses","gasPulses"},colors={"#080410","#ADEDFF","#3159E8","#FF7846"},
        controls={{"Separation","separation"},{"Orbit tilt","binaryTilt"},{"Gas stream","gasStream"}}},
    [scenes.helix]={name="Helix",wave={"Color wave","colorWave"},colors={"#030610","#81FBFF","#2349AE","#FF7397"},
        controls={{"Shell width","shellWidth"},{"Core glow","coreGlow"},{"Filaments","filaments"}}},
    [32]={name="Sombrero",wave={"Disk sweep","diskSweep"},colors={"#060610","#97AFFF","#684887","#FFDC99"},
        controls={{"Disk tilt","galaxyTilt"},{"Dust lane","dustLane"},{"Core light","coreLight"}}},
    [33]={name="Pulsar",wave={"Beam pulses","beamPulses"},colors={"#030411","#ACFFFF","#2479FF","#CE7CFF"},
        controls={{"Axis tilt","axisTilt"},{"Beam width","beamWidth"},{"Field lines","fieldLines"}}},
    [34]={name="Sun",wave={"Corona wave","coronaWave"},colors={"#0C0305","#FF7240","#DE3611","#FFE6A3"},
        controls={{"Flares","flares"},{"Corona","corona"},{"Sunspots","sunspots"}}},
    [scenes.manta]={name="Manta",reef=true,colors={"#020912","#4278AA","#0D2248","#9DFCF8"},
        controls={{"Wing stroke","wingStroke"},{"Tail sway","rayTail"},{"Spots","raySpots"}}},
    [scenes.shark]={name="Whale shark",reef=true,colors={"#020912","#83A6BF","#1D3853","#C6F4F2"},
        controls={{"Tail sweep","sharkTail"},{"Spots","sharkSpots"},{"Fin span","sharkFins"}}},
    [scenes.clown]={name="Clownfish",reef=true,colors={"#020912","#FF9137","#C64114","#FFF6DF"},
        controls={{"Tail sweep","clownTail"},{"Stripe width","clownBands"},{"Fin span","clownFins"}}},
    [scenes.tang]={name="Blue tang",reef=true,colors={"#020912","#50CAFF","#1432BC","#FFDA49"},
        controls={{"Tail sweep","tangTail"},{"Markings","tangMarks"},{"Fin span","tangFins"}}},
    [scenes.lion]={name="Lionfish",reef=true,colors={"#020912","#FF9465","#80213D","#FFE6BD"},
        controls={{"Tail sweep","lionTail"},{"Stripes","lionStripes"},{"Fan spread","lionFins"}}},
    [scenes.koi]={name="Koi",colors={"#020910","#9EFFF4","#167BB2","#FF8151"},
        controls={{"Tail sweep","tailSweep"},{"Markings","markings"},{"Ripples","ripples"}}},
    [scenes.cat]={name="Cat",colors={"#07080C","#E6DCFA","#A1A6C4","#DD5C64"},controls={}},
    [scenes.dog]={name="Dog",colors={"#07080C","#FFF6DF","#E7A151","#45989B"},controls={}},
    [scenes.fox]={name="Fox",colors={"#07080C","#FFF6DF","#E26428","#391F22"},controls={}},
    [scenes.penguin]={name="Penguin",colors={"#030A11","#F2FFFF","#597AA1","#FFAD54"},controls={}},
    [scenes.hamster]={name="Hamster",colors=scenes.coats[1].colors,controls={}},
}
for id,model in pairs(scenes.models) do scenes.names[id]=model.name end
function scenes.hasSettings(id) return id==scenes.jupiter or scenes.models[id]~=nil end
function scenes.isPet(id) return id>=scenes.hamster and id<=scenes.penguin end
function scenes.isReef(id) return scenes.models[id]~=nil and scenes.models[id].reef==true end
function scenes.isSpace(id) return scenes.hasSettings(id) and not scenes.isReef(id) and id~=scenes.koi and not scenes.isPet(id) end
function scenes.moving(s)
    if scenes.isPet(s.shape) then return s.run~=false end
    if s.shape==scenes.koi or scenes.isReef(s.shape) then return s.swim~=false end
    if scenes.models[s.shape] then return s.spaceMotion~=false end
    return s.motion==true
end
local retired={[12]=true,[15]=true,[18]=true,[19]=true,[20]=true}
function scenes.restore(s)
    if type(s)~="table" then return s end
    local oldHelix=s.shape==scenes.helix and s.colorWave==nil
    if oldHelix or retired[s.shape] or s.breathe~=nil or s.wide~=nil or s.orbitDate~=nil or s.hold~=nil or s.name=="Triple transit" then
        local copy=table.clone(s)
        if oldHelix then copy.colorWave=0 end
        if retired[s.shape] then copy.shape=8 end
        copy.breathe=nil
        copy.wide=nil
        if copy.name=="Triple transit" then copy.name="Jupiter" end
        copy.orbitDate=nil
        copy.hold=nil
        return copy
    end
    return s
end
scenes.orbitSpeeds={1,5,10,30,60,120,300,600,1200,1800,3600}
scenes.framing={"Fit","Crop","Stretch"}
scenes.imageBackground="#020308"
scenes.details = {"Coarse","Classic","Fine","Ultra"}
-- The original palette indices remain readable in saved scenes.
local inks = {"#FFDEE6","#DBF5FF","#D6FFDB","#F8E6FF","#FFF1C7","#F4F7FF"}
local glows = {"#86182C","#226AD2","#19AA66","#8136DC","#DE530C","#7181A0"}
function scenes.ink(s) return s.ink or inks[s.color] end
function scenes.glow(s) return s.glow or glows[s.color] end
function scenes.moonColor(s) return s.moonColor or scenes.ink(s) end
function scenes.accent(s) return s.accent or scenes.ink(s) end
function scenes.starColor(s) return s.starColor or scenes.ink(s) end
scenes.seasons={"Snow","Petals","Seeds","Leaves"}
scenes.seasonKeys={"snowColor","petalColor","seedColor","leafColor"}
local tints={"#F4F7FF","#FFAACA","#F5EDBD","#FF9834"}
function scenes.fallColor(s)
    local season=s.season or 1
    return s[scenes.seasonKeys[season]] or tints[season]
end
function scenes.glowLevel(s) return s.glowLevel or 100 end
scenes.presets = {
    {name="Frost", shape=1, color=6, size=94, shimmer=true, snow=44, speed=80, fps=15, bg="#020308"},
    {name="Dusk", shape=2, color=4, size=82, shimmer=true, snow=18, speed=60, fps=12, bg="#090410"},
    {name="Eclipse", shape=5, color=1, size=90, shimmer=true, snow=0, speed=100, fps=10, bg="#060103"},
    {name="Jupiter",shape=scenes.jupiter,color=5,size=100,detail=2,shimmer=false,
        snow=0,speed=100,fps=24,bg="#05070F",ink="#FEDEA5",glow="#A15549",motion=true,motionSpeed=100},
}
function scenes.originalColors(s)
    if s.shape==7 then
        s.sourceColors,s.invert,s.bg=true,false,scenes.imageBackground
        return
    end
    local model=scenes.models[s.shape]
    if model then
        local c=model.colors
        s.bg,s.ink,s.glow,s.accent=c[1],c[2],c[3],c[4]
    elseif s.shape==scenes.jupiter then
        local jupiter=scenes.presets[4]
        s.bg,s.ink,s.glow,s.moonColor=jupiter.bg,jupiter.ink,jupiter.glow,nil
    end
    s.starColor=if scenes.isReef(s.shape) then "#276578" else nil
end
local function modelPreset(p)
    p.color,p.detail,p.fps=3,3,24
    p.shimmer,p.snow,p.speed,p.motionSpeed=false,0,100,100
    scenes.originalColors(p)
    p.starColor=if p.shape==scenes.koi then "#94D1FA" else "#BCD3FF"
    table.insert(scenes.presets,p)
end
modelPreset({name="Helix",shape=scenes.helix,size=96,glowLevel=112,colorWave=100,
    shellWidth=110,coreGlow=128,filaments=142,starCount=142,starTwinkle=false,starDrift=false})
modelPreset({name="Koi",shape=scenes.koi,size=103,glowLevel=104,motes=65})
local hamster={name="Hamster",shape=scenes.hamster,size=100,color=3,detail=4,
    shimmer=false,snow=0,speed=100,motionSpeed=100,fps=30}
scenes.originalColors(hamster)
table.insert(scenes.presets,hamster)
local function hex(s)
    return type(s)=="string" and string.match(s,"^#%x%x%x%x%x%x$")~=nil
end
scenes.hex=hex
-- Models have distinct native palettes. Switching between them should not
-- overwrite a custom palette from another scene or an imported picture.
local colorKeys={"bg","ink","glow","accent","starColor"}
local function validColors(colors)
    if type(colors)~="table" or not hex(colors.bg) then return false end
    for _,key in ipairs(colorKeys) do
        if colors[key]~=nil and not hex(colors[key]) then return false end
    end
    return true
end
function scenes.select(s,id)
    if s.shape==id then return end
    local from=if scenes.models[s.shape] then tostring(s.shape) else "base"
    local to=if scenes.models[id] then tostring(id) else "base"
    s.shape=id
    if id==scenes.helix and s.colorWave==nil then s.colorWave=100 end
    if from==to then return end
    local saved=if type(s.modelColors)=="table" then table.clone(s.modelColors) else {}
    local current={}
    for _,key in ipairs(colorKeys) do current[key]=s[key] end
    saved[from]=current
    local nextColors=saved[to]
    saved[to]=nil
    s.modelColors=saved
    if validColors(nextColors) then
        for _,key in ipairs(colorKeys) do s[key]=nextColors[key] end
    elseif scenes.models[id] then
        scenes.originalColors(s)
    end
end
function scenes.encode(s)
    local line=string.format("%d %d %d %d %d %d %d %d %s %d %s %s %s %d %d %d %d",
        s.shape-1,s.color-1,s.size,if (s.season or 1)==1 then 0 else s.season,if s.shimmer then 1 else 0,
        s.snow,s.speed,s.fps,s.bg:sub(2),s.detail or 3,scenes.ink(s):sub(2),scenes.glow(s):sub(2),
        scenes.fallColor(s):sub(2),scenes.glowLevel(s),if s.invert then 1 else 0,
        if scenes.moving(s) then 1 else 0,s.motionSpeed or s.speed)
    if s.shape==7 then
        line..=string.format(" %d %d %d %d",s.framing or 1,s.alignX or 50,s.alignY or 50,if s.sourceColors then 1 else 0)
    elseif scenes.isPet(s.shape) then
        line..=string.format(" %d %d %d",if s.interact==false then 0 else 1,tonumber(scenes.accent(s):sub(2),16),if s.tracks==false then 0 else 1)
    elseif scenes.hasSettings(s.shape) then
        local model=scenes.models[s.shape]
        -- The low bit formerly indicated wide framing.
        local koi=s.shape==scenes.koi
        local sky=if koi then 1 else 1+(if s.starTwinkle~=false then 2 else 0)+(if s.starDrift~=false then 4 else 0)
        if scenes.isReef(s.shape) then
            line..=string.format(" %d %d %d %s %s",s.shoal or 24,s.route or 100,s.plankton or 135,
                scenes.accent(s):sub(2),scenes.starColor(s):sub(2))
        else
            line..=string.format(" %d %d %d %s %s",sky,
                if s.moons==false then 0 else 1,if koi then s.motes or 65 elseif s.stars==false then 0 else s.starCount or 220,
                (if model then scenes.accent(s) else scenes.moonColor(s)):sub(2),scenes.starColor(s):sub(2))
        end
        if model then
            for _,control in ipairs(model.controls) do
                line..=string.format(" %d",s[control[2]] or control[3] or 100)
            end
            if model.wave then line..=string.format(" %d",s[model.wave[2]] or 100) end
        elseif (s.orbitSpeed or 1)>1 then
            local orbit=noctalia.state.get("orbitClock")
            line..=string.format(" %d %.9f %.6f",s.orbitSpeed,orbit.at,orbit.utc)
        end
    end
    return line
end
function scenes.valid(s)
    local function between(x,a,b)
        return type(x)=="number" and x%1==0 and x>=a and x<=b
    end
    if type(s)~="table" or not scenes.names[s.shape] then return false end
    for _,model in pairs(scenes.models) do
        local amount=model.wave and s[model.wave[2]]
        if amount~=nil and not between(amount,0,100) then return false end
        for _,c in ipairs(model.controls) do
            local v=s[c[2]]
            if v~=nil and not between(v,if c[3] then 1 else 0,c[3] or 200) then return false end
        end
    end
    return between(s.color,1,6)
        and (s.run==nil or type(s.run)=="boolean")
        and (s.tracks==nil or type(s.tracks)=="boolean")
        and (s.interact==nil or type(s.interact)=="boolean")
        and (s.swim==nil or type(s.swim)=="boolean")
        and (s.shoal==nil or between(s.shoal,0,48))
        and (s.route==nil or between(s.route,25,125))
        and (s.plankton==nil or between(s.plankton,0,600))
        and (s.motes==nil or between(s.motes,0,600))
        and (s.spaceMotion==nil or type(s.spaceMotion)=="boolean")
        and (s.accent==nil or hex(s.accent))
        and between(s.size,25,200) and between(s.snow,0,240)
        and between(s.speed,1,200) and between(s.fps,4,120)
        and type(s.shimmer)=="boolean"
        and hex(s.bg) and (s.ink==nil or hex(s.ink)) and (s.glow==nil or hex(s.glow))
        and (s.season==nil or between(s.season,1,#scenes.seasons))
        and (s.petalColor==nil or hex(s.petalColor))
        and (s.seedColor==nil or hex(s.seedColor))
        and (s.leafColor==nil or hex(s.leafColor))
        and (s.snowColor==nil or hex(s.snowColor))
        and (s.glowLevel==nil or between(s.glowLevel,0,200))
        and (s.framing==nil or between(s.framing,1,#scenes.framing))
        and (s.alignX==nil or between(s.alignX,0,100))
        and (s.alignY==nil or between(s.alignY,0,100))
        and (s.invert==nil or type(s.invert)=="boolean")
        and (s.sourceColors==nil or type(s.sourceColors)=="boolean")
        and (s.motion==nil or type(s.motion)=="boolean")
        and (s.motionSpeed==nil or between(s.motionSpeed,1,200))
        and (s.detail==nil or between(s.detail,1,4))
        and (s.orbitSpeed==nil or table.find(scenes.orbitSpeeds,s.orbitSpeed)~=nil)
        and (s.moons==nil or type(s.moons)=="boolean")
        and (s.stars==nil or type(s.stars)=="boolean")
        and (s.starTwinkle==nil or type(s.starTwinkle)=="boolean")
        and (s.starDrift==nil or type(s.starDrift)=="boolean")
        and (s.starCount==nil or between(s.starCount,1,600))
        and (s.moonColor==nil or hex(s.moonColor))
        and (s.starColor==nil or hex(s.starColor))
end
return scenes
