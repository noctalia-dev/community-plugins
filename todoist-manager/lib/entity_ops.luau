--!nonstrict
-- lib/entity_ops.luau
-- Create projects, sections and labels on demand from the composer pickers.
--
-- These are the only create endpoints the plugin uses besides tasks. They are
-- never retried: a retried POST could create a second entity. A lost response
-- is therefore reported as an unknown outcome, exactly like task creation.
local api = require("./api.luau")

local M = {}

-- env: getSnapshot(), publish(), resolveToken()
function M.new(env)
	local self = {}

	local function fail(done, err)
		done({ ok = false, err = err })
	end

	local function transient(done, r)
		if r.err and api.isTransient(r.err.kind) then
			done({ ok = false, unknown_outcome = true, err = r.err })
		else
			fail(done, r.err)
		end
	end

	local function token(done)
		local t = env.resolveToken()
		if t == nil then
			fail(done, { kind = "config", status = 0, message = "missing token" })
		end
		return t
	end

	local function findByName(list, name)
		local needle = string.lower(name)
		for _, item in ipairs(list or {}) do
			if type(item.name) == "string" and string.lower(item.name) == needle then
				return item
			end
		end
		return nil
	end

	-- The server already rejects duplicates in most cases, but selecting the
	-- existing entity is friendlier than surfacing a 400 for a name the user
	-- can already see in the picker.
	function self.createProject(args, done)
		local name = noctalia.string.trim(tostring((args and args.name) or ""))
		if name == "" then
			fail(done, { kind = "validation", status = 0, message = "name" })
			return
		end
		local snap = env.getSnapshot()
		local existing = findByName(snap.projects, name)
		if existing ~= nil then
			done({ ok = true, data = { id = existing.id, name = existing.name, existing = true } })
			return
		end
		local tok = token(done)
		if tok == nil then
			return
		end
		api.createProject(tok, { name = name }, function(r)
			if not r.ok then
				transient(done, r)
				return
			end
			local p = r.data or {}
			local item = {
				id = p.id,
				name = p.name or name,
				color = p.color,
				parent_id = p.parent_id,
				inbox = false,
				shared = false,
				child_order = p.child_order,
			}
			snap.projects = snap.projects or {}
			snap.projects[#snap.projects + 1] = item
			env.publish()
			done({ ok = true, data = { id = item.id, name = item.name } })
		end)
	end

	function self.createLabel(args, done)
		local name = noctalia.string.trim(tostring((args and args.name) or ""))
		if name == "" then
			fail(done, { kind = "validation", status = 0, message = "name" })
			return
		end
		local snap = env.getSnapshot()
		local existing = findByName(snap.labels, name)
		if existing ~= nil then
			done({ ok = true, data = { id = existing.id, name = existing.name, existing = true } })
			return
		end
		local tok = token(done)
		if tok == nil then
			return
		end
		api.createLabel(tok, name, function(r)
			if not r.ok then
				transient(done, r)
				return
			end
			local l = r.data or {}
			local item = { id = l.id, name = l.name or name }
			snap.labels = snap.labels or {}
			snap.labels[#snap.labels + 1] = item
			table.sort(snap.labels, function(a, b)
				return tostring(a.name) < tostring(b.name)
			end)
			snap.labels_at = noctalia.nowMs()
			env.publish()
			done({ ok = true, data = { id = item.id, name = item.name } })
		end)
	end

	function self.createSection(args, done)
		local name = noctalia.string.trim(tostring((args and args.name) or ""))
		local pid = args and args.project_id
		if type(pid) ~= "string" or pid == "" then
			fail(done, { kind = "validation", status = 0, message = "project_id" })
			return
		end
		if name == "" then
			fail(done, { kind = "validation", status = 0, message = "name" })
			return
		end
		local snap = env.getSnapshot()
		local list = (snap.sections and snap.sections[pid]) or {}
		local existing = findByName(list, name)
		if existing ~= nil then
			done({ ok = true, data = { id = existing.id, name = existing.name, existing = true } })
			return
		end
		local tok = token(done)
		if tok == nil then
			return
		end
		api.createSection(tok, pid, name, function(r)
			if not r.ok then
				transient(done, r)
				return
			end
			local s = r.data or {}
			local item = { id = s.id, name = s.name or name, child_order = s.child_order }
			snap.sections = snap.sections or {}
			snap.sections[pid] = snap.sections[pid] or {}
			local target = snap.sections[pid]
			target[#target + 1] = item
			table.sort(target, function(a, b)
				return (tonumber(a.child_order) or 0) < (tonumber(b.child_order) or 0)
			end)
			snap.sections_at = snap.sections_at or {}
			snap.sections_at[pid] = noctalia.nowMs()
			env.publish()
			done({ ok = true, data = { id = item.id, name = item.name } })
		end)
	end

	return self
end

return M
