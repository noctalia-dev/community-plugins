--!nonstrict
-- Shared logic: read and edit the `touchpad { }` block inside `input { }` of
-- the niri config.
--
-- niri has no IPC action to disable a touchpad, but it hot-reloads its config,
-- so switching the `off` flag in the config file turns the touchpad off live.
--
-- Reading is done by every entry. Writing is done only by the service entry
-- (see service.luau), one request at a time; the panel and the shortcut tile
-- send requests through noctalia.state. That avoids two entries editing the
-- file at the same moment.

local M = {}

-- Full plugin id; must match `id` in plugin.toml.
M.ID = "mountaindave27/niri-touchpad"

-- Shared state keys.
M.KEY_ENABLED = "niri-touchpad.enabled" -- bool: effective touchpad state
M.KEY_REQUEST = "niri-touchpad.request" -- string: "<seq>\t<op>\t<arg>\t<arg>"
M.KEY_RESULT = "niri-touchpad.result" -- string: "<seq>\t<error or empty>"

-- Boolean options the panel can switch. Each one is a bare line in the block;
-- it is disabled by commenting it out ("// tap"), the same way niri's default
-- config ships its options.
M.FLAGS = {
	"off",
	"disabled-on-external-mouse",
	"tap",
	"natural-scroll",
	"dwt",
	"left-handed",
	"middle-emulation",
}

local MOUSE_RULE = "disabled-on-external-mouse"

---------------------------------------------------------------------------
-- Small helpers
---------------------------------------------------------------------------

local function trim(s)
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function escape(s)
	return (s:gsub("[%-%.%+%[%]%(%)%$%^%%%?%*]", "%%%0"))
end

local function count(s, ch)
	return select(2, s:gsub(ch, ""))
end

-- Split on "\n" with plain find(): linear and cheap, which matters because
-- plugin callbacks run under a CPU budget. A trailing "\n" leaves one empty
-- last element, so table.concat(lines, "\n") gives back the exact text.
local function splitLines(text)
	local lines = {}
	local pos = 1
	while true do
		local nl = string.find(text, "\n", pos, true)
		if not nl then
			table.insert(lines, string.sub(text, pos))
			return lines
		end
		table.insert(lines, string.sub(text, pos, nl - 1))
		pos = nl + 1
	end
end

local function expandHome(path)
	if path:sub(1, 2) == "~/" then
		return (noctalia.getenv("HOME") or "") .. path:sub(2)
	end
	return path
end

local function dirname(path)
	return path:match("^(.*)/[^/]*$") or "."
end

-- Locale-independent number formatting/parsing. string.format("%f") and
-- tonumber() follow the C locale, which may use a decimal comma; niri only
-- accepts a dot.
local function formatSpeed(v)
	local n = math.floor(math.abs(v) * 100 + 0.5)
	local sign = (v < 0 and n > 0) and "-" or ""
	return sign .. tostring(math.floor(n / 100)) .. "." .. string.format("%02d", n % 100)
end

local function parseNumber(s)
	local sign, int, frac = s:match("^(%-?)(%d*)%.?(%d*)$")
	if not sign or (int == "" and frac == "") then
		return nil
	end
	local v = (tonumber(int) or 0) + (frac ~= "" and (tonumber(frac) / 10 ^ #frac) or 0)
	return sign == "-" and -v or v
end

---------------------------------------------------------------------------
-- KDL scanning
---------------------------------------------------------------------------

-- For every line, return its "code": the text with comments removed and the
-- contents of quoted strings dropped, so braces and `//` inside strings or
-- comments are not mistaken for structure. Handles "..." with backslash
-- escapes (also across lines), `//` line comments and nested /* */ comments.
local function scan(lines)
	local clean = {}
	local inString = false
	local commentDepth = 0
	for i, line in ipairs(lines) do
		local out = {}
		local pos = 1
		while pos <= #line do
			if commentDepth > 0 then
				local s, e, tok = line:find("([/%*])", pos)
				if not s then
					break
				end
				local two = line:sub(s, s + 1)
				if two == "/*" then
					commentDepth += 1
					pos = s + 2
				elseif two == "*/" then
					commentDepth -= 1
					pos = s + 2
				else
					pos = e + 1
				end
			elseif inString then
				local s = line:find('["\\]', pos)
				if not s then
					break
				end
				if line:sub(s, s) == "\\" then
					pos = s + 2
				else
					inString = false
					table.insert(out, '"')
					pos = s + 1
				end
			else
				local s = line:find('[/"]', pos)
				if not s then
					table.insert(out, line:sub(pos))
					break
				end
				table.insert(out, line:sub(pos, s - 1))
				local two = line:sub(s, s + 1)
				if two == "//" then
					break
				elseif two == "/*" then
					commentDepth = 1
					pos = s + 2
				elseif line:sub(s, s) == '"' then
					inString = true
					table.insert(out, '"')
					pos = s + 1
				else
					table.insert(out, "/")
					pos = s + 1
				end
			end
		end
		clean[i] = table.concat(out)
	end
	return clean
end

-- Find `touchpad {` ... `}` directly inside a top-level `input { }`.
-- Returns first, last line numbers (or nil, reason) and the top-level
-- `include "..."` targets.
local function findBlock(lines, clean)
	local depth = 0
	local inInput = false
	local first = nil
	local includes = {}
	for i = 1, #lines do
		local c = clean[i]
		if depth == 0 then
			-- include "file.kdl" (also with properties such as optional=true)
			local inc = lines[i]:match('^%s*include%s.-"([^"]+)"')
			if inc and c:match("^%s*include%s") then
				table.insert(includes, inc)
			end
			if c:match("^%s*input%s*{") then
				inInput = true
			end
		end
		if inInput and first == nil and depth == 1 and c:match("^%s*touchpad%s*{") then
			first = i
		end
		depth += count(c, "{") - count(c, "}")
		if first ~= nil and depth == 1 then
			if i == first then
				return nil, "single-line"
			end
			return first, i, includes
		end
		if depth == 0 then
			inInput = false
		end
	end
	return nil, "missing", includes
end

-- Load the file that holds the touchpad block: the main config, else the
-- first file it includes that has one. Returns a context or nil, error.
local function locate()
	local main = M.configPath()
	local text, err = noctalia.readFile(main)
	if not text then
		return nil, noctalia.tr("error.read", { path = main, reason = tostring(err) })
	end
	local lines = splitLines(text)
	local clean = scan(lines)
	local first, last, includes = findBlock(lines, clean)
	if first then
		return { path = main, main = main, text = text, lines = lines, clean = clean, first = first, last = last }
	end
	if last == "single-line" then
		return nil, noctalia.tr("error.single_line")
	end
	for _, inc in ipairs(includes or {}) do
		local p = expandHome(inc)
		if p:sub(1, 1) ~= "/" then
			p = dirname(main) .. "/" .. p
		end
		local t = noctalia.readFile(p)
		if t then
			local l = splitLines(t)
			local c = scan(l)
			local f, la = findBlock(l, c)
			if f then
				return { path = p, main = main, text = t, lines = l, clean = c, first = f, last = la }
			end
		end
	end
	return nil, noctalia.tr("error.no_block")
end

---------------------------------------------------------------------------
-- Reading
---------------------------------------------------------------------------

-- Same lookup order as niri itself.
function M.configPath()
	local p = noctalia.getenv("NIRI_CONFIG")
	if p and p ~= "" then
		return expandHome(p)
	end
	local xdg = noctalia.getenv("XDG_CONFIG_HOME")
	if xdg and xdg ~= "" then
		return xdg .. "/niri/config.kdl"
	end
	return expandHome("~/.config/niri/config.kdl")
end

-- Is an external mouse connected? A USB (bus 0003) or Bluetooth (bus 0005)
-- input device with a mouse handler that reports relative X and Y motion.
-- Built-in touchpads sit on I2C or PS/2; tablets and touchscreens report
-- absolute axes only, so neither is counted.
function M.externalMouse()
	local text = noctalia.readFile("/proc/bus/input/devices")
	if not text then
		return false
	end
	local bus, handler, rel = nil, false, false
	local function isMouse()
		return (bus == "0003" or bus == "0005") and handler and rel
	end
	for _, line in ipairs(splitLines(text)) do
		if line == "" then
			if isMouse() then
				return true
			end
			bus, handler, rel = nil, false, false
		else
			local b = line:match("^I: Bus=(%x%x%x%x)")
			if b then
				bus = b
			elseif line:sub(1, 12) == "H: Handlers=" then
				handler = line:find("mouse%d") ~= nil
			elseif line:sub(1, 7) == "B: REL=" then
				local last = line:match("(%x+)%s*$")
				local bits = last and tonumber(last, 16) or 0
				rel = bits % 4 == 3 -- REL_X (bit 0) and REL_Y (bit 1)
			end
		end
	end
	return isMouse()
end

local function suspendedFlagPath()
	local dir = noctalia.pluginDataDir()
	if not dir then
		return nil
	end
	return dir .. "/mouse-rule-suspended"
end

-- The mouse rule was commented out by a manual "turn on" and will be put back
-- by the next manual "turn off".
function M.mouseRuleSuspended()
	local p = suspendedFlagPath()
	return p ~= nil and noctalia.fileExists(p)
end

local function readState(ctx)
	local s = { file = ctx.path, speed = 0 }
	for _, k in ipairs(M.FLAGS) do
		s[k] = false
	end
	for i = ctx.first + 1, ctx.last - 1 do
		local c = trim(ctx.clean[i])
		for _, k in ipairs(M.FLAGS) do
			if c == k then
				s[k] = true
			end
		end
		local v = c:match("^accel%-speed%s+(%S+)$")
		if v then
			s.speed = parseNumber(v) or 0
		end
	end
	s.mouse = M.externalMouse()
	s.suspended = M.mouseRuleSuspended()
	s.enabled = not s.off and not (s[MOUSE_RULE] and s.mouse)
	return s
end

-- Current settings, or nil, error.
function M.read()
	local ctx, err = locate()
	if not ctx then
		return nil, err
	end
	return readState(ctx)
end

---------------------------------------------------------------------------
-- Editing (service only)
---------------------------------------------------------------------------

local function activeLine(ctx, key)
	for i = ctx.first + 1, ctx.last - 1 do
		local c = trim(ctx.clean[i])
		if c == key or c:match("^" .. escape(key) .. "%s") then
			return i
		end
	end
	return nil
end

-- A commented-out option line, matched exactly (`// tap`), so ordinary
-- comments such as `// tap to click is nice` are never touched.
local function commentedLine(ctx, key, valuePattern)
	local pat = "^%s*//%s*" .. escape(key) .. (valuePattern or "") .. "%s*$"
	for i = ctx.first + 1, ctx.last - 1 do
		if ctx.clean[i]:match("^%s*$") and ctx.lines[i]:match(pat) then
			return i
		end
	end
	return nil
end

local function indentOf(ctx, i)
	return ctx.lines[i]:match("^(%s*)")
end

local function insertLine(ctx, text)
	table.insert(ctx.lines, ctx.last, indentOf(ctx, ctx.first) .. "    " .. text)
	table.insert(ctx.clean, ctx.last, text)
	ctx.last += 1
end

-- Turn a boolean option on or off. With `noInsert`, a missing option is not
-- added (used when restoring the mouse rule, so a rule the user removed by
-- hand is not brought back).
local function setFlag(ctx, key, on, noInsert)
	local active = activeLine(ctx, key)
	if on then
		if active then
			return
		end
		local commented = commentedLine(ctx, key)
		if commented then
			ctx.lines[commented] = indentOf(ctx, commented) .. key
			ctx.clean[commented] = key
		elseif not noInsert then
			insertLine(ctx, key)
		end
	elseif active then
		local line = ctx.lines[active]
		local indent = indentOf(ctx, active)
		ctx.lines[active] = indent .. "// " .. line:sub(#indent + 1)
		ctx.clean[active] = ""
	end
end

local function setSpeed(ctx, value)
	local v = math.max(-1, math.min(1, value))
	local text = "accel-speed " .. formatSpeed(v)
	local active = activeLine(ctx, "accel-speed")
	if math.abs(v) < 0.005 then
		-- 0 is niri's default: comment the option out instead of writing 0.
		if active then
			local indent = indentOf(ctx, active)
			ctx.lines[active] = indent .. "// " .. ctx.lines[active]:sub(#indent + 1)
		end
		return
	end
	if active then
		local line = ctx.lines[active]
		ctx.lines[active] = line:gsub("(accel%-speed%s+)%S+", "%1" .. formatSpeed(v), 1)
		return
	end
	local commented = commentedLine(ctx, "accel-speed", "%s+%-?[%d%.]+")
	if commented then
		ctx.lines[commented] = indentOf(ctx, commented) .. text
	else
		insertLine(ctx, text)
	end
end

local function validationError(res)
	if res.timedOut then
		return noctalia.tr("error.timeout")
	end
	local msg = trim(res.stderr or "")
	return noctalia.tr("error.validate") .. (msg ~= "" and ("\n" .. msg) or "")
end

-- Keep one copy of the user's original config the first time the plugin
-- changes it. Never overwritten afterwards.
local function backupOnce(ctx)
	local dir = noctalia.pluginDataDir()
	if not dir then
		return
	end
	local name = ctx.path:match("([^/]+)$") or "config.kdl"
	local p = dir .. "/" .. name .. ".orig"
	if not noctalia.fileExists(p) then
		noctalia.writeFile(p, ctx.text)
	end
end

-- Write the edited text safely and call cb(ok, err).
--
-- Main config: the new text is written to a hidden file next to it and
-- validated there first (relative includes still resolve); only a valid
-- config is written to the real path, and only if nobody changed the file in
-- the meantime. The real file is rewritten in place, keeping its mode and any
-- symlink.
--
-- Included file: it cannot be validated on its own, so it is written in place
-- and the main config is validated; on failure the old text is put back if the
-- file still holds what was written.
local function commit(ctx, cb)
	local newText = table.concat(ctx.lines, "\n")
	if newText == ctx.text then
		cb(true)
		return
	end
	backupOnce(ctx)

	local finished = false
	local function finish(ok, err)
		if finished then
			return
		end
		finished = true
		if ok then
			pcall(M.publish)
		end
		cb(ok, err)
	end
	-- Async callbacks run outside the caller's pcall: catch errors here so the
	-- service always hears back.
	local function guarded(fn)
		return function(...)
			local ok, e = pcall(fn, ...)
			if not ok then
				finish(false, tostring(e))
			end
		end
	end

	if ctx.path == ctx.main then
		local check = dirname(ctx.main) .. "/.niri-touchpad-check.kdl"
		local wrote, werr = noctalia.writeFile(check, newText)
		if not wrote then
			finish(false, noctalia.tr("error.write", { path = check, reason = tostring(werr) }))
			return
		end
		local started = noctalia.runAsync({ "niri", "validate", "-c", check }, guarded(function(res)
			noctalia.removeFile(check)
			if res.timedOut or res.exitCode ~= 0 then
				finish(false, validationError(res))
				return
			end
			local current = noctalia.readFile(ctx.path)
			if current ~= ctx.text then
				finish(false, noctalia.tr("error.changed"))
				return
			end
			local ok, err = noctalia.writeFile(ctx.path, newText)
			if not ok then
				finish(false, noctalia.tr("error.write", { path = ctx.path, reason = tostring(err) }))
				return
			end
			finish(true)
		end), 10000)
		if not started then
			noctalia.removeFile(check)
			finish(false, noctalia.tr("error.no_niri"))
		end
		return
	end

	local ok, err = noctalia.writeFile(ctx.path, newText)
	if not ok then
		finish(false, noctalia.tr("error.write", { path = ctx.path, reason = tostring(err) }))
		return
	end
	local function restore(reason)
		local current = noctalia.readFile(ctx.path)
		if current == newText then
			local back = noctalia.writeFile(ctx.path, ctx.text)
			if not back then
				finish(false, reason .. "\n" .. noctalia.tr("error.restore_failed", { path = ctx.path }))
				return
			end
		end
		finish(false, reason)
	end
	local started = noctalia.runAsync({ "niri", "validate", "-c", ctx.main }, guarded(function(res)
		if res.timedOut or res.exitCode ~= 0 then
			restore(validationError(res))
		else
			finish(true)
		end
	end), 10000)
	if not started then
		restore(noctalia.tr("error.no_niri"))
	end
end

-- Remove a validation file left behind if the shell exited during a check.
function M.cleanup()
	local check = dirname(M.configPath()) .. "/.niri-touchpad-check.kdl"
	if noctalia.fileExists(check) then
		noctalia.removeFile(check)
	end
end

-- Publish the effective on/off state for the shortcut tile.
function M.publish()
	local s = M.read()
	if s then
		noctalia.state.set(M.KEY_ENABLED, s.enabled)
	end
	return s
end

-- Operations. Each calls cb(ok, err).

function M.opFlag(key, on, cb)
	local ctx, err = locate()
	if not ctx then
		cb(false, err)
		return
	end
	setFlag(ctx, key, on)
	if key == MOUSE_RULE then
		-- An explicit choice replaces any pending restore.
		local p = suspendedFlagPath()
		if p and noctalia.fileExists(p) then
			noctalia.removeFile(p)
		end
	end
	commit(ctx, cb)
end

function M.opSpeed(value, cb)
	local ctx, err = locate()
	if not ctx then
		cb(false, err)
		return
	end
	setSpeed(ctx, value)
	commit(ctx, cb)
end

-- Manual toggle (tile right click, keybind). Turning the touchpad on also
-- works while "disable on external mouse" is set and a mouse is plugged in:
-- that rule is commented out and restored by the next manual "off".
function M.opToggle(want, cb)
	local ctx, err = locate()
	if not ctx then
		cb(false, err)
		return
	end
	local s = readState(ctx)
	if want == nil then
		want = not s.enabled
	end
	if want == s.enabled then
		cb(true)
		return
	end
	local flagPath = suspendedFlagPath()
	if not want then
		setFlag(ctx, "off", true)
		local restore = s.suspended
		if restore then
			setFlag(ctx, MOUSE_RULE, true, true)
		end
		commit(ctx, function(ok, e)
			if ok then
				if restore and flagPath then
					noctalia.removeFile(flagPath)
				end
				noctalia.notify(noctalia.tr("name"), noctalia.tr("notify.disabled"))
			end
			cb(ok, e)
		end)
	else
		setFlag(ctx, "off", false)
		local suspend = s[MOUSE_RULE] and s.mouse and flagPath ~= nil
		if suspend then
			-- Write the marker first: if it cannot be written, do not comment
			-- the rule out, or it could never be restored.
			if not noctalia.writeFile(flagPath, "1\n") then
				cb(false, noctalia.tr("error.write", { path = flagPath, reason = "marker" }))
				return
			end
			setFlag(ctx, MOUSE_RULE, false)
		end
		commit(ctx, function(ok, e)
			if ok then
				noctalia.notify(noctalia.tr("name"), noctalia.tr("notify.enabled"))
			elseif suspend then
				noctalia.removeFile(flagPath)
			end
			cb(ok, e)
		end)
	end
end

---------------------------------------------------------------------------
-- Requests from the panel and the tile to the service
---------------------------------------------------------------------------

local seq = 0

-- Send a request to the service. Returns its sequence id, which comes back
-- in KEY_RESULT when the request is done.
function M.request(op, a, b)
	seq += 1
	local id = tostring(os.time()) .. "-" .. tostring(math.random(1, 1000000)) .. "-" .. tostring(seq)
	noctalia.state.set(M.KEY_REQUEST, table.concat({ id, op, a or "", b or "" }, "\t"))
	return id
end

function M.parseRequest(v)
	if type(v) ~= "string" then
		return nil
	end
	local id, op, a, b = v:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)$")
	if not id then
		return nil
	end
	return { id = id, op = op, a = a, b = b }
end

function M.parseResult(v)
	if type(v) ~= "string" then
		return nil
	end
	local id, err = v:match("^([^\t]*)\t(.*)$")
	return id, err
end

M.parseNumber = parseNumber

return M
