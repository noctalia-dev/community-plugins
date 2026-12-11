--!nonstrict
-- lib/client.luau
-- Panel half of the command protocol. Every envelope carries a fresh id so two
-- identical presses are two commands; replies are matched by sender and id.
local M = {}

local WATCHDOG_MS = 30000

function M.new(sender, onReply)
	local self = { sender = sender, lastId = 0, pending = nil }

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
		self.pending = { id = id, op = op, since = noctalia.nowMs() }
		noctalia.state.set("nb.cmd", { sender = sender, id = id, op = op, args = args })
		return true
	end

	function self.busy()
		return self.pending ~= nil
	end

	function self.abandon()
		self.pending = nil
	end

	-- Clears a command whose reply never arrived (service restart). Returns true
	-- when something was abandoned.
	function self.tick()
		if self.pending ~= nil and (noctalia.nowMs() - (self.pending.since or 0)) > WATCHDOG_MS then
			self.pending = nil
			return true
		end
		return false
	end

	noctalia.state.watch("nb.evt", function(msg)
		if type(msg) ~= "table" or self.pending == nil then
			return
		end
		if msg.sender ~= sender or msg.id ~= self.pending.id then
			return
		end
		local op = self.pending.op
		self.pending = nil
		if onReply ~= nil then
			onReply(msg, op)
		end
	end)

	return self
end

return M
