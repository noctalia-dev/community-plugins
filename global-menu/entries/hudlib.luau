--!nonstrict
-- Asynchronous daemon HUD; preserve Phase 6's guarded command contract.
local M = {}
M.SEP = " › "
local ACTION = "\1action:"
function M.message(query, title, subtitle)
    launcher.setResults(query, {{id="", title=title, subtitle=subtitle, glyph="menu-2"}})
end

local querySerial = 0
local current = nil

-- Invalidate rows already returned to the launcher as well as late HTTP
-- replies. setResults is scoped to the original query by the host.
local function invalidate()
    if not current then return end
    local live = noctalia.state.get("hudContext")
    if type(live) == "table" and live.epoch == current.epoch and
            live.id == current.id and live.windowId == current.windowId and
            noctalia.state.get("finder") ~= true then return end
    local query = current.query
    current = nil
    querySerial = querySerial + 1
    M.message(query, "Menu changed — search again")
end
noctalia.state.watch("hudContext", invalidate)
noctalia.state.watch("finder", invalidate)

function M.remoteQuery(query, mode)
    querySerial = querySerial + 1
    local serial = querySerial
    current = nil
    local ctx = noctalia.state.get("hudContext")
    local port = tonumber(noctalia.state.get("port"))
    local token = noctalia.state.get("token")
    if noctalia.state.get("finder") == true or type(ctx) ~= "table" or
            type(ctx.id) ~= "number" or type(ctx.windowId) ~= "number" or
            type(ctx.epoch) ~= "number" or ctx.source == "none" or not port or not token then
        M.message(query, "No menu for this window")
        return
    end
    current = {query=query, epoch=ctx.epoch, id=ctx.id, windowId=ctx.windowId}
    M.message(query, "Searching menu…", ctx.appName)
    local accepted = noctalia.http({
        url = "http://127.0.0.1:" .. tostring(port) .. "/hud-search",
        method = "POST",
        headers = {
            "Content-Type: application/json",
            "X-GlobalMenu-Token: " .. tostring(token),
        },
        body = noctalia.json.encode({
            query = query, mode = mode, epoch = ctx.epoch, menuId = ctx.id, windowId = ctx.windowId,
        }),
    }, function(res)
        if serial ~= querySerial then return end
        local live = noctalia.state.get("hudContext")
        if type(live) ~= "table" or live.epoch ~= ctx.epoch or live.id ~= ctx.id or
                live.windowId ~= ctx.windowId or noctalia.state.get("finder") == true or
                noctalia.state.get("token") ~= token then
            M.message(query, "Menu changed — search again")
            return
        end
        local ok, data = pcall(noctalia.json.decode, res and res.body or "")
        if not res or res.ok ~= true or not ok or type(data) ~= "table" or
                data.ok ~= true or data.menuId ~= ctx.id or data.windowId ~= ctx.windowId or
                type(data.rows) ~= "table" then
            M.message(query, "Menu search unavailable", ctx.appName)
        elseif #data.rows == 0 then
            M.message(query, "No matching menu item", ctx.appName)
        else
            launcher.setResults(query, data.rows)
        end
    end)
    if not accepted and serial == querySerial then
        M.message(query, "Menu search unavailable", ctx.appName)
    end
end

function M.activate(id)
    if type(id) ~= "string" then return end
    local epoch, wid, revision, key = id:match("^" .. ACTION .. "(%d+):(%d+):(%d+):(.*)$")
    local ctx = noctalia.state.get("hudContext")
    local port = tonumber(noctalia.state.get("port"))
    local token = noctalia.state.get("token")
    if not key or key == "" or type(ctx) ~= "table" or not port or not token or
            noctalia.state.get("finder") == true or tonumber(epoch) ~= ctx.epoch or
            tonumber(wid) ~= ctx.windowId or tonumber(revision) ~= ctx.id then return end
    noctalia.http({
        url = "http://127.0.0.1:" .. tostring(port) .. "/cmd",
        method = "POST",
        headers = {"Content-Type: application/json", "X-GlobalMenu-Token: " .. tostring(token)},
        body = noctalia.json.encode({cmd="activate", id=ctx.id, windowId=ctx.windowId, key=key, hud=true}),
    }, function() end)
end
return M
