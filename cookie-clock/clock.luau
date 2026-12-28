-- Cookie Clock v5: native declarative recreation of the original QML widget.
local function circle(key, size, color, x, y)
    return ui.box({key=key, width=size, height=size, radius=size, fill=color,
        translateX=x or 0, translateY=y or 0})
end

local function hand(key, width, length, color, degrees, offset)
    -- Place the center of each hand along its own axis. This keeps its lower
    -- tip pinned to the dial hub after Noctalia applies the rotation transform.
    local angle = math.rad(degrees)
    return ui.box({key=key, width=width, height=length, radius=width,
        fill=color, rotation=degrees,
        translateX=math.sin(angle)*offset,
        translateY=-math.cos(angle)*offset})
end

local function render()
    local size = 230
    local sides = noctalia.getConfig("sides")
    local showSeconds = noctalia.getConfig("showSeconds")
    local dialStyle = noctalia.getConfig("dialStyle")
    local hourStyle = noctalia.getConfig("hourHandStyle")
    local minuteStyle = noctalia.getConfig("minuteHandStyle")
    local secondStyle = noctalia.getConfig("secondHandStyle")
    local dateStyle = noctalia.getConfig("dateStyle")
    local now = os.time()
    local hour = tonumber(os.date("%I", now)) % 12
    local minute = tonumber(os.date("%M", now))
    local second = tonumber(os.date("%S", now))
    local face = "surface_container"
    local ink = "on_surface_variant"
    local children = {ui.image({key="face", path="faces/"..tostring(sides)..".svg", width=size, height=size})}

    for i=0,11 do
        local a = 2*math.pi*i/12-math.pi/2
        local x, y = math.cos(a)*size*.29, math.sin(a)*size*.29
        if dialStyle == "numbers" then
            table.insert(children, ui.label({key="mark-"..i,
                text=tostring(i==0 and 12 or i), fontSize=size*.065,
                fontWeight="bold", color=ink, width=size*.12, height=size*.12,
                textAlign="center", baseline="inkCentered", translateX=x, translateY=y}))
        elseif dialStyle == "dots" then
            table.insert(children, circle("mark-"..i,size*.035,ink,x,y))
elseif dialStyle == "full" then
    local lineWidth = size * .012
    local lineHeight = size * .065
    local rotation = math.deg(a) + 90

    table.insert(children, ui.box({
        key = "mark-"..i,
        width = lineWidth,
        height = lineHeight,
        radius = lineWidth,
        fill = ink,
        rotation = rotation,
        translateX = x,
        translateY = y
    }))
end
    end

    local ha, ma, sa = (hour+minute/60)*30, (minute+second/60)*6, second*6
    if minuteStyle ~= "hide" then
        local w = minuteStyle == "bold" and size*.060 or (minuteStyle == "thin" and size*.022 or size*.040)
        table.insert(children, hand("minute",w,size*.32,"tertiary",ma,size*.16-5))
    end
    if hourStyle ~= "hide" then
        local w = hourStyle == "classic" and size*.040 or size*.065
        table.insert(children, hand("hour",w,size*.24,"primary",ha,size*.12-5))
    end
    if showSeconds and secondStyle ~= "hide" then
        if secondStyle == "dot" then
            table.insert(children, circle("second-dot", size*.045, "secondary",
                math.sin(math.rad(sa))*size*.25, -math.cos(math.rad(sa))*size*.25))
        else
            table.insert(children, hand("second",size*.018,size*.30,"secondary",sa,size*.15-5))
        end
    end
    table.insert(children,circle("hub",5,"#1c1b1f"))

    -- Date bubbles: day at upper left and month at lower right.
    local day = os.date("%d", now):gsub("^0", "")
    local month = os.date("%m", now)
    if dateStyle ~= "hide" then
    for _, badge in ipairs({
        {key="bubble-day", text=day, color="tertiary_container", ink="on_tertiary_container",
            x=-size*.29, y=-size*.29},
        {key="bubble-month", text=month, color="secondary_container", ink="on_secondary_container",
            x=size*.29, y=size*.29},
    }) do
        local bubbleWidth, bubbleHeight = size*.24, size*.24
        local bubble
        if dateStyle == "rect" then
            bubbleWidth, bubbleHeight = size*.27, size*.18
            bubble = ui.box({key=badge.key, width=bubbleWidth, height=bubbleHeight,
                radius=size*.035, fill=badge.color,
                translateX=badge.x, translateY=badge.y})
        else
            bubble = circle(badge.key, bubbleWidth, badge.color, badge.x, badge.y)
        end
        table.insert(children, bubble)
        table.insert(children, ui.label({key=badge.key.."-text", text=badge.text,
            width=bubbleWidth, height=bubbleHeight, fontSize=size*.12, fontWeight="heavy",
            color=badge.ink, textAlign="center", baseline="inkCentered",
            translateX=badge.x, translateY=badge.y}))
    end
    end

    local layers={}
    for i,node in ipairs(children) do
        table.insert(layers,ui.column({key="layer-"..i,width=size,height=size,
            align="center",justify="center"},{node}))
    end
    desktopWidget.render(ui.column({key="cookie-clock",width=size,height=size,
        align="center",justify="center",gap=-size,fill="#00000000"},layers))
end

function update()
    local seconds=noctalia.getConfig("showSeconds")
    desktopWidget.setWantsSecondTicks(seconds)
    render()
end
