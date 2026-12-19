--!nonstrict
-- lib/client.luau
-- Panel half of the command protocol. Every envelope carries a fresh id so two
-- identical presses are two commands; replies are matched by sender and id.
local M = {}

local WATCHDOG_MS = 30000

function M.new(sender, onReply)
	local self = { sender = sender, lastId = 0, pending = {} }

	local function nextId()
		local id = math.floor(noctalia.nowMs())
		if id <= self.lastId then
			id = self.lastId + 1
		end
		self.lastId = id
		return id
	end

	-- Returns false only when the shell refused the state write.
	function self.send(op, args)
		local id = nextId()
		self.pending[id] = { id = id, op = op, since = noctalia.nowMs() }
		local ok = noctalia.state.set("nb.cmd", { sender = sender, id = id, op = op, args = args })
		if ok == false then
			self.pending[id] = nil
			return false
		end
		return true
	end

	function self.busy()
		return next(self.pending) ~= nil
	end

	function self.abandon()
		self.pending = {}
	end

	-- Clears commands whose reply never arrived (service restart). Returns true
	-- when something was abandoned.
	function self.tick()
		local now = noctalia.nowMs()
		local expired = {}
		for id, entry in pairs(self.pending) do
			if (now - (entry.since or 0)) > WATCHDOG_MS then
				expired[#expired + 1] = entry
				self.pending[id] = nil
			end
		end
		if #expired == 0 then
			return false
		end
		if onReply ~= nil then
			for _, entry in ipairs(expired) do
				onReply({ sender = sender, id = entry.id, ok = false, error = "timeout" }, entry.op)
			end
		end
		return true
	end

	noctalia.state.watch("nb.evt", function(msg)
		if type(msg) ~= "table" or msg.sender ~= sender then
			return
		end
		local entry = self.pending[msg.id]
		if entry == nil then
			return
		end
		self.pending[msg.id] = nil
		if onReply ~= nil then
			onReply(msg, entry.op)
		end
	end)

	return self
end

return M
