--!nonstrict
-- A small expression parser: + - * / ^ %, parentheses, functions and constants.
-- Returns the value, or nil and a message. Never runs the text as code.
local FN = {
    sqrt = math.sqrt,
    abs = math.abs,
    round = math.round,
    floor = math.floor,
    ceil = math.ceil,
    exp = math.exp,
    ln = math.log,
    log = math.log10,
    sin = function(x)
        return math.sin(math.rad(x))
    end,
    cos = function(x)
        return math.cos(math.rad(x))
    end,
    tan = function(x)
        return math.tan(math.rad(x))
    end,
}
local CONST = { pi = math.pi, e = math.exp(1) }

return function(text)
    text = text:gsub("×", "*")
        :gsub("÷", "/")
        :gsub("−", "-")
        :gsub("√", "sqrt")
        :gsub("π", "pi")
        :gsub("[%s,]", "")
        :lower()
    if text == "" then
        return nil, "Nothing to calculate"
    end
    if #text > 200 then
        return nil, "Too long"
    end
    local pos, depth = 1, 0
    local expression

    local function atom()
        depth += 1
        if depth > 60 then
            error("Too deep", 0)
        end
        local v
        local c = text:sub(pos, pos)
        if c == "(" then
            pos += 1
            v = expression()
            if text:sub(pos, pos) == ")" then
                pos += 1
            elseif pos <= #text then
                error("Unexpected " .. text:sub(pos, pos), 0)
            end
        else
            local num = text:match("^%d+%.?%d*e[+-]?%d+", pos)
                or text:match("^%d+%.?%d*", pos)
                or text:match("^%.%d+", pos)
            local word = not num and text:match("^%a+", pos)
            if num then
                pos += #num
                v = tonumber(num)
            elseif word and CONST[word] then
                pos += #word
                v = CONST[word]
            elseif word and FN[word] then
                pos += #word
                v = FN[word](atom())
            else
                error(word and "Unknown word: " .. word or c == "" and "Unfinished" or "Unexpected " .. c, 0)
            end
        end
        depth -= 1
        return v
    end
    local unary
    local function power()
        local v = atom()
        if text:sub(pos, pos) == "^" then
            pos += 1
            return v ^ unary()
        end
        return v
    end
    function unary()
        local c = text:sub(pos, pos)
        if c == "-" then
            pos += 1
            return -unary()
        elseif c == "+" then
            pos += 1
            return unary()
        end
        return power()
    end
    -- "50%" is 0.5, but in "200 + 10%" the percentage is of the left side, as on a pocket calculator.
    local function percent()
        if text:sub(pos, pos) == "%" and not text:match("^[%d.(%a]", pos + 1) then
            pos += 1
            return true
        end
        return false
    end
    local function term()
        local v = unary()
        local pct = percent()
        if pct then
            v /= 100
        end
        while true do
            local c = text:sub(pos, pos)
            if c == "*" or c == "/" then
                pos += 1
                local r = unary()
                if percent() then
                    r /= 100
                end
                if c == "/" and r == 0 then
                    error("Cannot divide by zero", 0)
                end
                v = c == "*" and v * r or v / r
                pct = false
            elseif c == "%" then
                pos += 1
                local r = unary()
                if r == 0 then
                    error("Cannot divide by zero", 0)
                end
                v %= r
                pct = false
            elseif c == "(" or c:match("%a") then
                v *= unary()
                pct = false -- 2(3+4), 2pi
            else
                return v, pct
            end
        end
    end
    function expression()
        local v = term()
        while true do
            local c = text:sub(pos, pos)
            if c ~= "+" and c ~= "-" then
                return v
            end
            pos += 1
            local r, pct = term()
            if pct then
                r *= v
            end
            v = c == "+" and v + r or v - r
        end
    end
    local ok, v = pcall(expression)
    if not ok then
        return nil, tostring(v)
    end
    if pos <= #text then
        return nil, "Unexpected " .. text:sub(pos, pos)
    end
    return v
end
