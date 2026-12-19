--!nonstrict
-- lib/batch_ops.luau
-- Batch completion (via Sync with REST fallback) and batch reopen.
local api = require("./api.luau")
local reconcile = require("./reconcile.luau")

local M = {}

local SYNC_MAX_COMMANDS = 100

-- env: resolveToken(), retryTransient(fn, cb), currentJob(), getSnapshot(),
--      setActiveView(key), refreshCounts(), publish(), persist(), enqueueInternal(op, args)
function M.new(env)
	local self = {}
	local uuidSeq = 0

	local function commandUuid(id)
		uuidSeq = uuidSeq + 1
		return string.format("%d-%d-%s", noctalia.nowMs(), uuidSeq, tostring(id))
	end

	local function cleanIds(list)
		local order, seen = {}, {}
		if type(list) ~= "table" then
			return order
		end
		for _, v in ipairs(list) do
			local id = tostring(v)
			if id ~= "" and not seen[id] then
				seen[id] = true
				order[#order + 1] = id
			end
		end
		return order
	end

	local function syncCloseBatch(token, ids, cb)
		local commands, byUuid = {}, {}
		for _, id in ipairs(ids) do
			local uuid = commandUuid(id)
			byUuid[uuid] = id
			commands[#commands + 1] = { type = "item_close", uuid = uuid, args = { id = id } }
		end
		-- Retrying reuses the same uuids, so a lost response cannot advance a
		-- recurring task twice.
		env.retryTransient(function(c)
			api.syncCommands(token, commands, c)
		end, function(r)
			if not r.ok then
				cb({ ok = false, err = r.err })
				return
			end
			local statuses = {}
			if type(r.data) == "table" and type(r.data.sync_status) == "table" then
				statuses = r.data.sync_status
			end
			local completed, failed = {}, {}
			for _, cmd in ipairs(commands) do
				local st = statuses[cmd.uuid]
				if st == "ok" then
					completed[#completed + 1] = byUuid[cmd.uuid]
				else
					local message = "no sync status"
					if type(st) == "table" then
						message = tostring(st.error or st.error_tag or message)
					end
					failed[#failed + 1] = {
						id = byUuid[cmd.uuid],
						err = { kind = "server", status = 0, message = message },
					}
				end
			end
			cb({ ok = true, completed = completed, failed = failed })
		end)
	end

	local function closeSequentially(token, ids, cb)
		local job = env.currentJob()
		local completed, failed = {}, {}
		local i = 0
		local function step()
			if job ~= nil and job.settled then
				return
			end
			i = i + 1
			if i > #ids then
				cb({ ok = true, completed = completed, failed = failed })
				return
			end
			local id = ids[i]
			env.retryTransient(function(c)
				api.closeTask(token, id, c)
			end, function(r)
				if r.ok then
					completed[#completed + 1] = id
				else
					failed[#failed + 1] = { id = id, err = r.err }
				end
				step()
			end)
		end
		step()
	end

	function self.completeMany(args, done)
		local order = cleanIds(args and args.ids)
		if #order == 0 then
			done({ ok = false, err = { kind = "validation", status = 0, message = "ids" } })
			return
		end
		local token = env.resolveToken()
		if token == nil then
			done({ ok = false, err = { kind = "config", status = 0, message = "missing token" } })
			return
		end

		local completed, failed = {}, {}
		local unknown, lastErr = false, nil

		local function finish()
			local snap = env.getSnapshot()
			for _, id in ipairs(completed) do
				reconcile.removeWithDescendants(snap, env.setActiveView, id)
			end
			env.refreshCounts()
			env.publish()
			env.persist()
			done({
				ok = #failed == 0 and not unknown,
				unknown_outcome = unknown,
				err = (unknown and lastErr) or (failed[1] and failed[1].err) or nil,
				data = { completed = completed, failed = failed, count = #completed },
			})
		end

		local function runChunk(from)
			if from > #order then
				finish()
				return
			end
			local chunk = {}
			local last = math.min(from + SYNC_MAX_COMMANDS - 1, #order)
			for i = from, last do
				chunk[#chunk + 1] = order[i]
			end
			syncCloseBatch(token, chunk, function(res)
				if res.ok then
					for _, id in ipairs(res.completed) do
						completed[#completed + 1] = id
					end
					for _, f in ipairs(res.failed) do
						failed[#failed + 1] = f
					end
					runChunk(last + 1)
					return
				end
				local kind = res.err and res.err.kind
				if kind == "auth" or kind == "rate_limit" then
					for _, id in ipairs(chunk) do
						failed[#failed + 1] = { id = id, err = res.err }
					end
					runChunk(last + 1)
					return
				end
				if kind == "validation" or kind == "not_found" or kind == "forbidden" then
					closeSequentially(token, chunk, function(res2)
						for _, id in ipairs(res2.completed) do
							completed[#completed + 1] = id
						end
						for _, f in ipairs(res2.failed) do
							failed[#failed + 1] = f
						end
						runChunk(last + 1)
					end)
					return
				end
				unknown = true
				lastErr = res.err
				for _, id in ipairs(chunk) do
					failed[#failed + 1] = { id = id, err = res.err }
				end
				runChunk(last + 1)
			end)
		end

		runChunk(1)
	end

	function self.reopenMany(args, done)
		local order = cleanIds(args and args.ids)
		if #order == 0 then
			done({ ok = false, err = { kind = "validation", status = 0, message = "ids" } })
			return
		end
		local token = env.resolveToken()
		if token == nil then
			done({ ok = false, err = { kind = "config", status = 0, message = "missing token" } })
			return
		end
		local job = env.currentJob()
		local completed, failed = {}, {}
		local i = 0
		local function step()
			if job ~= nil and job.settled then
				return
			end
			i = i + 1
			if i > #order then
				local snap = env.getSnapshot()
				for _, id in ipairs(completed) do
					reconcile.patchInViews(snap, id, { checked = false })
				end
				env.refreshCounts()
				env.publish()
				env.persist()
				done({
					ok = #failed == 0,
					err = failed[1] and failed[1].err or nil,
					data = { completed = completed, failed = failed, count = #completed },
				})
				if #completed > 0 then
					env.enqueueInternal("tasks.refetch", {})
				end
				return
			end
			local id = order[i]
			env.retryTransient(function(c)
				api.reopenTask(token, id, c)
			end, function(r)
				if r.ok then
					completed[#completed + 1] = id
				else
					failed[#failed + 1] = { id = id, err = r.err }
				end
				step()
			end)
		end
		step()
	end

	return self
end

return M
