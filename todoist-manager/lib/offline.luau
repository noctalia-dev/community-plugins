--!nonstrict
-- lib/offline.luau
-- Connectivity inferred from request outcomes.
--
-- The runtime exposes no network-state API, so "offline" can only mean "the
-- last transfer failed for a transport reason". A status 0, `network` or
-- `timeout` means offline; any HTTP answer, including a 401/403, means the
-- connection works and the problem is elsewhere (a rejected token is a config
-- error and must never switch the panel into offline mode).
--
-- While offline the service re-probes with a cheap request on a backoff. This
-- module only owns that state and the schedule; it never sends anything.
local M = {}

-- 5 s, 15 s, 60 s, then once a minute's worth... and finally every five
-- minutes, which is also the reminder poll interval.
M.BACKOFF_MS = { 5000, 15000, 60000, 300000 }

function M.new(now)
	local self = {}
	local s = {
		online = true,
		known = false,
		last_ok_at = nil,
		last_err_at = nil,
		err_kind = nil,
		level = 1,
		probed_at = nil,
	}

	local function isTransport(err)
		if type(err) ~= "table" then
			return false
		end
		return err.status == 0 or err.kind == "network" or err.kind == "timeout"
	end

	-- r is the api result: { ok, status, err = { kind, status } }.
	-- Returns true when the state changed to online, which is the moment the
	-- outbox may be drained.
	function self.note(r, at)
		local err = type(r) == "table" and r.err or nil
		local offline = (type(r) == "table" and r.ok ~= true and isTransport(err))
		s.known = true
		if offline then
			local wasOffline = s.online == false
			s.online = false
			s.last_err_at = at
			s.err_kind = err and err.kind or "network"
			-- Only a re-probe pushes the next attempt out. A burst of requests
			-- failing at once (the boot refresh) is one offline episode, not
			-- five reasons to wait five minutes.
			if wasOffline and s.probed_at ~= nil then
				s.level = math.min(s.level + 1, #M.BACKOFF_MS)
			else
				s.level = 1
			end
			return false
		end
		-- A validation error raised locally (no request made) says nothing
		-- about the connection; leave the state alone.
		if type(r) == "table" and r.ok == true then
			s.last_ok_at = at
			s.err_kind = nil
			s.level = 1
		elseif err ~= nil and err.kind == "validation" then
			return false
		else
			-- A real HTTP error: the connection is fine.
			s.last_ok_at = at
			s.err_kind = nil
			s.level = 1
		end
		local wasOffline = s.online == false
		s.online = true
		return wasOffline
	end

	function self.state()
		return {
			online = s.online,
			known = s.known,
			last_ok_at = s.last_ok_at,
			last_err_at = s.last_err_at,
			err_kind = s.err_kind,
			attempts = s.level,
		}
	end

	function self.isOffline()
		return s.online == false
	end

	-- Only probe once a request has already failed; a fresh install is assumed
	-- online and the boot refresh settles it.
	function self.probeDue(at)
		if s.online ~= false then
			return false
		end
		if s.probed_at == nil then
			return true
		end
		return at >= s.probed_at + M.BACKOFF_MS[s.level]
	end

	function self.markProbe(at)
		s.probed_at = at
	end

	return self
end

return M
