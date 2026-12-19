--!nonstrict
local host = require("./lib/mock")
local noctalia, launcher = host.noctalia, host.launcher
local onQuery, onActivate
local mock = host.state

local function has(titles)
	for _, result in ipairs(mock.results or {}) do
		for _, wanted in ipairs(titles) do
			if result.title == wanted then
				return true
			end
		end
	end
	return false
end
