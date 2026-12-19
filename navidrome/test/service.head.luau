--!nonstrict
local host = require("./lib/mock")
local noctalia = host.noctalia
local update
local mock = host.state

local function scrobbles(): number
	local count = 0
	for _, url in ipairs(mock.requests) do
		if url:find("scrobble", 1, true) then
			count = count + 1
		end
	end
	return count
end

local function lastRequest(): string
	return mock.requests[#mock.requests]
end
