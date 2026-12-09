--!nonstrict
-- Headless [[service]] entry: runs `agy usage --json` and publishes the parsed
-- quota to noctalia.state, where the bar widget and panel read it. The command
-- asks the account for its limits and spends no quota itself.

local REFRESH_CMD = "usage.cmd"
local inFlight = false
local pending = false
local seq = 0

local function publish(payload)
	seq += 1
	payload.seq = seq
	noctalia.state.set("usage", payload)
end

local function fail(code, message)
	publish({ ready = true, ok = false, code = code, message = message })
end

local function parse(stdout)
	local data = noctalia.json.decode(stdout or "")
	local cmd = type(data) == "table" and data.command or nil
	local inner = type(cmd) == "table" and cmd.data or nil
	local groups = type(inner) == "table" and inner.groups or nil
	if type(groups) ~= "table" then
		fail("bad_response", noctalia.tr("status.bad_response"))
		return
	end
	local out = {}
	for _, group in ipairs(groups) do
		if type(group) == "table" then
			local buckets = {}
			if type(group.buckets) == "table" then
				for _, bucket in ipairs(group.buckets) do
					if type(bucket) == "table"
						and type(bucket.window) == "string"
						and type(bucket.remaining_fraction) == "number"
					then
						table.insert(buckets, {
							window = bucket.window,
							remaining = bucket.remaining_fraction,
							reset = type(bucket.reset_time) == "string" and bucket.reset_time or nil,
						})
					end
				end
			end
			local models = type(group.description) == "string" and group.description:gsub("^Models within this group:%s*", "") or nil
			table.insert(out, {
				name = type(group.name) == "string" and group.name or "—",
				models = models,
				buckets = buckets,
			})
		end
	end
	publish({ ready = true, ok = true, groups = out })
end

local function resolveBinary()
	local raw = noctalia.getConfig("agy_path")
	local trimmed = type(raw) == "string" and noctalia.string.trim(raw) or ""
	if trimmed ~= "" then
		local expanded = noctalia.expandPath(trimmed)
		if string.find(expanded, "/", 1, true) then
			if noctalia.fileExists(expanded) then
				return expanded, nil
			end
			return nil, expanded
		end
		if noctalia.commandExists(expanded) then
			return expanded, nil
		end
		return nil, expanded
	end
	if noctalia.commandExists("agy") then
		return "agy", nil
	end
	local fallback = noctalia.expandPath("~/.local/bin/agy")
	if noctalia.fileExists(fallback) then
		return fallback, nil
	end
	return nil, nil
end

local function fetch()
	if inFlight then
		pending = true
		return
	end
	local path, customMissing = resolveBinary()
	if not path then
		if customMissing then
			fail("missing", noctalia.tr("status.missing_custom", { path = customMissing }))
		else
			fail("missing", noctalia.tr("status.missing"))
		end
		return
	end

	inFlight = true
	local started = noctalia.runAsync({ path, "usage", "--json" }, function(result)
		inFlight = false
		if result.timedOut then
			fail("timeout", noctalia.tr("status.timeout"))
		elseif result.exitCode ~= 0 then
			fail("failed", noctalia.tr("status.failed"))
		else
			parse(result.stdout)
		end
		if pending then
			pending = false
			fetch()
		end
	end, 30000)
	if not started then
		inFlight = false
		pending = false
		fail("refused", noctalia.tr("status.failed"))
	end
end

local function applyInterval()
	local secs = math.clamp(tonumber(noctalia.getConfig("refresh_interval_sec")) or 300, 60, 86400)
	noctalia.setUpdateInterval(secs * 1000)
end

-- Refetch on demand: a widget click, or
-- `noctalia msg plugin omertahaoztop/agy-usage:poller all refresh`.
noctalia.state.watch(REFRESH_CMD, fetch)

function onIpc(event)
	if event == "refresh" then
		fetch()
	end
end

function onConfigChanged()
	applyInterval()
	fetch()
end

applyInterval()

function update()
	fetch()
end

fail("loading", noctalia.tr("status.loading"))
fetch()
