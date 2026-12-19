--!nonstrict
local host = require("./lib/mock")
local noctalia, ui, panel = host.noctalia, host.ui, host.panel
local onOpen, onClose, update
local mock = host.state

local function walk(root, visit)
	visit(root)
	for _, child in ipairs(root.children or {}) do
		walk(child, visit)
	end
end

local function find(root, predicate)
	local found
	walk(root, function(node)
		if found == nil and predicate(node) then
			found = node
		end
	end)
	return found
end
