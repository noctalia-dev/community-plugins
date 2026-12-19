--!nonstrict
-- Pure comparisons for the service: flake inputs between two lock files,
-- package versions between two evaluations, Flatpak updates from the TSV
-- files check.sh writes.

local M = {}

function M.quote(s)
	return "'" .. (tostring(s):gsub("'", "'\\''")) .. "'"
end

-- The whole update command goes to the terminal as one argument, so that
-- `a && b` runs in it entirely. A prefix can hold several words and its own
-- quoting; the setting is the user's own, like the update command.
function M.terminalCommand(terminal, cmd)
	return "systemd-run --user --scope --collect --quiet " .. terminal .. " sh -lc " .. M.quote(cmd)
end

-- The update command as the Update button runs it. tack finds its pins from the
-- working directory upwards, and the terminal starts in the home directory, so
-- with tack pins the command runs in the flake directory: a plain `tack update`
-- (or `sudo tack update`, sudo keeps the directory) then finds them. Without
-- tack the command runs as it always did.
function M.updateCommand(cmd, flakeDir, tack)
	if not tack or flakeDir == nil or flakeDir == "" then
		return cmd
	end
	return "cd " .. M.quote(flakeDir) .. " || exit 1\n" .. cmd
end

-- Links come from flake.lock and package metadata, i.e. from whoever controls
-- an input. Only plain http(s) URLs pass: a host, then a port, path, query or
-- fragment. That rules out file://, local paths, a leading dash xdg-open could
-- take for an option, a user part that disguises the host (https://a.org@b.org),
-- and whitespace and shell metacharacters, should a browser wrapper be careless.
function M.safeUrl(url)
	if type(url) ~= "string" or #url > 2048 then
		return nil
	end
	local rest = url:match("^https?://%w[%w%-%.]*(.*)$")
	if rest == nil or rest:find("[^%w%-%._~:/%?#%[%]@%+,=%%&]") ~= nil then
		return nil
	end
	if rest ~= "" and rest:match("^:%d+$") == nil and rest:match("^:%d+[/%?#]") == nil and rest:match("^[/%?#]") == nil then
		return nil
	end
	return url
end

-- A URL can carry credentials (https://token@host/..., ?token=...); they stay
-- out of the panel and result.json.
local function withoutCredentials(url)
	return (tostring(url):gsub("//[^/@]*@", "//"):gsub("[%?#].*$", ""))
end

local function shortRev(locked)
	if type(locked) ~= "table" then
		return ""
	end
	if type(locked.rev) == "string" then
		return locked.rev:sub(1, 7)
	end
	-- Tarball inputs (channels) have no rev; their URL names the release.
	if type(locked.url) == "string" then
		return withoutCredentials(locked.url):match("([^/]+)/[^/]*$") or ""
	end
	return ""
end

local function source(original)
	if type(original) ~= "table" then
		return ""
	end
	if original.owner ~= nil and original.repo ~= nil then
		local ref = original.ref ~= nil and ("/" .. original.ref) or ""
		return tostring(original.type) .. ":" .. original.owner .. "/" .. original.repo .. ref
	end
	return withoutCredentials(original.url or original.path or original.type or "")
end

-- Web page with the commits between two revisions, where the host has one.
local function compareUrl(original, oldLocked, newLocked)
	if type(original) ~= "table" or type(oldLocked) ~= "table" or type(newLocked) ~= "table" then
		return nil
	end
	if oldLocked.rev == nil or newLocked.rev == nil or original.owner == nil or original.repo == nil then
		return nil
	end
	local hosts = { github = "https://github.com", gitlab = "https://gitlab.com", codeberg = "https://codeberg.org" }
	local base = hosts[original.type]
	if base == nil then
		return nil
	end
	-- Self-hosted instance: github:owner/repo?host=git.example.org
	if original.host ~= nil then
		base = "https://" .. tostring(original.host)
	end
	local sep = original.type == "gitlab" and "/-/compare/" or "/compare/"
	return M.safeUrl(base .. "/" .. original.owner .. "/" .. original.repo .. sep .. oldLocked.rev .. "..." .. newLocked.rev)
end

local function rootInputs(lock)
	if type(lock) ~= "table" or type(lock.nodes) ~= "table" then
		return nil
	end
	local root = lock.nodes[lock.root or "root"]
	if type(root) ~= "table" then
		return nil
	end
	return root.inputs or {}
end

-- Direct inputs of the flake whose locked content differs. Inputs that follow
-- another one (lists in the lock) are left out, they show up under that one.
function M.inputs(oldLock, newLock, ignored)
	local oldInputs = rootInputs(oldLock)
	local newInputs = rootInputs(newLock)
	if oldInputs == nil or newInputs == nil then
		return nil
	end
	local skip = {}
	for _, name in ipairs(ignored or {}) do
		skip[tostring(name):match("^%s*(.-)%s*$")] = true
	end
	local rows = {}
	for name, oldKey in pairs(oldInputs) do
		local newKey = newInputs[name]
		if type(oldKey) == "string" and type(newKey) == "string" then
			local old = oldLock.nodes[oldKey] or {}
			local new = newLock.nodes[newKey] or {}
			local oldHash = old.locked and old.locked.narHash
			local newHash = new.locked and new.locked.narHash
			if not skip[name] and oldHash ~= newHash then
				table.insert(rows, {
					name = name,
					source = source(new.original or old.original),
					oldRev = shortRev(old.locked),
					newRev = shortRev(new.locked),
					oldDate = tonumber(old.locked and old.locked.lastModified) or 0,
					newDate = tonumber(new.locked and new.locked.lastModified) or 0,
					url = compareUrl(new.original or old.original, old.locked, new.locked),
				})
			end
		end
	end
	table.sort(rows, function(a, b)
		return a.name:lower() < b.name:lower()
	end)
	return rows
end

-- Where a tack pin comes from, in the shape of a flake.lock "original": owner,
-- repo and host from the locked entry for forges, the ref from the URL the pin
-- was declared with (github:owner/repo/ref), else that URL itself.
local function tackOriginal(entry, declared)
	declared = type(declared) == "string" and declared or nil
	if type(entry.owner) == "string" and type(entry.repo) == "string" then
		return {
			type = entry.type,
			owner = entry.owner,
			repo = entry.repo,
			host = type(entry.host) == "string" and entry.host or nil,
			ref = declared and declared:match("^[%w%-]+:[^/?#]+/[^/?#]+/([^?#]+)") or nil,
		}
	end
	return { type = entry.type, url = declared or entry.url }
end

-- tack (github:manic-systems/tack) keeps its pins in .tack/pins.lock.json: one
-- entry per pin with the locked attributes at its top level, beside tack's own
-- keys starting with "$" ("$declared": pin name -> declared URL). Shaped like a
-- flake.lock here, so M.inputs compares pins the way it compares inputs.
function M.tackLock(pins)
	if type(pins) ~= "table" then
		return nil
	end
	local declared = type(pins["$declared"]) == "table" and pins["$declared"] or {}
	local nodes = { root = { inputs = {} } }
	for name, entry in pairs(pins) do
		if type(name) == "string" and name:sub(1, 1) ~= "$" and type(entry) == "table" then
			-- Own keys, so a pin named "root" cannot replace the root node.
			local key = "pin:" .. name
			nodes.root.inputs[name] = key
			nodes[key] = { locked = entry, original = tackOriginal(entry, declared[name]) }
		end
	end
	return { root = "root", version = 7, nodes = nodes }
end

-- Changed tack pins as input rows, marked with tack = true and "tack" before
-- the source, so the panel tells them from flake inputs of the same name.
function M.pins(oldPins, newPins, ignored)
	local rows = M.inputs(M.tackLock(oldPins), M.tackLock(newPins), ignored)
	for _, row in ipairs(rows or {}) do
		row.tack = true
		row.source = row.source ~= "" and ("tack · " .. row.source) or "tack"
	end
	return rows
end

-- The rows of one kind (tack pins or flake inputs) from an earlier result, to
-- keep them when this run could not ask that kind for new revisions.
function M.inputsOfKind(rows, tack)
	if type(rows) ~= "table" then
		return nil
	end
	local out = {}
	for _, row in ipairs(rows) do
		if (row.tack == true) == tack then
			table.insert(out, row)
		end
	end
	return out
end

-- Flake input rows and tack pin rows in one list, by name; nil when neither
-- side has a lock to compare.
function M.mergeInputs(inputs, pins)
	if inputs == nil and pins == nil then
		return nil
	end
	local rows = {}
	for _, list in ipairs({ inputs or {}, pins or {} }) do
		for _, row in ipairs(list) do
			table.insert(rows, row)
		end
	end
	table.sort(rows, function(a, b)
		if a.name:lower() ~= b.name:lower() then
			return a.name:lower() < b.name:lower()
		end
		return a.tack ~= true and b.tack == true
	end)
	return rows
end

-- name -> versions joined with ", ", and name -> { c, h } (changelog and
-- homepage, the first non-empty one seen).
local function versions(list)
	local byName = {}
	local meta = {}
	for _, entry in ipairs(type(list) == "table" and list or {}) do
		local name = tostring(entry.n or "")
		if name ~= "" then
			byName[name] = byName[name] or {}
			byName[name][tostring(entry.v or "")] = true
			local m = meta[name] or { c = "", h = "" }
			if m.c == "" then
				m.c = tostring(entry.c or "")
			end
			if m.h == "" then
				m.h = tostring(entry.h or "")
			end
			meta[name] = m
		end
	end
	local out = {}
	for name, set in pairs(byName) do
		local list2 = {}
		for v in pairs(set) do
			table.insert(list2, v)
		end
		table.sort(list2)
		out[name] = table.concat(list2, ", ")
	end
	return out, meta
end

-- Where to read what changed: the package's meta.changelog (often for that
-- very version), else the releases page when the homepage is a GitHub repo.
local function changesUrl(m)
	local changelog = M.safeUrl(m.c)
	if changelog ~= nil then
		return changelog, "changelog"
	end
	local repo = tostring(m.h or ""):match("^https?://github%.com/([%w%._%-]+/[%w%._%-]+)")
	if repo ~= nil then
		local url = M.safeUrl("https://github.com/" .. repo:gsub("%.git$", "") .. "/releases")
		if url ~= nil then
			return url, "releases"
		end
	end
	return nil, nil
end

-- Packages whose version changes, appears or disappears; kind says which
-- ("changed", "added", "removed"), old/new are "" on the side that is missing.
-- The changes link comes from the new side, for removed packages from the old
-- one, and is nil when there is none.
function M.packages(oldList, newList)
	local old, oldMeta = versions(oldList)
	local new, newMeta = versions(newList)
	local rows = {}
	local function add(name, kind, o, n, meta)
		local url, urlKind = changesUrl(meta)
		table.insert(rows, { name = name, kind = kind, old = o, new = n, changes = url, changesKind = urlKind })
	end
	for name, v in pairs(old) do
		if new[name] == nil then
			add(name, "removed", v, "", oldMeta[name])
		elseif new[name] ~= v then
			add(name, "changed", v, new[name], newMeta[name])
		end
	end
	for name, v in pairs(new) do
		if old[name] == nil then
			add(name, "added", "", v, newMeta[name])
		end
	end
	table.sort(rows, function(a, b)
		return a.name:lower() < b.name:lower()
	end)
	return rows
end

local function tsv(text)
	local rows = {}
	for line in tostring(text or ""):gmatch("[^\n]+") do
		local fields = {}
		for field in (line .. "\t"):gmatch("([^\t]*)\t") do
			table.insert(fields, field)
		end
		table.insert(rows, fields)
	end
	return rows
end

-- installed: installation, application, branch, version, name, origin.
-- updates: installation, application, branch, new version.
function M.flatpak(installedText, updatesText)
	local installed = {}
	for _, f in ipairs(tsv(installedText)) do
		installed[(f[1] or "") .. "|" .. (f[2] or "") .. "|" .. (f[3] or "")] = { version = f[4] or "", name = f[5] or "", origin = f[6] or "" }
	end
	local rows = {}
	for _, f in ipairs(tsv(updatesText)) do
		local app = f[2] or ""
		if app ~= "" then
			local have = installed[(f[1] or "") .. "|" .. app .. "|" .. (f[3] or "")] or {}
			table.insert(rows, {
				installation = f[1] or "",
				app = app,
				branch = f[3] or "",
				name = (have.name ~= nil and have.name ~= "") and have.name or app,
				old = have.version or "",
				new = f[4] or "",
				-- Flathub shows the release notes on the app page; runtimes
				-- (versioned branches) have no such page.
				changes = (have.origin == "flathub" and f[3] == "stable") and M.safeUrl("https://flathub.org/apps/" .. app) or nil,
			})
		end
	end
	table.sort(rows, function(a, b)
		return a.name:lower() < b.name:lower()
	end)
	return rows
end

-- Every listed row counts: an input with new commits is an update even when
-- no package version changes (a package built from it can keep its version).
-- A list is absent while its check is off or unavailable, hence the lookup by
-- name: ipairs over { r.packages, r.flatpak, r.inputs } would stop at that nil.
function M.pendingCount(r)
	local n = 0
	for _, field in ipairs({ "packages", "flatpak", "inputs" }) do
		local list = r[field]
		if type(list) == "table" then
			n += #list
		end
	end
	return n
end

-- One size as Nix prints it ("1.2 GiB"), or "" for anything else.
local function size(text)
	return tostring(text or ""):match("^%s*(%d[%d%.]* %a?i?B)%s*$") or ""
end

-- What `nix build --dry-run` says the new system needs: store paths to download
-- with their sizes, derivations to build. nil when it said nothing usable.
function M.dryRun(text)
	if type(text) ~= "string" or text == "" then
		return nil
	end
	local estimate = { build = 0, fetch = 0, download = "", unpacked = "" }
	local found = false
	local built = text:match("these (%d+) derivations will be built")
	if built ~= nil then
		estimate.build = tonumber(built)
		found = true
	elseif text:find("this derivation will be built", 1, true) ~= nil then
		estimate.build = 1
		found = true
	end
	local fetched, download, unpacked = text:match("these (%d+) paths will be fetched %(([^,]+) download, ([^%)]+) unpacked%)")
	if fetched == nil then
		download, unpacked = text:match("this path will be fetched %(([^,]+) download, ([^%)]+) unpacked%)")
		fetched = download ~= nil and "1" or nil
	end
	if fetched ~= nil then
		estimate.fetch = tonumber(fetched)
		estimate.download = size(download)
		estimate.unpacked = size(unpacked)
		found = true
	end
	if not found and text:find("will be", 1, true) ~= nil then
		return nil
	end
	return estimate
end

-- Two package lists as one, either may be missing.
function M.concat(a, b)
	local out = {}
	-- Not ipairs({ a, b }): it would stop at a missing first list.
	for _, list in { a, b } do
		for _, entry in ipairs(type(list) == "table" and list or {}) do
			table.insert(out, entry)
		end
	end
	return out
end

-- Restart needed when the running kernel, initrd or kernel modules are not the
-- ones of the current system. `paths` are the resolved links in the order
-- booted/current kernel, initrd, kernel-modules; nil when they say nothing.
function M.reboot(paths)
	if type(paths) ~= "table" or #paths ~= 6 then
		return nil
	end
	if paths[1] == paths[2] and paths[3] == paths[4] and paths[5] == paths[6] then
		return nil
	end
	local function kernel(path)
		return tostring(path):match("%-linux%-([%w%.%-_]+)/") or ""
	end
	return { running = kernel(paths[1]), installed = kernel(paths[2]) }
end

-- Closure size from `nix path-info --closure-size`: the path, then the bytes.
function M.closureSize(text)
	return tonumber(tostring(text or ""):match("%s(%d+)%s*$"))
end

-- Generation number from a profile's link target: "system-212-link",
-- "home-manager-267-link".
function M.generation(text)
	return tonumber(tostring(text or ""):match("%-(%d+)%-link%s*$"))
end

-- Bytes from du's total line for the store, "118681122946\t/nix/store".
function M.duSize(line)
	return tonumber(tostring(line or ""):match("^(%d+)%s+/nix/store/?$"))
end

return M
