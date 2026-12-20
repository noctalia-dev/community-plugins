--!nonstrict
-- Run with the panel source appended in the same Luau chunk (see README).
local root, pending, lastArgs
local ui = setmetatable({}, {
    __index = function(_, kind)
        return function(props, children)
            return { kind = kind, props = props, children = children or {} }
        end
    end,
})
local panel = { render = function(node) root = node end }
local noctalia = {
    pluginDir = function() return "/plugin" end,
    tr = function(key) return key end,
    json = {
        encode = function(value) return table.clone(value), nil end,
        decode = function(value) return value end,
    },
    runAsync = function(args, callback)
        lastArgs, pending = args, callback
        return true
    end,
}

local function control(node, id)
    if node.props.key == id or node.props.text == id then return node.props end
    for _, child in ipairs(node.children) do
        local found = control(child, id)
        if found then return found end
    end
    return nil
end

local function test()
    onOpen()
    assert(lastArgs[3] == "read")
    pending({ exitCode = 0, stdout = {
        lock = 5, screen = 60, dim = true, brightness = 0,
        minutes = 600, respect = true, action = "hibernate",
    } })
    assert(control(root, "hours1").value == "10")
    assert(not control(root, "apply").enabled)
    control(root, "lock1").onChange("0")
    assert(control(root, "invalid"))
    control(root, "lock1").onChange("6")
    control(root, "hours1").onChange("0")
    assert(control(root, "order"))
    control(root, "hours1").onChange("2")
    control(root, "action1").onChange(1)
    control(root, "screen1").onChange("90")
    control(root, "brightness1").onChange("20")
    control(root, "respect1").onChange("false")
    assert(control(root, "apply").enabled)
    control(root, "apply").onClick()
    assert(lastArgs[3] == "apply" and #lastArgs == 5)
    assert(lastArgs[4].minutes == 120 and lastArgs[4].action == "suspend")
    assert(lastArgs[4].screen == 90 and lastArgs[4].brightness == 20)
    assert(lastArgs[4].respect == false and lastArgs[5].respect == true)
    assert(not control(root, "apply").enabled)
    pending({ exitCode = 1, stderr = "conflict" })
    assert(control(root, "conflict"))
    control(root, "apply").onClick()
    pending({ exitCode = 0, stdout = lastArgs[4] })
    assert(control(root, "saved") and not control(root, "apply").enabled)
    control(root, "action2").onChange(0)
    control(root, "dim2").onChange("false")
    assert(not control(root, "brightness2") and not control(root, "hours2"))
    print("Panel controls and error recovery passed")
end
