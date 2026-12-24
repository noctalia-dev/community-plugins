--!nonstrict
-- GitHub through the gh command, which keeps the login itself.
local K = require("./kit.luau")
return function(args, cb)
    if not K.has("gh") then
        return cb(nil, "This widget needs the GitHub CLI. Install gh and run: gh auth login")
    end
    K.run(args, function(out, ok, r)
        local d = ok and noctalia.json.decode(out)
        if d then
            return cb(d)
        end
        local e = r.stderr or ""
        cb(
            nil,
            e:find("auth login", 1, true) and "Sign in first: run gh auth login in a terminal."
                or r.timedOut and "GitHub did not answer in time."
                or K.trim(e:sub(1, 160)) ~= "" and K.trim(e:sub(1, 160))
                or "GitHub did not answer."
        )
    end, 30000)
end
