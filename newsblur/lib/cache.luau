--!nonstrict
-- lib/cache.luau
-- Atomic JSON snapshots in pluginDataDir(), with schema checks, size caps and
-- owner-only permissions. Nothing here ever publishes a credential.
local M = {}

M.SCHEMA = 1

-- Byte caps per file. A snapshot that grows past its cap is dropped instead of
-- rewritten; the network rebuilds it.
M.CAPS = {
	["feeds.json"] = 1024 * 1024,
	["pages.json"] = 2 * 1024 * 1024,
	["articles.json"] = 4 * 1024 * 1024,
	["queue.json"] = 1024 * 1024,
}

function M.dir()
	local dir = noctalia.pluginDataDir()
	if type(dir) ~= "string" or dir == "" then
		return nil
	end
	return dir
end

function M.path(name)
	local dir = M.dir()
	if dir == nil then
		return nil
	end
	return dir .. "/" .. name
end

function M.tmpDir()
	local dir = M.dir()
	return dir and (dir .. "/tmp") or nil
end

function M.ensurePrivateDirs()
	local dir = M.dir()
	if dir ~= nil then
		noctalia.mkdirAll(dir)
		if noctalia.commandExists("chmod") then
			pcall(noctalia.runAsync, { "chmod", "700", dir })
		end
	end
	local tmp = M.tmpDir()
	if tmp ~= nil then
		noctalia.mkdirAll(tmp)
		if noctalia.commandExists("chmod") then
			pcall(noctalia.runAsync, { "chmod", "700", tmp })
		end
	end
end

function M.load(name, schema)
	local path = M.path(name)
	if path == nil or not noctalia.fileExists(path) then
		return nil
	end
	local raw = noctalia.readFile(path)
	if type(raw) ~= "string" or raw == "" then
		return nil
	end
	local ok, data = pcall(noctalia.json.decode, raw)
	if not ok or type(data) ~= "table" then
		noctalia.log("newsblur: discarded corrupt cache " .. name)
		return nil
	end
	if schema ~= nil and data.schema ~= schema then
		noctalia.log("newsblur: cache schema changed, rebuilding " .. name)
		return nil
	end
	return data
end

function M.save(name, payload)
	local path = M.path(name)
	if path == nil or type(payload) ~= "table" then
		return false
	end
	M.ensurePrivateDirs()
	local encoded = noctalia.json.encode(payload)
	if type(encoded) ~= "string" then
		return false
	end
	local cap = M.CAPS[name]
	if cap ~= nil and #encoded > cap then
		noctalia.log("newsblur: cache " .. name .. " over its size cap, dropped")
		return false
	end
	local tmp = path .. ".tmp"
	if not noctalia.writeFile(tmp, encoded) then
		return false
	end
	if noctalia.commandExists("chmod") then
		pcall(noctalia.runAsync, { "chmod", "600", tmp })
	end
	if not noctalia.renameFile(tmp, path) then
		return false
	end
	if noctalia.commandExists("chmod") then
		pcall(noctalia.runAsync, { "chmod", "600", path })
	end
	return true
end

function M.remove(name)
	local path = M.path(name)
	if path ~= nil and noctalia.fileExists(path) then
		noctalia.removeFile(path)
	end
end

-- Sign-out removes every file the plugin owns in the data dir, the tmp
-- directory included, but leaves user settings untouched (they live in the
-- shell config, not here).
function M.clearAll()
	local names = { "session.json", "feeds.json", "pages.json", "articles.json", "queue.json", "meta.json" }
	for _, name in ipairs(names) do
		M.remove(name)
	end
	local tmp = M.tmpDir()
	if tmp ~= nil then
		local entries = noctalia.listDir(tmp)
		if type(entries) == "table" then
			for _, entry in ipairs(entries) do
				noctalia.removeFile(tmp .. "/" .. entry)
			end
		end
	end
end

-- Login leaves a body/jar/response behind if the process is killed mid-flight.
-- Anything older than ten minutes is an orphan and is removed at boot.
function M.cleanupTmp()
	M.ensurePrivateDirs()
	local tmp = M.tmpDir()
	if tmp == nil then
		return
	end
	local entries = noctalia.listDir(tmp)
	if type(entries) ~= "table" then
		return
	end
	local now = os.time()
	for _, entry in ipairs(entries) do
		local info = noctalia.fileInfo(tmp .. "/" .. entry)
		if type(info) == "table" and info.isDir ~= true and (now - (info.mtime or now)) > 600 then
			noctalia.removeFile(tmp .. "/" .. entry)
		end
	end
end

function M.tmpFile(prefix)
	local tmp = M.tmpDir()
	if tmp == nil then
		return nil
	end
	M.ensurePrivateDirs()
	local seed = tostring(os.time()) .. "-" .. tostring(math.random(100000, 999999))
	return tmp .. "/" .. prefix .. "-" .. seed
end

return M
